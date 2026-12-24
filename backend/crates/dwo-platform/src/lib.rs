//! Cross-platform OS, filesystem, machine-bound encryption, autostart, and
//! power-policy primitives shared across all DWO crates.

pub mod atomic_file;
pub mod attachment;
pub mod autostart;
pub mod file_guard;
pub mod power_policy;
pub mod scoped_file;
pub mod secret;

use std::path::{Path, PathBuf};
use std::process::Command;

use anyhow::Result;

pub const DAEMON_LOG_FILE: &str = "daemon.log";

/// Windows process creation flag that suppresses console allocation for child
/// processes even when stdout/stderr are piped.
#[cfg(windows)]
pub const CREATE_NO_WINDOW: u32 = 0x0800_0000;

/// Resolve the current executable path, following symlinks when possible.
pub fn current_exe_resolved() -> Result<PathBuf> {
    let exe = std::env::current_exe()?;
    Ok(std::fs::canonicalize(&exe).unwrap_or(exe))
}

/// Default location of the daemon startup log inside a profile directory.
pub fn daemon_startup_log(profile_root: &Path) -> PathBuf {
    profile_root.join("logs").join(DAEMON_LOG_FILE)
}

/// Strip Windows extended-length verbatim path prefixes (`\\?\UNC\` and `\\?\`)
/// for clean display and cross-component path comparisons.
pub fn strip_windows_verbatim(path: &Path) -> String {
    let text = path.to_string_lossy().into_owned();
    #[cfg(windows)]
    {
        if let Some(unc) = text.strip_prefix(r"\\?\UNC\") {
            return format!(r"\\{unc}");
        }
        if let Some(stripped) = text.strip_prefix(r"\\?\") {
            return stripped.to_string();
        }
    }
    text
}

/// Build a non-interactive system command with stdin redirected to null and
/// `CREATE_NO_WINDOW` set on Windows so GUI/daemon hosts never flash a console.
pub fn background_command(program: impl AsRef<std::ffi::OsStr>) -> Command {
    let mut command = Command::new(program);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(CREATE_NO_WINDOW);
    }
    command.stdin(std::process::Stdio::null());
    command
}
