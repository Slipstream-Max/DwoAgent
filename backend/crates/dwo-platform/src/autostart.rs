//! Unified cross-platform autostart registration and status detection.
//!
//! Used directly in-process by both `dwo-cli` and `dwo-host` so `daemon.get` /
//! `daemon.set` never drift from `dwo daemon autostart` and never spawn
//! `dwo.exe` as a subprocess.

use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use serde_json::{Value, json};

#[cfg(windows)]
use anyhow::bail;
#[cfg(windows)]
use std::process::Stdio;
#[cfg(windows)]
use winreg::RegKey;
#[cfg(windows)]
use winreg::enums::{HKEY_CURRENT_USER, KEY_READ, KEY_WRITE};

#[cfg(windows)]
const RUN_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
#[cfg(windows)]
const APPROVED_KEY: &str =
    r"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
#[cfg(windows)]
const VALUE_NAME: &str = "DwoAgent";

#[cfg(target_os = "linux")]
const SYSTEMD_SERVICE: &str = "dwoagent.service";
#[cfg(any(target_os = "macos", test))]
const LAUNCHD_LABEL: &str = "com.dwoagent.daemon";

/// Structured autostart inspection result returned by [`status`].
#[derive(Debug, Clone)]
pub struct AutostartStatus {
    pub enabled: bool,
    pub summary: String,
    pub json: Value,
}

/// Resolve the default sibling `dwo-launcher` binary path next to the current executable.
pub fn default_launcher_path() -> Result<PathBuf> {
    let exe = crate::current_exe_resolved()?;
    Ok(launcher_path_for(&exe))
}

/// Resolve the sibling launcher path next to a given `dwo` executable.
pub fn launcher_path_for(exe: &Path) -> PathBuf {
    let name = exe
        .file_stem()
        .and_then(|name| name.to_str())
        .map(|name| format!("{name}-launcher"))
        .unwrap_or_else(|| "dwo-launcher".to_owned());
    exe.with_file_name(match exe.extension().and_then(|ext| ext.to_str()) {
        Some(ext) => format!("{name}.{ext}"),
        None => name,
    })
}

/// Fast in-process autostart detection used by `daemon.get` heartbeats.
///
/// Mirrors [`status`] without spawning `systemctl` / `launchctl`.
pub fn is_enabled(_profile_root: &Path) -> bool {
    #[cfg(windows)]
    {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        let registered = hkcu
            .open_subkey_with_flags(RUN_KEY, KEY_READ)
            .ok()
            .and_then(|key| key.get_value::<String, _>(VALUE_NAME).ok())
            .is_some();
        if !registered {
            return false;
        }
        startup_approved(&hkcu).ok().flatten().unwrap_or(true)
    }
    #[cfg(target_os = "macos")]
    {
        launchd::plist_path().is_ok_and(|path| path.exists())
    }
    #[cfg(target_os = "linux")]
    {
        linux_systemd::service_path().is_ok_and(|path| path.exists())
    }
    #[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
    {
        false
    }
}

/// Enable autostart for the current executable (finding its sibling launcher
/// automatically on Windows).
pub fn enable_for_current_exe(
    profile_root: &Path,
    force: bool,
    daemon_running: bool,
) -> Result<()> {
    let exe = crate::current_exe_resolved().context("find dwo executable")?;
    let launcher = launcher_path_for(&exe);
    enable(profile_root, &launcher, force, daemon_running)
}

/// Enable OS autostart for the given profile and launcher executable.
///
/// `daemon_running` indicates whether a manually started daemon currently holds
/// the instance lock (used on Linux/macOS to avoid starting a duplicate service
/// right away).
pub fn enable(
    profile_root: &Path,
    launcher: &Path,
    force: bool,
    daemon_running: bool,
) -> Result<()> {
    #[cfg(windows)]
    {
        let _ = daemon_running;
        enable_windows(profile_root, launcher, force)
    }
    #[cfg(target_os = "linux")]
    {
        linux_systemd::enable(profile_root, launcher, force, daemon_running)
    }
    #[cfg(target_os = "macos")]
    {
        launchd::enable(profile_root, launcher, force, daemon_running)
    }
    #[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
    {
        let _ = (profile_root, launcher, force, daemon_running);
        anyhow::bail!("DwoAgent autostart is only supported on Windows, Linux and macOS")
    }
}

