//! Unified profile configuration store, fingerprinting, persistence, and live reload.
//!
//! Combines disk I/O serialization, file fingerprinting, in-memory `RuntimeProfile`
//! snapshots, and the serialized read/validate/stage/commit/notify settings pipeline
//! so `profile.yaml` and `config/models/model-extra.yaml` are parsed once on startup.

use std::collections::{BTreeMap, HashMap};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, RwLock, RwLockReadGuard};
use std::time::SystemTime;

use anyhow::{Context, Result};
use dwo_agent_service::{
    AgentProfileConfig, AgentProviderConfig, LoadedAgentProfile, ModelCatalog, SessionLlmSettings,
};
use dwo_channel_api::ChannelKind;
use dwo_protocol::{ReasoningOption, SessionModelOption};
use dwo_tools::SessionMode;
use indexmap::IndexMap;
use serde_json::{Map, Value, json};
use tokio::sync::{Mutex, MutexGuard};

use super::{AvailableModel, AvailableModelCapabilities, Host};

type FileFingerprint = (u64, Option<SystemTime>, u64);

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ConfigFingerprint {
    pub profile: u64,
    pub provider_secrets: u64,
    pub models: u64,
    pub prompts: u64,
    pub skills: u64,
    pub hooks: u64,
}

#[derive(Clone)]
pub(crate) struct RuntimeProfile {
    pub(crate) catalog: Arc<ModelCatalog>,
    pub(crate) custom_families: Vec<String>,
    pub(crate) custom_models: BTreeMap<String, Vec<String>>,
    pub(crate) prompts: BTreeMap<String, String>,
    pub(crate) source: ConfigFingerprint,
    pub(crate) config: AgentProfileConfig,
    pub(crate) model_options: Vec<SessionModelOption>,
    pub(crate) model_config: dwo_agent_service::ModelClientConfig,
    pub(crate) available_models: Vec<AvailableModel>,
    /// Resolved `model.subagent` defaults for new subsessions.
    pub(crate) subagent: Option<SessionLlmSettings>,
}

impl RuntimeProfile {
    pub(crate) fn from_loaded(
        source: ConfigFingerprint,
        loaded: &LoadedAgentProfile,
        catalog: Arc<ModelCatalog>,
        custom_families: Vec<String>,
        custom_models: BTreeMap<String, Vec<String>>,
        prompts: BTreeMap<String, String>,
    ) -> Self {
        Self {
            source,
            catalog,
            custom_families,
            custom_models,
            prompts,
            config: loaded.config.clone(),
            model_config: loaded.models.clone(),
            model_options: loaded
                .models
                .models
                .iter()
                .map(|(id, model)| SessionModelOption {
                    id: id.clone(),
                    name: model.model_name.clone(),
                    provider: model.provider.clone(),
                    reasoning: model
                        .reasoning
                        .efforts
                        .iter()
                        .map(|effort| ReasoningOption {
                            id: effort.as_str().to_string(),
                            name: effort.display_name().to_string(),
                        })
                        .collect(),
                    default_reasoning: model.reasoning.default.as_str().to_string(),
                })
                .collect(),
            available_models: loaded
                .models
                .models
                .iter()
                .map(|(id, model)| {
                    let mut hosted_tools = model
                        .hosted_tools
                        .iter()
                        .filter_map(|tool| {
                            tool.get("type").and_then(Value::as_str).map(str::to_owned)
                        })
                        .collect::<Vec<_>>();
                    hosted_tools.sort();
                    hosted_tools.dedup();
                    AvailableModel {
                        id: id.clone(),
                        name: model.model_name.clone(),
                        provider: model.provider.clone(),
                        capabilities: AvailableModelCapabilities {
                            image: model.capabilities.image,
                            audio: model.capabilities.audio,
                            video: model.capabilities.video,
                            image_file_url: model.image_file_url.clone(),
                            // Compatibility metadata, no longer configurable.
                            tool_calls: true,
                            hosted_tools,
                        },
                        reasoning: model
                            .reasoning
                            .efforts
                            .iter()
                            .map(|effort| ReasoningOption {
                                id: effort.as_str().to_string(),
                                name: effort.display_name().to_string(),
                            })
                            .collect(),
                        default_reasoning: model.reasoning.default.as_str().to_string(),
                    }
                })
                .collect(),
            subagent: loaded.models.subagent.as_ref().map(|subagent| {
                SessionLlmSettings::new(subagent.model.clone(), subagent.reasoning.clone())
            }),
        }
    }

    pub(crate) fn defaults(&self) -> (String, Option<String>, SessionMode) {
        (
            self.config
                .model
                .default
                .as_ref()
                .map(|default| default.model.clone())
                .unwrap_or_default(),
            self.config
                .model
                .default
                .as_ref()
                .and_then(|default| default.reasoning.clone()),
            self.config.policy_mode,
        )
    }
}

struct CatalogState {
    catalog: Arc<ModelCatalog>,
    custom_families: Vec<String>,
    custom_models: BTreeMap<String, Vec<String>>,
}

/// The single read/write/reload boundary for profile-owned configuration.
pub(crate) struct ProfileStore {
    root: PathBuf,
    path: PathBuf,
    io_lock: Mutex<()>,
    reload_lock: Mutex<()>,
    fingerprints: Arc<std::sync::Mutex<HashMap<PathBuf, FileFingerprint>>>,
    state: RwLock<RuntimeProfile>,
}

impl ProfileStore {
    /// Load `profile.yaml`, `config/providers/*.yaml`, `config/models/model-extra.yaml`,
    /// and `.agents/*.md` once on daemon startup.
    pub(crate) fn load(root: PathBuf) -> Result<(Self, LoadedAgentProfile)> {
        let path = root.join("profile.yaml");
        let fingerprints = Arc::new(std::sync::Mutex::new(HashMap::new()));
        let config = AgentProfileConfig::load(&root)?;
        let catalog_state = load_catalog_state(&root)?;
        let loaded = LoadedAgentProfile::from_config_and_catalog(
            root.clone(),
            config,
            &catalog_state.catalog,
        )?;
        let source = fingerprint_at(&root, &path, &fingerprints)?;
        let prompts = read_prompts_at(&root)?;
        let runtime = RuntimeProfile::from_loaded(
            source,
            &loaded,
            catalog_state.catalog,
            catalog_state.custom_families,
            catalog_state.custom_models,
            prompts,
        );
        let store = Self {
            root,
            path,
            io_lock: Mutex::new(()),
            reload_lock: Mutex::new(()),
            fingerprints,
            state: RwLock::new(runtime),
        };
        Ok((store, loaded))
    }

