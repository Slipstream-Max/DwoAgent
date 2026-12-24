//! Per-user local IPC listener (Windows Named Pipe / Unix Domain Socket).

#[cfg(unix)]
use std::path::Path;

use anyhow::Result;
use dwo_client::endpoint::endpoint_result;
pub use dwo_client::local::LocalStream;
use tokio_util::sync::CancellationToken;

/// Serve the per-user local IPC endpoint with owner-only access controls.
pub async fn serve_with<F, Fut>(shutdown: CancellationToken, handler: F) -> Result<()>
where
    F: Fn(LocalStream, Option<u32>) -> Fut + Clone + Send + Sync + 'static,
    Fut: std::future::Future<Output = Result<()>> + Send + 'static,
{
    let endpoint = endpoint_result()?;
    serve_at_with(shutdown, &endpoint, handler).await
}

pub async fn serve_at_with<F, Fut>(
    shutdown: CancellationToken,
    endpoint: &str,
    handler: F,
) -> Result<()>
where
    F: Fn(LocalStream, Option<u32>) -> Fut + Clone + Send + Sync + 'static,
    Fut: std::future::Future<Output = Result<()>> + Send + 'static,
{
    #[cfg(windows)]
    {
        serve_windows(shutdown, endpoint, handler).await
    }
    #[cfg(unix)]
    {
        serve_unix(shutdown, Path::new(endpoint), handler).await
    }
}

#[cfg(windows)]
async fn serve_windows<F, Fut>(
    shutdown: CancellationToken,
    endpoint: &str,
    handler: F,
) -> Result<()>
where
    F: Fn(LocalStream, Option<u32>) -> Fut + Clone + Send + Sync + 'static,
    Fut: std::future::Future<Output = Result<()>> + Send + 'static,
{
    use anyhow::Context;
    use dwo_client::local::{WindowsPipeSecurity, peer_pid};
    use tokio::net::windows::named_pipe::ServerOptions;

    let security = WindowsPipeSecurity::current_user()?;
    let mut first = true;
    loop {
        let mut options = ServerOptions::new();
        options.reject_remote_clients(true);
        if first {
            options.first_pipe_instance(true);
            first = false;
        }
        let mut attributes = security.attributes();
        // SAFETY: `security` owns the descriptor and outlives every pipe instance.
        let server = unsafe {
            options.create_with_security_attributes_raw(
                endpoint,
                (&mut attributes as *mut windows_sys::Win32::Security::SECURITY_ATTRIBUTES).cast(),
            )
        }
        .with_context(|| format!("listen on {endpoint}"))?;
        tokio::select! {
            result = server.connect() => result?,
            _ = shutdown.cancelled() => break,
        }
        let handler = handler.clone();
        tokio::spawn(async move {
            let peer = peer_pid(&server);
            if let Err(error) = handler(server, peer).await {
                tracing::warn!(
                    event = "ipc.connection_failed",
                    error = %format!("{error:#}"),
                    "IPC connection failed"
                );
            }
        });
    }
    Ok(())
}

#[cfg(unix)]
async fn serve_unix<F, Fut>(shutdown: CancellationToken, endpoint: &Path, handler: F) -> Result<()>
where
    F: Fn(LocalStream, Option<u32>) -> Fut + Clone + Send + Sync + 'static,
    Fut: std::future::Future<Output = Result<()>> + Send + 'static,
{
    use dwo_client::endpoint::{bind_unix_listener, current_uid, remove_endpoint_if_owned};
    use dwo_client::local::{PEER_CREDENTIALS_SUPPORTED, peer_pid, peer_uid};

    let listener = bind_unix_listener(endpoint)?;
    let owner = current_uid();
    loop {
        tokio::select! {
            accepted = listener.accept() => {
                let (stream, _) = accepted?;
                match peer_uid(&stream) {
                    Some(peer) if peer == owner => {}
                    Some(peer) => {
                        tracing::warn!(
                            event = "ipc.peer_rejected",
                            peer_uid = peer,
                            "refusing an IPC peer owned by another user"
                        );
                        continue;
                    }
                    None if PEER_CREDENTIALS_SUPPORTED => {
                        tracing::warn!(
                            event = "ipc.peer_rejected",
                            "cannot verify the IPC peer uid; refusing the connection"
                        );
                        continue;
                    }
                    None => {
                        tracing::warn!(
                            event = "ipc.peer_unverified",
                            "this kernel does not report peer credentials; relying on the private runtime directory"
                        );
                    }
                }
                let handler = handler.clone();
                let peer = peer_pid(&stream);
                tokio::spawn(async move {
                    if let Err(error) = handler(stream, peer).await {
                        tracing::warn!(
                            event = "ipc.connection_failed",
                            error = %format!("{error:#}"),
                            "IPC connection failed"
                        );
                    }
                });
            }
            _ = shutdown.cancelled() => break,
        }
    }
    remove_endpoint_if_owned(endpoint);
    Ok(())
}