/// Disable OS autostart and remove managed service entries.
pub fn disable() -> Result<()> {
    #[cfg(windows)]
    {
        disable_windows()
    }
    #[cfg(target_os = "linux")]
    {
        linux_systemd::disable()
    }
    #[cfg(target_os = "macos")]
    {
        launchd::disable()
    }
    #[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
    {
        anyhow::bail!("DwoAgent autostart is only supported on Windows, Linux and macOS")
    }
}

/// Inspect full autostart status (including service manager state on Unix and
/// StartupApproved state on Windows).
pub fn status(profile_root: &Path) -> Result<AutostartStatus> {
    #[cfg(windows)]
    {
        status_windows(profile_root)
    }
    #[cfg(target_os = "linux")]
    {
        linux_systemd::status(profile_root)
    }
    #[cfg(target_os = "macos")]
    {
        launchd::status(profile_root)
    }
    #[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
    {
        let _ = profile_root;
        anyhow::bail!("DwoAgent autostart is only supported on Windows, Linux and macOS")
    }
}

#[cfg(target_os = "macos")]
pub use launchd::{remove_desktop_agent, setup_desktop_agent};

/// Service definitions must not depend on the caller's working directory.
#[cfg(any(target_os = "linux", target_os = "macos", test))]
fn absolute_path(path: &Path) -> PathBuf {
    std::path::absolute(path).unwrap_or_else(|_| path.to_path_buf())
}

/// systemd user configuration directory.
///
/// `XDG_CONFIG_HOME` is only honored when it is absolute; a relative value is
/// ignored in favor of `$HOME/.config`, as required by the XDG base directory
/// specification. A relative `HOME` is not usable either.
#[cfg(any(target_os = "linux", test))]
fn systemd_user_dir_from(xdg_config_home: Option<&Path>, home: Option<&Path>) -> Option<PathBuf> {
    xdg_config_home
        .filter(|path| path.is_absolute())
        .map(Path::to_path_buf)
        .or_else(|| {
            home.filter(|path| path.is_absolute())
                .map(|home| home.join(".config"))
        })
        .map(|base| base.join("systemd").join("user"))
}

// The Windows entry runs the launcher, which starts the daemon and exits. Both
// Unix service managers supervise the daemon directly instead: a unit whose
// ExecStart returns immediately would look like a finished service.
#[cfg(windows)]
fn enable_windows(profile_root: &Path, launcher: &Path, force: bool) -> Result<()> {
    if !launcher.is_file() {
        bail!("launcher does not exist: {}", launcher.display());
    }
    let hkcu = RegKey::predef(HKEY_CURRENT_USER);
    let approved = startup_approved(&hkcu)?;
    if force {
        delete_value_if_present(&hkcu, APPROVED_KEY, VALUE_NAME)?;
    }

    let (run, _) = hkcu.create_subkey(RUN_KEY).context("open HKCU Run key")?;
    let command = format!(
        "{} --path {}",
        quote_windows_arg(&launcher.to_string_lossy()),
        quote_windows_arg(&profile_root.to_string_lossy())
    );
    run.set_value(VALUE_NAME, &command)
        .context("write DwoAgent startup entry")?;
    remove_legacy_task();
    if approved == Some(false) && !force {
        eprintln!(
            "DwoAgent startup is registered, but Windows Startup Apps currently has it disabled."
        );
    }
    Ok(())
}

#[cfg(windows)]
fn disable_windows() -> Result<()> {
    let hkcu = RegKey::predef(HKEY_CURRENT_USER);
    delete_value_if_present(&hkcu, RUN_KEY, VALUE_NAME)?;
    delete_value_if_present(&hkcu, APPROVED_KEY, VALUE_NAME)?;
    remove_legacy_task();
    Ok(())
}

