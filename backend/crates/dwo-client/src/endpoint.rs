//! Per-user local IPC endpoint, runtime directory and instance-lock paths.
//!
//! The daemon and the Dart client (`desktop/packages/dwo_rpc`) must derive
//! exactly the same paths, and neither may derive them from `USER`/`USERNAME`:
//! an environment variable is forgeable, so one account could aim a client at
//! another account's socket. The identity comes from the kernel instead - the
//! Windows token user SID, the Unix uid - and the Dart side mirrors the same
//! algorithm (`test/endpoint_parity_test.dart`, compared by
//! `tests/endpoint_parity.rs`).
//!
//! | platform | endpoint | instance lock |
//! | --- | --- | --- |
//! | Windows | `\\.\pipe\dwoagent-<fnv1a64(sid)>` | `%LOCALAPPDATA%\DwoAgent\run\dwoagent.lock` |
//! | Linux | `$XDG_RUNTIME_DIR/dwoagent/dwoagent.sock` | `<runtime dir>/dwoagent.lock` |
//! | Linux, no private `XDG_RUNTIME_DIR` | `/tmp/dwoagent-<uid>/dwoagent.sock` | same directory |
//! | macOS | `<per-user temp>/dwoagent/dwoagent.sock` | same directory |

use std::path::{Path, PathBuf};

use anyhow::{Context, Result, ensure};

/// Directory the daemon owns below the platform runtime base.
#[cfg(unix)]
const APP_DIR: &str = "dwoagent";
#[cfg(unix)]
const SOCKET_FILE: &str = "dwoagent.sock";
const LOCK_FILE: &str = "dwoagent.lock";

#[cfg(windows)]
const PIPE_PREFIX: &str = r"\\.\pipe\dwoagent-";

/// Local endpoint the daemon listens on for the current OS user.
///
/// The profile path is deliberately not part of it: there is one daemon per
/// user. On Windows the name carries the FNV-1a 64 digest of the token user SID
/// rather than the SID itself: the digest keeps the name short and stable, and
/// a security identifier does not end up in pipe lists, logs or the UI. A full
/// SID plus the prefix still fits the 256-character pipe-name limit, so length
/// is a convenience argument here, not the constraint. The name is not a
/// secret - the DACL protects the pipe.
///
/// This entry point fails closed: without the OS identity there is no safe
/// endpoint, and no shared name may stand in for one.
pub fn endpoint_result() -> Result<String> {
    #[cfg(windows)]
    {
        Ok(format!("{PIPE_PREFIX}{}", user_key()?))
    }
    #[cfg(unix)]
    {
        Ok(runtime_dir()
            .join(SOCKET_FILE)
            .to_string_lossy()
            .into_owned())
    }
}

/// Best-effort [`endpoint_result`] for logging and diagnostics.
///
/// When the identity cannot be read the returned name is unique to this
/// process, so a client and a daemon can never meet on it: the daemon start and
/// client connect paths call [`endpoint_result`] and report the real error.
pub fn endpoint() -> String {
    match endpoint_result() {
        Ok(endpoint) => endpoint,
        Err(error) => {
            tracing::warn!(
                event = "ipc.endpoint_identity",
                error = %format!("{error:#}"),
                "cannot derive the per-user IPC endpoint"
            );
            #[cfg(windows)]
            {
                format!("{PIPE_PREFIX}unresolved-{}", std::process::id())
            }
            #[cfg(unix)]
            {
                runtime_dir()
                    .join(format!("unresolved-{}.sock", std::process::id()))
                    .to_string_lossy()
                    .into_owned()
            }
        }
    }
}

/// User-private directory that holds the socket and the instance lock.
pub fn runtime_dir() -> PathBuf {
    runtime_dir_result().unwrap_or_else(|error| {
        tracing::warn!(
            event = "ipc.runtime_dir_identity",
            error = %format!("{error:#}"),
            "cannot derive the per-user IPC runtime directory"
        );
        #[cfg(windows)]
        {
            std::env::temp_dir()
                .join(format!("DwoAgent-unresolved-{}", std::process::id()))
                .join("run")
        }
        #[cfg(unix)]
        {
            unix_runtime_dir()
        }
    })
}

/// [`runtime_dir`] with the identity error kept instead of swallowed.
pub fn runtime_dir_result() -> Result<PathBuf> {
    #[cfg(windows)]
    {
        windows_run_dir_result()
    }
    #[cfg(unix)]
    {
        Ok(unix_runtime_dir())
    }
}

/// Kernel lock that keeps a single daemon per user.
pub fn instance_lock_path() -> PathBuf {
    runtime_dir().join(LOCK_FILE)
}

/// [`instance_lock_path`] with the identity error kept instead of swallowed.
pub fn instance_lock_path_result() -> Result<PathBuf> {
    Ok(runtime_dir_result()?.join(LOCK_FILE))
}

/// Creates (or tightens) the runtime directory, then returns it.
pub fn ensure_runtime_dir() -> Result<PathBuf> {
    let directory = runtime_dir_result()?;
    #[cfg(unix)]
    {
        ensure_private_dir(&directory).with_context(|| {
            format!("prepare the IPC runtime directory {}", directory.display())
        })?;
    }
    #[cfg(windows)]
    {
        std::fs::create_dir_all(&directory)
            .with_context(|| format!("create {}", directory.display()))?;
    }
    Ok(directory)
}

