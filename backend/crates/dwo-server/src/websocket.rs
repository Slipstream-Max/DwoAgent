//! Remote TLS WebSocket + public tunnel listener.
//!
//! Feeds `Message::Text` frames directly into [`crate::router::ConnectionRouter`]
//! with zero intermediate duplex pipes and zero double JSON serialization.

mod builtin;

use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, Result};
use dwo_host::{Host, HostEvent, TunnelState};
use dwo_protocol::CallerScope;
use futures::{SinkExt, StreamExt};
use subtle::ConstantTimeEq;
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpListener;
#[cfg(test)]
use tokio::net::TcpStream;
use tokio::sync::{OwnedSemaphorePermit, Semaphore, mpsc};
use tokio::task::JoinHandle;
use tokio_tungstenite::WebSocketStream;
use tokio_tungstenite::tungstenite::handshake::server::{Request, Response};
use tokio_tungstenite::tungstenite::http::StatusCode;
use tokio_tungstenite::tungstenite::protocol::{Message, WebSocketConfig};
use tokio_util::sync::CancellationToken;

use crate::router::{ConnectionRouter, MAX_MESSAGE_BYTES};

const MAX_CONNECTIONS: usize = 64;
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);

/// Runs the optional remote transport until the Host shuts down.
pub async fn serve(host: Arc<Host>) -> Result<()> {
    tokio::try_join!(serve_direct(host.clone()), builtin::supervise(host))?;
    Ok(())
}

async fn serve_direct(host: Arc<Host>) -> Result<()> {
    let (_replay, mut events) = host.subscribe_events(None, 1, None).await;
    let shutdown = host.shutdown_token();
    let mut running: Option<RunningWebsocket> = None;
    let mut health_check = tokio::time::interval(Duration::from_secs(5));

    reconcile(&host, &mut running).await;

    loop {
        tokio::select! {
            _ = shutdown.cancelled() => break,
            event = events.recv() => {
                match event {
                    Ok(HostEvent { event, .. }) if event == "websocket.changed" => {
                        reconcile(&host, &mut running).await;
                    }
                    Ok(_) => {}
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                        reconcile(&host, &mut running).await;
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                }
            }
            _ = health_check.tick() => {
                let should_reconcile = running
                    .as_ref()
                    .is_some_and(RunningWebsocket::is_finished)
                    || (running.is_none() && host.websocket_snapshot().enabled);
                if should_reconcile {
                    reconcile(&host, &mut running).await;
                }
            }
        }
    }

    if let Some(listener) = running.take() {
        listener.stop().await;
    }
    host.set_websocket_running(false);
    Ok(())
}

async fn reconcile(host: &Arc<Host>, running: &mut Option<RunningWebsocket>) {
    let runtime = match host.websocket_runtime().await {
        Ok(runtime) => runtime,
        Err(error) => {
            host.set_websocket_running(false);
            tracing::warn!(event = "websocket.config_failed", error = %format!("{error:#}"), "cannot load WebSocket runtime");
            return;
        }
    };

    if running.as_ref().is_some_and(|listener| {
        runtime.config.enabled && !listener.is_finished() && listener.matches(&runtime)
    }) {
        return;
    }

    if let Some(listener) = running.take() {
        listener.stop().await;
    }
    host.set_websocket_running(false);

    if !runtime.config.enabled {
        return;
    }

    match RunningWebsocket::start(host.clone(), runtime).await {
        Ok(listener) => {
            host.set_websocket_running(true);
            *running = Some(listener);
        }
        Err(error) => {
            tracing::warn!(event = "websocket.listen_failed", error = %format!("{error:#}"), "WebSocket transport is unavailable");
        }
    }
}

struct RunningWebsocket {
    config: dwo_agent_service::WebsocketConfig,
    token: String,
    shutdown: CancellationToken,
    task: JoinHandle<()>,
}