#[cfg(windows)]
fn status_windows(profile_root: &Path) -> Result<AutostartStatus> {
    let hkcu = RegKey::predef(HKEY_CURRENT_USER);
    let command = hkcu
        .open_subkey_with_flags(RUN_KEY, KEY_READ)
        .ok()
        .and_then(|key| key.get_value::<String, _>(VALUE_NAME).ok());
    let approved = startup_approved(&hkcu)?.unwrap_or(true);
    let launcher = infer_launcher(command.as_deref());
    let enabled = command.is_some();
    let summary = format!(
        "Autostart: {}; approved: {}",
        if enabled { "enabled" } else { "disabled" },
        approved
    );
    let json = json!({
        "enabled": enabled,
        "approved": approved,
        "command": command,
        "launcher": launcher,
        "profile": profile_root,
    });
    Ok(AutostartStatus {
        enabled: enabled && approved,
        summary,
        json,
    })
}

#[cfg(windows)]
fn startup_approved(hkcu: &RegKey) -> Result<Option<bool>> {
    let key = match hkcu.open_subkey_with_flags(APPROVED_KEY, KEY_READ) {
        Ok(key) => key,
        Err(_) => return Ok(None),
    };
    let bytes = match key.get_raw_value(VALUE_NAME) {
        Ok(value) => value.bytes,
        Err(_) => return Ok(None),
    };
    Ok(match bytes.first().copied() {
        Some(0x03 | 0x07) => Some(false),
        Some(0x02 | 0x06) => Some(true),
        _ => None,
    })
}

#[cfg(windows)]
fn delete_value_if_present(hkcu: &RegKey, path: &str, name: &str) -> Result<()> {
    if let Ok(key) = hkcu.open_subkey_with_flags(path, KEY_WRITE) {
        let _ = key.delete_value(name);
    }
    Ok(())
}

/// Removes the pre-installer logon task. Tasks registered from an elevated
/// context only grant the user read access, so deletion can fail with
/// "Access is denied"; say so instead of swallowing the error.
#[cfg(windows)]
fn remove_legacy_task() {
    const TASK: &str = "dwoagent";
    let exists = crate::background_command("schtasks.exe")
        .args(["/Query", "/TN", TASK])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|status| status.success())
        .unwrap_or(false);
    if !exists {
        return;
    }
    match crate::background_command("schtasks.exe")
        .args(["/Delete", "/TN", TASK, "/F"])
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .output()
    {
        Ok(output) if output.status.success() => {}
        Ok(output) => {
            let detail = String::from_utf8_lossy(&output.stderr);
            let detail = detail.trim();
            eprintln!(
                "warning: could not remove the legacy '{TASK}' scheduled task{}",
                if detail.is_empty() {
                    String::new()
                } else {
                    format!(": {detail}")
                }
            );
            eprintln!("warning: run `schtasks /Delete /TN {TASK} /F` from an elevated prompt");
        }
        Err(error) => {
            eprintln!(
                "warning: could not run schtasks to remove the legacy '{TASK}' task: {error}"
            );
        }
    }
}

#[cfg(windows)]
fn infer_launcher(command: Option<&str>) -> Option<String> {
    let text = command?;
    if let Some(rest) = text.strip_prefix('"') {
        return rest.split('"').next().map(str::to_owned);
    }
    text.split_whitespace().next().map(str::to_owned)
}

