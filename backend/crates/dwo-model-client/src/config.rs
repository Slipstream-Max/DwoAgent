use std::collections::{BTreeMap, HashSet};
use std::path::Path;
use std::time::Duration;

use indexmap::IndexMap;
use reqwest::Url;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::ModelClientError;

const RESERVED_BODY_FIELDS: &[&str] = &[
    "model",
    "input",
    "instructions",
    "previous_response_id",
    "tools",
    "stream",
    "stream_options",
    "max_tokens",
    "max_completion_tokens",
    "max_output_tokens",
    "prompt_cache_key",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ReasoningEffort {
    Off,
    Auto,
    Low,
    Medium,
    High,
    XHigh,
    Max,
}

impl ReasoningEffort {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Auto => "auto",
            Self::Low => "low",
            Self::Medium => "medium",
            Self::High => "high",
            Self::XHigh => "xhigh",
            Self::Max => "max",
        }
    }

    pub const fn display_name(self) -> &'static str {
        match self {
            Self::Off => "Off",
            Self::Auto => "Auto",
            Self::Low => "Low",
            Self::Medium => "Medium",
            Self::High => "High",
            Self::XHigh => "XHigh",
            Self::Max => "Max",
        }
    }

    pub(crate) const fn wire_value(self) -> Option<&'static str> {
        match self {
            Self::Off => Some("none"),
            Self::Auto => None,
            Self::Low => Some("low"),
            Self::Medium => Some("medium"),
            Self::High => Some("high"),
            Self::XHigh => Some("xhigh"),
            Self::Max => Some("max"),
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "off" | "none" | "nonthink" => Some(Self::Off),
            "auto" => Some(Self::Auto),
            "low" => Some(Self::Low),
            "medium" => Some(Self::Medium),
            "high" => Some(Self::High),
            "xhigh" => Some(Self::XHigh),
            "max" => Some(Self::Max),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ReasoningSummary {
    Auto,
}

impl ReasoningSummary {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Auto => "auto",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "auto" => Some(Self::Auto),
            _ => None,
        }
    }
}

/// Model-intrinsic reasoning configuration (`reasoning: { efforts, default, summary }`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ReasoningSpec {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub efforts: Vec<ReasoningEffort>,
    #[serde(
        default = "default_reasoning_effort",
        skip_serializing_if = "is_default_reasoning_effort"
    )]
    pub default: ReasoningEffort,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub summary: Option<ReasoningSummary>,
}

impl Default for ReasoningSpec {
    fn default() -> Self {
        Self {
            efforts: Vec::new(),
            default: ReasoningEffort::Auto,
            summary: None,
        }
    }
}

impl ReasoningSpec {
    pub fn is_empty(&self) -> bool {
        self.efforts.is_empty() && self.default == ReasoningEffort::Auto && self.summary.is_none()
    }

    pub(crate) fn validate(&self, source: &str) -> Result<(), ModelClientError> {
        validate_reasoning(&self.efforts, self.default, source)
    }
}

fn default_reasoning_effort() -> ReasoningEffort {
    ReasoningEffort::Auto
}

fn is_default_reasoning_effort(value: &ReasoningEffort) -> bool {
    *value == ReasoningEffort::Auto
}

/// Model-intrinsic multimodal input capabilities (`capabilities: { image, audio, video }`).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ModelCapabilities {
    #[serde(default, skip_serializing_if = "is_false")]
    pub image: bool,
    #[serde(default, skip_serializing_if = "is_false")]
    pub audio: bool,
    #[serde(default, skip_serializing_if = "is_false")]
    pub video: bool,
}

impl ModelCapabilities {
    pub fn is_empty(&self) -> bool {
        !self.image && !self.audio && !self.video
    }

