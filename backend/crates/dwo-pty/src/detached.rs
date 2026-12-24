//! Launch processes that outlive the terminal session that started them.
//!
//! A normal terminal owns a PTY and a process group: when the session is
//! closed the group is killed and the PTY master is dropped, so background
//! children die with it. Detached children instead call `setsid()` (Unix) or
//! use `CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP` (Windows), get no PTY and
//! no inherited stdio, and are never reaped by session teardown. That is what
//! `run_task(detach = true)` needs when a task must keep serving after the
//! agent turn ends.

use std::collections::HashMap;
use std::path::Path;
use std::process::{Command, Stdio};

/// A process that is intentionally not tracked by any terminal session.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DetachedProcess {
    pub pid: u32,
}

/// Spawn `program` with `args` in `cwd`, fully detached from the caller.
///
/// stdin/stdout/stderr are redirected to the null device so the child can
/// never block on a pipe whose reader is gone, and the child is placed in a
/// new session/process group so a later `killpg` on the caller's group cannot
/// reach it.
pub fn spawn_detached(
    program: &str,
    args: &[String],
    cwd: &Path,
    environment: &HashMap<String, String>,
    log: Option<&Path>,
) -> std::io::Result<DetachedProcess> {
    let (stdout, stderr) = match log {
        Some(path) => {
            let file = std::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(path)?;
            (Stdio::from(file.try_clone()?), Stdio::from(file))
        }
        None => (Stdio::null(), Stdio::null()),
    };
    let mut command = Command::new(program);
    command
        .args(args)
        .current_dir(cwd)
        .stdin(Stdio::null())
        .stdout(stdout)
        .stderr(stderr)
        .envs(environment);

    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        // SAFETY: `setsid` is async-signal-safe and only touches the child
        // between fork and exec.
        unsafe {
            command.pre_exec(|| {
                if libc::setsid() == -1 {
                    Err(std::io::Error::last_os_error())
                } else {
                    Ok(())
                }
            });
        }
    }

    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        command.creation_flags(CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW);
    }

    let mut child = command.spawn()?;
    let pid = child.id();
    // Reap in the background: without this the child stays a zombie on Unix
    // once it exits, and Windows needs the handle closed.
    std::thread::spawn(move || {
        let _ = child.wait();
    });
    Ok(DetachedProcess { pid })
}

/// Terminate a detached process group.
///
/// Unix sends `SIGKILL` to the group led by `pid` (the child called `setsid`,
/// so its process group id equals its pid). Windows terminates the process.
pub fn kill_detached(pid: u32) {
    #[cfg(unix)]
    {
        // SAFETY: `killpg` only signals the group we created for this child.
        unsafe {
            libc::killpg(pid as libc::pid_t, libc::SIGKILL);
        }
    }

    #[cfg(windows)]
    {
        // The detached child is the wrapper shell (`pwsh -Command ...`), so
        // terminating only that process would orphan the real command. Ask
        // taskkill to walk the tree; it is present on every supported Windows.
        let _ = Command::new("taskkill")
            .args(["/F", "/T", "/PID", &pid.to_string()])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    }

    #[cfg(not(any(unix, windows)))]
    {
        let _ = pid;
    }
}