    pub(crate) fn read(&self) -> RwLockReadGuard<'_, RuntimeProfile> {
        self.state.read().expect("profile lock poisoned")
    }

    pub(crate) fn snapshot(&self) -> RuntimeProfile {
        self.read().clone()
    }

    pub(crate) fn replace(&self, next: RuntimeProfile) {
        *self.state.write().expect("profile lock poisoned") = next;
    }

    pub(crate) async fn lock_reload(&self) -> MutexGuard<'_, ()> {
        self.reload_lock.lock().await
    }

    pub(crate) fn profile_fingerprint(&self) -> Result<u64> {
        profile_fingerprint_at(&self.root, &self.path, &self.fingerprints)
    }

    pub(crate) fn fingerprint(&self) -> Result<ConfigFingerprint> {
        fingerprint_at(&self.root, &self.path, &self.fingerprints)
    }

    /// Watch notifications invalidate even when an editor preserves file metadata.
    pub(crate) fn invalidator(&self) -> impl Fn(&[PathBuf]) + Send + 'static {
        let cache = self.fingerprints.clone();
        move |paths| {
            cache
                .lock()
                .expect("fingerprint lock poisoned")
                .retain(|cached, _| !paths.iter().any(|path| cached.starts_with(path)));
        }
    }

    /// Fingerprints bracket the read so a concurrent editor cannot tag stale data
    /// with a newer file revision. The caller owns `reload_lock` throughout.
    pub(crate) fn read_latest(&self) -> Result<RuntimeProfile> {
        for _ in 0..3 {
            let source = self.fingerprint()?;
            let mut current = self.snapshot();
            if current.source == source {
                return Ok(current);
            }
            let config = AgentProfileConfig::load(&self.root)?;
            let (catalog, custom_families, custom_models) =
                if source.models == current.source.models {
                    (
                        current.catalog.clone(),
                        current.custom_families.clone(),
                        current.custom_models.clone(),
                    )
                } else {
                    let loaded = load_catalog_state(&self.root)?;
                    (loaded.catalog, loaded.custom_families, loaded.custom_models)
                };
            let prompts = if source.prompts == current.source.prompts {
                current.prompts.clone()
            } else {
                read_prompts_at(&self.root)?
            };
            let models = if config.model == current.config.model
                && config.context == current.config.context
                && catalog == current.catalog
                && source.models == current.source.models
                && source.provider_secrets == current.source.provider_secrets
            {
                current.model_config.clone()
            } else {
                config.resolve_models_at(&catalog, Some(&self.root))?
            };
            if source != self.fingerprint()? {
                continue;
            }
            if models == current.model_config {
                current.source = source;
                current.config = config;
                current.catalog = catalog;
                current.custom_families = custom_families;
                current.custom_models = custom_models;
                current.prompts = prompts;
                return Ok(current);
            }
            let loaded = LoadedAgentProfile::from_resolved(self.root.clone(), config, models);
            return Ok(RuntimeProfile::from_loaded(
                source,
                &loaded,
                catalog,
                custom_families,
                custom_models,
                prompts,
            ));
        }
        anyhow::bail!("settings files kept changing during reload; retry after the editor finishes")
    }

    /// Persist only the changed portion (`profile.yaml`, `config/providers/provider-extra.yaml`, or both).
    pub(crate) async fn persist_config_diff(
        &self,
        before: &AgentProfileConfig,
        after: &AgentProfileConfig,
    ) -> Result<u64> {
        let providers_changed = before.model.providers != after.model.providers;
        if !providers_changed {
            return self.save_profile_only(after).await;
        }
        let mut before_body = before.clone();
        before_body.model.providers.clear();
        let mut after_body = after.clone();
        after_body.model.providers.clear();
        let body_changed = before_body != after_body;
        if !body_changed {
            return self.save_providers_only(&after.model.providers).await;
        }
        self.save(after).await
    }

    /// Write only `profile.yaml` without touching `config/providers/provider-extra.yaml`.
    pub(crate) async fn save_profile_only(&self, config: &AgentProfileConfig) -> Result<u64> {
        let _guard = self.io_lock.lock().await;
        let mut profile = config.clone();
        profile.model.providers.clear();
        let mut source = serde_saphyr::to_string(&profile)?;
        if !source.ends_with('\n') {
            source.push('\n');
        }
        dwo_platform::atomic_file::write_private(&self.path, source.into_bytes()).await?;
        self.invalidate_path(&self.path);
        self.profile_fingerprint()
    }

    /// Write or remove `config/providers/provider-extra.yaml` without touching `profile.yaml`.
    pub(crate) async fn save_providers_only(
        &self,
        providers: &IndexMap<String, AgentProviderConfig>,
    ) -> Result<u64> {
        let _guard = self.io_lock.lock().await;
        self.write_providers(providers).await?;
        self.profile_fingerprint()
    }

    /// Persist `profile.yaml` and `config/providers/provider-extra.yaml`.
    pub(crate) async fn save(&self, config: &AgentProfileConfig) -> Result<u64> {
        let _guard = self.io_lock.lock().await;
        let mut profile = config.clone();
        let providers = std::mem::take(&mut profile.model.providers);
        self.write_providers(&providers).await?;
        let mut source = serde_saphyr::to_string(&profile)?;
        if !source.ends_with('\n') {
            source.push('\n');
        }
        let existing = tokio::fs::read(&self.path).await.ok();
        if existing.as_deref() != Some(source.as_bytes()) {
            dwo_platform::atomic_file::write_private(&self.path, source.into_bytes()).await?;
            self.invalidate_path(&self.path);
        }
        self.profile_fingerprint()
    }

    fn invalidate_path(&self, path: &Path) {
        self.fingerprints
            .lock()
            .expect("fingerprint lock poisoned")
            .remove(path);
    }

    async fn write_providers(
        &self,
        providers: &IndexMap<String, AgentProviderConfig>,
    ) -> Result<()> {
        let path = self.root.join(dwo_agent_service::PROVIDER_EXTRA_FILE);
        if providers.is_empty() {
            if path.exists() {
                let _ = tokio::fs::remove_file(&path).await;
                self.invalidate_path(&path);
            }
            return Ok(());
        }
        if let Some(parent) = path.parent() {
            tokio::fs::create_dir_all(parent).await?;
        }
        let bytes = dwo_agent_service::serialize_extra_providers(providers)?;
        let existing = tokio::fs::read(&path).await.ok();
        if existing.as_deref() != Some(bytes.as_slice()) {
            dwo_platform::atomic_file::write_private(&path, bytes).await?;
            self.invalidate_path(&path);
        }
        Ok(())
    }

    pub(crate) async fn write_resource<F>(
        &self,
        path: &Path,
        bytes: Vec<u8>,
        validate: F,
    ) -> Result<()>
    where
        F: FnOnce(&[u8]) -> Result<()>,
    {
        self.ensure_managed_path(path)?;
        let _guard = self.io_lock.lock().await;
        validate(&bytes)?;
        if let Some(parent) = path.parent() {
            tokio::fs::create_dir_all(parent).await?;
        }
        dwo_platform::atomic_file::write(path, bytes).await?;
        Ok(())
    }

    pub(crate) async fn remove_resource_file(&self, path: &Path) -> Result<bool> {
        self.ensure_managed_path(path)?;
        let _guard = self.io_lock.lock().await;
        if !path.is_file() {
            return Ok(false);
        }
        tokio::fs::remove_file(path).await?;
        Ok(true)
    }

    pub(crate) async fn remove_resource_dir(&self, path: &Path) -> Result<bool> {
        self.ensure_managed_path(path)?;
        let _guard = self.io_lock.lock().await;
        if !path.is_dir() {
            return Ok(false);
        }
        tokio::fs::remove_dir_all(path).await?;
        Ok(true)
    }

    fn ensure_managed_path(&self, path: &Path) -> Result<()> {
        let relative = path.strip_prefix(&self.root).with_context(|| {
            format!("resource path escapes Host config root: {}", path.display())
        })?;
        anyhow::ensure!(
            !relative.as_os_str().is_empty(),
            "Host config root is not a resource"
        );
        anyhow::ensure!(
            relative
                .components()
                .all(|component| matches!(component, Component::Normal(_))),
            "resource path contains an invalid component: {}",
            path.display()
        );
        Ok(())
    }
}

