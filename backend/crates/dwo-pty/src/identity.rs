//! Maps a calling process back to the session whose terminal spawned it.
//!
//! Identity never travels through environment variables: an agent could edit
//! them. Instead a CLI invocation is attributed to the session that owns the
//! process tree its process belongs to, and to the tool call whose terminal
//! introduced that tree.
//!
//! * **Windows** uses a job object: the PTY child and every descendant share
//!   job membership, which the kernel tracks even if an intermediate parent
//!   exits.
//! * **Linux and macOS** use the POSIX session the terminal established. Every terminal
//!   child runs `setsid()`, becoming a session leader whose session id equals
//!   its pid; descendants inherit that session id until they start their own
//!   session. This mirrors job membership without any privilege (no cgroup
//!   delegation, which an unprivileged user daemon cannot rely on). A process
//!   that deliberately calls `setsid()` is additionally caught by walking its
//!   parent chain back to the registered terminal root.

/// Who spawned a process: the owning session and, when available, the tool
/// call whose terminal introduced the tree.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProcessIdentity {
    pub session_id: String,
    pub tool_call_id: Option<String>,
}

#[cfg(windows)]
mod windows {
    use std::sync::{Arc, Mutex, OnceLock};

    use super::ProcessIdentity;
    use crate::win::job::ProcessJob;

    struct Entry {
        identity: ProcessIdentity,
        job: Arc<ProcessJob>,
    }

    fn entries() -> &'static Mutex<Vec<Entry>> {
        static ENTRIES: OnceLock<Mutex<Vec<Entry>>> = OnceLock::new();
        ENTRIES.get_or_init(|| Mutex::new(Vec::new()))
    }

    fn lock() -> std::sync::MutexGuard<'static, Vec<Entry>> {
        entries().lock().unwrap_or_else(|error| error.into_inner())
    }

    /// Record that `job` (and every process inside it) belongs to `session_id`
    /// and was opened by `tool_call_id`.
    pub fn register_session_job(
        session_id: &str,
        tool_call_id: Option<&str>,
        job: Arc<ProcessJob>,
    ) {
        let mut entries = lock();
        entries.retain(|entry| entry.job.active_processes() != Some(0));
        entries.push(Entry {
            identity: ProcessIdentity {
                session_id: session_id.to_string(),
                tool_call_id: tool_call_id.map(str::to_string),
            },
            job,
        });
    }

    /// Resolve the identity that owns the job containing `pid`, if any.
    pub fn identity_for_pid(pid: u32) -> Option<ProcessIdentity> {
        let mut entries = lock();
        entries.retain(|entry| entry.job.active_processes() != Some(0));
        entries
            .iter()
            .find_map(|entry| entry.job.pid_in_job(pid).then(|| entry.identity.clone()))
    }

    /// Resolve the session that owns the job containing `pid`, if any.
    pub fn session_for_pid(pid: u32) -> Option<String> {
        identity_for_pid(pid).map(|identity| identity.session_id)
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn descendant_keeps_identity_after_windows_root_exits() {
            use std::io::{BufRead, Write};
            use std::process::{Command, Stdio};
            let script = "[void][Console]::ReadLine(); $p = New-Object System.Diagnostics.Process; $p.StartInfo.FileName = 'ping.exe'; $p.StartInfo.Arguments = '-n 30 127.0.0.1'; $p.StartInfo.UseShellExecute = $false; $p.StartInfo.RedirectStandardOutput = $true; [void]$p.Start(); [Console]::WriteLine($p.Id); [void][Console]::ReadLine()";
            let mut root = Command::new("powershell.exe")
                .args(["-NoProfile", "-Command", script])
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .spawn()
                .unwrap();
            let job = Arc::new(ProcessJob::assign(root.id()).unwrap());
            struct Cleanup(Arc<ProcessJob>);
            impl Drop for Cleanup {
                fn drop(&mut self) {
                    self.0.terminate();
                }
            }
            let _cleanup = Cleanup(job.clone());
            register_session_job("session-orphan-windows", Some("tool-orphan"), job);
            let mut input = root.stdin.take().unwrap();
            input.write_all(b"start\r\n").unwrap();
            let mut line = String::new();
            std::io::BufReader::new(root.stdout.take().unwrap())
                .read_line(&mut line)
                .unwrap();
            let descendant: u32 = line.trim().parse().unwrap();
            input.write_all(b"finish\r\n").unwrap();
            drop(input);
            assert!(root.wait().unwrap().success());
            assert_eq!(
                identity_for_pid(descendant).unwrap().session_id,
                "session-orphan-windows"
            );
        }

        #[test]
        fn registration_owns_job_while_process_survives_terminal_handle() {
            let mut process = std::process::Command::new("ping.exe")
                .args(["-n", "30", "127.0.0.1"])
                .stdout(std::process::Stdio::null())
                .spawn()
                .unwrap();
            let job = Arc::new(ProcessJob::assign(process.id()).unwrap());
            register_session_job("session-job-test", Some("tool-job"), job.clone());
            drop(job);
            let identity = identity_for_pid(process.id());
            let _ = process.kill();
            let _ = process.wait();
            assert_eq!(identity.unwrap().session_id, "session-job-test");
        }
    }
}