#[cfg(windows)]
fn quote_windows_arg(argument: &str) -> String {
    let mut quoted = String::from("\"");
    let mut backslashes = 0usize;
    for character in argument.chars() {
        match character {
            '\\' => backslashes += 1,
            '"' => {
                quoted.push_str(&"\\".repeat(backslashes * 2 + 1));
                quoted.push('"');
                backslashes = 0;
            }
            _ => {
                quoted.push_str(&"\\".repeat(backslashes));
                backslashes = 0;
                quoted.push(character);
            }
        }
    }
    quoted.push_str(&"\\".repeat(backslashes * 2));
    quoted.push('"');
    quoted
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
fn warn_if_daemon_is_running(daemon_running: bool) -> bool {
    if daemon_running {
        eprintln!(
            "note: a dwoagent daemon is already running without the autostart service; \
             stop it with `dwo daemon stop` to hand over."
        );
        true
    } else {
        false
    }
}

/// Quotes one `ExecStart` argument for systemd: spaces keep the argument
/// together, `%` and `$` must be doubled, and `\`/`"` use C-style escapes.
#[cfg(any(target_os = "linux", test))]
fn systemd_quote(argument: &str) -> String {
    let mut quoted = String::with_capacity(argument.len() + 2);
    quoted.push('"');
    for character in argument.chars() {
        match character {
            '\\' => quoted.push_str(r"\\"),
            '"' => quoted.push_str(r#"\""#),
            '%' => quoted.push_str("%%"),
            '$' => quoted.push_str("$$"),
            _ => quoted.push(character),
        }
    }
    quoted.push('"');
    quoted
}

/// User-scoped systemd unit. `Type=simple` supervises the foreground
/// `dwo serve`; the daemon itself performs the orderly shutdown on SIGTERM.
#[cfg(any(target_os = "linux", test))]
fn systemd_unit_contents(daemon: &Path, profile_root: &Path) -> String {
    let profile_root = absolute_path(profile_root);
    format!(
        "# Managed by `dwo daemon autostart`; local edits are overwritten.\n\
         [Unit]\n\
         Description=DwoAgent daemon\n\
         \n\
         [Service]\n\
         Type=simple\n\
         ExecStart={daemon} serve --path {profile}\n\
         Restart=on-failure\n\
         RestartSec=5\n\
         # SIGTERM goes to the daemon first; it stops terminals and turns itself.\n\
         KillMode=mixed\n\
         TimeoutStopSec=30\n\
         \n\
         [Install]\n\
         WantedBy=default.target\n",
        daemon = systemd_quote(&daemon.to_string_lossy()),
        profile = systemd_quote(&profile_root.to_string_lossy()),
    )
}

/// launchd user agent. It must supervise `dwo serve` (not the launcher) so
/// launchd can restart it, and it must not outlive a clean `dwo daemon stop`.
#[cfg(any(target_os = "macos", test))]
fn launchd_plist_contents(
    daemon: &Path,
    profile_root: &Path,
    log: &Path,
    working_directory: &Path,
) -> String {
    let profile_root = absolute_path(profile_root);
    let log = absolute_path(log);
    let working_directory = absolute_path(working_directory);
    let daemon = xml_escape(&daemon.to_string_lossy());
    let profile = xml_escape(&profile_root.to_string_lossy());
    let log = xml_escape(&log.to_string_lossy());
    let working_directory = xml_escape(&working_directory.to_string_lossy());
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>{label}</string>
	<key>ProgramArguments</key>
	<array>
		<string>{daemon}</string>
		<string>serve</string>
		<string>--path</string>
		<string>{profile}</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>ProcessType</key>
	<string>Background</string>
	<key>ThrottleInterval</key>
	<integer>10</integer>
	<key>WorkingDirectory</key>
	<string>{working_directory}</string>
	<key>StandardOutPath</key>
	<string>{log}</string>
	<key>StandardErrorPath</key>
	<string>{log}</string>
</dict>
</plist>
"#,
        label = LAUNCHD_LABEL,
    )
}

#[cfg(any(target_os = "macos", test))]
fn xml_escape(text: &str) -> String {
    let mut escaped = String::with_capacity(text.len());
    for character in text.chars() {
        match character {
            '&' => escaped.push_str("&amp;"),
            '<' => escaped.push_str("&lt;"),
            '>' => escaped.push_str("&gt;"),
            '"' => escaped.push_str("&quot;"),
            '\'' => escaped.push_str("&apos;"),
            _ => escaped.push(character),
        }
    }
    escaped
}

#[cfg(target_os = "linux")]
mod linux_systemd {
    use std::path::{Path, PathBuf};
    use std::process::{Command, Stdio};

    use anyhow::{Context, Result, bail};
    use serde_json::json;

    use super::{AutostartStatus, SYSTEMD_SERVICE as SERVICE};

    fn systemd_user_dir() -> Result<PathBuf> {
        let xdg_config_home = std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from);
        let home = std::env::var_os("HOME").map(PathBuf::from);
        super::systemd_user_dir_from(xdg_config_home.as_deref(), home.as_deref()).context(
            "cannot determine XDG config directory (HOME and XDG_CONFIG_HOME must be absolute)",
        )
    }

    pub(super) fn service_path() -> Result<PathBuf> {
        Ok(systemd_user_dir()?.join(SERVICE))
    }

    /// Run `systemctl --user` and return success plus the interesting output.
    fn systemctl(args: &[&str]) -> Result<(bool, String)> {
        let output = Command::new("systemctl")
            .arg("--user")
            .args(args)
            .stdin(Stdio::null())
            .output()
            .context("run systemctl --user (is systemd the init system?)")?;
        let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        let detail = if output.status.success() || stderr.is_empty() {
            stdout
        } else {
            stderr
        };
        Ok((output.status.success(), detail))
    }

    pub(super) fn enable(
        profile_root: &Path,
        _launcher: &Path,
        force: bool,
        daemon_running: bool,
    ) -> Result<()> {
        let profile_root = super::absolute_path(profile_root);
        let daemon = crate::current_exe_resolved().context("resolve the dwo executable")?;
        if !daemon.is_file() {
            bail!("dwo executable does not exist: {}", daemon.display());
        }
        let directory = systemd_user_dir()?;
        std::fs::create_dir_all(&directory)
            .with_context(|| format!("create {}", directory.display()))?;
        let path = service_path()?;
        let contents = super::systemd_unit_contents(&daemon, &profile_root);
        let previous = std::fs::read_to_string(&path).unwrap_or_default();
        if force || previous != contents {
            std::fs::write(&path, &contents)
                .with_context(|| format!("write {}", path.display()))?;
        }

        let (reloaded, detail) = systemctl(&["daemon-reload"])?;
        if !reloaded {
            eprintln!(
                "warning: systemctl --user daemon-reload failed{}",
                detail_suffix(&detail)
            );
        }
        // A daemon started by hand still owns the instance lock. Enabling the
        // unit is safe, but starting it now would only fail and retry. An
        // already active unit is not a "manual" daemon.
        let (_, active_state) =
            systemctl(&["is-active", SERVICE]).unwrap_or((false, String::new()));
        let running = if active_state == "active" {
            false
        } else {
            super::warn_if_daemon_is_running(daemon_running)
        };
        let (enabled, detail) = if running {
            systemctl(&["enable", SERVICE])?
        } else {
            systemctl(&["enable", "--now", SERVICE])?
        };
        if !enabled {
            let action = if running {
                SERVICE.to_string()
            } else {
                format!("--now {SERVICE}")
            };
            bail!(
                "systemctl --user enable {action} failed{}",
                detail_suffix(&detail)
            );
        }
        if running {
            eprintln!(
                "note: the unit stays inactive; start it with `systemctl --user start {SERVICE}` after the running daemon exits."
            );
        }
        // Keep the daemon running without an active login session. Best effort:
        // on some systems this needs polkit authorization.
        let lingered = Command::new("loginctl")
            .arg("enable-linger")
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map(|status| status.success())
            .unwrap_or(false);
        if !lingered {
            eprintln!(
                "note: could not enable lingering; the daemon will only run while you are logged in."
            );
            eprintln!("note: run `loginctl enable-linger $USER` to keep it running after logout.");
        }
        Ok(())
    }

    pub(super) fn disable() -> Result<()> {
        // Ignore failures from an already-disabled unit; still remove the file.
        let _ = systemctl(&["disable", "--now", SERVICE]);
        let path = service_path()?;
        if path.exists() {
            std::fs::remove_file(&path).with_context(|| format!("remove {}", path.display()))?;
        }
        let _ = systemctl(&["daemon-reload"]);
        Ok(())
    }

    pub(super) fn status(profile_root: &Path) -> Result<AutostartStatus> {
        let path = service_path()?;
        let installed = path.exists();
        let (_, enabled_state) =
            systemctl(&["is-enabled", SERVICE]).unwrap_or((false, String::new()));
        let (_, active_state) =
            systemctl(&["is-active", SERVICE]).unwrap_or((false, String::new()));
        let enabled = enabled_state.starts_with("enabled");
        let active = active_state == "active";
        let summary = format!(
            "Autostart: {}; service: {}",
            if enabled { "enabled" } else { "disabled" },
            if active { "active" } else { "inactive" },
        );
        let json = json!({
            "enabled": enabled,
            "active": active,
            "installed": installed,
            "enabledState": enabled_state,
            "activeState": active_state,
            "unit": path,
            "profile": profile_root,
        });
        Ok(AutostartStatus {
            enabled,
            summary,
            json,
        })
    }

    fn detail_suffix(detail: &str) -> String {
        if detail.is_empty() {
            String::new()
        } else {
            format!(": {detail}")
        }
    }
}

