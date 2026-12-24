//! Host power-policy control (Windows `powercfg` sleep/display timeout backup &
//! override).

use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub fn power_state_path(profile: &Path) -> PathBuf {
    profile.join("runtime").join("power-policy.json")
}

pub fn status(profile: &Path) -> Result<Value> {
    let enabled = std::fs::read_to_string(power_state_path(profile))
        .ok()
        .and_then(|raw| serde_json::from_str::<PowerPolicyState>(&raw).ok())
        .map(|state| state.enabled)
        .unwrap_or(false);
    Ok(json!({
        "enabled": enabled,
        "supported": cfg!(target_os = "windows"),
        "platform": std::env::consts::OS,
    }))
}

pub fn set(profile: &Path, enabled: bool) -> Result<Value> {
    if !cfg!(target_os = "windows") {
        bail!("当前平台暂不支持电源计划控制");
    }
    // Windows' active power plan is shared. Keep concurrent RPCs from
    // interleaving their backup, powercfg calls, and guarded state writes.
    static UPDATE: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _guard = UPDATE.lock().unwrap_or_else(|error| error.into_inner());
    update_power_policy(profile, enabled, change_power_setting)
}

fn update_power_policy(
    profile: &Path,
    enabled: bool,
    mut change: impl FnMut([String; 3]) -> Result<()>,
) -> Result<Value> {
    let path = power_state_path(profile);
    let previous = if enabled {
        let existing = std::fs::read_to_string(&path)
            .ok()
            .and_then(|raw| serde_json::from_str::<PowerPolicyState>(&raw).ok());
        existing
            .and_then(|state| state.backup)
            .or_else(|| query_power_policy().ok())
    } else {
        None
    };
    let commands = if enabled {
        vec![
            [
                "/change".to_owned(),
                "monitor-timeout-ac".to_owned(),
                "0".to_owned(),
            ],
            [
                "/change".to_owned(),
                "standby-timeout-ac".to_owned(),
                "0".to_owned(),
            ],
            [
                "/change".to_owned(),
                "hibernate-timeout-ac".to_owned(),
                "0".to_owned(),
            ],
            [
                "/change".to_owned(),
                "monitor-timeout-dc".to_owned(),
                "0".to_owned(),
            ],
            [
                "/change".to_owned(),
                "standby-timeout-dc".to_owned(),
                "0".to_owned(),
            ],
            [
                "/change".to_owned(),
                "hibernate-timeout-dc".to_owned(),
                "0".to_owned(),
            ],
        ]
    } else {
        // 没有备份说明这些超时本来就不是我们改的：保持原样，别拿一串 0
        // （= 永不关闭）去覆盖用户自己的电源计划。
        match std::fs::read_to_string(&path)
            .ok()
            .and_then(|raw| serde_json::from_str::<PowerPolicyState>(&raw).ok())
            .and_then(|state| state.backup)
        {
            None => Vec::new(),
            Some(backup) => vec![
                [
                    "/change".to_owned(),
                    "monitor-timeout-ac".to_owned(),
                    minutes(backup.monitor_ac),
                ],
                [
                    "/change".to_owned(),
                    "standby-timeout-ac".to_owned(),
                    minutes(backup.standby_ac),
                ],
                [
                    "/change".to_owned(),
                    "hibernate-timeout-ac".to_owned(),
                    minutes(backup.hibernate_ac),
                ],
                [
                    "/change".to_owned(),
                    "monitor-timeout-dc".to_owned(),
                    minutes(backup.monitor_dc),
                ],
                [
                    "/change".to_owned(),
                    "standby-timeout-dc".to_owned(),
                    minutes(backup.standby_dc),
                ],
                [
                    "/change".to_owned(),
                    "hibernate-timeout-dc".to_owned(),
                    minutes(backup.hibernate_dc),
                ],
            ],
        }
    };
    for args in commands {
        change(args)?;
    }
    let state = serde_json::to_vec(&PowerPolicyState {
        enabled,
        backup: previous,
    })?;
    // After a restart the daemon holds a deny-write guard on this file.
    // Use the regular atomic writer to release and re-arm it for the replace.
    crate::atomic_file::write_sync(&path, &state)
        .context("无法保存电源计划开关状态；Windows 电源超时可能已更改")?;
    Ok(json!({
        "enabled": enabled,
        "supported": true,
        "platform": std::env::consts::OS,
    }))
}