    pub fn supports_image_input(&self) -> bool {
        self.image
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct RequestPolicy {
    #[serde(default = "default_request_timeout_ms")]
    pub request_timeout_ms: u64,
    #[serde(default = "default_stream_idle_timeout_ms")]
    pub stream_idle_timeout_ms: u64,
}

impl Default for RequestPolicy {
    fn default() -> Self {
        Self {
            request_timeout_ms: default_request_timeout_ms(),
            stream_idle_timeout_ms: default_stream_idle_timeout_ms(),
        }
    }
}

impl RequestPolicy {
    pub(crate) fn request_timeout(self) -> Duration {
        Duration::from_millis(self.request_timeout_ms)
    }

    pub(crate) fn stream_idle_timeout(self) -> Duration {
        Duration::from_millis(self.stream_idle_timeout_ms)
    }

    fn validate(self, source: &str) -> Result<(), ModelClientError> {
        if self.request_timeout_ms == 0 || self.stream_idle_timeout_ms == 0 {
            return Err(ModelClientError::config(format!(
                "{source} timeout values must be positive"
            )));
        }
        Ok(())
    }
}

fn default_request_timeout_ms() -> u64 {
    300_000
}

fn default_stream_idle_timeout_ms() -> u64 {
    300_000
}

/// Single-file user model catalog override (`config/models/model-extra.yaml`).
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ModelExtraFile {
    #[serde(default)]
    families: BTreeMap<String, ModelFamilySpec>,
}

/// Read user-defined / overridden model families from `config/models/model-extra.yaml`.
/// Missing or blank files return an empty map.
pub fn read_extra_model_families(
    path: impl AsRef<Path>,
) -> Result<BTreeMap<String, ModelFamilySpec>, ModelClientError> {
    let path = path.as_ref();
    if !path.exists() {
        return Ok(BTreeMap::new());
    }
    if !path.is_file() {
        return Err(ModelClientError::config(format!(
            "model extra catalog path is not a file: {}",
            path.display()
        )));
    }
    let metadata = std::fs::metadata(path).map_err(|error| {
        ModelClientError::config(format!("stat model extra {}: {error}", path.display()))
    })?;
    if metadata.len() == 0 {
        return Ok(BTreeMap::new());
    }
    let file = std::fs::File::open(path).map_err(|error| {
        ModelClientError::config(format!("open model extra {}: {error}", path.display()))
    })?;
    let reader = std::io::BufReader::with_capacity(16 * 1024, file);
    let parsed: Option<ModelExtraFile> = serde_saphyr::from_reader(reader).map_err(|error| {
        ModelClientError::config(format!("parse model extra {}: {error}", path.display()))
    })?;
    let families = parsed.map(|file| file.families).unwrap_or_default();
    for (family, spec) in &families {
        validate_identifier(family, "model family")?;
        spec.validate(family)?;
    }
    Ok(families)
}

/// Serialize user-defined / overridden model families for `config/models/model-extra.yaml`.
pub fn serialize_extra_model_families(
    families: &BTreeMap<String, ModelFamilySpec>,
) -> Result<Vec<u8>, ModelClientError> {
    let payload = ModelExtraFile {
        families: families.clone(),
    };
    let mut text = serde_saphyr::to_string(&payload)
        .map_err(|error| ModelClientError::config(format!("serialize model extra: {error}")))?;
    if !text.ends_with('\n') {
        text.push('\n');
    }
    Ok(text.into_bytes())
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ModelCatalog {
    #[serde(default)]
    pub families: BTreeMap<String, ModelFamilySpec>,
}

impl ModelCatalog {
    pub fn from_yaml(source: &str) -> Result<Self, ModelClientError> {
        let catalog: Self = serde_saphyr::from_str(source)
            .map_err(|error| ModelClientError::config(error.to_string()))?;
        catalog.validate()?;
        Ok(catalog)
    }

    /// Insert profiles resolved on demand from `config/models/model-catalog.yaml`
    /// without overwriting `config/models/model-extra.yaml` definitions.
    pub fn insert_missing_profiles(&mut self, refs: BTreeMap<String, ModelSpec>) {
        for (profile, spec) in refs {
            let Some((family, model_id)) = profile.split_once('/') else {
                continue;
            };
            if family.is_empty() || model_id.is_empty() {
                continue;
            }
            let entry =
                self.families
                    .entry(family.to_string())
                    .or_insert_with(|| ModelFamilySpec {
                        display_name: None,
                        models: BTreeMap::new(),
                    });
            entry.models.entry(model_id.to_string()).or_insert(spec);
        }
    }

    /// Merge a single user override file (`config/models/model-extra.yaml`) whose schema is
    /// `families: { <family>: ModelFamilySpec }`.
    pub fn merge_extra_file(&mut self, path: impl AsRef<Path>) -> Result<(), ModelClientError> {
        let families = read_extra_model_families(path)?;
        for (family, spec) in families {
            self.merge_family(family, spec)?;
        }
        self.validate()
    }

    pub fn merge_family(
        &mut self,
        family: String,
        mut spec: ModelFamilySpec,
    ) -> Result<(), ModelClientError> {
        validate_identifier(&family, "model family")?;
        if let Some(existing) = self.families.get(&family) {
            for (model_id, model) in &mut spec.models {
                if let Some(existing_model) = existing.models.get(model_id)
                    && model.model_name.is_none()
                {
                    model.model_name = existing_model.model_name.clone();
                }
            }
        }
        spec.validate(&family)?;
        if let Some(existing) = self.families.get_mut(&family) {
            if spec.display_name.is_some() {
                existing.display_name = spec.display_name;
            }
            existing.models.extend(spec.models);
        } else {
            self.families.insert(family, spec);
        }
        self.validate()
    }

    pub fn validate(&self) -> Result<(), ModelClientError> {
        for (family, spec) in &self.families {
            validate_identifier(family, "model family")?;
            spec.validate(family)?;
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ModelFamilySpec {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display_name: Option<String>,
    pub models: BTreeMap<String, ModelSpec>,
}

impl ModelFamilySpec {
    fn validate(&self, family: &str) -> Result<(), ModelClientError> {
        validate_optional_string(
            &self.display_name,
            &format!("model family {family} displayName"),
        )?;
        if self.models.is_empty() {
            return Err(ModelClientError::config(format!(
                "model family {family} models must not be empty"
            )));
        }
        for (model_id, model) in &self.models {
            validate_identifier(model_id, "catalog model id")?;
            model.validate(family, model_id)?;
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ModelSpec {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model_name: Option<String>,
    pub context_window_tokens: u64,
    pub max_output_tokens: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub temperature: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub top_p: Option<f64>,
    #[serde(default, skip_serializing_if = "Map::is_empty")]
    pub extra_body: Map<String, Value>,
    #[serde(default, skip_serializing_if = "ReasoningSpec::is_empty")]
    pub reasoning: ReasoningSpec,
    #[serde(default, skip_serializing_if = "ModelCapabilities::is_empty")]
    pub capabilities: ModelCapabilities,
}

impl ModelSpec {
    fn validate(&self, family: &str, model_id: &str) -> Result<(), ModelClientError> {
        let source = format!("model catalog {family}/{model_id}");
        let _ =
            available_input_tokens(self.context_window_tokens, self.max_output_tokens, &source)?;
        validate_body(&self.extra_body, &format!("{source} extraBody"))?;
        self.reasoning.validate(&source)
    }
}

fn default_compaction_trigger_ratio() -> f64 {
    0.8
}

/// Below this window there is no room to summarize ahead of the hard trigger.
pub const MIN_BACKGROUND_COMPACTION_WINDOW_TOKENS: u64 = 64_000;

fn default_background_compaction() -> bool {
    false
}

fn default_background_compaction_lead_tokens() -> u64 {
    20_000
}

pub(crate) fn is_false(value: &bool) -> bool {
    !*value
}

fn is_default_background_compaction_lead_tokens(value: &u64) -> bool {
    *value == default_background_compaction_lead_tokens()
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct DefaultModelConfig {
    #[serde(default)]
    pub model: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", from = "AgentModelConfigInput")]
pub struct AgentModelConfig {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default: Option<DefaultModelConfig>,
    #[serde(
        default = "default_title_generation_enabled",
        skip_serializing_if = "is_default_title_generation_enabled"
    )]
    pub title_generation_enabled: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<DefaultModelConfig>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub summary: Option<DefaultModelConfig>,
    /// Default model for new subsessions; `None` keeps inheriting the parent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subagent: Option<DefaultModelConfig>,
    /// Loaded from `config/providers/provider-extra.yaml` (never written into `profile.yaml`).
    #[serde(default, skip_serializing_if = "IndexMap::is_empty")]
    pub providers: IndexMap<String, AgentProviderConfig>,
}

impl Default for AgentModelConfig {
    fn default() -> Self {
        Self {
            default: None,
            title_generation_enabled: default_title_generation_enabled(),
            title: None,
            summary: None,
            subagent: None,
            providers: IndexMap::new(),
        }
    }
}

impl AgentModelConfig {
    pub fn is_default(&self) -> bool {
        self.default.is_none()
            && is_default_title_generation_enabled(&self.title_generation_enabled)
            && self.title.is_none()
            && self.summary.is_none()
            && self.subagent.is_none()
            && self.providers.is_empty()
    }
}

/// 上下文/压缩偏好：对应设置页「上下文」那一组，和"选哪个模型"分开。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ContextConfig {
    #[serde(default = "default_compaction_trigger_ratio")]
    pub compaction_trigger_ratio: f64,
    #[serde(
        default = "default_background_compaction",
        skip_serializing_if = "is_false"
    )]
    pub background_compaction: bool,
    #[serde(
        default = "default_background_compaction_lead_tokens",
        skip_serializing_if = "is_default_background_compaction_lead_tokens"
    )]
    pub background_compaction_lead_tokens: u64,
}

impl Default for ContextConfig {
    fn default() -> Self {
        Self {
            compaction_trigger_ratio: default_compaction_trigger_ratio(),
            background_compaction: default_background_compaction(),
            background_compaction_lead_tokens: default_background_compaction_lead_tokens(),
        }
    }
}

impl ContextConfig {
    pub fn validate(&self) -> Result<(), ModelClientError> {
        validate_compaction_trigger_ratio(
            self.compaction_trigger_ratio,
            "context.compactionTriggerRatio",
        )?;
        validate_compaction_lead_tokens(
            self.background_compaction_lead_tokens,
            "context.backgroundCompactionLeadTokens",
        )?;
        Ok(())
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct AgentModelConfigInput {
    // Accept older profiles without keeping the retired setting on save.
    #[serde(default, rename = "narrative")]
    _legacy_narrative: Option<serde::de::IgnoredAny>,
    #[serde(default)]
    default: Option<DefaultModelConfig>,
    #[serde(default = "default_title_generation_enabled")]
    title_generation_enabled: bool,
    #[serde(default)]
    title: Option<DefaultModelConfig>,
    #[serde(default)]
    summary: Option<DefaultModelConfig>,
    #[serde(default)]
    subagent: Option<DefaultModelConfig>,
    #[serde(default, deserialize_with = "deserialize_null_value_index_map")]
    providers: IndexMap<String, AgentProviderConfig>,
}

fn deserialize_null_value_index_map<'de, D, V>(
    deserializer: D,
) -> Result<IndexMap<String, V>, D::Error>
where
    D: serde::Deserializer<'de>,
    V: Default + Deserialize<'de>,
{
    let raw = Option::<IndexMap<String, Option<V>>>::deserialize(deserializer)?;
    Ok(raw
        .unwrap_or_default()
        .into_iter()
        .map(|(key, value)| (key, value.unwrap_or_default()))
        .collect())
}

/// Deserialize `models` accepting either:
/// - a compact list of `family/modelId` profile references (`["deepseek/deepseek-v4-pro"]` or `[]`), or
/// - a mapping from display name to an optional [`AgentModelEntry`] override.
///
/// Uses a direct `Visitor` instead of `#[serde(untagged)]` so YAML scalars like
/// `promptCacheKey: off` deserialize directly into `String` without untagged buffering.
fn deserialize_provider_models<'de, D>(
    deserializer: D,
) -> Result<IndexMap<String, AgentModelEntry>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    struct ProviderModelsVisitor;

    impl<'de> serde::de::Visitor<'de> for ProviderModelsVisitor {
        type Value = IndexMap<String, AgentModelEntry>;

        fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("a list of model profile references, a map of model entries, or null")
        }

        fn visit_unit<E: serde::de::Error>(self) -> Result<Self::Value, E> {
            Ok(IndexMap::new())
        }

        fn visit_none<E: serde::de::Error>(self) -> Result<Self::Value, E> {
            Ok(IndexMap::new())
        }

        fn visit_seq<A: serde::de::SeqAccess<'de>>(
            self,
            mut seq: A,
        ) -> Result<Self::Value, A::Error> {
            let mut out = IndexMap::new();
            while let Some(reference) = seq.next_element::<String>()? {
                let model_id = reference
                    .rsplit_once('/')
                    .map(|(_, id)| id.to_string())
                    .unwrap_or_else(|| reference.clone());
                let entry = AgentModelEntry {
                    model_id: Some(model_id.clone()),
                    profile: Some(reference),
                    ..AgentModelEntry::default()
                };
                out.insert(model_id, entry);
            }
            Ok(out)
        }

        fn visit_map<A: serde::de::MapAccess<'de>>(
            self,
            mut map: A,
        ) -> Result<Self::Value, A::Error> {
            let mut out = IndexMap::new();
            while let Some((name, entry)) = map.next_entry::<String, Option<AgentModelEntry>>()? {
                out.insert(name, entry.unwrap_or_default());
            }
            Ok(out)
        }
    }

