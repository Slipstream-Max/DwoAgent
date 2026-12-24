use std::ffi::OsStr;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;

use anyhow::{Context, Result};
use dwo_hooks::{EMPTY_HOOKS_TEMPLATE, HookEngine, HooksState, sha256_prefixed};
use serde::Deserialize;
use serde_json::{Value, json};

use super::Host;

fn default_true() -> bool {
    true
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct HookListParam {
    session_id: Option<String>,
    cwd: Option<PathBuf>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct HookSetParam {
    id: String,
    enabled: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct HookTrustParam {
    path: String,
    #[serde(default = "default_true")]
    trusted: bool,
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct HookOpenParam {
    #[serde(default)]
    path: Option<String>,
}

impl Host {
    pub(crate) async fn dispatch_hook(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        let action = method.strip_prefix("hook.").unwrap_or_default();
        match action {
            "list" => {
                let params: HookListParam = if params.is_null() {
                    HookListParam::default()
                } else {
                    serde_json::from_value(params)?
                };
                self.hook_list(params).await
            }
            "set" => {
                let params: HookSetParam = serde_json::from_value(params)?;
                self.hook_set(params).await
            }
            "trust" => {
                let params: HookTrustParam = serde_json::from_value(params)?;
                self.hook_trust(params).await
            }
            "open" => {
                let params: HookOpenParam = if params.is_null() {
                    HookOpenParam::default()
                } else {
                    serde_json::from_value(params)?
                };
                self.hook_open(params).await
            }
            _ => anyhow::bail!("unknown hook action: {action}"),
        }
    }

    async fn hook_list(&self, params: HookListParam) -> Result<Value> {
        let effective_cwd = if let Some(id_raw) = params.session_id.as_deref() {
            let id = dwo_agent_service::SessionId::parse(id_raw.to_string())
                .map_err(anyhow::Error::msg)?;
            Some(self.service.status(&id).await?.record.info.cwd)
        } else {
            params.cwd
        };
        let profile_root = self.profile_root.clone();
        let inventory = tokio::task::spawn_blocking(move || {
            HookEngine::new(profile_root).inventory(effective_cwd.as_deref())
        })
        .await
        .context("join hook.list task")?;

        let sources: Vec<Value> = inventory
            .sources
            .into_iter()
            .map(|src| {
                json!({
                    "scope": src.scope,
                    "path": clean_display_path(&src.path),
                    "exists": src.exists,
                    "contentHash": src.content_hash,
                    "trustStatus": src.trust_status,
                    "parseError": src.parse_error,
                    "warnings": src.warnings,
                })
            })
            .collect();
        let hooks: Vec<Value> = inventory
            .hooks
            .into_iter()
            .map(|item| {
                json!({
                    "id": item.id,
                    "event": item.event,
                    "scope": item.scope,
                    "sourcePath": clean_display_path(&item.source_path),
                    "matcher": item.matcher,
                    "ifRule": item.if_rule,
                    "handlerType": item.handler_type,
                    "summary": item.summary,
                    "timeoutSecs": item.timeout_secs,
                    "async": item.r#async,
                    "enabled": item.enabled,
                    "trustStatus": item.trust_status,
                })
            })
            .collect();

        Ok(json!({
            "globalFile": clean_display_path(&inventory.global_file),
            "sources": sources,
            "hooks": hooks,
        }))
    }

    async fn hook_set(&self, params: HookSetParam) -> Result<Value> {
        let id = params.id.trim().to_string();
        anyhow::ensure!(!id.is_empty(), "hook id cannot be empty");
        let _guard = self.prefs_lock.lock().await;
        let profile_root = self.profile_root.clone();
        let enabled = params.enabled;
        let mut state = tokio::task::spawn_blocking(move || HooksState::load(&profile_root))
            .await
            .context("join hook.set load task")?;
        state.set_enabled(&id, enabled);
        state.save(&self.profile_root).await?;
        self.events
            .publish(
                "hook.changed",
                json!({
                    "action": "set",
                    "id": id,
                    "enabled": enabled,
                }),
            )
            .await;
        Ok(json!({
            "id": id,
            "enabled": enabled,
        }))
    }

    async fn hook_trust(&self, params: HookTrustParam) -> Result<Value> {
        let raw_path = params.path.trim();
        anyhow::ensure!(!raw_path.is_empty(), "hook file path cannot be empty");
        let target = PathBuf::from(raw_path);
        anyhow::ensure!(
            target.file_name() == Some(OsStr::new("hooks.json")),
            "only hooks.json files can be trusted"
        );
        let _guard = self.prefs_lock.lock().await;
        let profile_root = self.profile_root.clone();
        let trusted = params.trusted;
        let target_for_io = target.clone();
        let (state, content_hash) =
            tokio::task::spawn_blocking(move || -> Result<(HooksState, Option<String>)> {
                let mut state = HooksState::load(&profile_root);
                let hash = if trusted {
                    let bytes = std::fs::read(&target_for_io).with_context(|| {
                        format!("read workspace hooks file {}", target_for_io.display())
                    })?;
                    let hash = sha256_prefixed(&bytes);
                    state.set_trusted(&target_for_io, Some(hash.clone()));
                    Some(hash)
                } else {
                    state.set_trusted(&target_for_io, None);
                    None
                };
                Ok((state, hash))
            })
            .await
            .context("join hook.trust task")??;
        state.save(&self.profile_root).await?;

        let display_path = clean_display_path(&target);
        self.events
            .publish(
                "hook.changed",
                json!({
                    "action": "trust",
                    "path": display_path,
                    "trusted": trusted,
                }),
            )
            .await;
        Ok(json!({
            "path": display_path,
            "trusted": trusted,
            "contentHash": content_hash,
        }))
    }

    async fn hook_open(&self, params: HookOpenParam) -> Result<Value> {
        let target = match params
            .path
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            Some(path) => {
                let candidate = PathBuf::from(path);
                anyhow::ensure!(
                    candidate.file_name() == Some(OsStr::new("hooks.json")),
                    "only hooks.json files can be opened via hook.open"
                );
                candidate
            }
            None => self.profile_root.join(dwo_agent_service::HOOKS_FILE),
        };
        let display_path = clean_display_path(&target);
        let open_target = PathBuf::from(&display_path);
        tokio::task::spawn_blocking(move || -> Result<()> {
            ensure_hooks_file_exists(&open_target)?;
            open_file_in_editor(&open_target)
        })
        .await
        .context("join hook.open task")??;
        Ok(json!({
            "opened": true,
            "path": display_path,
        }))
    }
}

fn clean_display_path(path: &Path) -> String {
    dwo_platform::strip_windows_verbatim(path)
}

pub(crate) fn ensure_hooks_file_exists(path: &Path) -> Result<()> {
    if path.is_file() {
        return Ok(());
    }
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)
            .with_context(|| format!("create hooks directory {}", parent.display()))?;
    }
    std::fs::write(path, EMPTY_HOOKS_TEMPLATE)
        .with_context(|| format!("write default hooks template {}", path.display()))?;
    Ok(())
}

fn open_file_in_editor(path: &Path) -> Result<()> {
    anyhow::ensure!(
        path.is_file(),
        "hooks file does not exist: {}",
        path.display()
    );
    #[cfg(windows)]
    {
        Command::new("explorer.exe")
            .arg(path)
            .spawn()
            .context("launch explorer.exe for hooks.json")?;
        Ok(())
    }
    #[cfg(target_os = "macos")]
    {
        Command::new("open")
            .arg(path)
            .spawn()
            .context("launch open for hooks.json")?;
        Ok(())
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        Command::new("xdg-open")
            .arg(path)
            .spawn()
            .context("launch xdg-open for hooks.json")?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use crate::Host;
    use crate::host::tests::write_test_profile;

    use super::ensure_hooks_file_exists;

    #[tokio::test]
    async fn hook_list_set_trust_and_template_work() {
        let root = tempfile::tempdir().unwrap();
        let workspace = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();

        // Template creation for missing hooks.json
        let global_hooks = root.path().join(".agents/hooks.json");
        assert!(!global_hooks.exists());
        ensure_hooks_file_exists(&global_hooks).unwrap();
        assert!(global_hooks.is_file());

        // Write a global hook and a workspace hook
        std::fs::write(
            &global_hooks,
            r#"{
                "hooks": {
                    "PreToolUse": [{
                        "matcher": "Bash",
                        "hooks": [{ "type": "command", "command": "echo global" }]
                    }]
                }
            }"#,
        )
        .unwrap();

        let ws_hooks = workspace.path().join(".agents/hooks.json");
        std::fs::create_dir_all(ws_hooks.parent().unwrap()).unwrap();
        std::fs::write(
            &ws_hooks,
            r#"{
                "hooks": {
                    "Stop": [{
                        "hooks": [{ "type": "prompt", "prompt": "check done" }]
                    }]
                }
            }"#,
        )
        .unwrap();

        let listed = host
            .dispatch_hook("hook.list", json!({ "cwd": workspace.path() }))
            .await
            .unwrap();
        let hooks = listed["hooks"].as_array().unwrap();
        assert_eq!(hooks.len(), 2);
        let global_item = hooks.iter().find(|h| h["scope"] == "global").unwrap();
        let ws_item = hooks.iter().find(|h| h["scope"] == "workspace").unwrap();
        assert_eq!(global_item["enabled"], true);
        assert_eq!(global_item["trustStatus"], "trusted");
        assert_eq!(ws_item["trustStatus"], "untrusted");

        // Toggle global hook off
        let global_id = global_item["id"].as_str().unwrap().to_string();
        host.dispatch_hook("hook.set", json!({ "id": global_id, "enabled": false }))
            .await
            .unwrap();

        // Trust workspace hooks.json
        host.dispatch_hook(
            "hook.trust",
            json!({ "path": ws_hooks.to_string_lossy(), "trusted": true }),
        )
        .await
        .unwrap();

        let listed_after = host
            .dispatch_hook("hook.list", json!({ "cwd": workspace.path() }))
            .await
            .unwrap();
        let hooks_after = listed_after["hooks"].as_array().unwrap();
        let global_after = hooks_after.iter().find(|h| h["scope"] == "global").unwrap();
        let ws_after = hooks_after
            .iter()
            .find(|h| h["scope"] == "workspace")
            .unwrap();
        assert_eq!(global_after["enabled"], false);
        assert_eq!(ws_after["trustStatus"], "trusted");

        // Revoke workspace trust
        host.dispatch_hook(
            "hook.trust",
            json!({ "path": ws_hooks.to_string_lossy(), "trusted": false }),
        )
        .await
        .unwrap();
        let listed_revoked = host
            .dispatch_hook("hook.list", json!({ "cwd": workspace.path() }))
            .await
            .unwrap();
        let ws_revoked = listed_revoked["hooks"]
            .as_array()
            .unwrap()
            .iter()
            .find(|h| h["scope"] == "workspace")
            .unwrap();
        assert_eq!(ws_revoked["trustStatus"], "untrusted");

        host.shutdown().await;
    }
}
