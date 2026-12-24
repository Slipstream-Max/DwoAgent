use std::sync::{Arc, RwLock};

use async_trait::async_trait;
use dwo_model_client::{
    ConfiguredModelClient, ModelClient, ModelClientError, ModelLimits, ModelReply, ModelSelection,
    ModelStreamEvent,
};
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;

use crate::error::SessionServiceError;
use crate::events::SessionEventPayload;
use crate::profile::LoadedAgentProfile;

use super::SessionService;

/// Fallible client construction happens before a settings commit.
pub struct PreparedProfile {
    model: Option<Arc<ConfiguredModelClient>>,
    profile: LoadedAgentProfile,
}

pub(super) struct ModelRuntime {
    current: RwLock<Arc<dyn ModelClient>>,
    configured: RwLock<Option<Arc<ConfiguredModelClient>>>,
}

impl ModelRuntime {
    pub(super) fn from_configured(model: Arc<ConfiguredModelClient>) -> Self {
        let dyn_model: Arc<dyn ModelClient> = Arc::clone(&model) as Arc<dyn ModelClient>;
        Self {
            current: RwLock::new(dyn_model),
            configured: RwLock::new(Some(model)),
        }
    }

    pub(super) fn current(&self) -> Arc<dyn ModelClient> {
        self.current
            .read()
            .expect("reloadable model client lock poisoned")
            .clone()
    }

    pub(super) fn current_configured(&self) -> Option<Arc<ConfiguredModelClient>> {
        self.configured
            .read()
            .expect("reloadable configured model client lock poisoned")
            .clone()
    }

    #[cfg(test)]
    pub(super) fn replace(&self, model: Arc<dyn ModelClient>) {
        *self
            .configured
            .write()
            .expect("reloadable configured model client lock poisoned") = None;
        *self
            .current
            .write()
            .expect("reloadable model client lock poisoned") = model;
    }

    pub(super) fn replace_configured(&self, model: Arc<ConfiguredModelClient>) {
        let dyn_model: Arc<dyn ModelClient> = Arc::clone(&model) as Arc<dyn ModelClient>;
        *self
            .configured
            .write()
            .expect("reloadable configured model client lock poisoned") = Some(model);
        *self
            .current
            .write()
            .expect("reloadable model client lock poisoned") = dyn_model;
    }
}

#[async_trait]
impl ModelClient for ModelRuntime {
    fn model_limits(&self, model: &str) -> Result<ModelLimits, ModelClientError> {
        self.current().model_limits(model)
    }

    fn provider_id(&self, model: &str) -> Result<String, ModelClientError> {
        self.current().provider_id(model)
    }

    fn context_owner_id(&self, model: &str) -> Result<String, ModelClientError> {
        self.current().context_owner_id(model)
    }

    fn supports_image_input(&self, model: &str) -> Result<bool, ModelClientError> {
        self.current().supports_image_input(model)
    }

    fn reasoning_modes(&self, model: &str) -> Result<Vec<String>, ModelClientError> {
        self.current().reasoning_modes(model)
    }

    fn validate_selection(&self, selection: &ModelSelection) -> Result<(), ModelClientError> {
        self.current().validate_selection(selection)
    }

    async fn request(
        &self,
        selection: ModelSelection,
        messages: &dwo_context::ContextMessages,
        tools: Option<&[serde_json::Value]>,
        events: Option<mpsc::Sender<ModelStreamEvent>>,
        cancellation: CancellationToken,
    ) -> Result<ModelReply, ModelClientError> {
        self.current()
            .request(selection, messages, tools, events, cancellation)
            .await
    }

    async fn request_with_cache_key(
        &self,
        selection: ModelSelection,
        messages: &dwo_context::ContextMessages,
        tools: Option<&[serde_json::Value]>,
        events: Option<mpsc::Sender<ModelStreamEvent>>,
        cancellation: CancellationToken,
        cache_key: Option<&str>,
    ) -> Result<ModelReply, ModelClientError> {
        self.current()
            .request_with_cache_key(selection, messages, tools, events, cancellation, cache_key)
            .await
    }
}

impl SessionService {
    #[cfg(test)]
    pub(crate) fn replace_model_for_test(&self, model: Arc<dyn ModelClient>) {
        self.model.replace(model);
        self.auxiliary
            .write()
            .expect("auxiliary lock")
            .title_generation_enabled = false;
    }

    /// Notify subscribers after the Host has published the new model options.
    pub async fn refresh_config_options(&self) {
        let handles = self.loaded.lock().await.handles.clone();
        for handle in handles.values() {
            let _ = handle.refresh_config_options().await;
        }
        let hubs: Vec<_> = self
            .event_hubs
            .lock()
            .await
            .iter()
            .filter_map(|(id, hub)| hub.upgrade().map(|hub| (id.clone(), hub)))
            .collect();
        for (id, hub) in hubs {
            if handles.get(&id).is_none_or(|handle| handle.is_terminated())
                && let Ok(Some(header)) = self.repository.load_header(&id).await
            {
                hub.publish_live(
                    id,
                    SessionEventPayload::ConfigChanged {
                        config: header.config(),
                    },
                );
            }
        }
    }

    pub fn prepare_profile(
        &self,
        profile: LoadedAgentProfile,
        model_changed: bool,
    ) -> Result<PreparedProfile, SessionServiceError> {
        let model = model_changed
            .then(|| match self.model.current_configured() {
                Some(existing) => existing.from_resolved_reusing(profile.models.clone()),
                None => ConfiguredModelClient::from_resolved(profile.models.clone()),
            })
            .transpose()
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
        Ok(PreparedProfile { model, profile })
    }

    pub fn apply_profile(&self, prepared: PreparedProfile) {
        let PreparedProfile { model, profile } = prepared;
        *self
            .auxiliary
            .write()
            .expect("auxiliary models lock poisoned") =
            crate::session::AuxiliaryModels::from_config(&profile.config.model);
        if let Some(model) = model {
            self.model.replace_configured(model);
        }
        *self
            .external_skill_dirs
            .write()
            .expect("external skill dirs lock poisoned") = profile.external_skill_dirs;
        *self
            .disabled_skills
            .write()
            .expect("disabled skills lock poisoned") = profile.disabled_skills;
    }
}