impl RunningWebsocket {
    async fn start(host: Arc<Host>, runtime: dwo_host::WebsocketRuntime) -> Result<Self> {
        let address = runtime.config.socket_addr().map_err(anyhow::Error::msg)?;
        let listener = TcpListener::bind(address)
            .await
            .with_context(|| format!("listen on {address}"))?;
        let config = runtime.config.clone();
        let tls = if config.mode == dwo_agent_service::WebsocketMode::Lan {
            Some(tokio_rustls::TlsAcceptor::from(Arc::new(
                host.lan_tls_config().await?,
            )))
        } else {
            None
        };
        let token_value = runtime.token.clone();
        let shutdown = CancellationToken::new();
        let task_shutdown = shutdown.clone();
        let token = Arc::new(runtime.token);
        let connections = Arc::new(Semaphore::new(MAX_CONNECTIONS));
        let task = tokio::spawn(async move {
            loop {
                tokio::select! {
                    accepted = listener.accept() => {
                        let Ok((stream, _)) = accepted else {
                            tracing::warn!(event = "websocket.accept_failed", "WebSocket listener stopped");
                            break;
                        };
                        let token = token.clone();
                        let tls = tls.clone();
                        let Ok(permit) = connections.clone().try_acquire_owned() else { continue };
                        let host = host.clone();
                        let connection_shutdown = task_shutdown.clone();
                        tokio::spawn(async move {
                            let result = async {
                                let tls_stream = async {
                                    let Some(tls) = tls else { return Ok::<_, anyhow::Error>(None); };
                                    let mut first = [0];
                                    if stream.peek(&mut first).await? == 0 || first[0] != 22 {
                                        return Ok(None);
                                    }
                                    Ok(Some(tls))
                                };
                                let acceptor = tokio::select! {
                                    result = tokio::time::timeout(HANDSHAKE_TIMEOUT, tls_stream) => result??,
                                    _ = connection_shutdown.cancelled() => return Ok(()),
                                };
                                if let Some(tls) = acceptor {
                                    let stream = tokio::select! {
                                        result = tokio::time::timeout(HANDSHAKE_TIMEOUT, tls.accept(stream)) => result??,
                                        _ = connection_shutdown.cancelled() => return Ok(()),
                                    };
                                    serve_connection(stream, host, None, true, permit, connection_shutdown).await
                                } else {
                                    serve_connection(stream, host, Some(&token), false, permit, connection_shutdown).await
                                }
                            }.await;
                            if let Err(error) = result {
                                tracing::debug!(event = "websocket.connection_failed", error = %format!("{error:#}"), "WebSocket connection ended");
                            }
                        });
                    }
                    _ = task_shutdown.cancelled() => break,
                }
            }
            host.set_websocket_running(false);
        });
        Ok(Self {
            config,
            token: token_value,
            shutdown,
            task,
        })
    }

    fn matches(&self, runtime: &dwo_host::WebsocketRuntime) -> bool {
        self.config.port == runtime.config.port
            && self.config.mode == runtime.config.mode
            && self.token == runtime.token
    }

    fn is_finished(&self) -> bool {
        self.task.is_finished()
    }

    async fn stop(self) {
        self.shutdown.cancel();
        let _ = self.task.await;
    }
}