/// Read `config/models/model-extra.yaml` once and derive the overlay catalog,
/// `custom_families`, and `custom_models` together.
fn load_catalog_state(root: &Path) -> Result<CatalogState> {
    let extra = dwo_agent_service::read_extra_model_families(
        root.join(dwo_agent_service::MODEL_EXTRA_FILE),
    )?;
    let custom_families: Vec<String> = extra.keys().cloned().collect();
    let mut custom_models = BTreeMap::new();
    let mut catalog = ModelCatalog::default();
    for (family, spec) in extra {
        let mut ids: Vec<String> = spec.models.keys().cloned().collect();
        ids.sort();
        if !ids.is_empty() {
            custom_models.insert(family.clone(), ids);
        }
        catalog.merge_family(family, spec)?;
    }
    catalog.validate()?;
    Ok(CatalogState {
        catalog: Arc::new(catalog),
        custom_families,
        custom_models,
    })
}

fn read_prompts_at(root: &Path) -> Result<BTreeMap<String, String>> {
    let mut prompts = BTreeMap::new();
    let dir = root.join(dwo_agent_service::AGENTS_DIR);
    if dir.is_dir() {
        for entry in std::fs::read_dir(dir)? {
            let path = entry?.path();
            if path.is_file() && path.extension().is_some_and(|ext| ext == "md") {
                prompts.insert(
                    path.file_name().unwrap().to_string_lossy().into_owned(),
                    std::fs::read_to_string(path)?,
                );
            }
        }
    }
    Ok(prompts)
}

fn prompts_fingerprint_at(
    root: &Path,
    cache: &std::sync::Mutex<HashMap<PathBuf, FileFingerprint>>,
) -> Result<u64> {
    let dir = root.join(dwo_agent_service::AGENTS_DIR);
    let mut files = Vec::new();
    if dir.is_dir() {
        for entry in std::fs::read_dir(&dir)? {
            let path = entry?.path();
            if path.is_file() && path.extension().is_some_and(|ext| ext == "md") {
                files.push(path);
            }
        }
    }
    files.sort();
    let mut hasher = DefaultHasher::new();
    for path in files {
        path.strip_prefix(root).unwrap_or(&path).hash(&mut hasher);
        hash_file(&path, cache)?.hash(&mut hasher);
    }
    Ok(hasher.finish())
}

fn profile_fingerprint_at(
    root: &Path,
    profile_path: &Path,
    cache: &std::sync::Mutex<HashMap<PathBuf, FileFingerprint>>,
) -> Result<u64> {
    let mut hasher = DefaultHasher::new();
    hash_file(profile_path, cache)?.hash(&mut hasher);
    directory_fingerprint(root, &root.join(dwo_agent_service::PROVIDERS_DIR), cache)?
        .hash(&mut hasher);
    Ok(hasher.finish())
}

fn hooks_fingerprint_at(
    root: &Path,
    cache: &std::sync::Mutex<HashMap<PathBuf, FileFingerprint>>,
) -> Result<u64> {
    let mut hasher = DefaultHasher::new();
    for rel in [
        dwo_agent_service::HOOKS_FILE,
        dwo_agent_service::HOOKS_STATE_FILE,
    ] {
        let path = root.join(rel);
        rel.hash(&mut hasher);
        if path.is_file() {
            1u8.hash(&mut hasher);
            hash_file(&path, cache)?.hash(&mut hasher);
        } else {
            0u8.hash(&mut hasher);
        }
    }
    Ok(hasher.finish())
}

