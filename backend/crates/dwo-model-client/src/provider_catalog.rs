//! Disk-backed provider preset catalog (`config/providers/provider-catalog.yaml`)
//! and user provider overrides (`config/providers/provider-extra.yaml`).
//!
//! Mirrors `config/models/model-catalog.yaml` + `config/models/model-extra.yaml`:
//! - `provider-catalog.yaml` is shipped under `<install>/resources/providers/provider-catalog.yaml`,
//!   seeded into `<profile>/config/providers/provider-catalog.yaml`, and upgraded on app updates
//!   when its `schemaVersion` or `updatedAt` is strictly newer. All catalog entries default to
//!   `enabled: false`.
//! - `provider-extra.yaml` holds every user-configured, modified, enabled, disabled, or custom
//!   provider in full.

use std::fs::File;
use std::io::BufReader;
use std::path::{Path, PathBuf};

use indexmap::IndexMap;
use serde::{Deserialize, Serialize};

use crate::ModelClientError;
use crate::catalog_store::{bundled_resource_dirs, read_catalog_header, should_seed};
use crate::config::{AgentProviderConfig, validate_identifier};

pub const PROVIDER_CATALOG_SCHEMA_VERSION: u32 = 1;
/// Relative path of the factory-bundled provider catalog inside `<install>/resources/`.
pub const BUNDLED_PROVIDER_CATALOG_REL_PATH: &str = "providers/provider-catalog.yaml";
/// Relative path of the active provider catalog inside `<profile>/`.
pub const PROVIDER_CATALOG_REL_PATH: &str = "config/providers/provider-catalog.yaml";
/// Relative path of user-managed providers inside `<profile>/`.
pub const PROVIDER_EXTRA_REL_PATH: &str = "config/providers/provider-extra.yaml";

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProviderCatalogMetadata {
    #[serde(default)]
    pub schema_version: u32,
    #[serde(default)]
    pub updated_at: String,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProviderCatalogFile {
    #[serde(default)]
    pub schema_version: u32,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub updated_at: String,
    #[serde(default)]
    pub providers: IndexMap<String, AgentProviderConfig>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ProviderExtraFile {
    #[serde(default)]
    providers: IndexMap<String, AgentProviderConfig>,
}

/// Locate the factory-bundled `providers/provider-catalog.yaml` relative to the executable
/// or `DWO_RESOURCES_DIR`, if available on disk.
pub fn locate_bundled_provider_catalog_path() -> Option<PathBuf> {
    bundled_resource_dirs()
        .map(|dir| dir.join(BUNDLED_PROVIDER_CATALOG_REL_PATH))
        .find(|p| p.is_file())
}

/// Resolve the active provider catalog file for a profile:
/// `<profile>/config/providers/provider-catalog.yaml` if present,
/// falling back to the factory-bundled snapshot.
pub fn resolve_provider_catalog_path(profile_root: Option<&Path>) -> Option<PathBuf> {
    if let Some(root) = profile_root {
        let local = root.join(PROVIDER_CATALOG_REL_PATH);
        if local.is_file() {
            return Some(local);
        }
    }
    locate_bundled_provider_catalog_path()
}

/// Read only the header lines preceding `providers:`.
pub fn read_provider_catalog_metadata(
    path: &Path,
) -> Result<Option<ProviderCatalogMetadata>, ModelClientError> {
    read_catalog_header(path, "providers:", 32, 4096)
}

pub fn should_seed_provider_catalog(bundled_path: &Path, dst_path: &Path) -> bool {
    should_seed(bundled_path, dst_path, |path| {
        let meta = read_provider_catalog_metadata(path).ok()??;
        Some((meta.schema_version, meta.updated_at))
    })
}

/// Read provider presets from a `provider-catalog.yaml` file.
/// Catalog entries always have `enabled = false` at load time.
pub fn read_provider_catalog(
    path: impl AsRef<Path>,
) -> Result<IndexMap<String, AgentProviderConfig>, ModelClientError> {
    let path = path.as_ref();
    if !path.is_file() {
        return Ok(IndexMap::new());
    }
    let metadata = std::fs::metadata(path).map_err(|error| {
        ModelClientError::config(format!("stat provider catalog {}: {error}", path.display()))
    })?;
    if metadata.len() == 0 {
        return Ok(IndexMap::new());
    }
    let file = File::open(path).map_err(|error| {
        ModelClientError::config(format!("open provider catalog {}: {error}", path.display()))
    })?;
    let reader = BufReader::with_capacity(16 * 1024, file);
    let parsed: Option<ProviderCatalogFile> =
        serde_saphyr::from_reader(reader).map_err(|error| {
            ModelClientError::config(format!(
                "parse provider catalog {}: {error}",
                path.display()
            ))
        })?;
    let mut providers = parsed.map(|f| f.providers).unwrap_or_default();
    for (id, provider) in &mut providers {
        validate_identifier(id, "provider catalog id")?;
        provider.enabled = false;
        provider.validate(id)?;
    }
    Ok(providers)
}

/// Resolve and read `config/providers/provider-catalog.yaml` for `profile_root`
/// (falling back to the bundled snapshot if not yet seeded).
pub fn read_provider_catalog_at(
    profile_root: Option<&Path>,
) -> Result<IndexMap<String, AgentProviderConfig>, ModelClientError> {
    let Some(path) = resolve_provider_catalog_path(profile_root) else {
        return Ok(IndexMap::new());
    };
    read_provider_catalog(path)
}

/// Read user-configured / modified / custom providers from `config/providers/provider-extra.yaml`.
/// Missing or empty files return an empty map.
pub fn read_extra_providers(
    path: impl AsRef<Path>,
) -> Result<IndexMap<String, AgentProviderConfig>, ModelClientError> {
    let path = path.as_ref();
    if !path.exists() {
        return Ok(IndexMap::new());
    }
    if !path.is_file() {
        return Err(ModelClientError::config(format!(
            "provider extra path is not a file: {}",
            path.display()
        )));
    }
    let metadata = std::fs::metadata(path).map_err(|error| {
        ModelClientError::config(format!("stat provider extra {}: {error}", path.display()))
    })?;
    if metadata.len() == 0 {
        return Ok(IndexMap::new());
    }
    let file = File::open(path).map_err(|error| {
        ModelClientError::config(format!("open provider extra {}: {error}", path.display()))
    })?;
    let reader = BufReader::with_capacity(16 * 1024, file);
    let parsed: Option<ProviderExtraFile> = serde_saphyr::from_reader(reader).map_err(|error| {
        ModelClientError::config(format!("parse provider extra {}: {error}", path.display()))
    })?;
    let mut providers = parsed.map(|file| file.providers).unwrap_or_default();
    for (id, provider) in &mut providers {
        validate_identifier(id, "provider id")?;
        if provider
            .api_key
            .as_deref()
            .is_some_and(|key| !key.trim().is_empty())
        {
            provider.api_key_env = None;
        }
        provider.validate(id)?;
    }
    Ok(providers)
}

/// Serialize user providers for `config/providers/provider-extra.yaml`.
pub fn serialize_extra_providers(
    providers: &IndexMap<String, AgentProviderConfig>,
) -> Result<Vec<u8>, ModelClientError> {
    let payload = ProviderExtraFile {
        providers: providers.clone(),
    };
    let mut text = serde_saphyr::to_string(&payload)
        .map_err(|error| ModelClientError::config(format!("serialize provider extra: {error}")))?;
    if !text.ends_with('\n') {
        text.push('\n');
    }
    Ok(text.into_bytes())
}

/// Probe environment variables declared by `provider-catalog.yaml` presets once (used during
/// initial profile setup / onboarding) and return the presets whose `apiKeyEnv` is currently
/// populated in the environment, marked `enabled: true`.
pub fn probe_env_providers_from_catalog(
    catalog: &IndexMap<String, AgentProviderConfig>,
) -> IndexMap<String, AgentProviderConfig> {
    let mut detected = IndexMap::new();
    for (id, preset) in catalog {
        let Some(env_name) = preset
            .api_key_env
            .as_deref()
            .map(str::trim)
            .filter(|name| !name.is_empty())
        else {
            continue;
        };
        if crate::is_api_key_env_set(env_name) {
            let mut active = preset.clone();
            active.enabled = true;
            detected.insert(id.clone(), active);
        }
    }
    detected
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrips_provider_catalog_and_extra() {
        let dir = tempfile::tempdir().unwrap();
        let cat_path = dir.path().join("provider-catalog.yaml");
        std::fs::write(
            &cat_path,
            r#"schemaVersion: 1
updatedAt: "2026-12-09T00:00:00Z"
providers:
  deepseek:
    displayName: DeepSeek
    baseUrl: https://api.deepseek.com
    apiKeyEnv: DEEPSEEK_API_KEY
    hostedTools: [deepseek_web_search, deepseek_read_url]
    imageFileUrl: https://api.deepseek.com/files
    models:
      DeepSeek V4 Pro:
        modelId: deepseek-v4-pro
        profile: deepseek/deepseek-v4-pro
        hostedTools: []
      DeepSeek V4.1 Flash:
        modelId: deepseek-v4.1-flash
        profile: deepseek/deepseek-v4.1-flash
  ollama:
    displayName: Ollama
    baseUrl: http://127.0.0.1:11434/v1
    models: []
"#,
        )
        .unwrap();

        let meta = read_provider_catalog_metadata(&cat_path)
            .unwrap()
            .expect("metadata");
        assert_eq!(meta.schema_version, 1);
        assert_eq!(meta.updated_at, "2026-12-09T00:00:00Z");

        let catalog = read_provider_catalog(&cat_path).unwrap();
        assert_eq!(catalog.len(), 2);
        let ds = &catalog["deepseek"];
        assert!(!ds.enabled);
        assert_eq!(
            ds.hosted_tools,
            vec!["deepseek_web_search", "deepseek_read_url"]
        );
        assert_eq!(
            ds.image_file_url.as_deref(),
            Some("https://api.deepseek.com/files")
        );
        assert_eq!(ds.models.len(), 2);
        assert_eq!(
            ds.models["DeepSeek V4 Pro"].profile.as_deref(),
            Some("deepseek/deepseek-v4-pro")
        );
        assert_eq!(ds.models["DeepSeek V4 Pro"].hosted_tools, Some(vec![]));
        assert!(catalog["ollama"].models.is_empty());

        let mut extra = IndexMap::new();
        let mut custom = ds.clone();
        custom.enabled = true;
        custom.api_key_env = None;
        custom.api_key_ref = Some("deepseek".to_string());
        extra.insert("deepseek".to_string(), custom);

        let bytes = serialize_extra_providers(&extra).unwrap();
        let extra_path = dir.path().join("provider-extra.yaml");
        std::fs::write(&extra_path, &bytes).unwrap();
        let loaded = read_extra_providers(&extra_path).unwrap();
        assert_eq!(loaded, extra);
        assert!(loaded["deepseek"].enabled);
    }

    #[test]
    fn bundled_model_and_provider_catalogs_are_consistent_and_pure() {
        let repo_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
        let model_catalog_path = repo_root.join("resources/models/model-catalog.yaml");
        let provider_catalog_path = repo_root.join("resources/providers/provider-catalog.yaml");
        assert!(
            model_catalog_path.is_file(),
            "missing {}",
            model_catalog_path.display()
        );
        assert!(
            provider_catalog_path.is_file(),
            "missing {}",
            provider_catalog_path.display()
        );

        let model_meta = crate::read_catalog_metadata(&model_catalog_path)
            .unwrap()
            .expect("model catalog metadata");
        assert_eq!(
            model_meta.schema_version,
            crate::MODEL_CATALOG_SCHEMA_VERSION
        );
        assert!(model_meta.model_count > 100);

        let families =
            crate::summarize_catalog_families_streaming(&model_catalog_path, None).unwrap();
        let allowed: std::collections::HashSet<&str> =
            crate::FIRST_PARTY_VENDORS.iter().copied().collect();
        for summary in &families {
            assert!(
                allowed.contains(summary.family.as_str()),
                "unexpected non-first-party family in bundled model-catalog.yaml: {}",
                summary.family
            );
        }

        let providers = read_provider_catalog(&provider_catalog_path).unwrap();
        assert!(!providers.is_empty());
        let deepseek = &providers["deepseek"];
        assert_eq!(
            deepseek.models["DeepSeek V4 Pro"].hosted_tools,
            Some(vec![]),
            "V4 Pro must explicitly disable the provider's online tools"
        );
        assert_eq!(
            deepseek.models["DeepSeek V4.1 Flash"].hosted_tools, None,
            "Flash continues to inherit DeepSeek's online tools"
        );
        let mut referenced_profiles = std::collections::HashSet::new();
        for (id, provider) in &providers {
            assert!(
                !provider.enabled,
                "bundled provider preset {id} must default to enabled: false"
            );
            assert!(
                provider
                    .base_url
                    .as_deref()
                    .is_some_and(|u| !u.trim().is_empty()),
                "bundled provider preset {id} is missing baseUrl"
            );
            for entry in provider.models.values() {
                if let Some(profile) = entry.profile.as_deref() {
                    referenced_profiles.insert(profile.to_string());
                }
            }
        }
        // Every first-party vendor preset must bind real vendor models (never empty `models: []`).
        for first_party in [
            "deepseek",
            "openai",
            "anthropic",
            "meta",
            "moonshot",
            "moonshot-intl",
            "moonshot-coding",
            "moonshot-coding-intl",
            "qwen",
            "qwen-intl",
            "qwen-us",
            "zhipu",
            "zhipu-coding",
            "zhipu-intl",
            "zhipu-coding-intl",
            "tencent",
            "tencent-intl",
            "minimax",
            "minimax-intl",
            "stepfun",
            "stepfun-plan",
            "stepfun-intl",
            "stepfun-plan-intl",
            "xiaomi",
            "xiaomi-plan",
            "xiaomi-plan-intl",
            "xiaomi-plan-eu",
            "xai",
            "volcengine",
            "volcengine-coding",
            "volcengine-intl",
            "volcengine-coding-intl",
            "mistral",
        ] {
            assert!(
                !providers[first_party].models.is_empty(),
                "first-party provider preset {first_party} must not have empty models"
            );
        }

        let found =
            crate::lookup_profiles_streaming(&model_catalog_path, &referenced_profiles).unwrap();
        let missing: Vec<&String> = referenced_profiles
            .iter()
            .filter(|p| !found.contains_key(p.as_str()))
            .collect();
        assert!(
            missing.is_empty(),
            "bundled provider-catalog.yaml references profiles missing from model-catalog.yaml: {missing:?}"
        );
    }
}