    deserializer.deserialize_any(ProviderModelsVisitor)
}

impl From<AgentModelConfigInput> for AgentModelConfig {
    fn from(mut input: AgentModelConfigInput) -> Self {
        for provider in input.providers.values_mut() {
            if provider
                .api_key
                .as_deref()
                .is_some_and(|key| !key.trim().is_empty())
            {
                provider.api_key_env = None;
            }
        }
        Self {
            default: input.default,
            title_generation_enabled: input.title_generation_enabled,
            title: input.title,
            summary: input.summary,
            subagent: input.subagent,
            providers: input.providers,
        }
    }
}

/// Resolved `model.subagent`: the model new subsessions start from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SubagentModelConfig {
    pub model: String,
    pub reasoning: Option<String>,
}

impl AgentModelConfig {
    pub fn from_yaml(source: &str) -> Result<Self, ModelClientError> {
        let config: Self = serde_saphyr::from_str(source)
            .map_err(|error| ModelClientError::config(error.to_string()))?;
        config.validate()?;
        Ok(config)
    }

    pub fn validate(&self) -> Result<(), ModelClientError> {
        for (provider_id, provider) in &self.providers {
            validate_identifier(provider_id, "provider id")?;
            provider.validate(provider_id)?;
        }
        if let Some(default) = &self.default {
            let (default_provider, default_model_id) = split_model_ref(&default.model)?;
            if let Some(reasoning) = &default.reasoning {
                validate_identifier(reasoning, "model.default.reasoning")?;
            }
            if !self
                .providers
                .get(default_provider)
                .is_some_and(|provider| provider.enabled)
            {
                return Err(ModelClientError::config(format!(
                    "model.default.model references unavailable provider {default_provider}"
                )));
            }
            validate_identifier(default_model_id, "default model id")?;
        }
        if let Some(subagent) = &self.subagent {
            let (subagent_provider, subagent_model_id) = split_model_ref(&subagent.model)?;
            if let Some(reasoning) = &subagent.reasoning {
                validate_identifier(reasoning, "model.subagent.reasoning")?;
            }
            if !self
                .providers
                .get(subagent_provider)
                .is_some_and(|provider| provider.enabled)
            {
                return Err(ModelClientError::config(format!(
                    "model.subagent.model references unavailable provider {subagent_provider}"
                )));
            }
            validate_identifier(subagent_model_id, "subagent model id")?;
        }
        for (name, selection) in [("title", &self.title), ("summary", &self.summary)] {
            if let Some(selection) = selection {
                let (provider, model_id) = split_model_ref(&selection.model)?;
                if !self.providers.get(provider).is_some_and(|p| p.enabled) {
                    return Err(ModelClientError::config(format!(
                        "model.{name}.model references unavailable provider {provider}"
                    )));
                }
                validate_identifier(model_id, "auxiliary model id")?;
                if let Some(reasoning) = &selection.reasoning {
                    validate_identifier(reasoning, "auxiliary reasoning")?;
                }
            }
        }
        Ok(())
    }
}