#[cfg(target_os = "macos")]
mod launchd {
    use std::path::{Path, PathBuf};
    use std::process::{Command, Stdio};

    use anyhow::{Context, Result, bail};
    use serde_json::json;

    use super::{AutostartStatus, LAUNCHD_LABEL as LABEL};

    fn agents_dir() -> Result<PathBuf> {
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .filter(|path| path.is_absolute())
            .context("cannot determine the home directory (no absolute HOME)")?;
        Ok(home.join("Library").join("LaunchAgents"))
    }

    pub(super) fn plist_path() -> Result<PathBuf> {
        Ok(agents_dir()?.join(format!("{LABEL}.plist")))
    }

    fn domain() -> String {
        // SAFETY: getuid has no preconditions and cannot fail.
        format!("gui/{}", unsafe { libc::getuid() })
    }

    fn launchctl(args: &[&str]) -> Result<(bool, String)> {
        let output = Command::new("/bin/launchctl")
            .args(args)
            .stdin(Stdio::null())
            .output()
            .context("run launchctl (is this a macOS user session?)")?;
        let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        let detail = match (stdout.is_empty(), stderr.is_empty()) {
            (false, true) => stdout,
            (true, false) => stderr,
            (false, false) => format!("{stdout}\n{stderr}"),
            (true, true) => String::new(),
        };
        Ok((output.status.success(), detail))
    }

