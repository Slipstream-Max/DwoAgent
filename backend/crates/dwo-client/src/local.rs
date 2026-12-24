use std::path::Path;

use anyhow::{Context, Result, bail, ensure};
use dwo_protocol::{RpcRequest, RpcResponse};
use serde::Serialize;
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::sync::mpsc;

use crate::endpoint::{
    self, endpoint_result, ensure_runtime_dir, instance_lock_path, instance_lock_path_result,
};

/// Kernel lock: released on process exit, so it never goes stale.
#[derive(Debug)]
pub struct InstanceLock {
    _file: std::fs::File,
}

impl InstanceLock {
    /// Takes the per-user daemon lock.
    pub fn acquire() -> Result<Self> {
        ensure_runtime_dir()?;
        Self::acquire_at(&instance_lock_path_result()?)
    }

    pub fn acquire_at(path: &Path) -> Result<Self> {
        let file = create_lock_file(path)?;
        match file.try_lock() {
            Ok(()) => Ok(Self { _file: file }),
            Err(std::fs::TryLockError::WouldBlock) => bail!(
                "another dwoagent daemon is already running (lock {}); stop it with `dwo daemon stop` or terminate that process",
                path.display()
            ),
            Err(std::fs::TryLockError::Error(error)) => {
                Err(error).with_context(|| format!("lock daemon instance {}", path.display()))
            }
        }
    }

    pub fn held() -> bool {
        Self::held_at(&instance_lock_path())
    }

    pub fn held_at(path: &Path) -> bool {
        let Ok(file) = open_lock_file(path, false) else {
            return false;
        };
        match file.try_lock() {
            Ok(()) => {
                let _ = file.unlock();
                false
            }
            Err(std::fs::TryLockError::WouldBlock) => true,
            Err(std::fs::TryLockError::Error(_)) => false,
        }
    }
}

fn create_lock_file(path: &Path) -> Result<std::fs::File> {
    if let Some(parent) = path.parent() {
        endpoint::prepare_lock_dir(parent)?;
    }
    let file = open_lock_file(path, true)?;
    #[cfg(unix)]
    endpoint::tighten_lock_file(path)?;
    Ok(file)
}

fn open_lock_file(path: &Path, create: bool) -> Result<std::fs::File> {
    let mut options = std::fs::OpenOptions::new();
    options
        .read(true)
        .write(true)
        .create(create)
        .truncate(false);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600).custom_flags(libc::O_NOFOLLOW);
    }
    options
        .open(path)
        .with_context(|| format!("open daemon lock {}", path.display()))
}

#[cfg(windows)]
pub type LocalStream = tokio::net::windows::named_pipe::NamedPipeServer;
#[cfg(unix)]
pub type LocalStream = tokio::net::UnixStream;

#[cfg(windows)]
pub type ClientStream = tokio::net::windows::named_pipe::NamedPipeClient;
#[cfg(unix)]
pub type ClientStream = tokio::net::UnixStream;

#[cfg(all(
    unix,
    any(
        target_os = "linux",
        target_vendor = "apple",
        target_os = "freebsd",
        target_os = "netbsd",
        target_os = "openbsd",
        target_os = "dragonfly",
    )
))]
pub const PEER_CREDENTIALS_SUPPORTED: bool = true;

#[cfg(all(
    unix,
    not(any(
        target_os = "linux",
        target_vendor = "apple",
        target_os = "freebsd",
        target_os = "netbsd",
        target_os = "openbsd",
        target_os = "dragonfly",
    ))
))]
pub const PEER_CREDENTIALS_SUPPORTED: bool = false;

#[cfg(windows)]
pub fn peer_pid(stream: &LocalStream) -> Option<u32> {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::System::Pipes::GetNamedPipeClientProcessId;

    let mut pid = 0u32;
    let ok = unsafe { GetNamedPipeClientProcessId(stream.as_raw_handle() as _, &mut pid) };
    (ok != 0).then_some(pid)
}

