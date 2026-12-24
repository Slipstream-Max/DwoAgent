use crate::*;

/// Time budget for a freshly spawned daemon to answer `daemon.status`.
pub(crate) const DAEMON_START_TIMEOUT: Duration = Duration::from_secs(75);
/// How long `daemon stop` waits for the daemon to release its instance lock.
pub(crate) const DAEMON_STOP_TIMEOUT: Duration = Duration::from_secs(30);
pub(crate) const DAEMON_POLL_INTERVAL: Duration = Duration::from_millis(100);
pub(crate) const DAEMON_LOG_TAIL_BYTES: u64 = 8 * 1024;

/// Creation flags that mirror `setsid` on Unix: the daemon gets no console of
/// its own, is not attached to the caller's console, and has its own process
/// group so Ctrl-C in the launching terminal is not forwarded to it.
#[cfg(windows)]
pub(crate) mod creation_flags {
    pub(super) const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    pub(super) const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
    pub(super) const DETACHED_PROCESS: u32 = 0x0000_0008;
}

pub(crate) async fn daemon_start(config_path: &Path) -> Result<()> {
    let profile_root = config_path.parent().context("config path has no parent")?;
    // The daemon is detached from the caller's working directory, so hand it an
    // absolute profile path instead of one that only resolves in this shell.
    let profile_root =
        std::path::absolute(profile_root).unwrap_or_else(|_| profile_root.to_path_buf());
    if let Ok(status) = ipc::request("daemon.get", json!({})).await {
        ensure_daemon_serves_profile(&status, &profile_root)?;
        output::line(format_args!("dwoagent daemon is already running"))?;
        return Ok(());
    }
    if ipc::InstanceLock::held() {
        bail!(
            "another dwoagent daemon process is already running (lock {}); stop it with `dwo daemon stop` or terminate it, then retry",
            ipc::instance_lock_path().display()
        );
    }

    let executable = current_exe_resolved()?;
    let log_path = daemon_startup_log(&profile_root);
    if let Some(directory) = log_path.parent() {
        std::fs::create_dir_all(directory)
            .with_context(|| format!("create daemon log directory {}", directory.display()))?;
    }
    // Keep stdout/stderr instead of discarding them: a daemon that dies before
    // logging is initialized otherwise leaves the caller with no explanation.
    let mut log = std::fs::File::options()
        .create(true)
        .append(true)
        .open(&log_path)
        .with_context(|| format!("open daemon log {}", log_path.display()))?;
    {
        use std::io::Write as _;
        writeln!(
            log,
            "--- dwo daemon start requested at unix {} ---",
            unix_timestamp()
        )
        .with_context(|| format!("write {}", log_path.display()))?;
    }

    let mut command = ProcessCommand::new(&executable);
    command
        .arg("serve")
        .arg("--path")
        .arg(&profile_root)
        .env("DWO_PROFILE", &profile_root)
        .stdin(Stdio::null())
        .stdout(Stdio::from(log.try_clone()?))
        .stderr(Stdio::from(log));
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(
            creation_flags::CREATE_NO_WINDOW
                | creation_flags::DETACHED_PROCESS
                | creation_flags::CREATE_NEW_PROCESS_GROUP,
        );
    }
    detach_from_controlling_terminal(&mut command);
    let mut child = command.spawn().with_context(|| {
        format!(
            "start `{} serve` (the daemon log is {})",
            executable.display(),
            log_path.display()
        )
    })?;

    let deadline = tokio::time::Instant::now() + DAEMON_START_TIMEOUT;
    loop {
        if let Ok(status) = ipc::request("daemon.get", json!({})).await {
            ensure_daemon_serves_profile(&status, &profile_root)?;
            output::line(format_args!("dwoagent daemon started"))?;
            return Ok(());
        }
        // Report a daemon that died during startup immediately, with its log,
        // instead of making the caller wait out the health-check timeout.
        match child.try_wait() {
            Ok(Some(status)) => bail!(
                "{}",
                daemon_exited_before_ready(&status.to_string(), &log_path)
            ),
            Ok(None) => {}
            Err(error) => {
                return Err(error).with_context(|| {
                    format!(
                        "inspect the daemon process spawned from {}",
                        executable.display()
                    )
                });
            }
        }
        if tokio::time::Instant::now() >= deadline {
            break;
        }
        tokio::time::sleep(DAEMON_POLL_INTERVAL).await;
    }
    bail!(
        "dwoagent daemon (pid {}) did not become healthy within {}s; check {}",
        child.id(),
        DAEMON_START_TIMEOUT.as_secs(),
        log_path.display()
    )
}

