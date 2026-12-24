use std::collections::{BTreeMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

use dwo_context::{SystemPromptBuilder, normalize_skill_id};
use dwo_model_client::{
    AgentModelConfig, ContextConfig, MODEL_CATALOG_REL_PATH, MODEL_EXTRA_REL_PATH, ModelCatalog,
    ModelClientConfig, ModelClientError, ModelSpec, PROVIDER_CATALOG_REL_PATH,
    PROVIDER_EXTRA_REL_PATH, lookup_profiles_streaming, read_extra_providers, resolve_catalog_path,
};
use dwo_tools::SessionMode;
use serde::{Deserialize, Serialize};

use crate::SessionServiceError;

pub use dwo_paths::{
    AGENTS_DIR, AGENTS_RULES_FILE, CLIENT_PREFS_FILE, CONFIG_DIR, DATABASE_DIR, HOOKS_FILE,
    HOOKS_STATE_FILE, LEGACY_ONBOARDING_FILE, MODELS_DIR, PROVIDERS_DIR, SKILLS_DIR, STATE_DB_FILE,
    SYSTEM_PROMPT_FILE,
};

/// 可在线更新覆盖的模型预设库文件。
pub const MODEL_CATALOG_FILE: &str = MODEL_CATALOG_REL_PATH;

/// 用户自定义与覆写的单文件模型库。
pub const MODEL_EXTRA_FILE: &str = MODEL_EXTRA_REL_PATH;

/// 出厂供应商预设库文件。
pub const PROVIDER_CATALOG_FILE: &str = PROVIDER_CATALOG_REL_PATH;

/// 用户配置、修改或新建的供应商文件。
pub const PROVIDER_EXTRA_FILE: &str = PROVIDER_EXTRA_REL_PATH;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AgentProfileConfig {
    pub policy_mode: SessionMode,
    #[serde(default)]
    pub logging: LoggingConfig,
    #[serde(default)]
    pub external_skills_dirs: Vec<PathBuf>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub disabled_skills: Vec<String>,
    #[serde(default, skip_serializing_if = "AgentModelConfig::is_default")]
    pub model: AgentModelConfig,
    /// 设置页「上下文」那一组：压缩触发比例、后台压缩。
    #[serde(default)]
    pub context: ContextConfig,
    #[serde(default)]
    pub channels: BTreeMap<String, serde_json::Value>,
    #[serde(default)]
    pub websocket: WebsocketConfig,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(from = "WebsocketConfigFile", into = "WebsocketConfigFile")]
pub struct WebsocketConfig {
    pub enabled: bool,
    pub port: u16,
    pub mode: WebsocketMode,
    pub public: PublicWebsocketConfig,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct WebsocketConfigFile {
    #[serde(default)]
    enabled: bool,
    #[serde(default = "default_websocket_port")]
    port: u16,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    lan: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    mode: Option<WebsocketMode>,
    #[serde(default, skip_serializing_if = "PublicWebsocketConfig::is_default")]
    public: PublicWebsocketConfig,
}

impl From<WebsocketConfigFile> for WebsocketConfig {
    fn from(mut file: WebsocketConfigFile) -> Self {
        let mut seen = HashSet::new();
        file.public
            .channels
            .retain(|id| dwo_connect_api::provider(id).is_some() && seen.insert(id.clone()));
        file.public.enabled &= !file.public.channels.is_empty();
        let mode = match file.lan {
            Some(true) => WebsocketMode::Lan,
            Some(false) => WebsocketMode::Local,
            None => file.mode.unwrap_or_default(),
        };
        Self {
            enabled: file.enabled,
            port: file.port,
            mode,
            public: file.public,
        }
    }
}

impl From<WebsocketConfig> for WebsocketConfigFile {
    fn from(config: WebsocketConfig) -> Self {
        Self {
            enabled: config.enabled,
            port: config.port,
            lan: Some(config.mode == WebsocketMode::Lan),
            mode: None,
            public: config.public,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PublicWebsocketConfig {
    #[serde(default)]
    pub enabled: bool,
    /// Only built-in channel IDs are valid. Ignore retired script IDs on upgrade.
    #[serde(default, alias = "plugins", skip_serializing_if = "Vec::is_empty")]
    pub channels: Vec<String>,
}

impl PublicWebsocketConfig {
    fn is_default(&self) -> bool {
        !self.enabled && self.channels.is_empty()
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum WebsocketMode {
    #[default]
    Local,
    Lan,
}

impl Default for WebsocketConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            port: default_websocket_port(),
            mode: WebsocketMode::Local,
            public: PublicWebsocketConfig::default(),
        }
    }
}

fn default_websocket_port() -> u16 {
    7878
}

impl WebsocketConfig {
    pub fn socket_addr(&self) -> Result<std::net::SocketAddr, String> {
        if self.port == 0 {
            return Err("websocket.port must be between 1 and 65535".to_string());
        }
        let ip = match self.mode {
            WebsocketMode::Local => std::net::Ipv4Addr::LOCALHOST,
            WebsocketMode::Lan => std::net::Ipv4Addr::UNSPECIFIED,
        };
        Ok(std::net::SocketAddr::from((ip, self.port)))
    }

    pub fn validate(&self) -> Result<(), String> {
        self.socket_addr()?;
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LogLevel {
    Error,
    Warn,
    #[default]
    Info,
    Debug,
    Trace,
}

impl LogLevel {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Error => "error",
            Self::Warn => "warn",
            Self::Info => "info",
            Self::Debug => "debug",
            Self::Trace => "trace",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct LoggingConfig {
    #[serde(default)]
    pub level: LogLevel,
    #[serde(default = "default_retention_days")]
    pub retention_days: usize,
}

impl Default for LoggingConfig {
    fn default() -> Self {
        Self {
            level: LogLevel::Info,
            retention_days: default_retention_days(),
        }
    }
}

fn default_retention_days() -> usize {
    14
}

#[derive(Debug, Clone)]
pub struct LoadedAgentProfile {
    pub root: PathBuf,
    pub config: AgentProfileConfig,
    pub models: ModelClientConfig,
    pub external_skill_dirs: Vec<PathBuf>,
    pub disabled_skills: HashSet<String>,
}

impl LoadedAgentProfile {
    pub fn load(root: impl AsRef<Path>) -> Result<Self, SessionServiceError> {
        let root = std::fs::canonicalize(root.as_ref()).map_err(anyhow::Error::from)?;
        let config = AgentProfileConfig::load(&root)?;
        let mut catalog = ModelCatalog::default();
        catalog
            .merge_extra_file(root.join(MODEL_EXTRA_FILE))
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
        Self::from_config_and_catalog(root, config, &catalog)
    }

    /// Resolve models from an already-loaded `config` and `catalog`, and verify initial prompts.
    pub fn from_config_and_catalog(
        root: PathBuf,
        config: AgentProfileConfig,
        catalog: &ModelCatalog,
    ) -> Result<Self, SessionServiceError> {
        let models = config.resolve_models_at(catalog, Some(&root))?;
        let profile = Self::from_resolved(root, config, models);
        SystemPromptBuilder::new(profile.root.clone(), profile.root.clone())
            .with_external_skill_dirs(Arc::new(RwLock::new(profile.external_skill_dirs.clone())))
            .with_disabled_skills(Arc::new(RwLock::new(profile.disabled_skills.clone())))
            .build_initial()
            .map_err(anyhow::Error::from)?;
        Ok(profile)
    }

    /// Resolve paths without reading prompts or rescanning skills on a settings edit.
    pub fn from_resolved(
        root: PathBuf,
        config: AgentProfileConfig,
        models: ModelClientConfig,
    ) -> Self {
        let external_skill_dirs: Vec<PathBuf> = config
            .external_skills_dirs
            .iter()
            .map(|dir| resolve_profile_dir(&root, dir))
            .collect();
        let disabled_skills: HashSet<String> = config
            .disabled_skills
            .iter()
            .map(|id| normalize_skill_id(id))
            .filter(|id| !id.is_empty())
            .collect();
        Self {
            root,
            config,
            models,
            external_skill_dirs,
            disabled_skills,
        }
    }
}

fn resolve_profile_dir(root: &Path, dir: &Path) -> PathBuf {
    let raw = dir.to_string_lossy();
    if let Some(rest) = raw.strip_prefix("~/").or_else(|| raw.strip_prefix("~\\"))
        && let Some(home) = std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" })
    {
        return PathBuf::from(home).join(rest);
    }
    if dir.is_absolute() {
        dir.to_path_buf()
    } else {
        root.join(dir)
    }
}

pub fn load_profile(root: impl AsRef<Path>) -> Result<LoadedAgentProfile, SessionServiceError> {
    LoadedAgentProfile::load(root)
}

impl AgentProfileConfig {
    pub fn from_yaml(source: &str) -> Result<Self, SessionServiceError> {
        let profile: Self = serde_saphyr::from_str(source)
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
        profile.validate()?;
        Ok(profile)
    }

    /// `profile.yaml` 只留偏好；用户配置/修改/新建的供应商统一落在
    /// `config/providers/provider-extra.yaml`。
    /// 只读 `profile.yaml` 本身，不合并 `provider-extra.yaml`。
    pub fn load_file(root: impl AsRef<Path>) -> Result<Self, SessionServiceError> {
        let path = root.as_ref().join("profile.yaml");
        let source = std::fs::read_to_string(&path).map_err(anyhow::Error::from)?;
        serde_saphyr::from_str(&source)
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))
    }

    pub fn load(root: impl AsRef<Path>) -> Result<Self, SessionServiceError> {
        let root = root.as_ref();
        let path = root.join("profile.yaml");
        let source = std::fs::read_to_string(&path).map_err(anyhow::Error::from)?;
        let mut config: Self = serde_saphyr::from_str(&source)
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
        let extra_providers = read_extra_providers(root.join(PROVIDER_EXTRA_FILE))
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
        for (id, provider) in extra_providers {
            config.model.providers.insert(id, provider);
        }
        // First-run environment discovery writes providers without touching
        // profile.yaml. Repair that case on both startup and hot reload.
        config.model.ensure_default();
        config.validate()?;
        Ok(config)
    }

    pub fn validate(&self) -> Result<(), SessionServiceError> {
        if !(1..=365).contains(&self.logging.retention_days) {
            return Err(SessionServiceError::InvalidConfig(
                "logging.retentionDays must be between 1 and 365".to_string(),
            ));
        }
        self.websocket
            .validate()
            .map_err(SessionServiceError::InvalidConfig)?;
        self.context
            .validate()
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
        self.model
            .validate()
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))
    }

    pub fn resolve_models(
        &self,
        catalog: &ModelCatalog,
    ) -> Result<ModelClientConfig, SessionServiceError> {
        self.resolve_models_at(catalog, None)
    }

    /// Collect `family/modelId` profiles referenced by configured providers that are not
    /// present in `catalog` (so they can be streamed on demand from `config/models/model-catalog.yaml`).
    pub fn missing_catalog_profiles(&self, catalog: &ModelCatalog) -> HashSet<String> {
        self.model.missing_catalog_profiles(catalog)
    }

    /// Stream only the provider-referenced `profile` specs that are absent from `catalog`
    /// out of `config/models/model-catalog.yaml`. Returns empty without opening the file when all
    /// configured models belong to built-in families or `config/models/model-extra.yaml`.
    pub fn referenced_catalog_specs(
        &self,
        catalog: &ModelCatalog,
        root: Option<&Path>,
    ) -> Result<BTreeMap<String, ModelSpec>, SessionServiceError> {
        let missing = self.missing_catalog_profiles(catalog);
        if missing.is_empty() {
            return Ok(BTreeMap::new());
        }
        let Some(path) = resolve_catalog_path(root) else {
            return Ok(BTreeMap::new());
        };
        lookup_profiles_streaming(&path, &missing)
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))
    }

    pub fn resolve_models_at(
        &self,
        catalog: &ModelCatalog,
        root: Option<&Path>,
    ) -> Result<ModelClientConfig, SessionServiceError> {
        let extra_refs = self.referenced_catalog_specs(catalog, root)?;
        let resolved_catalog;
        let effective_catalog = if extra_refs.is_empty() {
            catalog
        } else {
            let mut merged = catalog.clone();
            merged.insert_missing_profiles(extra_refs);
            resolved_catalog = merged;
            &resolved_catalog
        };
        let root = root.map(Path::to_path_buf);
        ModelClientConfig::resolve_with_secret_loader(
            effective_catalog,
            &self.model,
            &self.context,
            move |_, reference| {
                let Some(root) = root.as_deref() else {
                    return Ok(None);
                };
                load_provider_secret(root, reference)
            },
        )
        .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))
    }
}