/// Stable, non-secret key for the current OS user (uid on Unix, SID hash on
/// Windows). Diagnostics and tests use it; the paths never do.
pub fn user_key() -> Result<String> {
    #[cfg(windows)]
    {
        current_user_sid().map(|sid| hex64(fnv1a64(sid.as_bytes())))
    }
    #[cfg(unix)]
    {
        Ok(current_uid().to_string())
    }
}

/// Context for a failed local connection.
pub fn connect_failure_context(endpoint: &str) -> String {
    format!("connect to the local daemon at {endpoint}")
}

/// Proves that the local daemon behind an already-connected stream belongs to
/// the current OS user, before any RPC is written to it.
///
/// The pipe name is a predictable digest of the user SID, so another account
/// can create that name first and wait for our client. Ownership is the part a
/// squatter cannot forge - pinning an object owner to another account takes
/// privileges a normal process does not hold, and our daemon pins the owner to
/// the token user SID explicitly - so a mismatch (or an answer we cannot read)
/// fails closed and the caller drops the handle.
#[cfg(windows)]
pub fn verify_server<T: std::os::windows::io::AsRawHandle>(stream: &T) -> Result<()> {
    let expected = current_user_sid()?;
    let owner = pipe_owner_sid(stream)?;
    ensure!(
        sids_equal(&owner, &expected)?,
        "refusing the local daemon pipe: it is owned by {owner}, not by the current user"
    );
    Ok(())
}

#[cfg(windows)]
fn pipe_owner_sid<T: std::os::windows::io::AsRawHandle>(stream: &T) -> Result<String> {
    use windows_sys::Win32::Foundation::{HANDLE, LocalFree};
    use windows_sys::Win32::Security::Authorization::{
        ConvertSidToStringSidW, GetSecurityInfo, SE_KERNEL_OBJECT,
    };
    use windows_sys::Win32::Security::{OWNER_SECURITY_INFORMATION, PSECURITY_DESCRIPTOR, PSID};

    let mut owner: PSID = std::ptr::null_mut();
    let mut descriptor: PSECURITY_DESCRIPTOR = std::ptr::null_mut();
    // SAFETY: the handle is live, the out-parameters point at locals, and the
    // descriptor returned for a successful call is freed below.
    let status = unsafe {
        GetSecurityInfo(
            stream.as_raw_handle() as HANDLE,
            SE_KERNEL_OBJECT,
            OWNER_SECURITY_INFORMATION,
            &mut owner,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            &mut descriptor,
        )
    };
    let result = (|| -> Result<String> {
        ensure!(
            status == 0,
            "read the local daemon pipe owner: {}",
            std::io::Error::from_raw_os_error(status as i32)
        );
        ensure!(!owner.is_null(), "the local daemon pipe reports no owner");
        let mut text: windows_sys::core::PWSTR = std::ptr::null_mut();
        // SAFETY: `owner` points into the live descriptor above.
        ensure!(
            unsafe { ConvertSidToStringSidW(owner, &mut text) } != 0,
            "format the pipe owner SID: {}",
            std::io::Error::last_os_error()
        );
        // SAFETY: `text` is the NUL-terminated string produced above.
        let value = unsafe { wide_string(text) };
        unsafe {
            LocalFree(text.cast());
        }
        Ok(value)
    })();
    if !descriptor.is_null() {
        // SAFETY: `descriptor` came from `GetSecurityInfo`.
        unsafe {
            LocalFree(descriptor.cast());
        }
    }
    result
}

#[cfg(windows)]
fn sids_equal(left: &str, right: &str) -> Result<bool> {
    use windows_sys::Win32::Foundation::LocalFree;
    use windows_sys::Win32::Security::Authorization::ConvertStringSidToSidW;
    use windows_sys::Win32::Security::{EqualSid, PSID};

    fn to_sid(text: &str) -> Result<PSID> {
        let wide: Vec<u16> = text.encode_utf16().chain(std::iter::once(0)).collect();
        let mut sid: PSID = std::ptr::null_mut();
        // SAFETY: `wide` is NUL-terminated and outlives the call.
        ensure!(
            unsafe { ConvertStringSidToSidW(wide.as_ptr(), &mut sid) } != 0,
            "decode SID {text}: {}",
            std::io::Error::last_os_error()
        );
        Ok(sid)
    }

    let left_sid = to_sid(left)?;
    let right_sid = match to_sid(right) {
        Ok(sid) => sid,
        Err(error) => {
            // SAFETY: `left_sid` came from `ConvertStringSidToSidW`.
            unsafe {
                LocalFree(left_sid.cast());
            }
            return Err(error);
        }
    };
    // SAFETY: both SIDs are valid until the frees below.
    let equal = unsafe { EqualSid(left_sid, right_sid) } != 0;
    unsafe {
        LocalFree(left_sid.cast());
        LocalFree(right_sid.cast());
    }
    Ok(equal)
}