#[cfg(target_os = "linux")]
fn peer_credentials<F: std::os::fd::AsRawFd>(stream: &F) -> Option<(u32, Option<u32>)> {
    let mut credentials = libc::ucred {
        pid: 0,
        uid: 0,
        gid: 0,
    };
    let mut length = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
    let result = unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            (&mut credentials as *mut libc::ucred).cast(),
            &mut length,
        )
    };
    (result == 0).then(|| {
        (
            credentials.uid,
            (credentials.pid > 0).then_some(credentials.pid as u32),
        )
    })
}

#[cfg(all(
    unix,
    not(target_os = "linux"),
    any(
        target_vendor = "apple",
        target_os = "freebsd",
        target_os = "netbsd",
        target_os = "openbsd",
        target_os = "dragonfly",
    )
))]
fn peer_credentials<F: std::os::fd::AsRawFd>(stream: &F) -> Option<(u32, Option<u32>)> {
    let mut uid: libc::uid_t = 0;
    let mut gid: libc::gid_t = 0;
    let result = unsafe { libc::getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) };
    if result != 0 {
        return None;
    }
    #[cfg(target_os = "macos")]
    let pid = {
        let mut pid: libc::pid_t = 0;
        let size = std::mem::size_of_val(&pid) as libc::socklen_t;
        let mut length = size;
        let result = unsafe {
            libc::getsockopt(
                stream.as_raw_fd(),
                libc::SOL_LOCAL,
                libc::LOCAL_PEERPID,
                (&mut pid as *mut libc::pid_t).cast(),
                &mut length,
            )
        };
        (result == 0 && length == size && pid > 0).then_some(pid as u32)
    };
    #[cfg(not(target_os = "macos"))]
    let pid = None;
    Some((uid, pid))
}

#[cfg(all(
    unix,
    not(any(
        target_os = "linux",
        target_vendor = "apple",
        target_os = "freebsd",
        target_os = "netbsd",
        target_os = "openbsd",
        target_os = "dragonfly",
    ))
))]
fn peer_credentials<F: std::os::fd::AsRawFd>(_stream: &F) -> Option<(u32, Option<u32>)> {
    None
}

#[cfg(unix)]
pub fn peer_pid(stream: &LocalStream) -> Option<u32> {
    peer_credentials(stream).and_then(|(_, pid)| pid)
}

#[cfg(unix)]
pub fn peer_uid(stream: &LocalStream) -> Option<u32> {
    peer_credentials(stream).map(|(uid, _)| uid)
}

#[cfg(windows)]
pub fn peer_uid(_stream: &LocalStream) -> Option<u32> {
    None
}

#[cfg(windows)]
pub struct WindowsPipeSecurity {
    descriptor: windows_sys::Win32::Security::PSECURITY_DESCRIPTOR,
}

#[cfg(windows)]
unsafe impl Send for WindowsPipeSecurity {}
#[cfg(windows)]
unsafe impl Sync for WindowsPipeSecurity {}

#[cfg(windows)]
impl WindowsPipeSecurity {
    pub fn current_user() -> Result<Self> {
        use windows_sys::Win32::Security::Authorization::{
            ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1,
        };

        let sid = endpoint::current_user_sid().context("read the current token user SID")?;
        let sddl = format!("O:{sid}D:P(A;;GA;;;SY)(A;;GA;;;{sid})\0")
            .encode_utf16()
            .collect::<Vec<_>>();
        let mut descriptor = std::ptr::null_mut();
        let result = unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                sddl.as_ptr(),
                SDDL_REVISION_1,
                &mut descriptor,
                std::ptr::null_mut(),
            )
        };
        if result == 0 {
            return Err(std::io::Error::last_os_error()).context("build named pipe ACL");
        }
        Ok(Self { descriptor })
    }

    pub fn attributes(&self) -> windows_sys::Win32::Security::SECURITY_ATTRIBUTES {
        windows_sys::Win32::Security::SECURITY_ATTRIBUTES {
            nLength: std::mem::size_of::<windows_sys::Win32::Security::SECURITY_ATTRIBUTES>()
                as u32,
            lpSecurityDescriptor: self.descriptor,
            bInheritHandle: 0,
        }
    }
}