fn default_title_generation_enabled() -> bool {
    true
}

fn is_default_title_generation_enabled(value: &bool) -> bool {
    *value == default_title_generation_enabled()
}

/// Unified provider configuration shared by `config/providers/provider-catalog.yaml`
/// and `config/providers/provider-extra.yaml`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AgentProviderConfig {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub api_key_env: Option<String>,
    /// Name of a DPAPI-protected provider secret. Resolved by the profile
    /// loader; it is not a filesystem path.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub api_key_ref: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub api_key: Option<String>,
    /// Single activation toggle. Only `enabled == true` providers resolve into
    /// runtime models and appear in the active provider list.
    #[serde(default, skip_serializing_if = "is_false")]
    pub enabled: bool,
    /// Endpoint-level hosted tools inherited by bound models unless overridden.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub hosted_tools: Vec<String>,
    /// Endpoint-level file upload URL for vision models (e.g. `https://api.deepseek.com/files`).
    /// When set, vision-capable models upload images via file reference instead of inline data URLs.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image_file_url: Option<String>,
    /// Endpoint-level prompt cache routing key (`session`, `off`, or a custom key).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prompt_cache_key: Option<String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub headers: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "is_default_request")]
    pub request: RequestPolicy,
    #[serde(default, skip_serializing_if = "Map::is_empty")]
    pub extra_body: Map<String, Value>,
    #[serde(
        default,
        skip_serializing_if = "IndexMap::is_empty",
        deserialize_with = "deserialize_provider_models"
    )]
    pub models: IndexMap<String, AgentModelEntry>,
}

fn is_default_request(request: &RequestPolicy) -> bool {
    *request == RequestPolicy::default()
}

impl AgentProviderConfig {
    pub(crate) fn validate(&self, provider_id: &str) -> Result<(), ModelClientError> {
        validate_optional_string(
            &self.display_name,
            &format!("provider {provider_id} displayName"),
        )?;
        let key_sources = [
            self.api_key.as_ref(),
            self.api_key_env.as_ref(),
            self.api_key_ref.as_ref(),
        ]
        .into_iter()
        .filter(|value| value.is_some())
        .count();
        if key_sources > 1 {
            return Err(ModelClientError::config(format!(
                "provider {provider_id} must choose only one of apiKey, apiKeyEnv or apiKeyRef"
            )));
        }
        if let Some(base_url) = &self.base_url {
            validate_base_url(base_url, &format!("provider {provider_id} baseUrl"))?;
        }
        validate_optional_string(
            &self.api_key_env,
            &format!("provider {provider_id} apiKeyEnv"),
        )?;
        validate_optional_string(
            &self.api_key_ref,
            &format!("provider {provider_id} apiKeyRef"),
        )?;
        validate_optional_string(&self.api_key, &format!("provider {provider_id} apiKey"))?;
        let mut unique_tools = HashSet::new();
        for tool in &self.hosted_tools {
            validate_identifier(tool, &format!("provider {provider_id} hosted tool"))?;
            if !unique_tools.insert(tool) {
                return Err(ModelClientError::config(format!(
                    "provider {provider_id} repeats hosted tool {tool}"
                )));
            }
        }
        if let Some(url) = &self.image_file_url {
            validate_base_url(url, &format!("provider {provider_id} imageFileUrl"))?;
        }
        validate_prompt_cache_key(
            self.prompt_cache_key.as_deref(),
            &format!("provider {provider_id} promptCacheKey"),
        )?;
        self.request
            .validate(&format!("provider {provider_id} request"))?;
        validate_body(
            &self.extra_body,
            &format!("provider {provider_id} extraBody"),
        )?;
        for (model_name, model) in &self.models {
            validate_identifier(model_name, "model display name")?;
            model.validate(provider_id, model_name)?;
        }
        Ok(())
    }