/// Unix counterpart: the kernel reports the peer of a connected socket, so a
/// client can refuse a socket that another account planted at the path.
#[cfg(unix)]
pub fn verify_server(stream: &crate::local::LocalStream) -> Result<()> {
    let uid = current_uid();
    match crate::local::peer_uid(stream) {
        Some(peer) if peer == uid => Ok(()),
        Some(peer) => {
            anyhow::bail!("refusing the local daemon socket: it belongs to uid {peer}, not {uid}")
        }
        None if crate::local::PEER_CREDENTIALS_SUPPORTED => {
            // The kernels we support always answer `SO_PEERCRED`/`getpeereid`;
            // no answer means the check did not run, so do not guess.
            anyhow::bail!("cannot verify the owner of the local daemon socket; refusing to use it")
        }
        None => {
            // The socket lives in a 0700 directory owned by this user and is
            // created 0600, so the path is already user-scoped on the few
            // targets whose kernel has no peer credentials at all.
            tracing::warn!(
                event = "ipc.peer_unverified",
                "the kernel does not report the daemon socket owner; relying on the private runtime directory"
            );
            Ok(())
        }
    }
}

/// FNV-1a 64 over the identity string.
///
/// The Dart client repeats this byte for byte;
/// `fnv1a64_matches_the_published_vectors` pins the algorithm down. It only has
/// to be stable and collision-resistant enough for pipe names - the DACL, not
/// the name, protects the pipe.
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn fnv1a64(bytes: &[u8]) -> u64 {
    let mut hash = 0xcbf2_9ce4_8422_2325u64;
    for byte in bytes {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    hash
}

#[cfg_attr(not(windows), allow(dead_code))]
fn hex64(value: u64) -> String {
    format!("{value:016x}")
}

#[cfg(windows)]
fn windows_run_dir_result() -> Result<PathBuf> {
    if let Some(base) = known_folder_local_app_data() {
        return Ok(base.join("DwoAgent").join("run"));
    }
    // The fallback lives in the per-user temp directory and therefore has to
    // name the user. Without the SID there is nothing safe to fall back to, so
    // report the error rather than invent a shared name.
    Ok(std::env::temp_dir()
        .join(format!("DwoAgent-{}", user_key()?))
        .join("run"))
}

/// `%LOCALAPPDATA%` as the shell knows it, not as the environment claims it is.
#[cfg(windows)]
fn known_folder_local_app_data() -> Option<PathBuf> {
    use windows_sys::Win32::System::Com::CoTaskMemFree;
    use windows_sys::Win32::UI::Shell::{FOLDERID_LocalAppData, SHGetKnownFolderPath};

    let mut path: windows_sys::core::PWSTR = std::ptr::null_mut();
    // SAFETY: on success the API hands back a CoTaskMem allocation that is
    // freed below; `path` is only read after that check.
    let result =
        unsafe { SHGetKnownFolderPath(&FOLDERID_LocalAppData, 0, std::ptr::null_mut(), &mut path) };
    if result < 0 || path.is_null() {
        return None;
    }
    let value = unsafe { wide_string(path) };
    unsafe {
        CoTaskMemFree(path.cast());
    }
    (!value.is_empty()).then(|| PathBuf::from(value))
}

/// The SID of the user behind the current process token.
#[cfg(windows)]
pub fn current_user_sid() -> Result<String> {
    use windows_sys::Win32::Foundation::{CloseHandle, HANDLE, LocalFree};
    use windows_sys::Win32::Security::Authorization::ConvertSidToStringSidW;
    use windows_sys::Win32::Security::{GetTokenInformation, TOKEN_QUERY, TOKEN_USER, TokenUser};
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};

    // SAFETY: the token handle is closed, the query buffer is sized by the API
    // itself, and every returned allocation is freed.
    unsafe {
        let mut token: HANDLE = std::ptr::null_mut();
        ensure!(
            OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) != 0,
            "open the current process token: {}",
            std::io::Error::last_os_error()
        );
        let result = (|| -> Result<String> {
            let mut size = 0u32;
            GetTokenInformation(token, TokenUser, std::ptr::null_mut(), 0, &mut size);
            ensure!(
                size > 0,
                "measure the token user: {}",
                std::io::Error::last_os_error()
            );
            // `TOKEN_USER` starts with a pointer, so keep the buffer aligned.
            let mut buffer = vec![0u64; (size as usize).div_ceil(std::mem::size_of::<u64>())];
            ensure!(
                GetTokenInformation(
                    token,
                    TokenUser,
                    buffer.as_mut_ptr().cast(),
                    size,
                    &mut size
                ) != 0,
                "read the token user: {}",
                std::io::Error::last_os_error()
            );
            let user = &*buffer.as_ptr().cast::<TOKEN_USER>();
            let mut string_sid: windows_sys::core::PWSTR = std::ptr::null_mut();
            ensure!(
                ConvertSidToStringSidW(user.User.Sid, &mut string_sid) != 0,
                "format the token user SID: {}",
                std::io::Error::last_os_error()
            );
            let value = wide_string(string_sid);
            LocalFree(string_sid.cast());
            Ok(value)
        })();
        CloseHandle(token);
        result
    }
}

#[cfg(windows)]
unsafe fn wide_string(pointer: *const u16) -> String {
    unsafe {
        let mut length = 0usize;
        while *pointer.add(length) != 0 {
            length += 1;
        }
        String::from_utf16_lossy(std::slice::from_raw_parts(pointer, length))
    }
}

// --------------------------------------------------------------------------
// Unix
// --------------------------------------------------------------------------

#[cfg(unix)]
pub fn current_uid() -> u32 {
    // SAFETY: `getuid` has no preconditions and cannot fail.
    unsafe { libc::getuid() }
}

#[cfg(target_os = "linux")]
fn unix_runtime_dir() -> PathBuf {
    let xdg = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from);
    select_linux_runtime_dir(xdg.as_deref(), current_uid())
}