fn fingerprint_at(
    root: &Path,
    profile_path: &Path,
    cache: &std::sync::Mutex<HashMap<PathBuf, FileFingerprint>>,
) -> Result<ConfigFingerprint> {
    Ok(ConfigFingerprint {
        profile: profile_fingerprint_at(root, profile_path, cache)?,
        provider_secrets: directory_fingerprint(root, &root.join("secrets/providers"), cache)?,
        models: directory_fingerprint(root, &root.join(dwo_agent_service::MODELS_DIR), cache)?,
        prompts: prompts_fingerprint_at(root, cache)?,
        skills: directory_fingerprint(root, &root.join(dwo_agent_service::SKILLS_DIR), cache)?,
        hooks: hooks_fingerprint_at(root, cache)?,
    })
}

fn directory_fingerprint(
    root: &Path,
    directory: &Path,
    cache: &std::sync::Mutex<HashMap<PathBuf, FileFingerprint>>,
) -> Result<u64> {
    let mut files = Vec::new();
    collect_files(directory, &mut files)?;
    files.sort();

    let mut hasher = DefaultHasher::new();
    for path in files {
        path.strip_prefix(root).unwrap_or(&path).hash(&mut hasher);
        hash_file(&path, cache)?.hash(&mut hasher);
    }
    Ok(hasher.finish())
}

fn hash_file(
    path: &Path,
    cache: &std::sync::Mutex<HashMap<PathBuf, FileFingerprint>>,
) -> Result<u64> {
    let metadata = std::fs::metadata(path)?;
    let stamp = (metadata.len(), metadata.modified().ok());
    let mut cache = cache.lock().expect("fingerprint lock poisoned");
    if let Some(&(size, modified, hash)) = cache.get(path)
        && (size, modified) == stamp
    {
        return Ok(hash);
    }
    use std::io::Read;
    let mut file = std::fs::File::open(path)
        .with_context(|| format!("read Host configuration {}", path.display()))?;
    let mut hasher = DefaultHasher::new();
    let mut buf = [0_u8; 16 * 1024];
    loop {
        let n = file
            .read(&mut buf)
            .with_context(|| format!("read Host configuration {}", path.display()))?;
        if n == 0 {
            break;
        }
        buf[..n].hash(&mut hasher);
    }
    let hash = hasher.finish();
    if cache.len() >= 4096 {
        cache.clear();
    }
    cache.insert(path.to_path_buf(), (stamp.0, stamp.1, hash));
    Ok(hash)
}

fn collect_files(root: &Path, files: &mut Vec<PathBuf>) -> Result<()> {
    if !root.is_dir() {
        return Ok(());
    }
    for entry in std::fs::read_dir(root)? {
        let entry = entry?;
        let file_type = entry.file_type()?;
        if file_type.is_dir() {
            collect_files(&entry.path(), files)?;
        } else if file_type.is_file() {
            files.push(entry.path());
        }
    }
    Ok(())
}

impl Host {
    pub(crate) fn redacted_providers(
        &self,
        model: &dwo_agent_service::AgentModelConfig,
    ) -> Result<Value> {
        Ok(super::redacted_model_config(model)?["providers"].clone())
    }

    pub(super) fn active_families_value(&self, profile: &RuntimeProfile) -> Result<Value> {
        let mut map = Map::new();
        for family in &profile.custom_families {
            if let Some(spec) = profile.catalog.families.get(family) {
                map.insert(family.clone(), serde_json::to_value(spec)?);
            }
        }
        Ok(Value::Object(map))
    }

    pub(super) async fn reload_profile_if_changed(self: &Arc<Self>) -> Result<bool> {
        let _guard = self.profile.lock_reload().await;
        self.reload_profile_locked().await
    }

    pub(super) async fn reload_profile_locked(self: &Arc<Self>) -> Result<bool> {
        let candidate = self.profile.read_latest()?;
        if self.profile.read().source == candidate.source {
            return Ok(false);
        }
        self.commit_settings(candidate, false).await?;
        Ok(true)
    }

    pub(crate) async fn edit_profile<F>(self: &Arc<Self>, update: F) -> Result<()>
    where
        F: FnOnce(&mut AgentProfileConfig) -> Result<()>,
    {
        let _guard = self.profile.lock_reload().await;
        self.edit_profile_locked(update).await
    }

    /// The caller already holds `profile.lock_reload()` while changing a profile resource.
    pub(super) async fn edit_profile_locked<F>(self: &Arc<Self>, update: F) -> Result<()>
    where
        F: FnOnce(&mut AgentProfileConfig) -> Result<()>,
    {
        let mut candidate = self.profile.read_latest()?;
        let mut config = candidate.config.clone();
        update(&mut config)?;
        config.validate()?;
        let persist = config != candidate.config;
        if persist {
            let models = if config.model == candidate.config.model
                && config.context == candidate.config.context
            {
                candidate.model_config.clone()
            } else if config.model.providers == candidate.config.model.providers {
                // Fast path: only `profile.yaml` preferences changed — update resolved models
                // in-memory without scanning `model-catalog.yaml` or decrypting secrets.
                candidate
                    .model_config
                    .apply_profile_preferences(&config.model, &config.context)?
            } else {
                config.resolve_models_at(&candidate.catalog, Some(&self.profile_root))?
            };
            if models == candidate.model_config {
                candidate.config = config;
            } else {
                let loaded =
                    LoadedAgentProfile::from_resolved(self.profile_root.clone(), config, models);
                candidate = RuntimeProfile::from_loaded(
                    candidate.source,
                    &loaded,
                    candidate.catalog,
                    candidate.custom_families,
                    candidate.custom_models,
                    candidate.prompts,
                );
            }
        }
        self.commit_settings(candidate, persist).await
    }