/// Waits until the daemon process exits and releases its instance lock.
pub(crate) async fn wait_for_daemon_exit() -> Result<()> {
    wait_for_lock_release(ipc::InstanceLock::held, DAEMON_STOP_TIMEOUT).await
}

pub(crate) async fn wait_for_lock_release(
    mut locked: impl FnMut() -> bool,
    timeout: Duration,
) -> Result<()> {
    let deadline = tokio::time::Instant::now() + timeout;
    loop {
        if !locked() {
            return Ok(());
        }
        if tokio::time::Instant::now() >= deadline {
            break;
        }
        tokio::time::sleep(DAEMON_POLL_INTERVAL).await;
    }
    bail!("the dwoagent daemon did not stop within {timeout:?}; runtime files stay locked")
}

pub(crate) fn ensure_daemon_serves_profile(status: &Value, profile_root: &Path) -> Result<()> {
    if daemon_serves_profile(status, profile_root) {
        return Ok(());
    }
    let running = status
        .get("profileRoot")
        .and_then(Value::as_str)
        .unwrap_or("unknown");
    bail!(
        "a dwoagent daemon is already running for a different profile ({running}); \
         stop it with `dwo daemon stop`, then start the daemon for {}",
        profile_root.display()
    )
}

pub(crate) fn daemon_serves_profile(status: &Value, profile_root: &Path) -> bool {
    let Some(reported) = status.get("profileRoot").and_then(Value::as_str) else {
        // Older daemons always reported it; assume compatibility if missing.
        return true;
    };
    same_path(Path::new(reported), profile_root)
}

pub(crate) fn same_path(first: &Path, second: &Path) -> bool {
    let first = std::fs::canonicalize(first).unwrap_or_else(|_| first.to_path_buf());
    let second = std::fs::canonicalize(second).unwrap_or_else(|_| second.to_path_buf());
    if cfg!(windows) {
        first
            .to_string_lossy()
            .eq_ignore_ascii_case(&second.to_string_lossy())
    } else {
        first == second
    }
}

pub(crate) fn daemon_exited_before_ready(status: &str, log_path: &Path) -> String {
    let mut message = format!(
        "the dwoagent daemon exited before it became healthy ({status}); output: {}",
        log_path.display()
    );
    let tail = log_tail(log_path, DAEMON_LOG_TAIL_BYTES);
    if !tail.is_empty() {
        message.push_str("\n--- last daemon output ---\n");
        message.push_str(&tail);
    }
    message
}

/// Reads the end of a log file, dropping a partial first line.
pub(crate) fn log_tail(path: &Path, max_bytes: u64) -> String {
    use std::io::{Read as _, Seek as _, SeekFrom};

    let Ok(mut file) = std::fs::File::open(path) else {
        return String::new();
    };
    let Ok(length) = file.metadata().map(|metadata| metadata.len()) else {
        return String::new();
    };
    let truncated = length > max_bytes;
    if file
        .seek(SeekFrom::Start(length.saturating_sub(max_bytes)))
        .is_err()
    {
        return String::new();
    }
    let mut buffer = Vec::new();
    if file.take(max_bytes).read_to_end(&mut buffer).is_err() {
        return String::new();
    }
    let text = String::from_utf8_lossy(&buffer);
    let text = if truncated {
        text.split_once('\n').map_or("", |(_, rest)| rest)
    } else {
        text.as_ref()
    };
    text.trim_end().to_string()
}

pub(crate) fn unix_timestamp() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|elapsed| elapsed.as_secs())
        .unwrap_or_default()
}

/// Starts the daemon in its own session so it survives the terminal that ran
/// `dwo daemon start`.
///
/// `Command::process_group(0)` is *not* enough: the child would still belong to
/// the caller's session and keep its controlling terminal, so closing that
/// terminal (or logging out, which tears down the session) sends SIGHUP to the
/// daemon. `setsid` creates a new session *and* process group without a
/// controlling terminal.
#[cfg(unix)]
pub(crate) fn detach_from_controlling_terminal(command: &mut ProcessCommand) {
    use std::os::unix::process::CommandExt;

    // SAFETY: between fork and exec only async-signal-safe calls are allowed;
    // `setsid` qualifies and the closure does not allocate or lock.
    unsafe {
        command.pre_exec(|| {
            if libc::setsid() == -1 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
}

#[cfg(not(unix))]
pub(crate) fn detach_from_controlling_terminal(_command: &mut ProcessCommand) {}