/// Linux: `$XDG_RUNTIME_DIR/dwoagent` when that base is a private directory of
/// this user, otherwise `/tmp/dwoagent-<uid>`.
#[cfg(target_os = "linux")]
fn select_linux_runtime_dir(xdg_runtime_dir: Option<&Path>, uid: u32) -> PathBuf {
    if let Some(base) = xdg_runtime_dir.filter(|base| private_base(base, uid)) {
        return base.join(APP_DIR);
    }
    PathBuf::from("/tmp").join(format!("dwoagent-{uid}"))
}

#[cfg(target_vendor = "apple")]
fn unix_runtime_dir() -> PathBuf {
    select_macos_runtime_dir(
        darwin_user_temp().as_deref(),
        &std::env::temp_dir(),
        current_uid(),
    )
}

#[cfg(target_vendor = "apple")]
fn select_macos_runtime_dir(user_temp: Option<&Path>, temp: &Path, uid: u32) -> PathBuf {
    if let Some(base) = user_temp.filter(|base| private_base(base, uid)) {
        return base.join(APP_DIR);
    }
    temp.join(format!("dwoagent-{uid}"))
}

/// The kernel-provided per-user temp directory, which is already 0700 and does
/// not depend on `$TMPDIR` (a parent process can rewrite that).
#[cfg(target_vendor = "apple")]
fn darwin_user_temp() -> Option<PathBuf> {
    use std::ffi::CStr;

    // SAFETY: `confstr` only writes into the buffer whose length is passed.
    let size = unsafe { libc::confstr(libc::_CS_DARWIN_USER_TEMP_DIR, std::ptr::null_mut(), 0) };
    if size == 0 {
        return None;
    }
    let mut buffer = vec![0u8; size];
    let written = unsafe {
        libc::confstr(
            libc::_CS_DARWIN_USER_TEMP_DIR,
            buffer.as_mut_ptr().cast(),
            buffer.len(),
        )
    };
    if written == 0 || written > buffer.len() {
        return None;
    }
    let value = CStr::from_bytes_until_nul(&buffer).ok()?.to_str().ok()?;
    (!value.is_empty()).then(|| PathBuf::from(value))
}

#[cfg(all(unix, not(any(target_os = "linux", target_vendor = "apple"))))]
fn unix_runtime_dir() -> PathBuf {
    std::env::temp_dir().join(format!("dwoagent-{}", current_uid()))
}

/// A base directory is only trusted when it belongs to this user and no other
/// account can enter it. Symlinks are rejected outright: a link would let
/// another process redirect the daemon into a directory it controls.
#[cfg(unix)]
fn private_base(base: &Path, uid: u32) -> bool {
    use std::os::unix::fs::MetadataExt;

    if !base.is_absolute() {
        return false;
    }
    match std::fs::symlink_metadata(base) {
        Ok(metadata) => metadata.is_dir() && metadata.uid() == uid && metadata.mode() & 0o077 == 0,
        Err(_) => false,
    }
}

/// Creates the runtime directory with 0700, or tightens a directory this user
/// already owns. Anything that is not a real directory owned by this uid (a
/// symlink, another user's directory) is refused.
#[cfg(unix)]
pub fn ensure_private_dir(directory: &Path) -> Result<()> {
    use std::os::unix::fs::DirBuilderExt;

    let uid = current_uid();
    match std::fs::symlink_metadata(directory) {
        Ok(metadata) => validate_private_dir(directory, &metadata, uid),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            let mut builder = std::fs::DirBuilder::new();
            builder.recursive(true).mode(0o700);
            builder
                .create(directory)
                .with_context(|| format!("create {}", directory.display()))?;
            let metadata = std::fs::symlink_metadata(directory)?;
            validate_private_dir(directory, &metadata, uid)
        }
        Err(error) => Err(error).with_context(|| format!("inspect {}", directory.display())),
    }
}

#[cfg(unix)]
fn validate_private_dir(directory: &Path, metadata: &std::fs::Metadata, uid: u32) -> Result<()> {
    use std::os::unix::fs::{MetadataExt, PermissionsExt};

    ensure!(
        !metadata.file_type().is_symlink(),
        "refusing a symlinked IPC runtime path: {}",
        directory.display()
    );
    ensure!(
        metadata.is_dir(),
        "IPC runtime path is not a directory: {}",
        directory.display()
    );
    ensure!(
        metadata.uid() == uid,
        "IPC runtime directory {} is owned by uid {}, not {}",
        directory.display(),
        metadata.uid(),
        uid
    );
    if metadata.mode() & 0o077 != 0 {
        std::fs::set_permissions(directory, std::fs::Permissions::from_mode(0o700))
            .with_context(|| format!("restrict permissions on {}", directory.display()))?;
        let mode = std::fs::symlink_metadata(directory)?.mode();
        ensure!(
            mode & 0o077 == 0,
            "IPC runtime directory {} stays accessible by group/other (mode {:o})",
            directory.display(),
            mode & 0o777
        );
    }
    Ok(())
}

/// Creates the lock file's directory, keeping the runtime directory private.
#[cfg(unix)]
pub fn prepare_lock_dir(directory: &Path) -> Result<()> {
    if directory == runtime_dir() {
        return ensure_private_dir(directory);
    }
    std::fs::create_dir_all(directory).with_context(|| format!("create {}", directory.display()))
}

#[cfg(windows)]
pub fn prepare_lock_dir(directory: &Path) -> Result<()> {
    std::fs::create_dir_all(directory).with_context(|| format!("create {}", directory.display()))
}