    pub fn setup_desktop_agent(profile: &Path, exe: &Path, first: bool) -> Result<()> {
        let path = plist_path()?;
        let target = format!("{}/{LABEL}", domain());
        let (loaded, _) = launchctl(&["print", &target])?;
        let (known, disabled) = launchctl(&["print-disabled", &domain()])?;
        if !known {
            eprintln!(
                "Could not read login item settings; keeping autostart unchanged: {disabled}"
            );
            return Ok(());
        }
        if super::label_is_disabled(&disabled) {
            return Ok(());
        }
        if path.exists() {
            let existing = std::fs::read_to_string(&path)?;
            // Do not take over a CLI-managed job associated with another profile.
            if !super::agent_matches(&existing, exe, profile) {
                eprintln!(
                    "Existing DwoAgent login item was kept. Run `dwo daemon autostart enable` to change its path."
                );
                return Ok(());
            }
            if loaded {
                let (started, detail) = launchctl(&["kickstart", &target])?;
                if !started {
                    eprintln!(
                        "Could not start the login item; the app can still start its backend: {detail}"
                    );
                }
            }
            // A present but unloaded job might be pending approval or disabled
            // in System Settings. Avoid bootstrapping it on every app update.
            return Ok(());
        }
        if first && !loaded {
            let log = crate::daemon_startup_log(profile);
            let home = agents_dir()?
                .parent()
                .and_then(Path::parent)
                .map(Path::to_path_buf);
            let contents = super::launchd_plist_contents(
                exe,
                profile,
                &log,
                home.as_deref().unwrap_or(profile),
            );
            std::fs::create_dir_all(agents_dir()?)?;
            crate::atomic_file::write_sync(&path, contents.as_bytes())?;
            let path = path.to_str().context("LaunchAgents path is not UTF-8")?;
            let (started, detail) = launchctl(&["bootstrap", &domain(), path])?;
            if !started {
                eprintln!(
                    "Login item registered for this user but not loaded: {detail}. Check System Settings > Login Items."
                );
            }
        }
        Ok(())
    }

    pub fn remove_desktop_agent(exe: &Path, profile: &Path) -> Result<()> {
        let path = plist_path()?;
        if path.try_exists()?
            && super::agent_matches(&std::fs::read_to_string(&path)?, exe, profile)
        {
            disable()?;
        }
        Ok(())
    }

