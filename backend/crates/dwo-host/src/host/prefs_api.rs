use std::collections::BTreeMap;
use std::path::PathBuf;

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::Host;

const CLIENT_PREFS_REL_PATH: &str = dwo_agent_service::CLIENT_PREFS_FILE;
const LEGACY_CONFIG_ONBOARDING_REL_PATH: &str = dwo_agent_service::LEGACY_ONBOARDING_FILE;
const LEGACY_ROOT_ONBOARDING_REL_PATH: &str = "onboarding.json";

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct OnboardingState {
    pub done: bool,
    pub skipped: bool,
    #[serde(default, skip_serializing_if = "is_false")]
    pub env_probed: bool,
}

fn is_false(value: &bool) -> bool {
    !*value
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct ClientPrefs {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub language: Option<String>,
    pub pinned_session_ids: Vec<String>,
    pub project_order: Vec<String>,
    pub board_order: BTreeMap<String, Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub onboarding: Option<OnboardingState>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ClientPrefsPatch {
    language: Option<String>,
    pinned_session_ids: Option<Vec<String>>,
    project_order: Option<Vec<String>>,
    board_order: Option<BTreeMap<String, Vec<String>>>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct OnboardingSetParam {
    #[serde(default)]
    done: Option<bool>,
    #[serde(default)]
    skipped: Option<bool>,
}

fn dedup_preserve_order(items: Vec<String>) -> Vec<String> {
    let mut seen = std::collections::HashSet::with_capacity(items.len());
    items
        .into_iter()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty() && seen.insert(s.clone()))
        .collect()
}

impl Host {
    fn client_prefs_path(&self) -> PathBuf {
        self.profile_root.join(CLIENT_PREFS_REL_PATH)
    }

    fn legacy_config_onboarding_path(&self) -> PathBuf {
        self.profile_root.join(LEGACY_CONFIG_ONBOARDING_REL_PATH)
    }

    fn legacy_root_onboarding_path(&self) -> PathBuf {
        self.profile_root.join(LEGACY_ROOT_ONBOARDING_REL_PATH)
    }

    pub(crate) async fn client_prefs_get(&self) -> Result<Value> {
        let _guard = self.prefs_lock.lock().await;
        let prefs = self.read_client_prefs_locked().await?;
        Ok(json!({
            "language": prefs.language.as_deref().unwrap_or("zh"),
            "pinnedSessionIds": prefs.pinned_session_ids,
            "projectOrder": prefs.project_order,
            "boardOrder": prefs.board_order,
        }))
    }

    pub(crate) async fn client_prefs_set(&self, params: Value) -> Result<Value> {
        let patch: ClientPrefsPatch = serde_json::from_value(params)?;
        anyhow::ensure!(
            patch.pinned_session_ids.is_some()
                || patch.project_order.is_some()
                || patch.board_order.is_some()
                || patch.language.is_some(),
            "client.prefs.set requires at least one field"
        );
        let updated = {
            let _guard = self.prefs_lock.lock().await;
            let mut prefs = self.read_client_prefs_locked().await?;
            if let Some(language) = patch.language {
                anyhow::ensure!(
                    matches!(language.as_str(), "zh" | "en"),
                    "language must be zh or en"
                );
                prefs.language = Some(language);
            }
            if let Some(pinned) = patch.pinned_session_ids {
                prefs.pinned_session_ids = dedup_preserve_order(pinned);
            }
            if let Some(projects) = patch.project_order {
                prefs.project_order = dedup_preserve_order(projects);
            }
            if let Some(boards) = patch.board_order {
                prefs.board_order = boards
                    .into_iter()
                    .filter_map(|(group, ids)| {
                        let key = group.trim().to_string();
                        if key.is_empty() {
                            return None;
                        }
                        Some((key, dedup_preserve_order(ids)))
                    })
                    .collect();
            }
            let bytes = serde_json::to_vec_pretty(&prefs)?;
            dwo_platform::atomic_file::write_private(&self.client_prefs_path(), bytes)
                .await
                .context("write client prefs")?;
            prefs
        };
        let value = json!({
            "language": updated.language.as_deref().unwrap_or("zh"),
            "pinnedSessionIds": updated.pinned_session_ids,
            "projectOrder": updated.project_order,
            "boardOrder": updated.board_order,
        });
        self.events
            .publish("client.prefs.changed", value.clone())
            .await;
        Ok(value)
    }

    pub(super) async fn channel_language_code(&self) -> String {
        let _guard = self.prefs_lock.lock().await;
        self.read_client_prefs_locked()
            .await
            .ok()
            .and_then(|prefs| prefs.language)
            .unwrap_or_else(|| "zh".to_string())
    }

    async fn read_client_prefs_locked(&self) -> Result<ClientPrefs> {
        let path = self.client_prefs_path();
        match tokio::fs::read(&path).await {
            Ok(bytes) => match serde_json::from_slice::<ClientPrefs>(&bytes) {
                Ok(prefs) => Ok(prefs),
                Err(error) => {
                    tracing::warn!(
                        path = %path.display(),
                        error = %error,
                        "client prefs file is corrupt; falling back to defaults"
                    );
                    Ok(ClientPrefs::default())
                }
            },
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                Ok(ClientPrefs::default())
            }
            Err(error) => Err(error).with_context(|| format!("read {}", path.display())),
        }
    }

    pub(crate) async fn onboarding_get(&self) -> Result<Value> {
        let _guard = self.prefs_lock.lock().await;
        let has_models = !self.profile.read().available_models.is_empty();
        let file = self.read_onboarding_locked().await?;
        let required = match file {
            Some(record) => !record.done || !has_models,
            None => !has_models,
        };
        let record = file.unwrap_or(OnboardingState {
            done: has_models,
            skipped: false,
            env_probed: false,
        });
        Ok(json!({
            "done": record.done,
            "skipped": record.skipped,
            "required": required,
        }))
    }

    pub(crate) async fn onboarding_set(&self, params: Value) -> Result<Value> {
        let param: OnboardingSetParam = serde_json::from_value(params)?;
        let record = {
            let _guard = self.prefs_lock.lock().await;
            let mut prefs = self.read_client_prefs_locked().await?;
            let prev_probed = prefs.onboarding.map(|o| o.env_probed).unwrap_or(false);
            let done = param.done.unwrap_or(true);
            let record = OnboardingState {
                done,
                skipped: param.skipped.unwrap_or(false),
                env_probed: prev_probed,
            };
            prefs.onboarding = Some(record);
            let bytes = serde_json::to_vec_pretty(&prefs)?;
            dwo_platform::atomic_file::write_private(&self.client_prefs_path(), bytes)
                .await
                .context("write onboarding state into client prefs")?;
            for legacy in [
                self.legacy_config_onboarding_path(),
                self.legacy_root_onboarding_path(),
            ] {
                if legacy.exists() {
                    let _ = tokio::fs::remove_file(&legacy).await;
                }
            }
            record
        };
        let has_models = !self.profile.read().available_models.is_empty();
        Ok(json!({
            "done": record.done,
            "skipped": record.skipped,
            "required": !record.done || !has_models,
        }))
    }

    async fn read_onboarding_locked(&self) -> Result<Option<OnboardingState>> {
        let prefs = self.read_client_prefs_locked().await?;
        if let Some(state) = prefs.onboarding {
            return Ok(Some(state));
        }
        for path in [
            self.legacy_config_onboarding_path(),
            self.legacy_root_onboarding_path(),
        ] {
            match tokio::fs::read(&path).await {
                Ok(bytes) => {
                    return Ok(Some(
                        serde_json::from_slice::<OnboardingState>(&bytes).unwrap_or_default(),
                    ));
                }
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
                Err(error) => {
                    return Err(error).with_context(|| format!("read {}", path.display()));
                }
            }
        }
        Ok(None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::tests::write_test_profile;

    #[tokio::test]
    async fn client_prefs_persist_dedup_and_emit_event() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();

        let initial = host
            .handle_method("client.prefs.get", json!({}))
            .await
            .unwrap();
        assert_eq!(initial["pinnedSessionIds"], json!([]));
        assert_eq!(initial["projectOrder"], json!([]));
        assert_eq!(initial["boardOrder"], json!({}));

        let updated = host
            .handle_method(
                "client.prefs.set",
                json!({
                    "pinnedSessionIds": ["s1", "s2", "s1", " "],
                    "projectOrder": ["p2", "p1"]
                }),
            )
            .await
            .unwrap();
        assert_eq!(updated["pinnedSessionIds"], json!(["s1", "s2"]));
        assert_eq!(updated["projectOrder"], json!(["p2", "p1"]));
        assert_eq!(updated["boardOrder"], json!({}));

        let partial = host
            .handle_method(
                "client.prefs.set",
                json!({"boardOrder": {"p1": ["s2", "s1", "s2"]}}),
            )
            .await
            .unwrap();
        assert_eq!(partial["pinnedSessionIds"], json!(["s1", "s2"]));
        assert_eq!(partial["boardOrder"], json!({"p1": ["s2", "s1"]}));

        let replay = host
            .events
            .read(Some(0), 20, Some("client.prefs.changed"))
            .await;
        assert_eq!(replay.events.len(), 2);
        host.shutdown().await;
    }

    #[tokio::test]
    async fn client_prefs_language_is_validated_and_shared_with_channels() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        assert_eq!(host.channel_language_code().await, "zh");
        let updated = host
            .handle_method("client.prefs.set", json!({"language": "en"}))
            .await
            .unwrap();
        assert_eq!(updated["language"], "en");
        assert_eq!(host.channel_language_code().await, "en");
        assert!(
            host.handle_method("client.prefs.set", json!({"language": "fr"}))
                .await
                .is_err()
        );
        assert_eq!(host.channel_language_code().await, "en");
        host.shutdown().await;
    }

    #[tokio::test]
    async fn onboarding_rpc_merges_into_client_prefs_and_removes_legacy_files() {
        let root = tempfile::tempdir().unwrap();
        let legacy = root.path().join("onboarding.json");
        std::fs::write(&legacy, r#"{"done":false,"skipped":false}"#).unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();

        host.handle_method("client.prefs.set", json!({"pinnedSessionIds": ["s-keep"]}))
            .await
            .unwrap();

        let before = host
            .handle_method("onboarding.get", json!({}))
            .await
            .unwrap();
        assert_eq!(before["done"], false);
        assert_eq!(before["required"], true);

        let after = host
            .handle_method("onboarding.set", json!({"done": true, "skipped": true}))
            .await
            .unwrap();
        assert_eq!(after["done"], true);
        assert_eq!(after["skipped"], true);
        assert!(!legacy.exists());
        assert!(!root.path().join("config/onboarding.json").exists());
        let raw: Value = serde_json::from_slice(
            &std::fs::read(root.path().join("config/client-prefs.json")).unwrap(),
        )
        .unwrap();
        assert_eq!(raw["pinnedSessionIds"], json!(["s-keep"]));
        assert_eq!(raw["onboarding"], json!({"done": true, "skipped": true}));
        host.shutdown().await;
    }
}
