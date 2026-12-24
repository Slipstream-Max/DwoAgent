#![cfg_attr(windows, windows_subsystem = "windows")]

use std::env;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

struct Options {
    profile: PathBuf,
    timeout: Duration,
}

fn main() {
    if let Err(error) = run() {
        eprintln!("dwo-launcher: {error:#}");
        std::process::exit(1);
    }
}

fn run() -> anyhow::Result<()> {
    let options = parse_args()?;
    let launcher = env::current_exe()?;
    let backend = launcher
        .parent()
        .ok_or_else(|| anyhow::anyhow!("launcher has no parent directory"))?;
    let dwo = backend.join(if cfg!(windows) { "dwo.exe" } else { "dwo" });

    let logs = options.profile.join("logs");
    fs::create_dir_all(&logs)?;
    let log_path = logs.join("launcher.log");
    let mut log = OpenOptions::new()
        .create(true)
        .append(true)
        .open(&log_path)?;
    writeln!(
        log,
        "{} launcher started; profile={}",
        timestamp(),
        options.profile.display()
    )?;
    if !dwo.is_file() {
        writeln!(
            log,
            "{} backend executable is missing: {}",
            timestamp(),
            dwo.display()
        )?;
        anyhow::bail!("backend executable not found: {}", dwo.display());
    }

    if let Some(active_profile) = daemon_profile(&dwo, &options.profile) {
        if same_path(&active_profile, &options.profile) {
            writeln!(log, "{} daemon already healthy", timestamp())?;
            return Ok(());
        }
        writeln!(
            log,
            "{} profile conflict: {}",
            timestamp(),
            active_profile.display()
        )?;
        anyhow::bail!(
            "a daemon for a different profile already owns the local IPC endpoint: {}",
            active_profile.display()
        );
    }

    writeln!(log, "{} launching daemon", timestamp())?;
    let stdout = Stdio::from(log.try_clone()?);
    let stderr = Stdio::from(log.try_clone()?);
    let mut command = Command::new(&dwo);
    command
        .arg("serve")
        .arg("--path")
        .arg(&options.profile)
        .current_dir(home_dir())
        .env("DWO_PROFILE", &options.profile)
        .stdin(Stdio::null())
        .stdout(stdout)
        .stderr(stderr);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x0800_0000 | 0x0000_0008 | 0x0000_0200);
    }
    detach_from_terminal(&mut command);
    let mut child = match command.spawn() {
        Ok(child) => child,
        Err(error) => {
            writeln!(log, "{} failed to launch daemon: {error}", timestamp())?;
            return Err(error.into());
        }
    };
    writeln!(
        log,
        "{} daemon process started pid={}",
        timestamp(),
        child.id()
    )?;

    let deadline = Instant::now() + options.timeout;
    while Instant::now() < deadline {
        if let Some(active_profile) = daemon_profile(&dwo, &options.profile) {
            if same_path(&active_profile, &options.profile) {
                writeln!(log, "{} daemon became healthy", timestamp())?;
                return Ok(());
            }
            writeln!(
                log,
                "{} profile conflict: {}",
                timestamp(),
                active_profile.display()
            )?;
            anyhow::bail!(
                "a daemon for a different profile already owns the local IPC endpoint: {}",
                active_profile.display()
            );
        }
        if let Some(status) = child.try_wait()? {
            writeln!(
                log,
                "{} daemon process exited before healthy: {status}",
                timestamp()
            )?;
            anyhow::bail!(
                "daemon process exited before becoming healthy (see {})",
                log_path.display()
            );
        }
        std::thread::sleep(Duration::from_millis(200));
    }
    writeln!(log, "{} timeout waiting for daemon health", timestamp())?;
    anyhow::bail!(
        "daemon did not become healthy within {} seconds (see {})",
        options.timeout.as_secs(),
        log_path.display()
    )
}

fn parse_args() -> anyhow::Result<Options> {
    let mut args = env::args_os().skip(1);
    let mut profile = None;
    let mut timeout = 15u64;
    while let Some(argument) = args.next() {
        if argument == "--path" {
            profile = Some(PathBuf::from(
                args.next()
                    .ok_or_else(|| anyhow::anyhow!("--path requires a value"))?,
            ));
        } else if argument == "--timeout" {
            let value = args
                .next()
                .ok_or_else(|| anyhow::anyhow!("--timeout requires a value"))?;
            timeout = value.to_string_lossy().parse()?;
        } else {
            anyhow::bail!("unknown argument: {}", argument.to_string_lossy());
        }
    }
    let profile = match profile {
        Some(profile) => profile,
        None => resolve_profile()?,
    };
    let profile = std::path::absolute(profile)?;
    anyhow::ensure!(timeout > 0, "--timeout must be greater than zero");
    Ok(Options {
        profile,
        timeout: Duration::from_secs(timeout),
    })
}

/// Profile selection mirrors the CLI: an explicit `--path`, then `DWO_PROFILE`,
/// then the per-user platform default.
fn resolve_profile() -> anyhow::Result<PathBuf> {
    if let Some(profile) = env::var_os("DWO_PROFILE").filter(|value| !value.is_empty()) {
        return Ok(PathBuf::from(profile));
    }
    Ok(dwo_paths::default_profile_root()?)
}

fn daemon_profile(dwo: &Path, profile: &Path) -> Option<PathBuf> {
    let mut command = Command::new(dwo);
    command
        .arg("daemon")
        .arg("status")
        .arg("--json")
        .arg("--path")
        .arg(profile)
        .stdin(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x0800_0000);
    }
    let output = command.output().ok()?;
    if !output.status.success() {
        return None;
    }
    let value: serde_json::Value = serde_json::from_slice(&output.stdout).ok()?;
    if value.get("healthy").and_then(serde_json::Value::as_bool) != Some(true) {
        return None;
    }
    value
        .get("profileRoot")
        .and_then(serde_json::Value::as_str)
        .map(PathBuf::from)
}

fn same_path(first: &Path, second: &Path) -> bool {
    let first = fs::canonicalize(first).unwrap_or_else(|_| first.to_path_buf());
    let second = fs::canonicalize(second).unwrap_or_else(|_| second.to_path_buf());
    if cfg!(windows) {
        first
            .to_string_lossy()
            .eq_ignore_ascii_case(&second.to_string_lossy())
    } else {
        first == second
    }
}

/// Keeps the daemon alive after the launcher exits. Without `setsid` the
/// daemon would share the launcher's session and controlling terminal.
#[cfg(unix)]
fn detach_from_terminal(command: &mut Command) {
    use std::os::unix::process::CommandExt;

    // SAFETY: `setsid` is async-signal-safe and nothing else runs here.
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
fn detach_from_terminal(_command: &mut Command) {}

fn home_dir() -> PathBuf {
    env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" })
        .map(PathBuf::from)
        .unwrap_or_else(env::temp_dir)
}

fn timestamp() -> String {
    // Keep the launcher dependency-free; this compact timestamp is only for diagnostics.
    format!(
        "unix:{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs()
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolve_profile_uses_default_when_env_not_set() {
        let resolved = resolve_profile().unwrap();
        assert!(!resolved.as_os_str().is_empty());
    }
}
