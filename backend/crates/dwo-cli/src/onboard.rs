use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use serde_json::{Map, Value, json};

use crate::output;

fn prefs_path(profile_root: &Path) -> PathBuf {
    profile_root.join(dwo_paths::CLIENT_PREFS_FILE)
}

fn legacy_config_onboarding_path(profile_root: &Path) -> PathBuf {
    profile_root.join(dwo_paths::LEGACY_ONBOARDING_FILE)
}

fn legacy_root_onboarding_path(profile_root: &Path) -> PathBuf {
    profile_root.join("onboarding.json")
}

fn read_state(profile_root: &Path) -> Result<Value> {
    let prefs = prefs_path(profile_root);
    if prefs.is_file() {
        let bytes = std::fs::read(&prefs).with_context(|| format!("read {}", prefs.display()))?;
        let parsed: Value =
            serde_json::from_slice(&bytes).with_context(|| format!("parse {}", prefs.display()))?;
        if let Some(onboarding) = parsed.get("onboarding").and_then(Value::as_object) {
            return Ok(json!({
                "done": onboarding.get("done").and_then(Value::as_bool).unwrap_or(true),
                "skipped": onboarding.get("skipped").and_then(Value::as_bool).unwrap_or(false),
            }));
        }
    }
    for legacy in [
        legacy_config_onboarding_path(profile_root),
        legacy_root_onboarding_path(profile_root),
    ] {
        if legacy.is_file() {
            let bytes =
                std::fs::read(&legacy).with_context(|| format!("read {}", legacy.display()))?;
            let state: Value = serde_json::from_slice(&bytes)
                .with_context(|| format!("parse {}", legacy.display()))?;
            return Ok(json!({
                "done": state.get("done").and_then(Value::as_bool).unwrap_or(true),
                "skipped": state.get("skipped").and_then(Value::as_bool).unwrap_or(false),
            }));
        }
    }
    // Profiles created before onboarding was introduced belong to existing users.
    Ok(json!({"done": true, "skipped": false}))
}

pub(super) fn status(profile_root: &Path, as_json: bool) -> Result<()> {
    let state = read_state(profile_root)?;
    if as_json {
        output::line(format_args!("{}", state))?;
    } else if state["done"] == true {
        output::line(format_args!("Onboarding complete"))?;
    } else {
        output::line(format_args!("Onboarding required"))?;
    }
    Ok(())
}

pub(super) fn finish(profile_root: &Path, skipped: bool, as_json: bool) -> Result<()> {
    let path = prefs_path(profile_root);
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)
            .with_context(|| format!("create config directory {}", parent.display()))?;
    }
    let mut prefs_obj = match std::fs::read(&path) {
        Ok(bytes) => serde_json::from_slice::<Value>(&bytes)
            .ok()
            .and_then(|value| value.as_object().cloned())
            .unwrap_or_default(),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Map::new(),
        Err(error) => return Err(error).with_context(|| format!("read {}", path.display())),
    };
    let state = json!({"done": true, "skipped": skipped});
    prefs_obj.insert("onboarding".to_string(), state.clone());
    let bytes = serde_json::to_vec_pretty(&Value::Object(prefs_obj))?;
    std::fs::write(&path, bytes).with_context(|| format!("write {}", path.display()))?;
    for legacy in [
        legacy_config_onboarding_path(profile_root),
        legacy_root_onboarding_path(profile_root),
    ] {
        if legacy.is_file() {
            let _ = std::fs::remove_file(&legacy);
        }
    }
    if as_json {
        output::line(format_args!("{}", state))?;
    } else {
        output::line(format_args!(
            "Onboarding {}",
            if skipped { "skipped" } else { "complete" }
        ))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_marker_means_existing_profile_is_already_onboarded() {
        let directory = tempfile::tempdir().unwrap();
        let state = read_state(directory.path()).unwrap();
        assert_eq!(state["done"], true);
        assert_eq!(state["skipped"], false);
    }

    #[test]
    fn finishing_and_skipping_persist_in_client_prefs() {
        let directory = tempfile::tempdir().unwrap();
        finish(directory.path(), false, true).unwrap();
        let complete = read_state(directory.path()).unwrap();
        assert_eq!(complete["done"], true);
        assert_eq!(complete["skipped"], false);

        finish(directory.path(), true, true).unwrap();
        let skipped = read_state(directory.path()).unwrap();
        assert_eq!(skipped["done"], true);
        assert_eq!(skipped["skipped"], true);
        assert!(directory.path().join("config/client-prefs.json").is_file());
    }

    #[test]
    fn reads_legacy_onboarding_marker_and_cleans_it_on_finish() {
        let directory = tempfile::tempdir().unwrap();
        let legacy = directory.path().join("onboarding.json");
        std::fs::write(&legacy, "{\"done\":false,\"skipped\":false}\n").unwrap();

        let state = read_state(directory.path()).unwrap();
        assert_eq!(state["done"], false);
        assert_eq!(state["skipped"], false);

        finish(directory.path(), false, true).unwrap();
        assert!(directory.path().join("config/client-prefs.json").is_file());
        assert!(!legacy.exists());
    }
}
