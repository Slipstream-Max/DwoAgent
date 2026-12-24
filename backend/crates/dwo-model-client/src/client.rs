use std::collections::BTreeMap;
use std::sync::Arc;

use async_trait::async_trait;
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;

use crate::{
    AgentModelConfig, BaseClient, ModelCatalog, ModelClient, ModelClientConfig, ModelClientError,
    ModelLimits, ModelReply, ModelSelection, ModelStreamEvent,
};

pub struct ConfiguredModelClient {
    config: ModelClientConfig,
    providers: BTreeMap<String, Arc<BaseClient>>,
}

impl ConfiguredModelClient {
    pub fn new(
        catalog: &ModelCatalog,
        agent: &AgentModelConfig,
    ) -> Result<Arc<Self>, ModelClientError> {
        let config = ModelClientConfig::resolve(catalog, agent)?;
        Self::from_resolved(config)
    }

    pub fn from_resolved(config: ModelClientConfig) -> Result<Arc<Self>, ModelClientError> {
        let providers = config
            .providers
            .iter()
            .map(|(id, config)| Ok((id.clone(), Arc::new(BaseClient::new(config.clone())?))))
            .collect::<Result<BTreeMap<_, _>, ModelClientError>>()?;
        Ok(Arc::new(Self { config, providers }))
    }

    /// Build a new client while reusing existing `BaseClient` HTTP pools for every
    /// provider whose connection/key settings did not change.
    pub fn from_resolved_reusing(
        &self,
        config: ModelClientConfig,
    ) -> Result<Arc<Self>, ModelClientError> {
        let providers = config
            .providers
            .iter()
            .map(|(id, next_cfg)| {
                if self.config.providers.get(id) == Some(next_cfg)
                    && let Some(existing) = self.providers.get(id)
                {
                    return Ok((id.clone(), Arc::clone(existing)));
                }
                Ok((id.clone(), Arc::new(BaseClient::new(next_cfg.clone())?)))
            })
            .collect::<Result<BTreeMap<_, _>, ModelClientError>>()?;
        Ok(Arc::new(Self { config, providers }))
    }

    pub fn from_yaml(catalog: &str, agent: &str) -> Result<Arc<Self>, ModelClientError> {
        Self::new(
            &ModelCatalog::from_yaml(catalog)?,
            &AgentModelConfig::from_yaml(agent)?,
        )
    }

    pub fn default_model(&self) -> Option<&str> {
        self.config.default_model.as_deref()
    }

    pub fn default_reasoning(&self) -> Option<&str> {
        self.config.default_reasoning.as_deref()
    }

    fn resolve(&self, alias: &str) -> Result<(&BaseClient, &crate::ModelConfig), ModelClientError> {
        if alias.trim().is_empty() {
            return Err(ModelClientError::config(
                "尚未配置模型提供商或默认模型，请先完成配置",
            ));
        }
        let model = self
            .config
            .models
            .get(alias)
            .ok_or_else(|| ModelClientError::UnknownModel(alias.to_string()))?;
        let provider = self.providers.get(&model.provider).ok_or_else(|| {
            ModelClientError::config(format!("provider disappeared: {}", model.provider))
        })?;
        Ok((provider.as_ref(), model))
    }
}

#[async_trait]
impl ModelClient for ConfiguredModelClient {
    fn model_limits(&self, model: &str) -> Result<ModelLimits, ModelClientError> {
        let (_, model) = self.resolve(model)?;
        let max_input_tokens = model.max_input_tokens()?;
        Ok(ModelLimits {
            context_window_tokens: model.context_window_tokens,
            max_output_tokens: model.max_output_tokens,
            max_input_tokens,
            compact_trigger_tokens: model.compact_trigger_tokens()?,
            compact_soft_trigger_tokens: model.compact_soft_trigger_tokens(),
        })
    }

    fn supports_image_input(&self, model: &str) -> Result<bool, ModelClientError> {
        Ok(self.resolve(model)?.1.capabilities.supports_image_input())
    }

    fn provider_id(&self, model: &str) -> Result<String, ModelClientError> {
        Ok(self.resolve(model)?.1.provider.clone())
    }

    fn context_owner_id(&self, model: &str) -> Result<String, ModelClientError> {
        Ok(self.resolve(model)?.1.context_owner_id())
    }

    fn reasoning_modes(&self, model: &str) -> Result<Vec<String>, ModelClientError> {
        Ok(self
            .resolve(model)?
            .1
            .reasoning
            .efforts
            .iter()
            .map(|effort| effort.as_str().to_string())
            .collect())
    }

    fn validate_selection(&self, selection: &ModelSelection) -> Result<(), ModelClientError> {
        let (_, model) = self.resolve(&selection.model)?;
        let effort = selection
            .reasoning
            .as_deref()
            .and_then(crate::ReasoningEffort::parse)
            .unwrap_or(model.reasoning.default);
        if !model.reasoning.efforts.contains(&effort)
            && (selection.reasoning.is_some() || effort != crate::ReasoningEffort::Auto)
        {
            return Err(ModelClientError::config(format!(
                "model {} does not support reasoning effort {}",
                model.model_id,
                effort.as_str()
            )));
        }
        if let Some(value) = selection.reasoning.as_deref()
            && crate::ReasoningEffort::parse(value).is_none()
        {
            return Err(ModelClientError::config(format!(
                "unknown reasoning effort {value}"
            )));
        }
        Ok(())
    }

    async fn request(
        &self,
        selection: ModelSelection,
        messages: &dwo_context::ContextMessages,
        tools: Option<&[serde_json::Value]>,
        events: Option<mpsc::Sender<ModelStreamEvent>>,
        cancellation: CancellationToken,
    ) -> Result<ModelReply, ModelClientError> {
        self.request_with_cache_key(selection, messages, tools, events, cancellation, None)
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
        self.validate_selection(&selection)?;
        if messages
            .descriptor(0)
            .is_none_or(|message| message.role != dwo_context::MessageRole::System)
        {
            return Err(ModelClientError::protocol(
                "request messages must start with the system message",
            ));
        }
        let (provider, model) = self.resolve(&selection.model)?;
        provider
            .request_with_cache_key(
                model,
                messages,
                tools,
                selection.reasoning.as_deref(),
                events.as_ref(),
                &cancellation,
                cache_key,
            )
            .await
    }
}