#[allow(clippy::result_large_err)]
async fn serve_connection<S: AsyncRead + AsyncWrite + Unpin>(
    stream: S,
    host: Arc<Host>,
    legacy_token: Option<&str>,
    secure: bool,
    _permit: OwnedSemaphorePermit,
    shutdown: CancellationToken,
) -> Result<()> {
    let credentials = if secure {
        host.paired_credentials().await?
    } else {
        Vec::new()
    };
    let (mut pairing, mut paired) = (None, None);
    let handshake = async {
        let config = WebSocketConfig::default()
            .max_message_size(Some(MAX_MESSAGE_BYTES - 1))
            .max_frame_size(Some(MAX_MESSAGE_BYTES - 1));
        tokio_tungstenite::accept_hdr_async_with_config(
            stream,
            |request: &Request, mut response: Response| {
                if secure && request.uri().path() == "/pair" && request.uri().query().is_none() {
                    if let Some(value) = bearer(request).filter(|value| value.len() == 43) {
                        pairing = Some(value.to_owned());
                        return Ok(response);
                    }
                    *response.status_mut() = StatusCode::UNAUTHORIZED;
                } else if request.uri().path() != "/" {
                    *response.status_mut() = StatusCode::NOT_FOUND;
                } else if legacy_token.is_some_and(|token| token_matches(request, token)) {
                    return Ok(response);
                } else {
                    if let Some(value) = bearer(request).filter(|_| request.uri().query().is_none())
                    {
                        paired = credentials
                            .iter()
                            .find(|(_, token, revoked)| {
                                !revoked.is_cancelled()
                                    && bool::from(token.as_bytes().ct_eq(value.as_bytes()))
                            })
                            .map(|(id, _, revoked)| (id.clone(), revoked.clone()));
                    }
                    if paired.is_some() {
                        return Ok(response);
                    }
                    *response.status_mut() = StatusCode::UNAUTHORIZED;
                }
                Err(response.map(|_| Some("WebSocket authentication or path failed".to_string())))
            },
            Some(config),
        )
        .await
        .context("WebSocket handshake")
    };
    let websocket = tokio::select! {
        result = tokio::time::timeout(HANDSHAKE_TIMEOUT, handshake) => result.context("WebSocket handshake timed out")??,
        _ = shutdown.cancelled() => return Ok(()),
    };
    if let Some(token) = pairing {
        return tokio::select! {
            _ = shutdown.cancelled() => Ok(()),
            result = serve_pairing(websocket, host, &token) => result,
        };
    }
    let scope = if paired.is_some() {
        CallerScope::RemotePaired
    } else {
        CallerScope::RemoteLegacy
    };
    let (terminals, revoked) = match paired {
        Some((device_id, revoked)) => {
            host.touch_paired_device(&device_id).await;
            (
                Some(Arc::new(dwo_host::ConnectionTerminals::new(device_id))),
                revoked,
            )
        }
        None => (None, CancellationToken::new()),
    };
    if revoked.is_cancelled() {
        return Ok(());
    }

    let (outgoing, mut outgoing_rx) = mpsc::channel::<String>(64);
    let host_shutdown = host.shutdown_token();
    let mut router = ConnectionRouter::new(host, None, scope, outgoing);
    router.terminals = terminals;
    let (mut socket_write, mut socket_read) = websocket.split();

    // Poll both halves for the lifetime of this connection. A slow history
    // download must leave the reader free to accept a prompt or cancellation.
    // The single writer also keeps draining the bounded FIFO when handle_frame
    // itself has to wait for space to enqueue a reply.
    let stopping = || {
        revoked.is_cancelled() || shutdown.is_cancelled() || host_shutdown.is_cancelled()
    };
    let mut writing = false;
    let writer = async {
        while let Some(text) = outgoing_rx.recv().await {
            if stopping() {
                break;
            }
            writing = true;
            socket_write.send(Message::Text(text.into())).await?;
            writing = false;
        }
        Ok::<(), anyhow::Error>(())
    };
    let reader = async {
        while !stopping() {
            tokio::select! {
                incoming = socket_read.next() => match incoming {
                    Some(Ok(Message::Text(text))) => {
                        anyhow::ensure!(text.len() < MAX_MESSAGE_BYTES, "WebSocket message exceeds size limit");
                        router.handle_frame(text.as_bytes()).await?;
                    }
                    Some(Ok(Message::Close(_))) | None => break,
                    Some(Ok(Message::Binary(_))) => anyhow::bail!("binary frames are unsupported"),
                    Some(Ok(_)) => {}
                    Some(Err(error)) => return Err(error.into()),
                },
                finished = router.tasks.join_next(), if !router.tasks.is_empty() => {
                    match finished.context("connection workers stopped")? {
                        Ok(result) => result?,
                        Err(error) if error.is_cancelled() => {}
                        Err(error) => return Err(error.into()),
                    }
                }
            }
        }
        Ok::<(), anyhow::Error>(())
    };
    let result = tokio::select! {
        biased;
        _ = revoked.cancelled() => Ok(()),
        _ = shutdown.cancelled() => Ok(()),
        _ = host_shutdown.cancelled() => Ok(()),
        result = reader => result,
        result = writer => result,
    };

    router.abort_all();
    drop(router);
    // Closing a partially written frame would flush its remaining application
    // data even after revocation. Drop that connection without another write.
    if !writing {
        let _ = tokio::time::timeout(Duration::from_secs(1), socket_write.close()).await;
    }
    result
}