    async fn commit_settings(
        self: &Arc<Self>,
        mut candidate: RuntimeProfile,
        persist: bool,
    ) -> Result<()> {
        let current = self.profile.snapshot();
        let model_changed = current.model_config != candidate.model_config;
        let service_changed = model_changed
            || current.config.model.subagent != candidate.config.model.subagent
            || current.config.model.title != candidate.config.model.title
            || current.config.model.summary != candidate.config.model.summary
            || current.config.model.title_generation_enabled
                != candidate.config.model.title_generation_enabled
            || current.config.external_skills_dirs != candidate.config.external_skills_dirs
            || current.config.disabled_skills != candidate.config.disabled_skills;
        let channels_changed = ChannelKind::ALL
            .into_iter()
            .filter(|kind| {
                current.config.channels.get(kind.as_str())
                    != candidate.config.channels.get(kind.as_str())
            })
            .collect::<Vec<_>>();
        // Every fallible input check happens before persistence or runtime mutation.
        if current.config.channels != candidate.config.channels {
            self.gateway().validate_config(&candidate.config.channels)?;
        }
        let prepared = if service_changed {
            Some(self.service.prepare_profile(
                LoadedAgentProfile::from_resolved(
                    self.profile_root.clone(),
                    candidate.config.clone(),
                    candidate.model_config.clone(),
                ),
                model_changed,
            )?)
        } else {
            None
        };
        if persist && current.config != candidate.config {
            candidate.source.profile = self
                .profile
                .persist_config_diff(&current.config, &candidate.config)
                .await?;
        }
        let config_patch = object_patch(&public_config(&current), &public_config(&candidate));
        let providers_changed = current.config.model.providers != candidate.config.model.providers
            || current.source.provider_secrets != candidate.source.provider_secrets;
        let models_domain_changed = current.catalog != candidate.catalog
            || current.source.models != candidate.source.models
            || current.custom_families != candidate.custom_families
            || current.custom_models != candidate.custom_models;
        let catalog_refs_val = if providers_changed || models_domain_changed {
            Some(serde_json::to_value(self.all_referenced_catalog_specs(
                &candidate.config,
                &candidate.catalog,
            ))?)
        } else {
            None
        };
        let available_val = (current.available_models != candidate.available_models)
            .then(|| serde_json::to_value(&candidate.available_models))
            .transpose()?;
        let provider_event = if providers_changed {
            let mut body = Map::new();
            insert_patch(
                &mut body,
                "providers",
                &self.redacted_providers(&current.config.model)?,
                &self.redacted_providers(&candidate.config.model)?,
            );
            if let Some(avail) = &available_val {
                body.insert("availableModels".into(), avail.clone());
            }
            body.insert("catalogRefs".into(), catalog_refs_val.clone().unwrap());
            Some(Value::Object(body))
        } else {
            None
        };
        let model_event = if models_domain_changed {
            let mut body = Map::new();
            insert_patch(
                &mut body,
                "families",
                &self.active_families_value(&current)?,
                &self.active_families_value(&candidate)?,
            );
            body.insert(
                "customFamilies".into(),
                serde_json::to_value(&candidate.custom_families)?,
            );
            body.insert(
                "customModels".into(),
                serde_json::to_value(&candidate.custom_models)?,
            );
            body.insert("catalogRefs".into(), catalog_refs_val.unwrap());
            body.insert(
                "catalogModels".into(),
                serde_json::to_value(self.catalog_model_index(None))?,
            );
            body.insert("catalogMeta".into(), self.model_catalog_status_value());
            if let Some(avail) = available_val {
                body.insert("availableModels".into(), avail);
            }
            Some(Value::Object(body))
        } else {
            None
        };
        let prompt_event = if current.prompts != candidate.prompts {
            let mut body = Map::new();
            insert_patch(
                &mut body,
                "prompts",
                &serde_json::to_value(&current.prompts)?,
                &serde_json::to_value(&candidate.prompts)?,
            );
            (!body.is_empty()).then_some(Value::Object(body))
        } else {
            None
        };
        if !channels_changed.is_empty() {
            self.gateway()
                .apply_config(self.clone(), &candidate.config.channels)
                .await?;
        }
        if let Some(prepared) = prepared {
            self.service.apply_profile(prepared);
        }
        let (model, reasoning, mode) = candidate.defaults();
        self.sessions.apply_defaults(
            SessionLlmSettings::new(model, reasoning),
            mode,
            candidate.subagent.clone(),
        );
        if current.config.logging != candidate.config.logging
            && let Err(error) = crate::logging::reload(&candidate.config.logging)
        {
            tracing::warn!(%error, "logging maintenance failed after applying settings");
        }
        let options_changed = current.model_options != candidate.model_options;
        let websocket_changed = current.config.websocket != candidate.config.websocket;
        let skills_changed = current.source.skills != candidate.source.skills
            || current.config.external_skills_dirs != candidate.config.external_skills_dirs
            || current.config.disabled_skills != candidate.config.disabled_skills;
        let hooks_changed = current.source.hooks != candidate.source.hooks;
        self.profile.replace(candidate);
        if options_changed {
            self.service.refresh_config_options().await;
        }
        for channel in channels_changed {
            self.publish_channel_changed(channel).await?;
        }
        if websocket_changed {
            self.events
                .publish("websocket.changed", self.websocket_status_value())
                .await;
        }
        if skills_changed {
            self.events
                .publish("skill.changed", json!({"action": "reload"}))
                .await;
        }
        if hooks_changed {
            self.events
                .publish("hook.changed", json!({"action": "reload"}))
                .await;
        }
        if !config_patch.as_object().expect("config patch").is_empty() {
            self.events.publish("config.changed", config_patch).await;
        }
        if let Some(event) = provider_event {
            self.events.publish("provider.changed", event).await;
        }
        if let Some(event) = model_event {
            self.events.publish("model.changed", event).await;
        }
        if let Some(event) = prompt_event {
            self.events.publish("prompt.changed", event).await;
        }
        Ok(())
    }
}

pub(crate) fn model_selection_value(
    selection: Option<&dwo_agent_service::DefaultModelConfig>,
) -> Value {
    match selection {
        Some(sel) => json!({
            "model": sel.model,
            "reasoning": sel.reasoning,
        }),
        None => Value::Null,
    }
}