    pub(super) fn enable(
        profile_root: &Path,
        _launcher: &Path,
        force: bool,
        daemon_running: bool,
    ) -> Result<()> {
        let profile_root = super::absolute_path(profile_root);
        let daemon = crate::current_exe_resolved().context("resolve the dwo executable")?;
        let log = crate::daemon_startup_log(&profile_root);
        if let Some(directory) = log.parent() {
            std::fs::create_dir_all(directory)
                .with_context(|| format!("create {}", directory.display()))?;
        }
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .filter(|path| path.is_absolute());
        let contents = super::launchd_plist_contents(
            &daemon,
            &profile_root,
            &log,
            home.as_deref().unwrap_or(&profile_root),
        );
        let directory = agents_dir()?;
        std::fs::create_dir_all(&directory)
            .with_context(|| format!("create {}", directory.display()))?;
        let path = plist_path()?;
        let previous = std::fs::read_to_string(&path).unwrap_or_default();
        let changed = force || previous != contents;
        if changed {
            std::fs::write(&path, &contents)
                .with_context(|| format!("write {}", path.display()))?;
        }

        let target = format!("{}/{LABEL}", domain());
        let loaded = launchctl(&["print", &target])
            .map(|(loaded, _)| loaded)
            .unwrap_or(false);
        // Already loaded with the same definition: leave the running daemon
        // alone instead of restarting it for nothing.
        if loaded && !changed {
            let _ = launchctl(&["enable", &target]);
            return Ok(());
        }
        // Never bootstrap while an unrelated daemon owns the instance lock: the
        // agent would immediately fail and launchd would retry it on a throttle.
        if !loaded && super::warn_if_daemon_is_running(daemon_running) {
            eprintln!(
                "note: the LaunchAgent was installed but not loaded; another daemon still runs."
            );
            eprintln!("note: after it exits, load the agent with:");
            eprintln!("      launchctl bootstrap {} {}", domain(), path.display());
            return Ok(());
        }
        // Replacing a loaded job requires unloading it first; ignore "not loaded".
        let _ = launchctl(&["bootout", &target]);
        // A label disabled with `launchctl disable` refuses to bootstrap again.
        let _ = launchctl(&["enable", &target]);
        let (loaded, detail) = launchctl(&["bootstrap", &domain(), &path.to_string_lossy()])?;
        if !loaded {
            // macOS versions before 10.10 only know `load -w`.
            let (legacy_loaded, legacy_detail) =
                launchctl(&["load", "-w", &path.to_string_lossy()])?;
            if !legacy_loaded {
                bail!(
                    "launchctl bootstrap {} {} failed: {detail}; launchctl load -w failed: {legacy_detail}",
                    domain(),
                    path.display()
                );
            }
        }
        Ok(())
    }

    pub(super) fn disable() -> Result<()> {
        let target = format!("{}/{LABEL}", domain());
        let (removed, detail) = launchctl(&["bootout", &target])?;
        if !removed && launchctl(&["print", &target])?.0 {
            bail!("could not unload {target}: {detail}");
        }
        let path = plist_path()?;
        if path.exists() {
            std::fs::remove_file(&path).with_context(|| format!("remove {}", path.display()))?;
        }
        Ok(())
    }

    pub(super) fn status(profile_root: &Path) -> Result<AutostartStatus> {
        let path = plist_path()?;
        let installed = path.exists();
        let (loaded, detail) = launchctl(&["print", &format!("{}/{LABEL}", domain())])
            .unwrap_or((false, String::new()));
        let active = loaded
            && detail
                .lines()
                .any(|line| line.trim().starts_with("state = running"));
        let pid = detail.lines().find_map(|line| {
            line.trim()
                .strip_prefix("pid = ")
                .and_then(|pid| pid.trim().parse::<u32>().ok())
        });
        let summary = format!(
            "Autostart: {}; service: {}",
            if installed { "enabled" } else { "disabled" },
            if active {
                pid.map_or_else(|| "active".to_string(), |pid| format!("active (pid {pid})"))
            } else if loaded {
                "loaded, not running".to_string()
            } else {
                "not loaded".to_string()
            },
        );
        let json = json!({
            "enabled": installed,
            "installed": installed,
            "loaded": loaded,
            "active": active,
            "pid": pid,
            "unit": path,
            "profile": profile_root,
        });
        Ok(AutostartStatus {
            enabled: installed,
            summary,
            json,
        })
    }
}

#[cfg(target_os = "macos")]
fn agent_matches(contents: &str, exe: &Path, profile: &Path) -> bool {
    [exe, profile].into_iter().all(|path| {
        let value = xml_escape(&path.to_string_lossy());
        contents.contains(&format!("<string>{value}</string>"))
    })
}