#[cfg(windows)]
pub use windows::{identity_for_pid, register_session_job, session_for_pid};

#[cfg(any(target_os = "linux", target_os = "macos"))]
mod unix_session {
    use std::sync::{Mutex, OnceLock};

    use super::ProcessIdentity;

    struct Entry {
        identity: ProcessIdentity,
        /// The terminal's PTY child: the session leader and tree root.
        root_pid: u32,
        /// Session id established by the terminal child (`setsid()` makes it
        /// equal to `root_pid`). Zero when it could not be read.
        sid: i32,
        root_start: Option<StartTime>,
    }

    fn entries() -> &'static Mutex<Vec<Entry>> {
        static ENTRIES: OnceLock<Mutex<Vec<Entry>>> = OnceLock::new();
        ENTRIES.get_or_init(|| Mutex::new(Vec::new()))
    }

    fn lock() -> std::sync::MutexGuard<'static, Vec<Entry>> {
        entries().lock().unwrap_or_else(|error| error.into_inner())
    }

    /// True if `pid` exists (or exists but is owned by another user).
    fn alive(pid: u32) -> bool {
        let result = unsafe { libc::kill(pid as libc::pid_t, 0) };
        if result == 0 {
            return true;
        }
        std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
    }

    /// Session id of `pid`, or `None` when the process is gone.
    fn session_of(pid: u32) -> Option<i32> {
        let sid = unsafe { libc::getsid(pid as libc::pid_t) };
        (sid >= 0).then_some(sid)
    }

    /// Parent pid of `pid` parsed from `/proc/<pid>/stat`.
    ///
    /// The second field (`comm`) may contain spaces and parentheses, so the
    /// fixed fields are read after the final `)`.
    #[cfg(target_os = "linux")]
    fn parent_pid(pid: u32) -> Option<u32> {
        let data = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
        let close = data.rfind(')')?;
        let rest = data.get(close + 2..)?;
        let mut fields = rest.split_whitespace();
        let _state = fields.next()?;
        fields.next()?.parse().ok()
    }

    /// Whether `pid` is `root` or one of its descendants, by walking parents.
    fn is_descendant(mut pid: u32, root: u32) -> bool {
        for _ in 0..1024 {
            if pid == root {
                return true;
            }
            if pid <= 1 {
                return false;
            }
            match parent_pid(pid) {
                Some(parent) if parent != pid => pid = parent,
                _ => return false,
            }
        }
        false
    }

    fn belongs(pid: u32, entry: &Entry) -> bool {
        // Primary: the process is in the session the terminal created. Session
        // membership is inherited and survives the terminal's intermediate
        // parents exiting, matching Windows job semantics.
        if entry.sid > 0
            && let Some(session) = session_of(pid)
            && session == entry.sid
        {
            return true;
        }
        // Fallback: a descendant that started its own session is still caught
        // by its ancestry back to the terminal root.
        entry.root_start.is_some()
            && start_time(entry.root_pid) == entry.root_start
            && is_descendant(pid, entry.root_pid)
    }

    #[cfg(target_os = "macos")]
    fn process_info(pid: u32) -> Option<libc::proc_bsdinfo> {
        let mut info = std::mem::MaybeUninit::<libc::proc_bsdinfo>::uninit();
        let size = std::mem::size_of::<libc::proc_bsdinfo>() as i32;
        // SAFETY: the writable buffer matches PROC_PIDTBSDINFO; only read it
        // after libproc confirms it filled the entire structure.
        unsafe {
            let copied = libc::proc_pidinfo(
                pid as libc::pid_t,
                libc::PROC_PIDTBSDINFO,
                0,
                info.as_mut_ptr().cast(),
                size,
            );
            (copied == size).then(|| info.assume_init())
        }
    }

    #[cfg(target_os = "macos")]
    fn parent_pid(pid: u32) -> Option<u32> {
        Some(process_info(pid)?.pbi_ppid)
    }

    #[cfg(target_os = "linux")]
    type StartTime = String;
    #[cfg(target_os = "macos")]
    type StartTime = (u64, u64);

    #[cfg(target_os = "linux")]
    fn start_time(pid: u32) -> Option<StartTime> {
        let data = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
        data.get(data.rfind(')')? + 2..)?
            .split_whitespace()
            .nth(19)
            .map(str::to_owned)
    }

    #[cfg(target_os = "macos")]
    fn start_time(pid: u32) -> Option<StartTime> {
        let info = process_info(pid)?;
        Some((info.pbi_start_tvsec, info.pbi_start_tvusec))
    }

    #[cfg(target_os = "linux")]
    fn session_still_has_members(sid: i32) -> bool {
        std::fs::read_dir("/proc")
            .map(|entries| {
                entries.filter_map(Result::ok).any(|p| {
                    p.file_name()
                        .to_str()
                        .and_then(|s| s.parse::<u32>().ok())
                        .is_some_and(|pid| session_of(pid) == Some(sid))
                })
            })
            .unwrap_or(true)
    }

    #[cfg(target_os = "macos")]
    fn session_still_has_members(sid: i32) -> bool {
        // Darwin's PID list can grow between the two calls; leave headroom.
        // SAFETY: a null buffer requests the count; the second call receives
        // a writable array with the byte length passed to libproc.
        let count = unsafe { libc::proc_listallpids(std::ptr::null_mut(), 0) };
        if count <= 0 {
            return false;
        }
        let mut pids = vec![0 as libc::pid_t; count as usize + 256];
        let count = unsafe {
            libc::proc_listallpids(
                pids.as_mut_ptr().cast(),
                std::mem::size_of_val(&pids[..]) as i32,
            )
        };
        pids.iter()
            .take(count.max(0) as usize)
            .any(|pid| *pid > 1 && session_of(*pid as u32) == Some(sid))
    }

    fn registration_alive(entry: &Entry) -> bool {
        if let Some(start) = start_time(entry.root_pid) {
            if Some(start) != entry.root_start {
                return false;
            }
        }
        if alive(entry.root_pid) && start_time(entry.root_pid) == entry.root_start {
            return true;
        }
        // Session membership outlives the session leader. Do not prune just
        // because the original shell exited, and do not keep stale SID claims.
        entry.sid > 0 && session_still_has_members(entry.sid)
    }

    /// Record that the process tree rooted at `root_pid` (the terminal's PTY
    /// child) belongs to `session_id` and was opened by `tool_call_id`.
    pub fn register_session_pid(session_id: &str, tool_call_id: Option<&str>, root_pid: u32) {
        let sid = session_of(root_pid).unwrap_or(0);
        #[cfg(target_os = "macos")]
        let sid = if sid == root_pid as i32 { sid } else { 0 };
        let mut entries = lock();
        entries.retain(registration_alive);
        entries.push(Entry {
            identity: ProcessIdentity {
                session_id: session_id.to_string(),
                tool_call_id: tool_call_id.map(str::to_string),
            },
            root_pid,
            sid,
            root_start: start_time(root_pid),
        });
    }

    /// Resolve the identity that owns the terminal tree containing `pid`.
    pub fn identity_for_pid(pid: u32) -> Option<ProcessIdentity> {
        let mut entries = lock();
        entries.retain(registration_alive);
        // A nested terminal's exact kernel session is stronger evidence than
        // an older ancestor registration (including one outside that session).
        if let Some(sid) = session_of(pid) {
            if let Some(entry) = entries
                .iter()
                .rev()
                .find(|entry| entry.sid > 0 && entry.sid == sid)
            {
                return Some(entry.identity.clone());
            }
        }
        entries
            .iter()
            .rev()
            .find(|entry| entry.root_pid > 1 && belongs(pid, entry))
            .map(|entry| entry.identity.clone())
    }

    /// Resolve the session that owns the terminal tree containing `pid`.
    pub fn session_for_pid(pid: u32) -> Option<String> {
        identity_for_pid(pid).map(|identity| identity.session_id)
    }
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
pub use unix_session::{identity_for_pid, register_session_pid, session_for_pid};