fn load_provider_secret(root: &Path, reference: &str) -> Result<Option<String>, ModelClientError> {
    if reference.is_empty()
        || reference.contains('/')
        || reference.contains('\\')
        || reference == "."
        || reference == ".."
    {
        return Err(ModelClientError::Config(format!(
            "invalid provider apiKeyRef {reference}"
        )));
    }
    let path = root
        .join("secrets/providers")
        .join(format!("{reference}.secret"));
    let envelope = match std::fs::read(&path) {
        Ok(envelope) => envelope,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => {
            return Err(ModelClientError::Config(format!(
                "read provider secret {}: {error}",
                path.display()
            )));
        }
    };
    let plaintext = dwo_platform::secret::unprotect(&envelope).map_err(|error| {
        ModelClientError::Config(format!(
            "decrypt provider secret {}: {error}",
            path.display()
        ))
    })?;
    let key = String::from_utf8(plaintext).map_err(|error| {
        ModelClientError::Config(format!(
            "provider secret {} is not UTF-8: {error}",
            path.display()
        ))
    })?;
    let key = key.trim().to_owned();
    Ok((!key.is_empty()).then_some(key))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_profile_stays_compact_and_resolves_models() {
        let source = include_str!("../profile.full.yaml");
        let config = AgentProfileConfig::from_yaml(source).unwrap();
        let serialized = serde_saphyr::to_string(&config).unwrap();
        let expected: serde_json::Value = serde_saphyr::from_str(source).unwrap();
        assert_eq!(
            serde_saphyr::from_str::<serde_json::Value>(&serialized).unwrap(),
            expected
        );
        assert_eq!(AgentProfileConfig::from_yaml(&serialized).unwrap(), config);
        let models = config.resolve_models(&ModelCatalog::default()).unwrap();
        assert_eq!(models.default_model, None);
        assert!(models.providers.is_empty());
        assert!(models.models.is_empty());
        assert_eq!(
            config.websocket.socket_addr().unwrap().to_string(),
            "127.0.0.1:7878"
        );
        assert_eq!(config.context.compaction_trigger_ratio, 0.7);
        assert!(!serialized.contains("baseUrl: null"));
    }

    #[test]
    fn load_profile_keeps_empty_providers_without_injecting_presets() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(
            root.path().join(".agents/SYSTEM.md"),
            "You are a coding agent.",
        )
        .unwrap();
        std::fs::write(
            root.path().join("profile.yaml"),
            include_str!("../profile.full.yaml"),
        )
        .unwrap();

        let loaded = load_profile(root.path()).unwrap();
        assert!(loaded.config.model.providers.is_empty());
        assert!(loaded.config.model.default.is_none());
        assert!(loaded.config.model.subagent.is_none());
        assert!(loaded.models.providers.is_empty());
        assert!(loaded.models.models.is_empty());
        assert!(loaded.models.default_model.is_none());
    }

    #[test]
    fn websocket_preserves_only_builtin_channel_ids_on_upgrade() {
        let config: WebsocketConfig = serde_saphyr::from_str(
            "public:\n  enabled: true\n  plugins: [opentunnel, builtin-iroh, builtin-iroh, builtin-easytier]\n",
        ).unwrap();
        let value = serde_json::to_value(&config).unwrap();
        assert_eq!(
            value["public"],
            serde_json::json!({
                "enabled": true, "channels": ["builtin-iroh", "builtin-easytier"]
            })
        );
    }

    #[test]
    fn websocket_modes_resolve_and_reject_invalid_config() {
        for (source, expected) in [
            ("{}", "127.0.0.1:7878"),
            ("enabled: true\nmode: lan\nport: 9000", "0.0.0.0:9000"),
            ("mode: local\nport: 9001", "127.0.0.1:9001"),
        ] {
            let config: WebsocketConfig = serde_saphyr::from_str(source).unwrap();
            config.validate().unwrap();
            assert_eq!(config.socket_addr().unwrap().to_string(), expected);
            let value = serde_json::to_value(&config).unwrap();
            assert!(value.get("url").is_none() && value.get("bind").is_none());
            assert_eq!(
                serde_json::from_value::<WebsocketConfig>(value).unwrap(),
                config
            );
        }
        for source in [
            "port: 0",
            "port: 65536",
            "port: -1",
            "mode: public",
            "url: 127.0.0.1:7878",
            "bind: 127.0.0.1",
            "tls: {certPath: cert.pem, keyPath: key.pem}",
        ] {
            let config = serde_saphyr::from_str::<WebsocketConfig>(source);
            assert!(
                config.is_err() || config.unwrap().validate().is_err(),
                "{source}"
            );
        }
    }

    #[test]
    fn profile_rejects_invalid_log_retention() {
        let error = AgentProfileConfig::from_yaml(
            r#"
policyMode: confirm
logging:
  retentionDays: 0
model:
  default:
    model: deepseek/deepseek-v4-pro
  providers:
    deepseek:
"#,
        )
        .unwrap_err();

        assert!(error.to_string().contains("logging.retentionDays"));
    }

    #[test]
    fn load_profile_merges_custom_model_families() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::create_dir_all(root.path().join("config/models")).unwrap();
        std::fs::write(
            root.path().join(".agents/SYSTEM.md"),
            "You are a coding agent.",
        )
        .unwrap();
        std::fs::write(
            root.path().join("config/models/model-extra.yaml"),
            r#"
families:
  minimax:
    models:
      minimax-m2.5:
        contextWindowTokens: 200000
        maxOutputTokens: 32000
"#,
        )
        .unwrap();
        std::fs::write(
            root.path().join("profile.yaml"),
            r#"
policyMode: confirm
model:
  default:
    model: gateway/minimax-m2.5
  providers:
    gateway:
      baseUrl: https://gateway.example.com/v1
      enabled: true
      models:
        "MiniMax M2.5":
          modelId: minimax-m2.5
          profile: minimax/minimax-m2.5
"#,
        )
        .unwrap();

        let loaded = load_profile(root.path()).unwrap();
        assert_eq!(
            loaded.models.default_model.as_deref(),
            Some("gateway/minimax-m2.5")
        );
        assert_eq!(
            loaded.models.models["gateway/minimax-m2.5"].model_name,
            "MiniMax M2.5"
        );
    }

    #[test]
    fn profile_resolves_external_skill_dirs_and_disabled_skills() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::create_dir_all(root.path().join("config/models")).unwrap();
        std::fs::write(
            root.path().join(".agents/SYSTEM.md"),
            "You are a coding agent.",
        )
        .unwrap();
        std::fs::write(
            root.path().join("config/models/model-extra.yaml"),
            r#"
families:
  deepseek:
    models:
      deepseek-v4-pro:
        contextWindowTokens: 1000000
        maxOutputTokens: 384000
"#,
        )
        .unwrap();
        // The absolute entry must be absolute on the host running the test.
        let absolute_skills = if cfg!(windows) {
            "C:/Users/example/shared-skills"
        } else {
            "/opt/example/shared-skills"
        };
        std::fs::write(
            root.path().join("profile.yaml"),
            format!(
                r#"
policyMode: confirm
externalSkillsDirs:
  - {absolute_skills}
  - team-skills
disabledSkills:
  - managed:demo
model:
  default:
    model: deepseek/deepseek-v4-pro
  providers:
    deepseek:
      baseUrl: https://api.deepseek.com
      enabled: true
      models:
        - deepseek/deepseek-v4-pro
"#
            ),
        )
        .unwrap();

        let loaded = load_profile(root.path()).unwrap();
        assert_eq!(loaded.external_skill_dirs.len(), 2);
        assert_eq!(
            loaded.external_skill_dirs[0],
            PathBuf::from(absolute_skills)
        );
        assert!(loaded.external_skill_dirs[1].is_absolute());
        assert!(loaded.disabled_skills.contains("managed:demo"));
    }

    #[test]
    fn provider_extra_loads_from_providers_dir() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::create_dir_all(root.path().join("config/models")).unwrap();
        std::fs::create_dir_all(root.path().join("config/providers")).unwrap();
        std::fs::write(
            root.path().join(".agents/SYSTEM.md"),
            "You are a coding agent.",
        )
        .unwrap();
        std::fs::write(
            root.path().join("config/models/model-extra.yaml"),
            r#"
families:
  deepseek:
    models:
      deepseek-v4-pro:
        contextWindowTokens: 1000000
        maxOutputTokens: 384000
"#,
        )
        .unwrap();
        std::fs::write(
            root.path().join("profile.yaml"),
            r#"
policyMode: confirm
model:
  default:
    model: gateway/ds-v4
"#,
        )
        .unwrap();
        std::fs::write(
            root.path().join("config/providers/provider-extra.yaml"),
            r#"
providers:
  gateway:
    baseUrl: https://gateway.example.com/v1
    enabled: true
    models:
      "DeepSeek V4":
        modelId: ds-v4
        profile: deepseek/deepseek-v4-pro
"#,
        )
        .unwrap();

        let loaded = load_profile(root.path()).unwrap();
        assert_eq!(
            loaded.models.default_model.as_deref(),
            Some("gateway/ds-v4")
        );
        assert_eq!(
            loaded.models.providers["gateway"].base_url,
            "https://gateway.example.com/v1"
        );
    }
}