#[cfg(windows)]
impl Drop for WindowsPipeSecurity {
    fn drop(&mut self) {
        unsafe {
            windows_sys::Win32::Foundation::LocalFree(self.descriptor.cast());
        }
    }
}

#[derive(Debug)]
struct DaemonUnreachable {
    endpoint: String,
    source: std::io::Error,
}

impl std::fmt::Display for DaemonUnreachable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", endpoint::connect_failure_context(&self.endpoint))
    }
}

impl std::error::Error for DaemonUnreachable {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        Some(&self.source)
    }
}

pub fn is_daemon_unreachable(error: &anyhow::Error) -> bool {
    error.chain().any(|cause| cause.is::<DaemonUnreachable>())
}

fn map_connect_error(endpoint: &str, error: std::io::Error) -> anyhow::Error {
    if matches!(
        error.kind(),
        std::io::ErrorKind::NotFound | std::io::ErrorKind::ConnectionRefused
    ) {
        DaemonUnreachable {
            endpoint: endpoint.to_owned(),
            source: error,
        }
        .into()
    } else {
        anyhow::Error::new(error).context(endpoint::connect_failure_context(endpoint))
    }
}

#[cfg(windows)]
pub async fn connect_client(endpoint: &str) -> Result<ClientStream> {
    use tokio::net::windows::named_pipe::ClientOptions;
    const ERROR_PIPE_BUSY: i32 = 231;
    for attempt in 0..100 {
        match ClientOptions::new().open(endpoint) {
            Ok(stream) => {
                endpoint::verify_server(&stream)?;
                return Ok(stream);
            }
            Err(error) if error.raw_os_error() == Some(ERROR_PIPE_BUSY) && attempt < 99 => {
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
            Err(error) => return Err(map_connect_error(endpoint, error)),
        }
    }
    unreachable!()
}

#[cfg(unix)]
pub async fn connect_client(endpoint: &str) -> Result<ClientStream> {
    let stream = tokio::net::UnixStream::connect(endpoint)
        .await
        .map_err(|error| map_connect_error(endpoint, error))?;
    endpoint::verify_server(&stream)?;
    Ok(stream)
}

#[derive(Debug)]
pub(crate) struct RpcRejected(pub(crate) String);
impl std::fmt::Display for RpcRejected {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for RpcRejected {}

/// One-shot native JSON-RPC 2.0 request to the local daemon.
pub async fn request(method: &str, params: Value) -> Result<Value> {
    let endpoint = endpoint_result()?;
    let mut params = params;
    let agent = std::env::var("DWO_SESSION_ID").ok();
    if let (Some(agent), Some(object)) = (&agent, params.as_object_mut()) {
        object.insert("agentOriginClaim".into(), json!(agent));
    }
    let req = RpcRequest::new(method, params);
    if agent.is_some() && method == "session.prompt" {
        let mut last = String::new();
        for _ in 0..3 {
            let attempt = tokio::time::timeout(
                std::time::Duration::from_secs(10),
                request_endpoint(&endpoint, &req),
            )
            .await;
            match attempt {
                Ok(Ok(value)) => return Ok(value),
                Ok(Err(error)) if error.is::<RpcRejected>() => return Err(error),
                Ok(Err(error)) => last = error.to_string(),
                Err(_) => last = "receipt timeout".into(),
            }
        }
        bail!(
            "delivery_unknown: request {} could not be confirmed after bounded retries: {}",
            req.id,
            last
        );
    }
    request_endpoint(&endpoint, &req).await
}

async fn request_endpoint(endpoint: &str, request: &RpcRequest) -> Result<Value> {
    let stream = connect_client(endpoint).await?;
    request_once(stream, request).await
}

/// One-shot session watch over a dedicated local IPC connection (for `dwo session watch`).
pub async fn watch_session(
    session_id: &str,
    endpoint_id: &str,
) -> Result<(Value, mpsc::Receiver<Value>)> {
    let endpoint = endpoint_result()?;
    let req = RpcRequest::new(
        "session.watch",
        json!({"sessionId": session_id, "endpointId": endpoint_id}),
    );
    let stream = connect_client(&endpoint).await?;
    subscribe_stream(stream, &req).await
}

async fn request_once<S>(stream: S, request: &RpcRequest) -> Result<Value>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    let (read, mut write) = tokio::io::split(stream);
    write_json_line(&mut write, request).await?;
    let mut line = String::new();
    BufReader::new(read).read_line(&mut line).await?;
    let response: RpcResponse = serde_json::from_str(&line)?;
    validate_response(&response, request)?;
    if let Some(error) = response.error {
        return Err(RpcRejected(format!("{}: {}", error.code, error.message)).into());
    }
    Ok(response.result.unwrap_or(Value::Null))
}

async fn subscribe_stream<S>(
    stream: S,
    request: &RpcRequest,
) -> Result<(Value, mpsc::Receiver<Value>)>
where
    S: AsyncRead + AsyncWrite + Unpin + Send + 'static,
{
    let (read, mut write) = tokio::io::split(stream);
    write_json_line(&mut write, request).await?;
    let mut reader = BufReader::new(read);
    let mut first = String::new();
    if reader.read_line(&mut first).await? == 0 {
        bail!("daemon closed watch before snapshot");
    }
    let response: RpcResponse = serde_json::from_str(&first)?;
    validate_response(&response, request)?;
    if let Some(error) = response.error {
        bail!("{}: {}", error.code, error.message);
    }
    let snapshot = response.result.unwrap_or(Value::Null);
    let (events, receiver) = mpsc::channel(256);
    tokio::spawn(async move {
        let mut line = String::new();
        loop {
            line.clear();
            let length = tokio::select! {
                _ = events.closed() => break,
                result = reader.read_line(&mut line) => match result { Ok(length) => length, Err(_) => break },
            };
            if length == 0 {
                break;
            }
            if let Ok(value) = serde_json::from_str(&line)
                && events.send(value).await.is_err()
            {
                break;
            }
        }
    });
    Ok((snapshot, receiver))
}

fn validate_response(response: &RpcResponse, request: &RpcRequest) -> Result<()> {
    ensure!(
        response.jsonrpc == "2.0",
        "daemon returned an unsupported RPC version"
    );
    ensure!(
        response.id == request.id,
        "daemon returned a mismatched RPC request id"
    );
    ensure!(
        response.result.is_some() ^ response.error.is_some(),
        "daemon returned an invalid RPC response"
    );
    Ok(())
}

pub(crate) async fn write_json_line<W: AsyncWrite + Unpin>(
    write: &mut W,
    value: &(impl Serialize + ?Sized),
) -> Result<()> {
    let mut bytes = serde_json::to_vec(value)?;
    bytes.push(b'\n');
    write.write_all(&bytes).await?;
    write.flush().await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rpc_envelope_is_pure_json_rpc_without_route() {
        let request = RpcRequest::new("session.list", json!({"all": true}));
        let encoded = serde_json::to_value(&request).unwrap();
        assert_eq!(encoded["jsonrpc"], "2.0");
        assert!(encoded.get("route").is_none());
        assert!(encoded["id"].as_str().is_some());
    }

    #[test]
    fn instance_lock_rejects_a_second_daemon() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("dwoagent.lock");

        let first = InstanceLock::acquire_at(&path).unwrap();
        assert!(InstanceLock::held_at(&path));
        let error = InstanceLock::acquire_at(&path).unwrap_err();
        assert!(
            error.to_string().contains("already running"),
            "unexpected error: {error}"
        );

        drop(first);
        assert!(!InstanceLock::held_at(&path));
        let second = InstanceLock::acquire_at(&path).unwrap();
        assert!(InstanceLock::held_at(&path));
        drop(second);
        assert!(!InstanceLock::held_at(&path));
    }
}