pub(crate) fn public_config(profile: &RuntimeProfile) -> Value {
    let config = &profile.config;
    json!({
        "policyMode": config.policy_mode,
        "logging": config.logging,
        "context": {
            "compactionTriggerRatio": config.context.compaction_trigger_ratio,
            "backgroundCompaction": config.context.background_compaction,
            "backgroundCompactionLeadTokens": config.context.background_compaction_lead_tokens,
        },
        "models": {
            "default": model_selection_value(config.model.default.as_ref()),
            "subagent": model_selection_value(config.model.subagent.as_ref()),
            "titleGenerationEnabled": config.model.title_generation_enabled,
            "title": model_selection_value(config.model.title.as_ref()),
            "summary": model_selection_value(config.model.summary.as_ref()),
        },
        "externalSkillsDirs": config.external_skills_dirs,
        "disabledSkills": config.disabled_skills,
    })
}

fn insert_patch(body: &mut Map<String, Value>, key: &str, before: &Value, after: &Value) {
    let patch = object_patch(before, after);
    if !patch.as_object().expect("settings patch").is_empty() {
        body.insert(key.into(), patch);
    }
}

/// Object patches contain changed keys; null removes a provider/family/prompt.
fn object_patch(before: &Value, after: &Value) -> Value {
    let before = before.as_object().expect("settings object");
    let after = after.as_object().expect("settings object");
    let mut patch = Map::new();
    for (key, value) in after {
        if before.get(key) != Some(value) {
            patch.insert(key.clone(), value.clone());
        }
    }
    for key in before.keys() {
        if !after.contains_key(key) {
            patch.insert(key.clone(), Value::Null);
        }
    }
    Value::Object(patch)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::tests::write_test_profile;
    use dwo_agent_service::{EndpointId, SessionEventPayload, SessionId};
    use dwo_context::MessageContent;
    use std::time::Duration;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    fn test_store(root: &Path) -> ProfileStore {
        let prompt = root.join(".agents/SYSTEM.md");
        if !prompt.exists() {
            std::fs::create_dir_all(prompt.parent().unwrap()).unwrap();
            std::fs::write(prompt, "Test prompt").unwrap();
        }
        let profile = root.join("profile.yaml");
        if !profile.exists() {
            std::fs::write(profile, "policyMode: confirm\n").unwrap();
        }
        ProfileStore::load(root.to_path_buf()).unwrap().0
    }

    #[tokio::test]
    async fn resource_writes_stay_inside_host_config_root() {
        let root = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let store = test_store(root.path());
        let managed = root.path().join(".agents/SYSTEM.md");

        store
            .write_resource(&managed, b"prompt".to_vec(), |_| Ok(()))
            .await
            .unwrap();
        assert_eq!(std::fs::read_to_string(managed).unwrap(), "prompt");

        let escaped = outside.path().join("System.md");
        assert!(
            store
                .write_resource(&escaped, b"bad".to_vec(), |_| Ok(()))
                .await
                .is_err()
        );
        assert!(!escaped.exists());
    }

    #[tokio::test]
    async fn provider_extra_persists_separately_from_profile_yaml() {
        let root = tempfile::tempdir().unwrap();
        write_test_profile(root.path());
        let store = test_store(root.path());
        let mut config = AgentProfileConfig::load(root.path()).unwrap();
        config.model.providers["deepseek"].api_key_env = Some("MY_KEY".into());
        store.save(&config).await.unwrap();
        let provider_extra =
            std::fs::read_to_string(root.path().join("config/providers/provider-extra.yaml"))
                .unwrap();
        assert!(provider_extra.contains("apiKeyEnv: MY_KEY"));
        assert!(
            provider_extra.contains("deepseek-v4-pro"),
            "{provider_extra}"
        );
        let saved = std::fs::read_to_string(root.path().join("profile.yaml")).unwrap();
        assert!(
            saved.ends_with('\n'),
            "profile.yaml must end with a newline: {saved:?}"
        );
        assert!(
            !saved.contains("providers"),
            "profile.yaml must not mention providers: {saved}"
        );
        let reloaded = AgentProfileConfig::load(root.path()).unwrap();
        let models = &reloaded.model.providers["deepseek"].models;
        assert!(models.contains_key("DeepSeek V4 Pro"));
        assert_eq!(
            reloaded.model.providers["deepseek"].api_key_env.as_deref(),
            Some("MY_KEY")
        );
    }

    #[test]
    fn fingerprint_only_tracks_supported_resource_directories() {
        let root = tempfile::tempdir().unwrap();
        let store = test_store(root.path());
        let mut previous = store.fingerprint().unwrap();
        let retired = root.path().join("resource/mcp/mcp.json");
        std::fs::create_dir_all(retired.parent().unwrap()).unwrap();
        std::fs::write(&retired, "obsolete").unwrap();
        assert_eq!(previous, store.fingerprint().unwrap());
        for relative in [
            "config/models/model-extra.yaml",
            "config/providers/custom.yaml",
            ".agents/SYSTEM.md",
            ".agents/skills/demo/SKILL.md",
        ] {
            let path = root.path().join(relative);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, "new content").unwrap();
            let current = store.fingerprint().unwrap();
            assert_ne!(previous, current);
            previous = current;
        }
        std::fs::write(retired, "changed obsolete config").unwrap();
        assert_eq!(previous, store.fingerprint().unwrap());
    }

    #[test]
    fn fingerprint_tracks_profile_and_resource_changes() {
        let root = tempfile::tempdir().unwrap();
        let store = test_store(root.path());
        let initial = store.fingerprint().unwrap();

        let prompt = root.path().join(".agents/SYSTEM.md");
        std::fs::write(&prompt, "first").unwrap();
        let with_prompt = store.fingerprint().unwrap();
        assert_ne!(initial, with_prompt);

        std::fs::write(prompt, "second").unwrap();
        assert_ne!(with_prompt, store.fingerprint().unwrap());
    }

    async fn mock_provider() -> (String, tokio::sync::mpsc::Receiver<(String, Value)>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let (requests, updates) = tokio::sync::mpsc::channel(8);
        tokio::spawn(async move {
            loop {
                let (mut stream, _) = tokio::select! {
                    _ = requests.closed() => return,
                    accepted = listener.accept() => accepted.unwrap(),
                };
                let mut head = Vec::new();
                while !head.ends_with(b"\r\n\r\n") {
                    head.push(stream.read_u8().await.unwrap());
                }
                let head = String::from_utf8(head).unwrap();
                let header = |name: &str| {
                    head.lines()
                        .filter_map(|line| line.split_once(':'))
                        .find_map(|(key, value)| {
                            key.eq_ignore_ascii_case(name).then(|| value.trim())
                        })
                };
                let mut body = vec![0; header("content-length").unwrap().parse().unwrap()];
                stream.read_exact(&mut body).await.unwrap();
                let body: Value = serde_json::from_slice(&body).unwrap();
                let invoke_child = body["model"] == "deepseek-v4-pro"
                    && body.to_string().contains("trigger-child")
                    && !body["input"]
                        .as_array()
                        .unwrap()
                        .iter()
                        .any(|item| item["type"] == "function_call_output");
                requests
                    .send((header("authorization").unwrap_or_default().into(), body))
                    .await
                    .unwrap();
                let output = if invoke_child {
                    json!({"type":"function_call", "call_id":"hot-child", "name":"run_subagent",
                        "arguments": "{\"prompt\":\"child payload\",\"wait_sec\":5}"})
                } else {
                    json!({"type":"message", "role":"assistant", "content":[{"type":"output_text", "text":"done"}]})
                };
                let event = json!({"type":"response.completed", "response": {
                    "status":"completed", "output":[output],
                    "usage":{"input_tokens":10,"output_tokens":2,"total_tokens":12}
                }});
                let body = format!("data: {event}\n\n");
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                stream.write_all(response.as_bytes()).await.unwrap();
            }
        });
        (url, updates)
    }

    async fn prompt_and_wait(host: &Host, session: &SessionId, text: &str) {
        let mut events = host.watch_session(session).await.unwrap().events;
        let accepted = host
            .prompt_session(
                session,
                EndpointId::parse("test").unwrap(),
                MessageContent::text(text),
            )
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(12), async {
            loop {
                match &events.recv().await.unwrap().payload {
                    SessionEventPayload::TurnCompleted { turn_id, .. }
                        if *turn_id == accepted.turn_id =>
                    {
                        break;
                    }
                    SessionEventPayload::TurnFailed { turn_id, .. }
                        if *turn_id == accepted.turn_id =>
                    {
                        panic!("test turn failed")
                    }
                    _ => {}
                }
            }
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn subagent_default_and_same_reference_key_rotation_reach_actual_requests() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let (url, mut requests) = mock_provider().await;
        host.handle_method(
            "config.set",
            json!({"models": {"titleGenerationEnabled": false}}),
        )
        .await
        .unwrap();
        let set_key = |key: &'static str| {
            host.handle_method(
                "provider.set",
                json!({
                    "id": "deepseek",
                    "baseUrl": url,
                    "apiKey": key,
                }),
            )
        };
        set_key("old-test-key").await.unwrap();
        let session = host
            .create_session(super::super::HostSessionOptions::default())
            .await
            .unwrap();
        prompt_and_wait(&host, &session, "first").await;
        assert_eq!(requests.try_recv().unwrap().0, "Bearer old-test-key");
        set_key("new-test-key").await.unwrap();
        let secret = host.profile_root.join("secrets/providers/deepseek.secret");
        let saved = tokio::fs::read(&secret).await.unwrap();
        assert!(
            host.handle_method(
                "provider.set",
                json!({
                    "id": "deepseek",
                    "baseUrl": "not-a-url",
                    "apiKey": "rejected-test-key"
                })
            )
            .await
            .is_err()
        );
        assert_eq!(tokio::fs::read(&secret).await.unwrap(), saved);
        host.handle_method(
            "config.set",
            json!({"models": {"subagent": {"model": "deepseek/deepseek-flash", "reasoning": "max"}}}),
        )
        .await
        .unwrap();
        prompt_and_wait(&host, &session, "trigger-child").await;
        let (parent_auth, parent_body) = requests.try_recv().unwrap();
        let (child_auth, child_body) = requests.try_recv().unwrap();
        assert_eq!(parent_auth, "Bearer new-test-key");
        assert_eq!(child_auth, parent_auth);
        assert_eq!(parent_body["model"], "deepseek-v4-pro");
        assert_eq!(child_body["model"], "deepseek-flash");
        assert_eq!(child_body["reasoning"]["effort"], "max");
        assert_eq!(requests.try_recv().unwrap().0, "Bearer new-test-key");

        let replacement = dwo_platform::secret::protect(b"disk-test-key").unwrap();
        dwo_platform::atomic_file::write_private(&secret, replacement)
            .await
            .unwrap();
        host.reload_profile_if_changed().await.unwrap();
        prompt_and_wait(&host, &session, "after disk update").await;
        assert_eq!(requests.try_recv().unwrap().0, "Bearer disk-test-key");
        host.shutdown().await;
    }

    #[tokio::test]
    async fn context_only_edits_recompute_resolved_models_for_rpc_and_disk() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        host.handle_method(
            "config.set",
            json!({
                "context": {
                    "compactionTriggerRatio": 0.61,
                    "backgroundCompaction": true,
                    "backgroundCompactionLeadTokens": 12345
                }
            }),
        )
        .await
        .unwrap();
        let check = |ratio, background, lead| {
            let profile = host.profile.read();
            let model = &profile.model_config.models["deepseek/deepseek-v4-pro"];
            assert_eq!(model.compaction_trigger_ratio, ratio);
            assert_eq!(model.background_compaction, background);
            assert_eq!(model.background_compaction_lead_tokens, lead);
        };
        check(0.61, true, 12345);
        let mut config = AgentProfileConfig::load(root.path()).unwrap();
        config.context.compaction_trigger_ratio = 0.53;
        config.context.background_compaction = false;
        config.context.background_compaction_lead_tokens = 23456;
        host.profile.save(&config).await.unwrap();
        host.reload_profile_if_changed().await.unwrap();
        check(0.53, false, 23456);
        host.shutdown().await;
    }

    #[tokio::test]
    async fn edits_and_external_changes_publish_domain_specific_events() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let cursor = host.events.cursor().await;
        let gateway = host.gateway();
        let channels = host.channels();
        let catalog = host.profile.read().catalog.clone();
        host.handle_method(
            "channel.set",
            json!({"channel": "weixin", "config": {"replayTurns": 3}}),
        )
        .await
        .unwrap();
        let changed = host.events.read(Some(cursor), 100, None).await.events;
        assert_eq!(changed.len(), 1);
        assert_eq!(changed[0].event, "channel.changed");
        assert_eq!(changed[0].params["config"]["replayTurns"], 3);
        assert!(Arc::ptr_eq(&gateway, &host.gateway()));
        assert!(Arc::ptr_eq(&channels, &host.channels()));
        assert!(Arc::ptr_eq(&catalog, &host.profile.read().catalog));

        let cursor = host.events.cursor().await;
        host.handle_method(
            "channel.set",
            json!({"channel": "weixin", "config": {"replayTurns": 3}}),
        )
        .await
        .unwrap();
        assert_eq!(
            host.events.cursor().await,
            cursor,
            "no-op edits must not notify or restart"
        );
        host.handle_method("config.set", json!({"logging": {"retentionDays": 8}}))
            .await
            .unwrap();
        host.handle_method("config.set", json!({"logging": {"level": "warn"}}))
            .await
            .unwrap();
        assert_eq!(host.profile.read().config.logging.retention_days, 8);
        let events = host.events.read(Some(cursor), 100, None).await.events;
        assert_eq!(events.len(), 2);
        assert_eq!(events[1].event, "config.changed");
        assert_eq!(
            events[1]
                .params
                .as_object()
                .unwrap()
                .keys()
                .collect::<Vec<_>>(),
            vec!["logging"]
        );

        let cursor = host.events.cursor().await;
        let source = std::fs::read_to_string(&path).unwrap();
        std::fs::write(
            &path,
            source.replace("policyMode: confirm", "policyMode: full_access"),
        )
        .unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "External prompt").unwrap();
        host.reload_profile_if_changed().await.unwrap();
        let events = host.events.read(Some(cursor), 100, None).await.events;
        let config_ev = events.iter().find(|e| e.event == "config.changed").unwrap();
        let prompt_ev = events.iter().find(|e| e.event == "prompt.changed").unwrap();
        assert_eq!(config_ev.params, json!({"policyMode": "full_access"}));
        assert_eq!(
            prompt_ev.params,
            json!({"prompts": {"SYSTEM.md": "External prompt"}})
        );
        assert_eq!(host.config_get()["policyMode"], "full_access");
        assert_eq!(
            host.prompt_get("System.md".into()).await.unwrap()["content"],
            "External prompt"
        );
        host.shutdown().await;
    }

    #[tokio::test]
    async fn invalid_mixed_edits_do_not_persist_or_apply_and_credentials_are_redacted() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let original = std::fs::read(&path).unwrap();
        let cursor = host.events.cursor().await;
        let result = host
            .edit_profile(|profile| {
                profile.policy_mode = dwo_tools::SessionMode::FullAccess;
                profile.channels.insert(
                    "unknown-channel".into(),
                    serde_saphyr::from_str("replayTurns: 5").unwrap(),
                );
                Ok(())
            })
            .await;
        assert!(result.is_err());
        assert_eq!(std::fs::read(&path).unwrap(), original);
        assert_eq!(
            host.profile.read().config.policy_mode,
            dwo_tools::SessionMode::Confirm
        );
        assert_eq!(host.events.cursor().await, cursor);
        host.handle_method(
            "provider.set",
            json!({"id": "deepseek", "apiKey": "settings-test-secret"}),
        )
        .await
        .unwrap();
        let events = host.events.read(Some(cursor), 100, None).await.events;
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].event, "provider.changed");
        assert_eq!(
            events[0].params["providers"]["deepseek"]["apiKeyConfigured"],
            true
        );
        assert!(
            !events[0]
                .params
                .to_string()
                .contains("settings-test-secret")
        );
        let all = host
            .handle_method("provider.list.all", json!({}))
            .await
            .unwrap();
        assert!(!all.to_string().contains("settings-test-secret"));
        host.shutdown().await;
    }

    #[tokio::test]
    async fn concurrent_field_edits_merge_and_prompt_writes_emit_once() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let (policy, logging) = tokio::join!(
            host.handle_method("config.set", json!({"policyMode": "full_access"})),
            host.handle_method("config.set", json!({"logging": {"retentionDays": 10}}))
        );
        policy.unwrap();
        logging.unwrap();
        let config = AgentProfileConfig::load(root.path()).unwrap();
        assert_eq!(config.policy_mode, dwo_tools::SessionMode::FullAccess);
        assert_eq!(config.logging.retention_days, 10);
        let cursor = host.events.cursor().await;
        host.handle_method("prompt.set", json!({"content": "Prompt from UI"}))
            .await
            .unwrap();
        assert!(!host.reload_profile_if_changed().await.unwrap());
        let events = host.events.read(Some(cursor), 100, None).await.events;
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].event, "prompt.changed");
        assert_eq!(
            events[0].params,
            json!({"prompts": {"SYSTEM.md": "Prompt from UI"}})
        );
        host.shutdown().await;
    }

    #[tokio::test]
    async fn profile_preference_edits_match_fingerprint_and_skip_provider_rewrites() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let provider_file = root.path().join("config/providers/provider-extra.yaml");
        let before_mtime = std::fs::metadata(&provider_file)
            .unwrap()
            .modified()
            .unwrap();
        tokio::time::sleep(Duration::from_millis(25)).await;
        host.handle_method(
            "config.set",
            json!({
                "context": {
                    "compactionTriggerRatio": 0.65,
                    "backgroundCompaction": true
                }
            }),
        )
        .await
        .unwrap();
        assert!(
            !host.reload_profile_if_changed().await.unwrap(),
            "save_profile_only must keep source.profile equal to ProfileStore::fingerprint"
        );
        let after_mtime = std::fs::metadata(&provider_file)
            .unwrap()
            .modified()
            .unwrap();
        assert_eq!(
            before_mtime, after_mtime,
            "profile-only edit must not rewrite config/providers/*.yaml"
        );
        host.shutdown().await;
    }
}