/// The lock file is owner-only as well; it names no secrets, but an outside
/// account must not be able to replace it.
#[cfg(unix)]
pub fn tighten_lock_file(path: &Path) -> Result<()> {
    use std::os::unix::fs::{MetadataExt, PermissionsExt};

    let metadata =
        std::fs::symlink_metadata(path).with_context(|| format!("inspect {}", path.display()))?;
    ensure!(
        !metadata.file_type().is_symlink(),
        "refusing a symlinked daemon lock: {}",
        path.display()
    );
    // Never adjust a file that belongs to somebody else (an old daemon, or a
    // planted file): the probe path has to stay read-only in spirit too.
    ensure!(
        metadata.uid() == current_uid(),
        "refusing to change permissions on {}: owned by uid {}",
        path.display(),
        metadata.uid()
    );
    if metadata.mode() & 0o077 != 0 {
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))
            .with_context(|| format!("restrict permissions on {}", path.display()))?;
    }
    Ok(())
}

/// Binds the Unix socket with the same checks the client relies on.
#[cfg(unix)]
pub fn bind_unix_listener(endpoint: &Path) -> Result<tokio::net::UnixListener> {
    ensure!(
        endpoint.is_absolute(),
        "IPC endpoint must be an absolute path: {}",
        endpoint.display()
    );
    let directory = endpoint
        .parent()
        .with_context(|| format!("IPC endpoint has no parent: {}", endpoint.display()))?;
    prepare_endpoint_dir(directory)?;
    remove_stale_socket(endpoint)?;
    let listener = tokio::net::UnixListener::bind(endpoint)
        .with_context(|| format!("listen on {}", endpoint.display()))?;
    restrict_socket(endpoint)?;
    Ok(listener)
}

/// The socket's directory is either the private runtime directory or a
/// caller-supplied directory that is owned by this user and not writable by
/// group/other; an insecure one is tightened instead of silently used.
#[cfg(unix)]
fn prepare_endpoint_dir(directory: &Path) -> Result<()> {
    use std::os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt};

    if directory == runtime_dir() {
        return ensure_private_dir(directory);
    }
    match std::fs::symlink_metadata(directory) {
        Ok(metadata) => {
            ensure!(
                !metadata.file_type().is_symlink(),
                "refusing an IPC endpoint in a symlinked directory: {}",
                directory.display()
            );
            ensure!(
                metadata.is_dir(),
                "IPC endpoint directory is not a directory: {}",
                directory.display()
            );
            ensure!(
                metadata.uid() == current_uid(),
                "IPC endpoint directory {} is owned by uid {}",
                directory.display(),
                metadata.uid()
            );
            if metadata.mode() & 0o022 != 0 {
                std::fs::set_permissions(directory, std::fs::Permissions::from_mode(0o700))
                    .with_context(|| format!("restrict permissions on {}", directory.display()))?;
                let mode = std::fs::symlink_metadata(directory)?.mode();
                ensure!(
                    mode & 0o022 == 0,
                    "IPC endpoint directory {} stays writable by group/other (mode {:o})",
                    directory.display(),
                    mode & 0o777
                );
            }
            Ok(())
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            let mut builder = std::fs::DirBuilder::new();
            builder.recursive(true).mode(0o700);
            builder
                .create(directory)
                .with_context(|| format!("create {}", directory.display()))?;
            Ok(())
        }
        Err(error) => Err(error).with_context(|| format!("inspect {}", directory.display())),
    }
}

/// Removes a socket left behind by a crash, but never a live listener, a
/// symlink, a regular file or another user's object.
#[cfg(unix)]
fn remove_stale_socket(endpoint: &Path) -> Result<()> {
    use std::os::unix::fs::{FileTypeExt, MetadataExt};

    let metadata = match std::fs::symlink_metadata(endpoint) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(error) => {
            return Err(error).with_context(|| format!("inspect {}", endpoint.display()));
        }
    };
    ensure!(
        !metadata.file_type().is_symlink(),
        "refusing to replace a symlink at the IPC endpoint {}",
        endpoint.display()
    );
    ensure!(
        metadata.file_type().is_socket(),
        "refusing to replace {}: not a socket",
        endpoint.display()
    );
    ensure!(
        metadata.uid() == current_uid(),
        "refusing to replace {}: owned by uid {}",
        endpoint.display(),
        metadata.uid()
    );
    match std::os::unix::net::UnixStream::connect(endpoint) {
        Ok(stream) => {
            drop(stream);
            anyhow::bail!(
                "another daemon is already listening on {}",
                endpoint.display()
            );
        }
        Err(error) if error.kind() == std::io::ErrorKind::ConnectionRefused => {
            std::fs::remove_file(endpoint)
                .with_context(|| format!("remove stale IPC socket {}", endpoint.display()))?;
            Ok(())
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error).with_context(|| format!("probe {}", endpoint.display())),
    }
}