async fn serve_pairing<S: AsyncRead + AsyncWrite + Unpin>(
    mut socket: WebSocketStream<S>,
    host: Arc<Host>,
    token: &str,
) -> Result<()> {
    use serde_json::{Value, json};
    let first = tokio::time::timeout(HANDSHAKE_TIMEOUT, socket.next()).await?;
    let Some(Ok(Message::Text(text))) = first else {
        return Ok(());
    };
    anyhow::ensure!(text.len() <= 512, "pairing request too large");
    let body: Value = serde_json::from_str(&text)?;
    let result = host
        .begin_device_pairing(token, body["name"].as_str().unwrap_or_default())
        .await;
    let Ok((reply, expires)) = result else {
        socket
            .send(Message::Text(
                json!({"status": "invalid"}).to_string().into(),
            ))
            .await?;
        return Ok(());
    };
    socket
        .send(Message::Text(
            json!({"status": "waiting"}).to_string().into(),
        ))
        .await?;
    tokio::pin!(reply);
    let result = loop {
        tokio::select! {
            incoming = socket.next() => match incoming {
                Some(Ok(Message::Ping(_) | Message::Pong(_))) => {}
                _ => return Ok(()),
            },
            answer = &mut reply => break match answer {
                Ok(Some(token)) => json!({"status": "accepted", "token": token}),
                Ok(None) => json!({"status": "declined"}),
                Err(_) => json!({"status": "invalid"}),
            },
            _ = tokio::time::sleep_until(expires) => break json!({"status": "invalid"}),
        }
    };
    socket
        .send(Message::Text(result.to_string().into()))
        .await?;
    Ok(())
}

fn bearer(request: &Request) -> Option<&str> {
    request
        .headers()
        .get("authorization")?
        .to_str()
        .ok()?
        .strip_prefix("Bearer ")
}