fn change_power_setting(args: [String; 3]) -> Result<()> {
    let output = crate::background_command("powercfg")
        .args(&args)
        .output()
        .with_context(|| format!("run powercfg {}", args[1]))?;
    if !output.status.success() {
        let detail = String::from_utf8_lossy(&output.stderr);
        let detail = detail.trim();
        if detail.is_empty() {
            bail!("powercfg {} failed ({})", args[1], output.status);
        }
        bail!("powercfg {} failed: {detail}", args[1]);
    }
    Ok(())
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
struct PowerPolicyBackup {
    monitor_ac: u32,
    monitor_dc: u32,
    standby_ac: u32,
    standby_dc: u32,
    hibernate_ac: u32,
    hibernate_dc: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
struct PowerPolicyState {
    enabled: bool,
    backup: Option<PowerPolicyBackup>,
}

fn minutes(seconds: u32) -> String {
    seconds.div_ceil(60).to_string()
}

fn query_power_policy() -> Result<PowerPolicyBackup> {
    let (monitor_ac, monitor_dc) = query_power_setting("SUB_VIDEO", "VIDEOIDLE")?;
    let (standby_ac, standby_dc) = query_power_setting("SUB_SLEEP", "STANDBYIDLE")?;
    let (hibernate_ac, hibernate_dc) = query_power_setting("SUB_SLEEP", "HIBERNATEIDLE")?;
    Ok(PowerPolicyBackup {
        monitor_ac,
        monitor_dc,
        standby_ac,
        standby_dc,
        hibernate_ac,
        hibernate_dc,
    })
}

fn query_power_setting(subgroup: &str, setting: &str) -> Result<(u32, u32)> {
    let output = crate::background_command("powercfg")
        .args(["/query", "SCHEME_CURRENT", subgroup, setting])
        .output()
        .context("query powercfg setting")?;
    if !output.status.success() {
        bail!("powercfg query failed");
    }
    let text = String::from_utf8_lossy(&output.stdout);
    let mut ac = None;
    let mut dc = None;
    for line in text.lines() {
        let lower = line.to_ascii_lowercase();
        let value = line
            .split_once("0x")
            .and_then(|(_, raw)| u32::from_str_radix(raw.trim(), 16).ok());
        if lower.contains("current ac power setting index") {
            ac = value;
        } else if lower.contains("current dc power setting index") {
            dc = value;
        }
    }
    Ok((
        ac.context("powercfg AC value missing")?,
        dc.context("powercfg DC value missing")?,
    ))
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;

    #[test]
    fn settings_child_has_no_console_and_preserves_output() {
        const PROBE: &str = "DWO_TEST_SETTINGS_CONSOLE_CHILD";
        if std::env::var_os(PROBE).is_some() {
            #[link(name = "kernel32")]
            unsafe extern "system" {
                fn GetConsoleWindow() -> *mut std::ffi::c_void;
            }
            // SAFETY: GetConsoleWindow takes no arguments and returns a borrowed HWND.
            assert!(unsafe { GetConsoleWindow() }.is_null());
            println!("probe stdout");
            eprintln!("probe stderr");
            std::process::exit(23);
        }
        let output = crate::background_command(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "power_policy::tests::settings_child_has_no_console_and_preserves_output",
                "--nocapture",
            ])
            .env(PROBE, "1")
            .output()
            .unwrap();
        assert_eq!(output.status.code(), Some(23), "{output:?}");
        assert!(String::from_utf8_lossy(&output.stdout).contains("probe stdout"));
        assert!(String::from_utf8_lossy(&output.stderr).contains("probe stderr"));
    }

    /// `powercfg` 只认分钟；秒往回折时向上取整，别把 90 秒还原成 1 分钟。
    #[test]
    fn power_policy_restores_seconds_as_whole_minutes() {
        assert_eq!(minutes(0), "0");
        assert_eq!(minutes(60), "1");
        assert_eq!(minutes(61), "2");
        assert_eq!(minutes(1800), "30");
        assert_eq!(minutes(604_800), "10080");
    }

    #[test]
    fn disabling_power_policy_replaces_and_reprotects_the_state_file() {
        let root = tempfile::tempdir().unwrap();
        let profile = std::fs::canonicalize(root.path()).unwrap();
        let path = power_state_path(&profile);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(
            &path,
            br#"{"enabled":true,"backup":{"monitor_ac":0,"monitor_dc":1800,"standby_ac":0,"standby_dc":1800,"hibernate_ac":0,"hibernate_dc":604800}}"#,
        )
        .unwrap();
        let _protection = crate::file_guard::Protection::install(&profile, &["runtime"], &[]);
        assert!(crate::file_guard::is_protected(&path));
        assert_eq!(
            std::fs::OpenOptions::new()
                .write(true)
                .open(&path)
                .unwrap_err()
                .raw_os_error(),
            Some(32), // ERROR_SHARING_VIOLATION
        );

        // Exercise the toggle against the real file guard, without changing
        // the Windows power plan on the machine running the test.
        let mut commands = Vec::new();
        let result = update_power_policy(&profile, false, |args| {
            commands.push(args);
            Ok(())
        })
        .unwrap();
        assert_eq!(commands.len(), 6);
        assert_eq!(commands[3], ["/change", "monitor-timeout-dc", "30"]);
        assert_eq!(commands[4], ["/change", "standby-timeout-dc", "30"]);
        assert_eq!(commands[5], ["/change", "hibernate-timeout-dc", "10080"]);
        assert_eq!(result["enabled"], false);
        assert_eq!(status(&profile).unwrap()["enabled"], false);
        assert!(crate::file_guard::is_protected(&path));
    }
}