#[cfg(unix)]
fn restrict_socket(endpoint: &Path) -> Result<()> {
    use std::os::unix::fs::{MetadataExt, PermissionsExt};

    // Replace the umask-derived mode before the accept loop starts.
    std::fs::set_permissions(endpoint, std::fs::Permissions::from_mode(0o600))
        .with_context(|| format!("restrict permissions on {}", endpoint.display()))?;
    let metadata = std::fs::symlink_metadata(endpoint)
        .with_context(|| format!("inspect {}", endpoint.display()))?;
    ensure!(
        metadata.uid() == current_uid(),
        "IPC socket {} is not owned by uid {}",
        endpoint.display(),
        metadata.uid()
    );
    ensure!(
        metadata.mode() & 0o777 == 0o600,
        "IPC socket {} is not owner-only (mode {:o})",
        endpoint.display(),
        metadata.mode() & 0o777
    );
    Ok(())
}

/// Removes the socket at shutdown, but only when it is still ours.
#[cfg(unix)]
pub fn remove_endpoint_if_owned(endpoint: &Path) {
    use std::os::unix::fs::{FileTypeExt, MetadataExt};

    let Ok(metadata) = std::fs::symlink_metadata(endpoint) else {
        return;
    };
    if metadata.file_type().is_socket() && metadata.uid() == current_uid() {
        let _ = std::fs::remove_file(endpoint);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fnv1a64_matches_the_published_vectors() {
        assert_eq!(fnv1a64(b""), 0xcbf2_9ce4_8422_2325);
        assert_eq!(fnv1a64(b"a"), 0xaf63_dc4c_8601_ec8c);
        assert_eq!(fnv1a64(b"foobar"), 0x8594_4171_f739_67e8);
    }

    /// Probing a lock must never create it, never chmod it, and never touch a
    /// file it cannot prove to be ours; only acquiring tightens our own lock.
    #[test]
    fn lock_probe_does_not_create_or_modify_the_file() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("dwoagent.lock");

        assert!(!crate::InstanceLock::held_at(&path));
        assert!(!path.exists(), "probing must not create the lock file");

        std::fs::write(&path, b"").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
        }
        assert!(!crate::InstanceLock::held_at(&path));
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            assert_eq!(
                std::fs::metadata(&path).unwrap().mode() & 0o777,
                0o644,
                "probing must not change the lock file's permissions"
            );
        }

        let held = crate::InstanceLock::acquire_at(&path).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            assert_eq!(
                std::fs::metadata(&path).unwrap().mode() & 0o777,
                0o600,
                "acquiring tightens our own lock"
            );
        }
        assert!(crate::InstanceLock::held_at(&path));
        drop(held);
        assert!(!crate::InstanceLock::held_at(&path));
    }

    #[cfg(windows)]
    #[test]
    fn pipe_name_is_derived_from_the_token_sid() {
        let sid = current_user_sid().unwrap();
        let expected = format!("{PIPE_PREFIX}{}", hex64(fnv1a64(sid.as_bytes())));
        let endpoint = endpoint();
        assert_eq!(endpoint, expected);
        assert_eq!(endpoint_result().unwrap(), expected);
        assert!(
            !endpoint.contains("unknown"),
            "identity failures must not fall back to a shared name: {endpoint}"
        );
        assert!(
            endpoint.len() <= 256,
            "named pipe names are limited to 256 characters: {endpoint}"
        );
        assert_eq!(user_key().unwrap(), hex64(fnv1a64(sid.as_bytes())));
    }

    #[cfg(windows)]
    #[test]
    fn lock_path_lives_under_local_app_data() {
        let lock = instance_lock_path();
        assert!(
            lock.ends_with(Path::new("DwoAgent").join("run").join("dwoagent.lock")),
            "unexpected lock path: {}",
            lock.display()
        );
        assert_eq!(runtime_dir(), lock.parent().unwrap());
    }

    #[cfg(windows)]
    #[test]
    fn sid_comparison_uses_equal_sid() {
        let ours = current_user_sid().unwrap();
        assert!(sids_equal(&ours, &ours).unwrap());
        let other = if ours == "S-1-5-18" {
            "S-1-5-19"
        } else {
            "S-1-5-18"
        };
        assert!(!sids_equal(&ours, other).unwrap(), "{ours} vs {other}");
    }

    /// The client checks the owner of the pipe object it actually opened, so a
    /// squatter that grabbed the predictable name first is refused.
    #[cfg(windows)]
    #[tokio::test]
    async fn client_verifies_the_daemon_pipe_owner() {
        use windows_sys::Win32::Security::SECURITY_ATTRIBUTES;

        let security = crate::local::WindowsPipeSecurity::current_user().unwrap();
        let name = format!(r"\\.\pipe\dwo-test-owner-{}", std::process::id());
        let mut attributes = security.attributes();
        let mut options = tokio::net::windows::named_pipe::ServerOptions::new();
        options.first_pipe_instance(true);
        // SAFETY: `attributes` outlives the call and points at a live descriptor.
        let server = unsafe {
            options.create_with_security_attributes_raw(
                &name,
                (&mut attributes as *mut SECURITY_ATTRIBUTES).cast(),
            )
        }
        .unwrap();
        let client = tokio::net::windows::named_pipe::ClientOptions::new()
            .open(&name)
            .unwrap();

        assert_eq!(
            pipe_owner_sid(&client).unwrap(),
            current_user_sid().unwrap()
        );
        verify_server(&client).expect("a daemon pipe of this user must verify");

        drop(client);
        drop(server);
    }

    /// A live pipe, inspected through `GetSecurityInfo`: only SYSTEM and the
    /// current user may be granted access, and no ACE may be inherited.
    #[cfg(windows)]
    #[tokio::test]
    async fn pipe_dacl_grants_only_the_current_user_and_system() {
        use std::os::windows::io::AsRawHandle;
        use windows_sys::Win32::Foundation::{HANDLE, LocalFree};
        use windows_sys::Win32::Security::Authorization::{GetSecurityInfo, SE_KERNEL_OBJECT};
        use windows_sys::Win32::Security::{
            ACCESS_ALLOWED_ACE, ACL, ACL_SIZE_INFORMATION, AclSizeInformation,
            DACL_SECURITY_INFORMATION, GetAce, GetAclInformation, OWNER_SECURITY_INFORMATION,
            PSECURITY_DESCRIPTOR, PSID,
        };

        let security = crate::local::WindowsPipeSecurity::current_user().unwrap();
        let name = format!(r"\\.\pipe\dwo-test-acl-{}", std::process::id());
        let mut attributes = security.attributes();
        let mut options = tokio::net::windows::named_pipe::ServerOptions::new();
        options.first_pipe_instance(true);
        // SAFETY: `attributes` outlives the call and points at a live descriptor.
        let attributes_pointer: *mut std::ffi::c_void =
            (&mut attributes as *mut windows_sys::Win32::Security::SECURITY_ATTRIBUTES).cast();
        // SAFETY: `attributes` outlives the call and points at a live descriptor.
        let server =
            unsafe { options.create_with_security_attributes_raw(&name, attributes_pointer) }
                .unwrap();

        let mut owner: PSID = std::ptr::null_mut();
        let mut dacl: *mut ACL = std::ptr::null_mut();
        let mut descriptor: PSECURITY_DESCRIPTOR = std::ptr::null_mut();
        // SAFETY: the pipe handle is live and every out-parameter is owned by us.
        let result = unsafe {
            GetSecurityInfo(
                server.as_raw_handle() as HANDLE,
                SE_KERNEL_OBJECT,
                OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                &mut owner,
                std::ptr::null_mut(),
                &mut dacl,
                std::ptr::null_mut(),
                &mut descriptor,
            )
        };
        assert_eq!(
            result,
            0,
            "GetSecurityInfo: {}",
            std::io::Error::last_os_error()
        );
        assert_eq!(sid_to_string(owner), current_user_sid().unwrap());

        let mut information = ACL_SIZE_INFORMATION::default();
        let ok = unsafe {
            GetAclInformation(
                dacl,
                (&mut information as *mut ACL_SIZE_INFORMATION).cast(),
                std::mem::size_of::<ACL_SIZE_INFORMATION>() as u32,
                AclSizeInformation,
            )
        };
        assert_ne!(
            ok,
            0,
            "GetAclInformation: {}",
            std::io::Error::last_os_error()
        );

        let mut granted = Vec::new();
        for index in 0..information.AceCount {
            let mut ace: *mut std::ffi::c_void = std::ptr::null_mut();
            assert_ne!(unsafe { GetAce(dacl, index, &mut ace) }, 0);
            let header = unsafe { &*ace.cast::<windows_sys::Win32::Security::ACE_HEADER>() };
            assert_eq!(header.AceType, 0, "unexpected ACE type {}", header.AceType);
            assert_eq!(
                header.AceFlags & 0x10,
                0,
                "the DACL must stay protected from inherited ACEs"
            );
            let allowed = unsafe { &*ace.cast::<ACCESS_ALLOWED_ACE>() };
            let sid = (&allowed.SidStart as *const u32 as *mut u32).cast::<std::ffi::c_void>();
            granted.push(sid_to_string(sid));
        }

        granted.sort();
        let mut expected = vec!["S-1-5-18".to_string(), current_user_sid().unwrap()];
        expected.sort();
        assert_eq!(granted, expected, "unexpected pipe DACL");

        unsafe {
            LocalFree(descriptor.cast());
        }
        drop(server);

        fn sid_to_string(sid: PSID) -> String {
            use windows_sys::Win32::Foundation::LocalFree;
            use windows_sys::Win32::Security::Authorization::ConvertSidToStringSidW;

            let mut text: windows_sys::core::PWSTR = std::ptr::null_mut();
            assert_ne!(unsafe { ConvertSidToStringSidW(sid, &mut text) }, 0);
            let value = unsafe { wide_string(text) };
            unsafe {
                LocalFree(text.cast());
            }
            value
        }
    }

    #[cfg(unix)]
    #[test]
    fn endpoint_and_lock_share_the_runtime_directory() {
        let socket = endpoint();
        let directory = runtime_dir();
        assert_eq!(Path::new(&socket), directory.join(SOCKET_FILE));
        assert_eq!(instance_lock_path(), directory.join(LOCK_FILE));
        assert_eq!(user_key().unwrap(), current_uid().to_string());
    }

    #[cfg(unix)]
    #[test]
    fn runtime_directory_is_created_owner_only() {
        use std::os::unix::fs::MetadataExt;

        let base = tempfile::tempdir().unwrap();
        let directory = base.path().join("nested").join("dwoagent");
        ensure_private_dir(&directory).unwrap();
        assert_eq!(std::fs::metadata(&directory).unwrap().mode() & 0o777, 0o700);
        // Idempotent: an existing private directory stays as it is.
        ensure_private_dir(&directory).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn widened_runtime_directory_is_tightened() {
        use std::os::unix::fs::{MetadataExt, PermissionsExt};

        let base = tempfile::tempdir().unwrap();
        let directory = base.path().join("dwoagent");
        std::fs::create_dir(&directory).unwrap();
        std::fs::set_permissions(&directory, std::fs::Permissions::from_mode(0o755)).unwrap();
        ensure_private_dir(&directory).unwrap();
        assert_eq!(std::fs::metadata(&directory).unwrap().mode() & 0o777, 0o700);
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn insecure_or_symlinked_xdg_runtime_dirs_fall_back_to_tmp() {
        use std::os::unix::fs::{PermissionsExt, symlink};

        let base = tempfile::tempdir().unwrap();
        let xdg = base.path().join("runtime");
        std::fs::create_dir(&xdg).unwrap();
        std::fs::set_permissions(&xdg, std::fs::Permissions::from_mode(0o700)).unwrap();
        let uid = current_uid();
        assert_eq!(select_linux_runtime_dir(Some(&xdg), uid), xdg.join(APP_DIR));

        std::fs::set_permissions(&xdg, std::fs::Permissions::from_mode(0o755)).unwrap();
        let fallback = PathBuf::from(format!("/tmp/dwoagent-{uid}"));
        assert_eq!(select_linux_runtime_dir(Some(&xdg), uid), fallback);

        std::fs::set_permissions(&xdg, std::fs::Permissions::from_mode(0o700)).unwrap();
        let link = base.path().join("link");
        symlink(&xdg, &link).unwrap();
        assert_eq!(select_linux_runtime_dir(Some(&link), uid), fallback);
        let error = ensure_private_dir(&link).unwrap_err().to_string();
        assert!(error.contains("symlink"), "{error}");
    }

    #[cfg(target_vendor = "apple")]
    #[test]
    fn macos_runtime_dir_prefers_the_per_user_temp_directory() {
        use std::os::unix::fs::{PermissionsExt, symlink};

        let base = tempfile::tempdir().unwrap();
        let user_temp = base.path().join("T");
        std::fs::create_dir(&user_temp).unwrap();
        std::fs::set_permissions(&user_temp, std::fs::Permissions::from_mode(0o700)).unwrap();
        let uid = current_uid();
        assert_eq!(
            select_macos_runtime_dir(Some(&user_temp), Path::new("/tmp"), uid),
            user_temp.join(APP_DIR)
        );

        std::fs::set_permissions(&user_temp, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!(
            select_macos_runtime_dir(Some(&user_temp), Path::new("/tmp"), uid),
            Path::new("/tmp").join(format!("dwoagent-{uid}"))
        );

        std::fs::set_permissions(&user_temp, std::fs::Permissions::from_mode(0o700)).unwrap();
        let link = base.path().join("link");
        symlink(&user_temp, &link).unwrap();
        assert_eq!(
            select_macos_runtime_dir(Some(&link), Path::new("/tmp"), uid),
            Path::new("/tmp").join(format!("dwoagent-{uid}"))
        );
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn unix_socket_is_owner_only_and_never_replaces_foreign_objects() {
        use std::os::unix::fs::{FileTypeExt, MetadataExt, symlink};

        let base = tempfile::tempdir().unwrap();
        let socket = base.path().join(SOCKET_FILE);
        let listener = bind_unix_listener(&socket).unwrap();
        let metadata = std::fs::symlink_metadata(&socket).unwrap();
        assert!(metadata.file_type().is_socket());
        assert_eq!(metadata.mode() & 0o777, 0o600);

        // A live listener is reported, not replaced.
        let error = bind_unix_listener(&socket).unwrap_err().to_string();
        assert!(error.contains("already listening"), "{error}");

        // A socket left behind by a crash is replaced.
        drop(listener);
        let listener = bind_unix_listener(&socket).unwrap();
        drop(listener);

        // A symlink at the endpoint is refused, whatever it points at.
        std::fs::remove_file(&socket).unwrap();
        let target = base.path().join("target");
        std::fs::write(&target, b"x").unwrap();
        symlink(&target, &socket).unwrap();
        let error = bind_unix_listener(&socket).unwrap_err().to_string();
        assert!(error.contains("symlink"), "{error}");

        // So is a regular file: the daemon must not delete data.
        std::fs::remove_file(&socket).unwrap();
        std::fs::write(&socket, b"x").unwrap();
        let error = bind_unix_listener(&socket).unwrap_err().to_string();
        assert!(error.contains("not a socket"), "{error}");
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn endpoint_directory_is_tightened_to_owner_only() {
        use std::os::unix::fs::{MetadataExt, PermissionsExt};

        let base = tempfile::tempdir().unwrap();
        let shared = base.path().join("shared");
        std::fs::create_dir(&shared).unwrap();
        std::fs::set_permissions(&shared, std::fs::Permissions::from_mode(0o777)).unwrap();
        let listener = bind_unix_listener(&shared.join(SOCKET_FILE)).unwrap();
        assert_eq!(std::fs::metadata(&shared).unwrap().mode() & 0o777, 0o700);
        drop(listener);
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn peer_credentials_report_the_local_user() {
        let base = tempfile::tempdir().unwrap();
        let socket = base.path().join(SOCKET_FILE);
        let listener = bind_unix_listener(&socket).unwrap();
        let client = tokio::net::UnixStream::connect(&socket).await.unwrap();
        let (server, _) = listener.accept().await.unwrap();
        assert_eq!(crate::local::peer_uid(&server), Some(current_uid()));
        #[cfg(target_os = "linux")]
        assert_eq!(crate::local::peer_pid(&server), Some(std::process::id()));
        drop(client);
        drop(server);
    }
}