    /// Returns `true` when this provider has any credential source configured
    /// (inline key, DPAPI secret reference, or non-empty environment variable).
    pub fn has_credentials(&self) -> bool {
        self.api_key
            .as_deref()
            .is_some_and(|v| !v.trim().is_empty())
            || self
                .api_key_ref
                .as_deref()
                .is_some_and(|v| !v.trim().is_empty())
            || self
                .api_key_env
                .as_deref()
                .map(str::trim)
                .filter(|v| !v.is_empty())
                .is_some_and(crate::is_api_key_env_set)
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AgentModelEntry {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub profile: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub context_window_tokens: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub max_output_tokens: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning: Option<ReasoningSpec>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub capabilities: Option<ModelCapabilities>,
    /// Per-model override of the provider's `imageFileUrl`.
    /// An empty string `""` explicitly disables file-ref upload and forces inline image transport.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image_file_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prompt_cache_key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hosted_tools: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub temperature: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub top_p: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compaction_trigger_ratio: Option<f64>,
    #[serde(default, skip_serializing_if = "Map::is_empty")]
    pub extra_body: Map<String, Value>,
}

impl AgentModelEntry {
    fn validate(&self, provider_id: &str, model_name: &str) -> Result<(), ModelClientError> {
        if let Some(model_id) = &self.model_id {
            validate_identifier(model_id, "modelId")?;
        }
        if let Some(profile) = &self.profile {
            split_model_ref(profile).map_err(|_| {
                ModelClientError::config(format!(
                    "provider {provider_id} model {model_name} profile must be family/modelId"
                ))
            })?;
        }
        if let Some(reasoning) = &self.reasoning {
            reasoning.validate(&format!("provider {provider_id} model {model_name}"))?;
        }
        if let Some(url) = self.image_file_url.as_deref()
            && !url.trim().is_empty()
        {
            validate_base_url(
                url,
                &format!("provider {provider_id} model {model_name} imageFileUrl"),
            )?;
        }
        if let Some(hosted_tools) = &self.hosted_tools {
            let mut unique = HashSet::new();
            for name in hosted_tools {
                validate_identifier(name, "hosted tool name")?;
                if !unique.insert(name) {
                    return Err(ModelClientError::config(format!(
                        "provider {provider_id} model {model_name} repeats hosted tool {name}"
                    )));
                }
            }
        }
        validate_prompt_cache_key(
            self.prompt_cache_key.as_deref(),
            &format!("provider {provider_id} model {model_name} promptCacheKey"),
        )?;
        if let Some(ratio) = self.compaction_trigger_ratio {
            validate_compaction_trigger_ratio(
                ratio,
                &format!("provider {provider_id} model {model_name} compactionTriggerRatio"),
            )?;
        }
        validate_body(&self.extra_body, &format!("model {model_name} extraBody"))
    }

    pub fn effective_model_id<'a>(&'a self, model_name: &'a str) -> &'a str {
        self.model_id.as_deref().unwrap_or(model_name)
    }

    pub fn is_empty(&self) -> bool {
        *self == Self::default()
    }
}

impl AgentModelConfig {
    /// Collect `family/modelId` profiles referenced by **enabled** providers that are absent from `catalog`.
    pub fn missing_catalog_profiles(&self, catalog: &ModelCatalog) -> HashSet<String> {
        let mut missing = HashSet::new();
        for provider in self.providers.values().filter(|p| p.enabled) {
            for entry in provider.models.values() {
                let Some(profile) = entry
                    .profile
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                else {
                    continue;
                };
                let exists = profile.split_once('/').is_some_and(|(family, model_id)| {
                    catalog
                        .families
                        .get(family)
                        .is_some_and(|spec| spec.models.contains_key(model_id))
                });
                if !exists {
                    missing.insert(profile.to_string());
                }
            }
        }
        missing
    }

    /// Collect all `provider/modelId` identifiers currently available under **enabled** providers.
    pub fn available_model_ids(&self) -> Vec<String> {
        let mut ids = Vec::new();
        for (provider_id, provider) in &self.providers {
            if !provider.enabled {
                continue;
            }
            for (name, entry) in &provider.models {
                ids.push(format!("{provider_id}/{}", entry.effective_model_id(name)));
            }
        }
        ids
    }

    /// Pick in provider/model order, skipping empty and disabled providers. A
    /// keyless endpoint is valid. Prefer it to a missing environment variable.
    fn fallback_selection(&self, preferred_provider: Option<&str>) -> Option<DefaultModelConfig> {
        let (id, provider) = self
            .providers
            .iter()
            .filter(|(_, p)| p.enabled && !p.models.is_empty())
            .min_by_key(|(id, p)| {
                (
                    p.api_key_env.is_some() && !p.has_credentials(),
                    preferred_provider != Some(id.as_str()),
                )
            })?;
        let (name, entry) = provider.models.first()?;
        Some(DefaultModelConfig {
            model: model_ref(id, entry.effective_model_id(name)),
            reasoning: None,
        })
    }

    /// Profile loading merges the provider file after deserializing model
    /// preferences. Only then can an omitted default be resolved.
    pub fn ensure_default(&mut self) {
        if self
            .default
            .as_ref()
            .is_none_or(|d| d.model.trim().is_empty())
        {
            self.default = self.fallback_selection(None);
        }
    }

    /// Reconcile default and auxiliary model selections against currently available enabled models.
    pub fn reconcile_selections(
        &mut self,
        preferred_provider: Option<&str>,
        reconcile_default: bool,
        reconcile_subagent: bool,
    ) {
        let available = self.available_model_ids();
        if reconcile_default {
            let keep_default = self
                .default
                .as_ref()
                .is_some_and(|current| available.contains(&current.model));
            if !keep_default {
                self.default = self.fallback_selection(preferred_provider);
            }
        }

        if reconcile_subagent
            && self
                .subagent
                .as_ref()
                .is_some_and(|selection| !available.contains(&selection.model))
        {
            self.subagent = None;
        }
        for auxiliary in [&mut self.title, &mut self.summary] {
            if auxiliary
                .as_ref()
                .is_some_and(|selection| !available.contains(&selection.model))
            {
                *auxiliary = None;
            }
        }
    }
}

/// Collect model IDs currently configured for a single provider.
pub fn configured_model_ids_for_provider(
    existing: Option<&AgentProviderConfig>,
) -> HashSet<String> {
    let mut ids = HashSet::new();
    let Some(existing) = existing else {
        return ids;
    };
    for (name, entry) in &existing.models {
        ids.insert(entry.effective_model_id(name).to_string());
    }
    ids
}

#[derive(Debug, Clone, PartialEq)]
pub struct ModelClientConfig {
    pub default_model: Option<String>,
    pub default_reasoning: Option<String>,
    pub subagent: Option<SubagentModelConfig>,
    pub providers: BTreeMap<String, ProviderConfig>,
    pub models: IndexMap<String, ModelConfig>,
}

impl ModelClientConfig {
    pub fn resolve(
        catalog: &ModelCatalog,
        agent: &AgentModelConfig,
    ) -> Result<Self, ModelClientError> {
        Self::resolve_with_secret_loader(catalog, agent, &ContextConfig::default(), |_, _| Ok(None))
    }

    /// Resolve **enabled** providers into runtime model clients, loading DPAPI-backed
    /// provider secrets through `load_secret`.
    ///
    /// Disabled providers (`enabled == false`) are skipped completely so inactive records
    /// never pollute chat model pickers or block daemon startup on stale catalog references.
    pub fn resolve_with_secret_loader<F>(
        catalog: &ModelCatalog,
        agent: &AgentModelConfig,
        context: &ContextConfig,
        mut load_secret: F,
    ) -> Result<Self, ModelClientError>
    where
        F: FnMut(&str, &str) -> Result<Option<String>, ModelClientError>,
    {
        catalog.validate()?;
        agent.validate()?;

        let mut providers = BTreeMap::new();
        let mut models = IndexMap::new();
        for (provider_id, agent_provider) in &agent.providers {
            if !agent_provider.enabled {
                continue;
            }
            let base_url = agent_provider.base_url.clone().ok_or_else(|| {
                ModelClientError::config(format!("provider {provider_id} must configure baseUrl"))
            })?;
            let resolved_secret = match agent_provider.api_key_ref.as_deref() {
                Some(reference) if agent_provider.api_key.is_none() => {
                    load_secret(provider_id, reference)?
                }
                _ => None,
            };
            let provider = ProviderConfig {
                base_url,
                api_key_env: agent_provider.api_key_env.clone(),
                api_key_ref: agent_provider.api_key_ref.clone(),
                api_key: agent_provider
                    .api_key
                    .clone()
                    .or(resolved_secret)
                    .filter(|key| !key.trim().is_empty()),
                headers: agent_provider.headers.clone(),
                request: agent_provider.request,
                extra_body: agent_provider.extra_body.clone(),
            };
            provider.validate(provider_id)?;
            providers.insert(provider_id.clone(), provider);

            let mut provider_model_ids = HashSet::new();
            for (model_name, entry) in &agent_provider.models {
                let model_id = entry.effective_model_id(model_name);
                if !provider_model_ids.insert(model_id) {
                    return Err(ModelClientError::config(format!(
                        "provider {provider_id} has duplicate modelId {model_id}"
                    )));
                }
                let standalone_spec;
                let (family, spec): (&str, &ModelSpec) = match &entry.profile {
                    Some(profile) => {
                        let (fam, profile_model_id) = split_model_ref(profile)?;
                        let spec = catalog
                            .families
                            .get(fam)
                            .and_then(|f| f.models.get(profile_model_id))
                            .ok_or_else(|| {
                                ModelClientError::config(format!(
                                    "provider {provider_id} model {model_name} references unknown profile {fam}/{profile_model_id}"
                                ))
                            })?;
                        (fam, spec)
                    }
                    None => {
                        let (Some(ctx), Some(out)) =
                            (entry.context_window_tokens, entry.max_output_tokens)
                        else {
                            return Err(ModelClientError::config(format!(
                                "provider {provider_id} model {model_name} must configure profile or contextWindowTokens/maxOutputTokens"
                            )));
                        };
                        standalone_spec = ModelSpec {
                            model_name: Some(model_name.clone()),
                            context_window_tokens: ctx,
                            max_output_tokens: out,
                            temperature: entry.temperature,
                            top_p: entry.top_p,
                            extra_body: Map::new(),
                            reasoning: entry.reasoning.clone().unwrap_or_default(),
                            capabilities: entry.capabilities.unwrap_or_default(),
                        };
                        (provider_id.as_str(), &standalone_spec)
                    }
                };
                let id = model_ref(provider_id, model_id);
                models.insert(
                    id,
                    resolved_model(
                        provider_id,
                        agent_provider,
                        family,
                        model_name,
                        model_id,
                        spec,
                        entry,
                        CompactionPolicy {
                            trigger_ratio: context.compaction_trigger_ratio,
                            background: context.background_compaction,
                            lead_tokens: context.background_compaction_lead_tokens,
                        },
                        &providers,
                    )?,
                );
            }
        }

        let (default_model, default_reasoning, subagent) =
            resolve_model_selections(agent, &models)?;

        Ok(Self {
            default_model,
            default_reasoning,
            subagent,
            providers,
            models,
        })
    }

    /// Fast in-memory update for `profile.yaml`-only preference edits (`model.default`,
    /// `model.subagent`, `model.title*`, `model.summary*`, and `context.*`) when provider
    /// definitions and the model catalog have not changed.
    pub fn apply_profile_preferences(
        &self,
        agent: &AgentModelConfig,
        context: &ContextConfig,
    ) -> Result<Self, ModelClientError> {
        agent.validate()?;
        validate_compaction_trigger_ratio(
            context.compaction_trigger_ratio,
            "context.compactionTriggerRatio",
        )?;
        validate_compaction_lead_tokens(
            context.background_compaction_lead_tokens,
            "context.backgroundCompactionLeadTokens",
        )?;
        let mut models = self.models.clone();
        for model in models.values_mut() {
            let entry_ratio = agent.providers.get(&model.provider).and_then(|provider| {
                provider
                    .models
                    .iter()
                    .find(|(name, entry)| entry.effective_model_id(name) == model.model_id)
                    .and_then(|(_, entry)| entry.compaction_trigger_ratio)
            });
            model.compaction_trigger_ratio =
                entry_ratio.unwrap_or(context.compaction_trigger_ratio);
            model.background_compaction = context.background_compaction;
            model.background_compaction_lead_tokens = context.background_compaction_lead_tokens;
        }
        let (default_model, default_reasoning, subagent) =
            resolve_model_selections(agent, &models)?;
        Ok(Self {
            default_model,
            default_reasoning,
            subagent,
            providers: self.providers.clone(),
            models,
        })
    }
}

fn resolve_model_selections(
    agent: &AgentModelConfig,
    models: &IndexMap<String, ModelConfig>,
) -> Result<(Option<String>, Option<String>, Option<SubagentModelConfig>), ModelClientError> {
    let (default_model, default_reasoning) = match &agent.default {
        Some(default) => {
            let default_config = models.get(&default.model).ok_or_else(|| {
                ModelClientError::config(format!(
                    "model.default.model references unavailable model {}",
                    default.model
                ))
            })?;
            let reasoning = default
                .reasoning
                .as_deref()
                .map(|reasoning| {
                    let effort = ReasoningEffort::parse(reasoning).ok_or_else(|| {
                        ModelClientError::config(format!("unknown reasoning effort {reasoning}"))
                    })?;
                    if !default_config.reasoning.efforts.contains(&effort) {
                        return Err(ModelClientError::config(format!(
                            "default model {} does not support reasoning effort {reasoning}",
                            default.model
                        )));
                    }
                    Ok(effort.as_str().to_string())
                })
                .transpose()?;
            (Some(default.model.clone()), reasoning)
        }
        None => (agent.fallback_selection(None).map(|d| d.model), None),
    };

    let subagent = agent
        .subagent
        .as_ref()
        .map(
            |subagent| -> Result<SubagentModelConfig, ModelClientError> {
                let config = models.get(&subagent.model).ok_or_else(|| {
                    ModelClientError::config(format!(
                        "model.subagent.model references unavailable model {}",
                        subagent.model
                    ))
                })?;
                let reasoning = subagent
                    .reasoning
                    .as_deref()
                    .map(|reasoning| -> Result<String, ModelClientError> {
                        let effort = ReasoningEffort::parse(reasoning).ok_or_else(|| {
                            ModelClientError::config(format!(
                                "unknown reasoning effort {reasoning}"
                            ))
                        })?;
                        if !config.reasoning.efforts.contains(&effort) {
                            return Err(ModelClientError::config(format!(
                                "subagent model {} does not support reasoning effort {reasoning}",
                                subagent.model
                            )));
                        }
                        Ok(effort.as_str().to_string())
                    })
                    .transpose()?;
                Ok(SubagentModelConfig {
                    model: subagent.model.clone(),
                    reasoning,
                })
            },
        )
        .transpose()?;

    Ok((default_model, default_reasoning, subagent))
}

#[derive(Debug, Clone, PartialEq)]
pub struct ProviderConfig {
    pub base_url: String,
    pub api_key_env: Option<String>,
    pub api_key_ref: Option<String>,
    pub api_key: Option<String>,
    pub headers: BTreeMap<String, String>,
    pub request: RequestPolicy,
    pub extra_body: Map<String, Value>,
}

impl ProviderConfig {
    pub(crate) fn validate(&self, id: &str) -> Result<(), ModelClientError> {
        validate_base_url(&self.base_url, &format!("provider {id} baseUrl"))?;
        self.request.validate(&format!("provider {id} request"))?;
        validate_body(&self.extra_body, &format!("provider {id} extraBody"))
    }

    pub(crate) fn resolve_api_key(&self) -> Result<Option<String>, ModelClientError> {
        if let Some(key) = self
            .api_key
            .as_deref()
            .map(str::trim)
            .filter(|key| !key.is_empty())
        {
            return Ok(Some(key.to_string()));
        }
        if let Some(reference) = self
            .api_key_ref
            .as_deref()
            .map(str::trim)
            .filter(|reference| !reference.is_empty())
        {
            return Err(ModelClientError::MissingApiKey(format!(
                "provider secret {reference}"
            )));
        }
        let Some(name) = self
            .api_key_env
            .as_deref()
            .map(str::trim)
            .filter(|name| !name.is_empty())
        else {
            return Ok(None);
        };
        crate::credential_env::read(name)
            .map_err(|error| {
                ModelClientError::config(format!("read API key variable {name}: {error}"))
            })?
            .filter(|key| !key.trim().is_empty())
            .map(Some)
            .ok_or_else(|| ModelClientError::MissingApiKey(name.to_string()))
    }

    pub(crate) fn responses_endpoint(&self) -> Result<Url, ModelClientError> {
        let mut base = self.base_url.trim().trim_end_matches('/').to_string();
        base.push_str("/responses");
        Url::parse(&base).map_err(|error| ModelClientError::config(error.to_string()))
    }

    pub(crate) fn models_endpoint(&self) -> Result<Url, ModelClientError> {
        let mut base = self.base_url.trim().trim_end_matches('/').to_string();
        base.push_str("/models");
        Url::parse(&base).map_err(|error| ModelClientError::config(error.to_string()))
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ModelConfig {
    pub provider: String,
    pub family: String,
    pub model_name: String,
    pub model_id: String,
    pub context_window_tokens: u64,
    pub max_output_tokens: u32,
    pub compaction_trigger_ratio: f64,
    pub background_compaction: bool,
    pub background_compaction_lead_tokens: u64,
    pub temperature: Option<f64>,
    pub top_p: Option<f64>,
    pub extra_body: Map<String, Value>,
    pub hosted_tools: Vec<Value>,
    pub reasoning: ReasoningSpec,
    pub prompt_cache_key: Option<String>,
    pub capabilities: ModelCapabilities,
    /// Non-empty when images should be uploaded via file reference to this endpoint URL
    /// rather than sent inline. Always `None` when `!capabilities.image`.
    pub image_file_url: Option<String>,
}

impl ModelConfig {
    fn validate(
        &self,
        id: &str,
        providers: &BTreeMap<String, ProviderConfig>,
    ) -> Result<(), ModelClientError> {
        if !providers.contains_key(&self.provider) {
            return Err(ModelClientError::config(format!(
                "model {id} references unknown provider {}",
                self.provider
            )));
        }
        validate_identifier(&self.model_id, "modelId")?;
        let _ = self.max_input_tokens()?;
        validate_compaction_trigger_ratio(
            self.compaction_trigger_ratio,
            &format!("model {id} compactionTriggerRatio"),
        )?;
        validate_compaction_lead_tokens(
            self.background_compaction_lead_tokens,
            &format!("model {id} backgroundCompactionLeadTokens"),
        )?;
        validate_body(&self.extra_body, &format!("model {id} extraBody"))?;
        if let Some(url) = &self.image_file_url {
            validate_base_url(url, &format!("model {id} imageFileUrl"))?;
        }
        self.reasoning.validate(&format!("model {id}"))?;
        validate_prompt_cache_key(
            self.prompt_cache_key.as_deref(),
            &format!("model {id} promptCacheKey"),
        )
    }

    pub fn max_input_tokens(&self) -> Result<u64, ModelClientError> {
        available_input_tokens(
            self.context_window_tokens,
            self.max_output_tokens,
            &format!("model {}", self.model_id),
        )
    }

    /// Token line that forces a compaction before the next request.
    pub fn compact_trigger_tokens(&self) -> Result<u64, ModelClientError> {
        Ok(
            ((self.max_input_tokens()? as f64) * self.compaction_trigger_ratio)
                .floor()
                .max(1.0) as u64,
        )
    }

    /// Token line that starts a background compaction, or `None` when the
    /// feature is off or this model cannot run it safely.
    pub fn compact_soft_trigger_tokens(&self) -> Option<u64> {
        if !self.background_compaction
            || self.context_window_tokens < MIN_BACKGROUND_COMPACTION_WINDOW_TOKENS
        {
            return None;
        }
        let hard = self.compact_trigger_tokens().ok()?;
        let soft = hard.checked_sub(self.background_compaction_lead_tokens)?;
        (soft * 4 >= hard).then_some(soft)
    }

    pub fn context_owner_id(&self) -> String {
        format!("{}/{}", self.provider, self.family)
    }
}

/// Compaction knobs resolved once from `context.*` and applied to every model
/// unless an entry overrides `compactionTriggerRatio`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CompactionPolicy {
    pub trigger_ratio: f64,
    pub background: bool,
    pub lead_tokens: u64,
}

#[allow(clippy::too_many_arguments)]
fn resolved_model(
    provider_id: &str,
    provider_cfg: &AgentProviderConfig,
    family: &str,
    model_name: &str,
    model_id: &str,
    spec: &ModelSpec,
    entry: &AgentModelEntry,
    policy: CompactionPolicy,
    providers: &BTreeMap<String, ProviderConfig>,
) -> Result<ModelConfig, ModelClientError> {
    let hosted_tool_names = entry
        .hosted_tools
        .as_deref()
        .unwrap_or(&provider_cfg.hosted_tools);
    let hosted_tools = hosted_tool_names
        .iter()
        .map(|tool_type| json!({"type": tool_type}))
        .collect();
    let reasoning = entry
        .reasoning
        .clone()
        .unwrap_or_else(|| spec.reasoning.clone());
    let capabilities = entry.capabilities.unwrap_or(spec.capabilities);
    let image_file_url = if capabilities.image {
        match entry.image_file_url.as_deref() {
            Some(url) if url.trim().is_empty() => None,
            Some(url) => Some(url.trim().to_string()),
            None => provider_cfg
                .image_file_url
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned),
        }
    } else {
        None
    };
    let prompt_cache_key = entry
        .prompt_cache_key
        .clone()
        .or_else(|| provider_cfg.prompt_cache_key.clone());
    let mut extra_body = spec.extra_body.clone();
    merge_map(&mut extra_body, &entry.extra_body);
    let model = ModelConfig {
        provider: provider_id.to_string(),
        family: family.to_string(),
        model_name: model_name.to_string(),
        model_id: model_id.to_string(),
        context_window_tokens: entry
            .context_window_tokens
            .unwrap_or(spec.context_window_tokens),
        max_output_tokens: entry.max_output_tokens.unwrap_or(spec.max_output_tokens),
        compaction_trigger_ratio: entry
            .compaction_trigger_ratio
            .unwrap_or(policy.trigger_ratio),
        background_compaction: policy.background,
        background_compaction_lead_tokens: policy.lead_tokens,
        temperature: entry.temperature.or(spec.temperature),
        top_p: entry.top_p.or(spec.top_p),
        extra_body,
        hosted_tools,
        reasoning,
        prompt_cache_key,
        capabilities,
        image_file_url,
    };
    model.validate(&model_ref(provider_id, model_id), providers)?;
    Ok(model)
}

fn model_ref(provider: &str, model_id: &str) -> String {
    format!("{provider}/{model_id}")
}

pub(crate) fn split_model_ref(value: &str) -> Result<(&str, &str), ModelClientError> {
    let (provider, model_id) = value.split_once('/').ok_or_else(|| {
        ModelClientError::config(format!("model reference {value} must be provider/modelId"))
    })?;
    validate_identifier(provider, "model reference provider")?;
    validate_identifier(model_id, "model reference modelId")?;
    Ok((provider, model_id))
}

fn merge_map(target: &mut Map<String, Value>, source: &Map<String, Value>) {
    for (key, value) in source {
        match (target.get_mut(key), value) {
            (Some(Value::Object(target)), Value::Object(source)) => merge_map(target, source),
            _ => {
                target.insert(key.clone(), value.clone());
            }
        }
    }
}

fn available_input_tokens(
    context_window_tokens: u64,
    max_output_tokens: u32,
    source: &str,
) -> Result<u64, ModelClientError> {
    if context_window_tokens == 0 {
        return Err(ModelClientError::config(format!(
            "{source} contextWindowTokens must be positive"
        )));
    }
    if max_output_tokens == 0 {
        return Err(ModelClientError::config(format!(
            "{source} maxOutputTokens must be positive"
        )));
    }
    context_window_tokens
        .checked_sub(u64::from(max_output_tokens))
        .filter(|tokens| *tokens > 0)
        .ok_or_else(|| {
            ModelClientError::config(format!(
                "{source} must leave input capacity after max output"
            ))
        })
}

fn validate_reasoning(
    efforts: &[ReasoningEffort],
    default_effort: ReasoningEffort,
    source: &str,
) -> Result<(), ModelClientError> {
    let mut unique = HashSet::new();
    for effort in efforts {
        if !unique.insert(*effort) {
            return Err(ModelClientError::config(format!(
                "{source} repeats reasoning effort {}",
                effort.as_str()
            )));
        }
    }
    if !efforts.is_empty() && !efforts.contains(&default_effort) {
        return Err(ModelClientError::config(format!(
            "{source} reasoning.default {} is not supported",
            default_effort.as_str()
        )));
    }
    Ok(())
}

fn validate_compaction_trigger_ratio(value: f64, source: &str) -> Result<(), ModelClientError> {
    if !value.is_finite() || value <= 0.0 || value > 1.0 {
        return Err(ModelClientError::config(format!(
            "{source} must be in (0, 1]"
        )));
    }
    Ok(())
}

fn validate_compaction_lead_tokens(value: u64, source: &str) -> Result<(), ModelClientError> {
    if !(1..=1_000_000).contains(&value) {
        return Err(ModelClientError::config(format!(
            "{source} must be between 1 and 1000000"
        )));
    }
    Ok(())
}

fn validate_base_url(value: &str, source: &str) -> Result<(), ModelClientError> {
    let value = value.trim();
    if value.is_empty() {
        return Err(ModelClientError::config(format!(
            "{source} must not be empty"
        )));
    }
    let url = Url::parse(value)
        .map_err(|error| ModelClientError::config(format!("{source} is invalid: {error}")))?;
    if !matches!(url.scheme(), "http" | "https") {
        return Err(ModelClientError::config(format!(
            "{source} must use http or https"
        )));
    }
    if url.query().is_some() || url.fragment().is_some() {
        return Err(ModelClientError::config(format!(
            "{source} must not contain a query or fragment"
        )));
    }
    Ok(())
}

pub(crate) fn validate_identifier(value: &str, kind: &str) -> Result<(), ModelClientError> {
    if value.trim().is_empty() {
        return Err(ModelClientError::config(format!(
            "{kind} must not be empty"
        )));
    }
    if value != value.trim() {
        return Err(ModelClientError::config(format!(
            "{kind} must not contain surrounding whitespace"
        )));
    }
    Ok(())
}

fn validate_optional_string(value: &Option<String>, source: &str) -> Result<(), ModelClientError> {
    if value.as_ref().is_some_and(|value| value.trim().is_empty()) {
        return Err(ModelClientError::config(format!(
            "{source} must not be empty"
        )));
    }
    Ok(())
}

fn validate_prompt_cache_key(value: Option<&str>, source: &str) -> Result<(), ModelClientError> {
    let Some(value) = value else {
        return Ok(());
    };
    if value.trim().is_empty() {
        return Err(ModelClientError::config(format!(
            "{source} must not be empty; omit it for none"
        )));
    }
    if value != value.trim() {
        return Err(ModelClientError::config(format!(
            "{source} must not contain surrounding whitespace"
        )));
    }
    if matches!(value, "session" | "off") {
        return Ok(());
    }
    if value.chars().count() > 64 {
        return Err(ModelClientError::config(format!(
            "{source} must be at most 64 characters"
        )));
    }
    if value.chars().any(char::is_control) {
        return Err(ModelClientError::config(format!(
            "{source} must not contain control characters"
        )));
    }
    Ok(())
}

fn validate_body(body: &Map<String, Value>, source: &str) -> Result<(), ModelClientError> {
    let reserved: HashSet<&str> = RESERVED_BODY_FIELDS.iter().copied().collect();
    if let Some(field) = body.keys().find(|field| reserved.contains(field.as_str())) {
        return Err(ModelClientError::config(format!(
            "{source} must not override reserved field {field}"
        )));
    }
    Ok(())
}