/// Unix platforms without a session-tracking backend accept the registration
/// but cannot resolve callers; callers treat the miss as "unknown identity".
#[cfg(all(unix, not(any(target_os = "linux", target_os = "macos"))))]
pub fn register_session_pid(_session_id: &str, _tool_call_id: Option<&str>, _root_pid: u32) {}

/// Platforms without a tracking backend cannot resolve a caller; callers treat
/// this as "unknown identity" and must reject any explicit agent claim.
#[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
pub fn identity_for_pid(_pid: u32) -> Option<ProcessIdentity> {
    None
}

#[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
pub fn session_for_pid(_pid: u32) -> Option<String> {
    None
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn descendant_keeps_identity_after_registered_root_exits() {
        use std::io::{BufRead, Write};
        use std::os::unix::process::CommandExt;
        use std::process::{Command, Stdio};
        let mut command = Command::new("/bin/sh");
        command
            .args([
                "-c",
                "trap '' HUP; sleep 30 >/dev/null 2>&1 & echo $!; read finish",
            ])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped());
        // SAFETY: the callback only starts a kernel session in the child.
        unsafe {
            command.pre_exec(|| {
                if libc::setsid() == -1 {
                    return Err(std::io::Error::last_os_error());
                }
                Ok(())
            });
        }
        let mut root = command.spawn().unwrap();
        let mut line = String::new();
        std::io::BufReader::new(root.stdout.take().unwrap())
            .read_line(&mut line)
            .unwrap();
        let descendant: u32 = line.trim().parse().unwrap();
        struct Cleanup(u32);
        impl Drop for Cleanup {
            fn drop(&mut self) {
                unsafe {
                    libc::kill(self.0 as i32, libc::SIGKILL);
                }
            }
        }
        let _cleanup = Cleanup(descendant);
        register_session_pid("session-orphan-test", Some("tool-orphan"), root.id());
        root.stdin.take().unwrap().write_all(b"finish\n").unwrap();
        root.wait().unwrap();
        let identity =
            identity_for_pid(descendant).expect("live descendant must retain attribution");
        assert_eq!(identity.session_id, "session-orphan-test");
        assert_eq!(identity.tool_call_id.as_deref(), Some("tool-orphan"));
        assert!(
            identity_for_pid(std::process::id())
                .is_none_or(|identity| { identity.session_id != "session-orphan-test" })
        );
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn current_process_is_attributed_to_its_own_session_root() {
        // getsid(0) is this process's session; register that session's leader
        // and confirm this pid resolves back to it.
        let sid = unsafe { libc::getsid(0) };
        assert!(sid > 0);
        register_session_pid("session-self", Some("tool-1"), sid as u32);
        let pid = std::process::id();
        let identity = identity_for_pid(pid).expect("own pid resolves to its session");
        assert_eq!(identity.session_id, "session-self");
        assert_eq!(identity.tool_call_id.as_deref(), Some("tool-1"));
    }

    #[test]
    fn unrelated_root_pid_is_not_matched() {
        // pid 1 is init: never in this test's session, and not an ancestor of
        // this process in a way the registry should claim.
        register_session_pid("session-init", None, 1);
        // A fabricated, almost-certainly-dead pid resolves to nothing.
        assert!(identity_for_pid(999_999_999).is_none());
    }
}