fn token_matches(request: &Request, expected: &str) -> bool {
    let Some(supplied) = bearer(request) else {
        return false;
    };
    !expected.is_empty()
        && request.uri().query().is_none()
        && bool::from(supplied.as_bytes().ct_eq(expected.as_bytes()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

    #[test]
    fn tokens_require_a_bearer_header_and_clean_url() {
        for (uri, header, expected) in [
            ("/?token=right", None, false),
            ("/?token=right", Some("Bearer right"), false),
            ("/", Some("Bearer right"), true),
            ("/", Some("Bearer wrong"), false),
            ("/", None, false),
        ] {
            let mut request = Request::builder().uri(uri);
            if let Some(header) = header {
                request = request.header("authorization", header);
            }
            assert_eq!(token_matches(&request.body(()).unwrap(), "right"), expected);
        }
        let empty = Request::builder()
            .uri("/")
            .header("authorization", "Bearer ")
            .body(())
            .unwrap();
        assert!(!token_matches(&empty, ""));
    }

    fn authenticated(
        endpoint: &str,
        token: &str,
    ) -> tokio_tungstenite::tungstenite::handshake::client::Request {
        use tokio_tungstenite::tungstenite::client::IntoClientRequest;
        let mut request = endpoint.into_client_request().unwrap();
        request
            .headers_mut()
            .insert("authorization", format!("Bearer {token}").parse().unwrap());
        request
    }

    #[tokio::test]
    async fn listener_routes_auth_hot_rebinds_and_stops_without_races() {
        let port = reserve_port().await;

        let profile = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(profile.path().join(".agents")).unwrap();
        std::fs::write(
            profile.path().join(".agents/SYSTEM.md"),
            "You are a test agent.",
        )
        .unwrap();
        let config_path = profile.path().join("profile.yaml");
        std::fs::create_dir_all(profile.path().join("config/models")).unwrap();
        std::fs::create_dir_all(profile.path().join("config/providers")).unwrap();
        std::fs::write(
            profile.path().join("config/models/model-extra.yaml"),
            "families:\n  deepseek:\n    displayName: DeepSeek\n    models:\n      deepseek-v4-pro:\n        modelName: DeepSeek V4 Pro\n        contextWindowTokens: 1000000\n        maxOutputTokens: 384000\n",
        )
        .unwrap();
        std::fs::write(
            profile.path().join("config/providers/provider-extra.yaml"),
            "providers:\n  deepseek:\n    displayName: DeepSeek\n    baseUrl: https://api.deepseek.com\n    enabled: true\n    models:\n      DeepSeek V4 Pro:\n        modelId: deepseek-v4-pro\n        profile: deepseek/deepseek-v4-pro\n",
        )
        .unwrap();
        std::fs::write(
            &config_path,
            format!(
                r#"policyMode: confirm
websocket:
  enabled: true
  port: {port}
  mode: local
model:
  default:
    model: deepseek/deepseek-v4-pro
"#
            ),
        )
        .unwrap();

        let host = Host::build(&config_path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let server = tokio::spawn(serve(host.clone()));
        wait_for_running(&host, true).await;
        let token = host.websocket_token().await.unwrap()["token"]
            .as_str()
            .unwrap()
            .to_owned();
        let address = format!("127.0.0.1:{port}");
        let wrong =
            tokio_tungstenite::connect_async(authenticated(&format!("ws://{address}/"), "wrong"))
                .await
                .unwrap_err();
        assert!(wrong.to_string().contains("401"));
        for path in ["/acp", "/dwo"] {
            let error = tokio_tungstenite::connect_async(authenticated(
                &format!("ws://{address}{path}"),
                &token,
            ))
            .await
            .unwrap_err();
            assert!(error.to_string().contains("404"));
        }
        let (mut connection, _) =
            tokio_tungstenite::connect_async(authenticated(&format!("ws://{address}/"), &token))
                .await
                .unwrap();
        connection
            .send(Message::Text(
                json!({
                    "jsonrpc": "2.0", "id": "caps-id", "method": "dwo.capabilities", "params": {}
                })
                .to_string()
                .into(),
            ))
            .await
            .unwrap();
        connection
            .send(Message::Text(
                json!({
                    "jsonrpc": "2.0", "id": "health-id", "method": "daemon.get", "params": {}
                })
                .to_string()
                .into(),
            ))
            .await
            .unwrap();
        let mut caps_seen = false;
        let mut health_seen = false;
        for _ in 0..2 {
            let text = tokio::time::timeout(Duration::from_secs(3), connection.next())
                .await
                .unwrap()
                .unwrap()
                .unwrap()
                .into_text()
                .unwrap();
            let value: serde_json::Value = serde_json::from_str(&text).unwrap();
            assert!(value.get("route").is_none());
            if value["id"] == "caps-id" {
                assert_eq!(value["result"]["protocolVersion"], 4);
                caps_seen = true;
            } else {
                assert_eq!(value["id"], "health-id");
                assert_eq!(value["result"]["healthy"], true);
                health_seen = true;
            }
        }
        assert!(caps_seen && health_seen);

        let replacement_port = reserve_port().await;
        host.handle_request(
            "local-test",
            "ws-rebind",
            "websocket.set",
            json!({
                "enabled": true,
                "port": replacement_port,
                "mode": "lan",
            }),
        )
        .await
        .unwrap();
        let replacement_address = format!("127.0.0.1:{replacement_port}");
        let mut replacement =
            wait_for_connection(format!("ws://{replacement_address}/"), &token).await;
        let mut peer = wait_for_connection(format!("ws://{replacement_address}/"), &token).await;
        // Local IPC uses this same router and must survive WebSocket rotation.
        let (local_client, local_server) = tokio::io::duplex(4096);
        let local_task = tokio::spawn(crate::router::serve(local_server, host.clone()));
        let (local_read, mut local_write) = tokio::io::split(local_client);
        let mut local_lines = BufReader::new(local_read).lines();
        local_write
            .write_all(b"{\"jsonrpc\":\"2.0\",\"id\":\"before\",\"method\":\"daemon.get\",\"params\":{}}\n")
            .await
            .unwrap();
        assert!(local_lines.next_line().await.unwrap().is_some());
        replacement
            .send(Message::Text(
                json!({
                    "jsonrpc": "2.0", "id": "reset", "method": "websocket.token.reset", "params": {}
                })
                .to_string()
                .into(),
            ))
            .await
            .unwrap();
        for socket in [&mut replacement, &mut peer] {
            tokio::time::timeout(Duration::from_secs(3), async {
                loop {
                    match socket.next().await {
                        None | Some(Ok(Message::Close(_))) | Some(Err(_)) => break,
                        _ => {}
                    }
                }
            })
            .await
            .expect("WebSocket stayed connected after token reset");
        }
        let new_token = host.websocket_token().await.unwrap()["token"]
            .as_str()
            .unwrap()
            .to_owned();
        assert_ne!(new_token, token);
        let mut rotated =
            wait_for_connection(format!("ws://{replacement_address}/"), &new_token).await;
        assert!(
            tokio_tungstenite::connect_async(authenticated(
                &format!("ws://{replacement_address}/"),
                &token
            ))
            .await
            .is_err()
        );
        local_write
            .write_all(
                b"{\"jsonrpc\":\"2.0\",\"id\":\"after\",\"method\":\"daemon.get\",\"params\":{}}\n",
            )
            .await
            .unwrap();
        let local_reply = tokio::time::timeout(Duration::from_secs(3), local_lines.next_line())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        let local_reply: serde_json::Value = serde_json::from_str(&local_reply).unwrap();
        assert_eq!(local_reply["id"], "after");
        assert_eq!(local_reply["result"]["healthy"], true);
        drop(local_write);
        drop(local_lines);
        local_task.await.unwrap().unwrap();
        rotated.close(None).await.unwrap();
        assert!(
            tokio_tungstenite::connect_async(authenticated(&format!("ws://{address}/"), &token))
                .await
                .is_err(),
            "old listener remained reachable after hot rebind"
        );

        host.handle_request(
            "local-test",
            "ws-disable",
            "websocket.set",
            json!({"enabled": false}),
        )
        .await
        .unwrap();
        wait_for_running(&host, false).await;
        assert!(
            tokio_tungstenite::connect_async(authenticated(
                &format!("ws://{replacement_address}/"),
                &token
            ))
            .await
            .is_err()
        );

        host.shutdown_token().cancel();
        server.await.unwrap().unwrap();
        host.shutdown().await;
    }

    async fn reserve_port() -> u16 {
        let reservation = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        reservation.local_addr().unwrap().port()
    }

    #[tokio::test]
    async fn retired_tunnel_names_do_not_enable_any_channel() {
        let profile = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(profile.path().join(".agents")).unwrap();
        std::fs::write(profile.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let path = profile.path().join("profile.yaml");
        std::fs::create_dir_all(profile.path().join("config/models")).unwrap();
        std::fs::create_dir_all(profile.path().join("config/providers")).unwrap();
        std::fs::write(
            profile.path().join("config/models/model-extra.yaml"),
            "families:\n  deepseek:\n    displayName: DeepSeek\n    models:\n      deepseek-v4-pro:\n        modelName: DeepSeek V4 Pro\n        contextWindowTokens: 1000000\n        maxOutputTokens: 384000\n",
        )
        .unwrap();
        std::fs::write(
            profile.path().join("config/providers/provider-extra.yaml"),
            "providers:\n  deepseek:\n    displayName: DeepSeek\n    baseUrl: https://api.deepseek.com\n    enabled: true\n    models:\n      DeepSeek V4 Pro:\n        modelId: deepseek-v4-pro\n        profile: deepseek/deepseek-v4-pro\n",
        )
        .unwrap();
        std::fs::write(
            &path,
            r#"policyMode: confirm
websocket:
  enabled: false
  public:
    enabled: true
    plugins: [alpha, beta]
model:
  default:
    model: deepseek/deepseek-v4-pro
"#,
        )
        .unwrap();
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let cfg = host.websocket_snapshot().public;
        assert!(!cfg.enabled);
        assert!(cfg.channels.is_empty());
        assert!(!profile.path().join("config/tunnels").exists());
        host.shutdown().await;
    }

    #[tokio::test]
    async fn pairing_uses_tls_and_revoke_disconnects() {
        use rustls::pki_types::ServerName;
        use serde_json::Value;

        let port = reserve_port().await;
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let path = root.path().join("profile.yaml");
        std::fs::create_dir_all(root.path().join("config/models")).unwrap();
        std::fs::create_dir_all(root.path().join("config/providers")).unwrap();
        std::fs::write(
            root.path().join("config/models/model-extra.yaml"),
            "families:\n  deepseek:\n    displayName: DeepSeek\n    models:\n      deepseek-v4-pro:\n        modelName: DeepSeek V4 Pro\n        contextWindowTokens: 1000000\n        maxOutputTokens: 384000\n",
        )
        .unwrap();
        std::fs::write(
            root.path().join("config/providers/provider-extra.yaml"),
            "providers:\n  deepseek:\n    displayName: DeepSeek\n    baseUrl: https://api.deepseek.com\n    enabled: true\n    models:\n      DeepSeek V4 Pro:\n        modelId: deepseek-v4-pro\n        profile: deepseek/deepseek-v4-pro\n",
        )
        .unwrap();
        std::fs::write(
            &path,
            format!(
                r#"policyMode: confirm
websocket:
  enabled: true
  port: {port}
  lan: true
model:
  default:
    model: deepseek/deepseek-v4-pro
"#
            ),
        )
        .unwrap();
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let server = tokio::spawn(serve(host.clone()));
        wait_for_running(&host, true).await;
        let request = |id, method, params| host.handle_request("local-test", id, method, params);
        let invite = request("1", "device.invite.add", json!({})).await.unwrap();
        assert!(
            invite["inviteLink"]
                .as_str()
                .unwrap()
                .starts_with("dwo://pair/v2#")
        );
        let invitation = invite["token"].as_str().unwrap();
        assert_eq!(invite["lanPin"].as_str().unwrap().len(), 64);
        let cleartext = tokio_tungstenite::connect_async(authenticated(
            &format!("ws://127.0.0.1:{port}/pair"),
            invitation,
        ))
        .await
        .unwrap_err();
        assert!(cleartext.to_string().contains("404"));

        let envelope = std::fs::read(root.path().join("secrets/websocket-lan.secret")).unwrap();
        let contents = dwo_platform::secret::unprotect(&envelope).unwrap();
        let secret: Value = serde_json::from_slice(&contents).unwrap();
        let cert: Vec<u8> = serde_json::from_value(secret["certificate"].clone()).unwrap();
        let mut roots = rustls::RootCertStore::empty();
        roots.add(cert.into()).unwrap();
        let client = Arc::new(
            rustls::ClientConfig::builder_with_provider(Arc::new(
                rustls::crypto::ring::default_provider(),
            ))
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_root_certificates(roots)
            .with_no_client_auth(),
        );
        let open = |path: &str, token: &str| {
            let client = client.clone();
            let request = authenticated(&format!("wss://dwo.local:{port}{path}"), token);
            async move {
                let tcp = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
                let tls = tokio_rustls::TlsConnector::from(client)
                    .connect(ServerName::try_from("dwo.local").unwrap(), tcp)
                    .await
                    .unwrap();
                tokio_tungstenite::client_async(request, tls)
                    .await
                    .map(|(socket, _)| socket)
            }
        };
        let mut pair = open("/pair", invitation).await.unwrap();
        pair.send(Message::Text(
            json!({"name": "Notebook"}).to_string().into(),
        ))
        .await
        .unwrap();
        let waiting = pair.next().await.unwrap().unwrap().into_text().unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&waiting).unwrap()["status"],
            "waiting"
        );
        assert!(open("/", invitation).await.is_err());
        let mut replay = open("/pair", invitation).await.unwrap();
        replay
            .send(Message::Text(json!({"name": "Replay"}).to_string().into()))
            .await
            .unwrap();
        let invalid = replay.next().await.unwrap().unwrap().into_text().unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&invalid).unwrap()["status"],
            "invalid"
        );
        let pending = request("2", "device.pending.get", json!({})).await.unwrap();
        let device = &pending["request"];
        assert_eq!(device["name"], "Notebook");
        request(
            "3",
            "device.pending.set",
            json!({"id": device["id"], "allow": true}),
        )
        .await
        .unwrap();
        let accepted = pair.next().await.unwrap().unwrap().into_text().unwrap();
        let accepted: Value = serde_json::from_str(&accepted).unwrap();
        let token = accepted["token"].as_str().unwrap();
        assert_ne!(token, invitation);
        let mut paired = open("/", token).await.unwrap();
        for (method, expected) in [
            ("daemon.get", "result"),
            ("tunnel.list", "result"),
            ("websocket.get", "result"),
            ("device.route.list", "result"),
            ("workspace.list", "result"),
            ("device.list", "error"),
            ("websocket.token.get", "error"),
            ("websocket.set", "error"),
            ("daemon.stop", "error"),
            ("daemon.set", "error"),
            ("tunnel.set", "error"),
            ("tunnel.trust", "error"),
            ("tunnel.test", "error"),
            ("storage.open", "error"),
        ] {
            paired
                .send(Message::Text(
                    json!({"jsonrpc": "2.0", "id": method, "method": method, "params": {}})
                        .to_string()
                        .into(),
                ))
                .await
                .unwrap();
            let reply = paired.next().await.unwrap().unwrap().into_text().unwrap();
            assert!(
                serde_json::from_str::<Value>(&reply)
                    .unwrap()
                    .get(expected)
                    .is_some(),
                "method {method} expected {expected}, got {reply}"
            );
        }
        request(
            "4",
            "device.set",
            json!({"id": device["id"], "name": "Studio"}),
        )
        .await
        .unwrap();
        let renamed = request("5", "device.list", json!({})).await.unwrap();
        assert_eq!(renamed["devices"][0]["name"], "Studio");
        request("6", "device.del", json!({"id": device["id"]}))
            .await
            .unwrap();
        let closed = tokio::time::timeout(Duration::from_secs(3), paired.next())
            .await
            .unwrap();
        assert!(matches!(closed, Some(Ok(Message::Close(_))) | None));
        assert!(open("/", token).await.is_err());
        host.shutdown().await;
        server.await.unwrap().unwrap();
    }

    async fn wait_for_connection(
        endpoint: String,
        token: &str,
    ) -> WebSocketStream<tokio_tungstenite::MaybeTlsStream<TcpStream>> {
        for _ in 0..100 {
            if let Ok((socket, _)) =
                tokio_tungstenite::connect_async(authenticated(&endpoint, token)).await
            {
                return socket;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        panic!("WebSocket listener did not accept connections at {endpoint}");
    }

    async fn wait_for_running(host: &Arc<Host>, expected: bool) {
        for _ in 0..100 {
            let status = host.websocket_status_value();
            if status["running"] == expected {
                return;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        panic!("WebSocket running state did not become {expected}");
    }
}