#[cfg(target_os = "macos")]
fn label_is_disabled(launchctl_output: &str) -> bool {
    launchctl_output
        .lines()
        .filter_map(|line| line.split_once("=>"))
        .any(|(label, value)| {
            label.trim().trim_matches('"') == LAUNCHD_LABEL
                && matches!(value.trim(), "disabled" | "true")
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(windows)]
    #[test]
    fn quotes_paths_with_spaces_and_trailing_separators() {
        assert_eq!(
            quote_windows_arg(r"C:\Program Files\DwoAgent\"),
            r#""C:\Program Files\DwoAgent\\""#
        );
        assert_eq!(quote_windows_arg("plain"), "\"plain\"");
    }

    #[test]
    fn systemd_unit_supervises_the_foreground_daemon() {
        let unit = systemd_unit_contents(
            &std::env::temp_dir().join("dwo"),
            &std::env::temp_dir().join("profile with space"),
        );
        assert!(unit.contains("Type=simple"), "{unit}");
        assert!(unit.contains(" serve --path \""), "{unit}");
        assert!(unit.contains("profile with space"), "{unit}");
        assert!(unit.contains("Restart=on-failure"), "{unit}");
        assert!(unit.contains("KillMode=mixed"), "{unit}");
        assert!(unit.contains("WantedBy=default.target"), "{unit}");
    }

    #[test]
    fn systemd_unit_escapes_specifiers_and_quotes() {
        let unit = systemd_unit_contents(
            &std::env::temp_dir().join("100%").join("dwo"),
            &std::env::temp_dir().join("$USER").join("\"p\""),
        );
        assert!(unit.contains("100%%"), "{unit}");
        assert!(unit.contains("$$USER"), "{unit}");
        assert!(unit.contains("\\\"p\\\""), "{unit}");
    }

    #[test]
    fn launchd_agent_plist_supervises_the_foreground_daemon() {
        let base = std::env::temp_dir().join("a & b");
        let profile = base.join("profile");
        let plist = launchd_plist_contents(
            &base.join("dwo"),
            &profile,
            &profile.join("logs").join("daemon.log"),
            &base,
        );
        assert!(
            plist.contains("<string>com.dwoagent.daemon</string>"),
            "{plist}"
        );
        assert!(plist.contains("<string>serve</string>"), "{plist}");
        assert!(plist.contains("<string>--path</string>"), "{plist}");
        assert!(plist.contains("a &amp; b"), "{plist}");
        assert!(plist.contains("<key>SuccessfulExit</key>"), "{plist}");
        assert!(plist.contains("<key>StandardErrorPath</key>"), "{plist}");
        assert!(plist.contains("<key>ThrottleInterval</key>"), "{plist}");
        assert!(plist.contains("</plist>"), "{plist}");
    }

    #[test]
    fn relative_paths_are_made_absolute() {
        assert!(absolute_path(Path::new("relative/profile")).is_absolute());
    }

    #[cfg(unix)]
    #[test]
    fn relative_profile_paths_are_absolute_in_service_files() {
        let relative = Path::new("relative/profile");
        let absolute = absolute_path(relative);
        let unit = systemd_unit_contents(Path::new("/opt/dwo"), relative);
        assert!(
            unit.contains(&absolute.to_string_lossy().to_string()),
            "{unit}"
        );
        let plist = launchd_plist_contents(
            Path::new("/opt/dwo"),
            relative,
            &absolute.join("logs").join("daemon.log"),
            Path::new("/home/u"),
        );
        assert!(
            plist.contains(&absolute.to_string_lossy().to_string()),
            "{plist}"
        );
    }

    #[test]
    fn relative_xdg_config_home_falls_back_to_home() {
        let temp = std::env::temp_dir();
        let home = temp.join("dwo-home");
        let xdg = temp.join("dwo-xdg");
        assert_eq!(
            systemd_user_dir_from(Some(Path::new("relative/config")), Some(&home)),
            Some(home.join(".config").join("systemd").join("user"))
        );
        assert_eq!(
            systemd_user_dir_from(Some(&xdg), Some(&home)),
            Some(xdg.join("systemd").join("user"))
        );
        assert_eq!(
            systemd_user_dir_from(Some(Path::new("relative/config")), None),
            None
        );
        assert_eq!(
            systemd_user_dir_from(None, Some(Path::new("relative/home"))),
            None
        );
    }
}
