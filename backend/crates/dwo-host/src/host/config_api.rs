use std::path::PathBuf;

use anyhow::Result;
use serde::Deserialize;
use serde_json::Value;

use super::Host;
use super::profile_store::public_config;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct ConfigSetParam {
    #[serde(default)]
    policy_mode: Option<dwo_tools::SessionMode>,
    #[serde(default)]
    logging: Option<LoggingPatch>,
    #[serde(default)]
    context: Option<ContextPatch>,
    #[serde(default)]
    models: Option<ModelsConfigPatch>,
    #[serde(default)]
    external_skills_dirs: Option<Vec<PathBuf>>,
    #[serde(default)]
    disabled_skills: Option<Vec<String>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct LoggingPatch {
    #[serde(default)]
    level: Option<dwo_agent_service::LogLevel>,
    #[serde(default)]
    retention_days: Option<usize>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ContextPatch {
    #[serde(default)]
    compaction_trigger_ratio: Option<f64>,
    #[serde(default)]
    background_compaction: Option<bool>,
    #[serde(default)]
    background_compaction_lead_tokens: Option<u64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct DefaultModelPatch {
    #[serde(default)]
    model: Option<String>,
    #[serde(default, deserialize_with = "present_nullable")]
    reasoning: Option<Option<String>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ModelSelectionInput {
    model: String,
    #[serde(default)]
    reasoning: Option<String>,
}

impl From<ModelSelectionInput> for dwo_agent_service::DefaultModelConfig {
    fn from(sel: ModelSelectionInput) -> Self {
        Self {
            model: sel.model,
            reasoning: sel.reasoning,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ModelsConfigPatch {
    #[serde(default)]
    default: Option<DefaultModelPatch>,
    #[serde(default, deserialize_with = "present_nullable")]
    subagent: Option<Option<ModelSelectionInput>>,
    #[serde(default)]
    title_generation_enabled: Option<bool>,
    #[serde(default, deserialize_with = "present_nullable")]
    title: Option<Option<ModelSelectionInput>>,
    #[serde(default, deserialize_with = "present_nullable")]
    summary: Option<Option<ModelSelectionInput>>,
}

fn present_nullable<'de, T: Deserialize<'de>, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<Option<Option<T>>, D::Error> {
    Option::<T>::deserialize(deserializer).map(Some)
}

impl Host {
    pub(crate) fn config_get(&self) -> Value {
        let profile = self.profile.read();
        public_config(&profile)
    }

    pub(crate) async fn config_set(
        self: &std::sync::Arc<Self>,
        params: ConfigSetParam,
    ) -> Result<Value> {
        self.edit_profile(|profile| {
            if let Some(policy_mode) = params.policy_mode {
                profile.policy_mode = policy_mode;
            }
            if let Some(logging) = params.logging {
                if let Some(level) = logging.level {
                    profile.logging.level = level;
                }
                if let Some(days) = logging.retention_days {
                    profile.logging.retention_days = days;
                }
            }
            if let Some(context) = params.context {
                if let Some(ratio) = context.compaction_trigger_ratio {
                    profile.context.compaction_trigger_ratio = ratio;
                }
                if let Some(enabled) = context.background_compaction {
                    profile.context.background_compaction = enabled;
                }
                if let Some(tokens) = context.background_compaction_lead_tokens {
                    profile.context.background_compaction_lead_tokens = tokens;
                }
            }
            if let Some(models) = params.models {
                if let Some(default_patch) = models.default {
                    if let Some(model) = default_patch.model {
                        let changed = profile
                            .model
                            .default
                            .as_ref()
                            .is_none_or(|current| current.model != model);
                        let reasoning = if changed {
                            None
                        } else {
                            profile
                                .model
                                .default
                                .as_ref()
                                .and_then(|current| current.reasoning.clone())
                        };
                        profile.model.default =
                            Some(dwo_agent_service::DefaultModelConfig { model, reasoning });
                    }
                    if let Some(reasoning) = default_patch.reasoning {
                        let default = profile.model.default.as_mut().ok_or_else(|| {
                            anyhow::anyhow!("cannot set default reasoning without a default model")
                        })?;
                        default.reasoning = reasoning;
                    }
                }
                if let Some(subagent) = models.subagent {
                    profile.model.subagent = subagent.map(Into::into);
                }
                if let Some(enabled) = models.title_generation_enabled {
                    profile.model.title_generation_enabled = enabled;
                }
                if let Some(title) = models.title {
                    profile.model.title = title.map(Into::into);
                }
                if let Some(summary) = models.summary {
                    profile.model.summary = summary.map(Into::into);
                }
            }
            if let Some(dirs) = params.external_skills_dirs {
                profile.external_skills_dirs = dirs;
            }
            if let Some(disabled) = params.disabled_skills {
                profile.disabled_skills = disabled;
            }
            Ok(())
        })
        .await?;
        Ok(self.config_get())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[tokio::test]
    async fn auxiliary_model_modes_round_trip_through_config_set() {
        let root = tempfile::tempdir().unwrap();
        let config = crate::host::tests::write_test_profile(root.path());
        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let initial = host.config_get();
        let model = initial["models"]["default"]["model"].as_str().unwrap();
        assert_eq!(initial["models"]["titleGenerationEnabled"], true);
        assert!(initial["models"]["summary"].is_null());

        host.handle_request(
            "test",
            "aux-1",
            "config.set",
            json!({
                "models": {
                    "titleGenerationEnabled": false,
                    "summary": { "model": model },
                }
            }),
        )
        .await
        .unwrap();
        let updated = host.config_get();
        assert_eq!(updated["models"]["titleGenerationEnabled"], false);
        assert_eq!(updated["models"]["summary"]["model"], model);

        host.handle_request(
            "test",
            "aux-2",
            "config.set",
            json!({
                "models": {
                    "titleGenerationEnabled": true,
                    "title": { "model": model },
                    "summary": null,
                }
            }),
        )
        .await
        .unwrap();
        let cleared = host.config_get();
        assert_eq!(cleared["models"]["title"]["model"], model);
        assert!(cleared["models"]["summary"].is_null());
        host.shutdown().await;
    }

    #[tokio::test]
    async fn gui_configuration_round_trips_without_exposing_secrets() {
        let root = tempfile::tempdir().unwrap();
        let config = crate::host::tests::write_test_profile(root.path());
        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let existing = host
            .create_session(super::super::HostSessionOptions::default())
            .await
            .unwrap();
        host.handle_request(
            "gui-test",
            "config-1",
            "config.set",
            json!({
                "policyMode": "full_access",
                "logging": {"level": "debug", "retentionDays": 7},
                "externalSkillsDirs": []
            }),
        )
        .await
        .unwrap();
        let snapshot = host.config_get();
        assert_eq!(snapshot["policyMode"], "full_access");
        assert_eq!(snapshot["logging"]["retentionDays"], 7);
        assert_eq!(snapshot["externalSkillsDirs"], json!([]));
        assert!(snapshot["context"]["compactionTriggerRatio"].is_number());
        assert!(!snapshot.to_string().contains("apiKey"));
        // Changing the default policy must not change an existing session.
        let previous = host
            .handle_request(
                "gui-test",
                "status-1",
                "session.get",
                json!({"sessionId": existing}),
            )
            .await
            .unwrap();
        assert_eq!(previous["record"]["info"]["mode"], "confirm");
        let new_id = host
            .create_session(super::super::HostSessionOptions::default())
            .await
            .unwrap();
        let next = host
            .handle_request(
                "gui-test",
                "status-2",
                "session.get",
                json!({"sessionId": new_id}),
            )
            .await
            .unwrap();
        assert_eq!(next["record"]["info"]["mode"], "full_access");
        host.shutdown().await;
    }
}
