//! Disk-backed, streaming model catalog store (`config/models/model-catalog.yaml`).
//!
//! Shipped with a factory snapshot under `resources/models/model-catalog.yaml`,
//! seeded into `<profile>/config/models/model-catalog.yaml`, and atomically replaceable
//! via online updates from `models.dev/api.json` (or a mirror).
//!
//! Strictly restricted to the 15 curated first-party vendors and tool-capable LLMs.
//! Entries are never pinned in daemon memory. Metadata reads only the leading header lines;
//! profile lookups skip non-matching entries via `serde::de::IgnoredAny`; model discovery
//! streams the file once keeping only one entry alive at a time.

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::fmt;
use std::fs::File;
use std::io::{BufRead, BufReader, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use futures::StreamExt;
use reqwest::Client;
use reqwest::header::{ACCEPT, ETAG, IF_NONE_MATCH, USER_AGENT};
use serde::de::{self, DeserializeSeed, IgnoredAny, MapAccess, Visitor};
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::Map;

use crate::ModelClientError;
use crate::config::{
    ModelCapabilities, ModelFamilySpec, ModelSpec, ReasoningEffort, ReasoningSpec, ReasoningSummary,
};
use crate::discover::{choose_default_effort, clamp_max_output, is_non_llm_kind};

pub const DEFAULT_MODELS_DEV_URL: &str = "https://models.dev/api.json";
pub const MODEL_CATALOG_SCHEMA_VERSION: u32 = 2;
/// Relative path of the factory-bundled catalog snapshot inside `<install>/resources/`.
pub const BUNDLED_MODEL_CATALOG_REL_PATH: &str = "models/model-catalog.yaml";
/// Relative path of the active catalog file inside `<profile>/`.
pub const MODEL_CATALOG_REL_PATH: &str = "config/models/model-catalog.yaml";
/// Relative path of user-managed model overrides inside `<profile>/`.
pub const MODEL_EXTRA_REL_PATH: &str = "config/models/model-extra.yaml";

/// Curated first-party model vendor prefixes allowed in `model-catalog.yaml`.
pub const FIRST_PARTY_VENDORS: &[&str] = &[
    "anthropic",
    "openai",
    "google",
    "xai",
    "meta",
    "mistral",
    "deepseek",
    "alibaba",
    "zhipuai",
    "moonshotai",
    "bytedance",
    "minimax",
    "stepfun",
    "xiaomi",
    "tencent",
];

const MAX_ALIASES_PER_MODEL: usize = 8;
const MAX_DOWNLOAD_BYTES: u64 = 64 * 1024 * 1024;
const DOWNLOAD_TIMEOUT: Duration = Duration::from_secs(60);

/// Map raw `models.dev` vendor identifiers onto one of the 15 canonical
/// first-party vendor prefixes. Returns `None` for aggregators and unlisted vendors.
pub fn normalize_first_party_vendor(raw: &str) -> Option<&'static str> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "anthropic" => Some("anthropic"),
        "openai" => Some("openai"),
        "google" => Some("google"),
        "xai" | "x-ai" => Some("xai"),
        "meta" | "meta-llama" => Some("meta"),
        "mistral" | "mistralai" => Some("mistral"),
        "deepseek" => Some("deepseek"),
        "alibaba" | "alibaba-cn" | "qwen" => Some("alibaba"),
        "zhipuai" | "zhipu" | "zai" => Some("zhipuai"),
        "moonshotai" | "moonshotai-cn" | "moonshot" => Some("moonshotai"),
        "bytedance" | "bytedance-seed" | "volcengine" => Some("bytedance"),
        "minimax" | "minimax-cn" => Some("minimax"),
        "stepfun" | "stepfun-ai" => Some("stepfun"),
        "xiaomi" => Some("xiaomi"),
        "tencent" | "tencent-tokenhub" => Some("tencent"),
        _ => None,
    }
}

/// Top-level `models.dev/api.json` provider keys that represent the 15 vendors'
/// own official API channels (excluding third-party aggregators, cloud resellers,
/// and multi-vendor subscription bundles).
fn normalize_official_models_dev_provider(provider_id: &str) -> Option<&'static str> {
    match provider_id.trim().to_ascii_lowercase().as_str() {
        "anthropic" => Some("anthropic"),
        "openai" => Some("openai"),
        "google" => Some("google"),
        "xai" => Some("xai"),
        "meta" => Some("meta"),
        "mistral" => Some("mistral"),
        "deepseek" => Some("deepseek"),
        "alibaba" | "alibaba-cn" => Some("alibaba"),
        "zhipuai" | "zai" => Some("zhipuai"),
        "moonshotai" | "moonshotai-cn" => Some("moonshotai"),
        "bytedance" | "bytedance-seed" | "volcengine" => Some("bytedance"),
        "minimax" | "minimax-cn" => Some("minimax"),
        "stepfun" | "stepfun-ai" => Some("stepfun"),
        "xiaomi" => Some("xiaomi"),
        "tencent" | "tencent-tokenhub" => Some("tencent"),
        _ => None,
    }
}

fn is_primary_first_party_provider(provider_id: &str, canonical_vendor: &str) -> bool {
    let lower = provider_id.trim().to_ascii_lowercase();
    lower == canonical_vendor
        || (canonical_vendor == "bytedance"
            && matches!(lower.as_str(), "bytedance-seed" | "volcengine"))
        || (canonical_vendor == "tencent" && lower == "tencent-tokenhub")
}

fn vendor_defaults_reasoning_summary(vendor: &str) -> bool {
    matches!(vendor, "openai" | "google" | "xai" | "moonshotai")
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogMetadata {
    #[serde(default)]
    pub schema_version: u32,
    #[serde(default)]
    pub source_url: String,
    #[serde(default)]
    pub updated_at: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub etag: Option<String>,
    #[serde(default)]
    pub model_count: usize,
    #[serde(skip_serializing, default)]
    pub size_bytes: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogModelEntry {
    pub model_name: String,
    pub context_window_tokens: u64,
    pub max_output_tokens: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub temperature: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub top_p: Option<f64>,
    #[serde(default, skip_serializing_if = "ReasoningSpec::is_empty")]
    pub reasoning: ReasoningSpec,
    #[serde(default, skip_serializing_if = "ModelCapabilities::is_empty")]
    pub capabilities: ModelCapabilities,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub release_date: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub status: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub aliases: Vec<String>,
}

impl CatalogModelEntry {
    /// Convert into a runtime `ModelSpec`. `extraBody` is intentionally never synced.
    pub fn to_model_spec(&self) -> ModelSpec {
        let model_name = self.model_name.trim();
        ModelSpec {
            model_name: (!model_name.is_empty()).then(|| model_name.to_string()),
            context_window_tokens: self.context_window_tokens,
            max_output_tokens: self.max_output_tokens,
            temperature: self.temperature,
            top_p: self.top_p,
            extra_body: Map::new(),
            reasoning: self.reasoning.clone(),
            capabilities: self.capabilities,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogFamilySummary {
    pub family: String,
    pub model_count: usize,
    pub max_context_window_tokens: u64,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub matched_models: Vec<String>,
}

/// Lightweight model index entry streamed from `config/models/model-catalog.yaml`
/// for instant model search pickers without retaining full catalog specs in memory.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogModelIndexEntry {
    pub id: String,
    pub name: String,
    pub provider: String,
    pub context_window_tokens: u64,
    pub max_output_tokens: u32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct BuiltCatalog {
    pub metadata: CatalogMetadata,
    pub models: BTreeMap<String, CatalogModelEntry>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum CatalogFetchOutcome {
    NotModified,
    Downloaded(BuiltCatalog),
}

/// Override, installed Windows/Linux, macOS bundle, then same-folder layout.
/// Each caller checks for the resource it actually needs in this order.
pub fn bundled_resource_dirs() -> impl Iterator<Item = PathBuf> {
    let exe = std::env::current_exe()
        .ok()
        .map(|exe| std::fs::canonicalize(&exe).unwrap_or(exe));
    let dir = exe.as_deref().and_then(Path::parent);
    let parent = dir.and_then(Path::parent);
    [
        std::env::var("DWO_RESOURCES_DIR").ok().map(PathBuf::from),
        parent.map(|p| p.join("resources")),
        parent.map(|p| p.join("Resources/dwo-resources")),
        dir.map(|p| p.join("resources")),
    ]
    .into_iter()
    .flatten()
}

pub fn locate_bundled_catalog_path() -> Option<PathBuf> {
    bundled_resource_dirs()
        .map(|dir| dir.join(BUNDLED_MODEL_CATALOG_REL_PATH))
        .find(|p| p.is_file())
}

/// Resolve the active catalog file for a profile: `<profile>/config/models/model-catalog.yaml`
/// if present, falling back to the factory-bundled snapshot.
pub fn resolve_catalog_path(profile_root: Option<&Path>) -> Option<PathBuf> {
    if let Some(root) = profile_root {
        let local = root.join(MODEL_CATALOG_REL_PATH);
        if local.is_file() {
            return Some(local);
        }
    }
    locate_bundled_catalog_path()
}

/// Shared response for the daemon and the CLI's offline fallback.
pub fn model_catalog_status(profile_root: &Path) -> serde_json::Value {
    let target = profile_root.join(MODEL_CATALOG_REL_PATH);
    let catalog = resolve_catalog_path(Some(profile_root)).and_then(|path| {
        read_catalog_metadata(&path)
            .ok()
            .flatten()
            .map(|meta| (path, meta))
    });
    let available = catalog.is_some();
    let (path, meta) = catalog.unwrap_or_else(|| {
        (
            target,
            CatalogMetadata {
                source_url: DEFAULT_MODELS_DEV_URL.to_string(),
                ..Default::default()
            },
        )
    });
    serde_json::json!({
        "available": available,
        "path": path.display().to_string(),
        "schemaVersion": meta.schema_version,
        "sourceUrl": meta.source_url,
        "updatedAt": meta.updated_at,
        "etag": meta.etag,
        "modelCount": meta.model_count,
        "sizeBytes": meta.size_bytes.unwrap_or(0),
        "defaultUrl": DEFAULT_MODELS_DEV_URL,
    })
}

/// Prefer a newer schema, then a newer timestamp within the same schema.
pub(crate) fn should_seed(
    bundled: &Path,
    dst: &Path,
    version: impl Fn(&Path) -> Option<(u32, String)>,
) -> bool {
    bundled.is_file() && (!dst.is_file() || version(bundled) > version(dst))
}

pub fn should_seed_catalog(bundled_path: &Path, dst_path: &Path) -> bool {
    should_seed(bundled_path, dst_path, |path| {
        let meta = read_catalog_metadata(path).ok()??;
        Some((meta.schema_version, meta.updated_at))
    })
}

/// Upgrade `<profile>/config/models/model-catalog.yaml` from `bundled_catalog` when
/// [`should_seed_catalog`] reports it is newer. Before replacing an existing catalog,
/// any catalog profiles still referenced by `config/providers/provider-extra.yaml`
/// that were dropped/renamed in `bundled_catalog` (and are not already defined in
/// `config/models/model-extra.yaml`) are snapshotted into `model-extra.yaml` so
/// existing user providers continue loading cleanly after an upgrade.
pub fn seed_bundled_catalog_preserving_profiles(
    profile_root: &Path,
    bundled_catalog: &Path,
    dst_catalog: &Path,
) -> Result<bool, ModelClientError> {
    if !should_seed_catalog(bundled_catalog, dst_catalog) {
        return Ok(false);
    }
    if dst_catalog.is_file() {
        preserve_dropped_profiles_before_replace(profile_root, dst_catalog, bundled_catalog);
    }
    if let Some(parent) = dst_catalog.parent() {
        std::fs::create_dir_all(parent).map_err(|e| {
            ModelClientError::config(format!(
                "create catalog directory {}: {e}",
                parent.display()
            ))
        })?;
    }
    std::fs::copy(bundled_catalog, dst_catalog).map_err(|e| {
        ModelClientError::config(format!(
            "copy bundled catalog {} to {}: {e}",
            bundled_catalog.display(),
            dst_catalog.display()
        ))
    })?;
    Ok(true)
}

fn preserve_dropped_profiles_before_replace(
    profile_root: &Path,
    prev_catalog: &Path,
    next_catalog: &Path,
) {
    let providers_path = profile_root.join(crate::PROVIDER_EXTRA_REL_PATH);
    let Ok(providers) = crate::read_extra_providers(&providers_path) else {
        return;
    };
    let mut referenced: HashSet<String> = HashSet::new();
    for (provider_id, provider) in &providers {
        for (model_name, entry) in &provider.models {
            let profile = entry
                .profile
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned)
                .unwrap_or_else(|| {
                    format!(
                        "{provider_id}/{}",
                        entry.model_id.as_deref().unwrap_or(model_name)
                    )
                });
            referenced.insert(profile);
        }
    }
    if referenced.is_empty() {
        return;
    }
    let extra_path = profile_root.join(MODEL_EXTRA_REL_PATH);
    let mut extra = crate::read_extra_model_families(&extra_path).unwrap_or_default();
    let missing_in_extra: HashSet<String> = referenced
        .into_iter()
        .filter(|profile| {
            profile.split_once('/').is_none_or(|(fam, mid)| {
                !extra
                    .get(fam)
                    .is_some_and(|spec| spec.models.contains_key(mid))
            })
        })
        .collect();
    if missing_in_extra.is_empty() {
        return;
    }
    let present_in_next =
        lookup_profiles_streaming(next_catalog, &missing_in_extra).unwrap_or_default();
    let dropped: HashSet<String> = missing_in_extra
        .into_iter()
        .filter(|p| !present_in_next.contains_key(p))
        .collect();
    if dropped.is_empty() {
        return;
    }
    let prev_specs = lookup_profiles_streaming(prev_catalog, &dropped).unwrap_or_default();
    if prev_specs.is_empty() {
        return;
    }
    let mut preserved = 0usize;
    for (profile, spec) in prev_specs {
        if let Some((family, model_id)) = profile.split_once('/') {
            let fam = extra
                .entry(family.to_string())
                .or_insert_with(|| ModelFamilySpec {
                    display_name: None,
                    models: BTreeMap::new(),
                });
            fam.models.entry(model_id.to_string()).or_insert(spec);
            preserved += 1;
        }
    }
    if preserved == 0 {
        return;
    }
    let Ok(bytes) = crate::serialize_extra_model_families(&extra) else {
        return;
    };
    if let Some(parent) = extra_path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let tmp_path = extra_path.with_extension("yaml.tmp");
    if std::fs::write(&tmp_path, &bytes).is_ok() {
        if std::fs::rename(&tmp_path, &extra_path).is_err() {
            let _ = std::fs::write(&extra_path, &bytes);
            let _ = std::fs::remove_file(&tmp_path);
        }
    } else {
        let _ = std::fs::write(&extra_path, &bytes);
    }
}

/// Read only the header lines preceding `models:` without scanning the catalog entries.
pub fn read_catalog_metadata(path: &Path) -> Result<Option<CatalogMetadata>, ModelClientError> {
    let mut meta: Option<CatalogMetadata> = read_catalog_header(path, "models:", 64, 8192)?;
    if let Some(meta) = &mut meta {
        meta.size_bytes = std::fs::metadata(path).ok().map(|m| m.len());
    }
    Ok(meta)
}

pub(crate) fn read_catalog_header<T: serde::de::DeserializeOwned>(
    path: &Path,
    section: &str,
    max_lines: usize,
    max_bytes: usize,
) -> Result<Option<T>, ModelClientError> {
    if !path.is_file() {
        return Ok(None);
    }
    let file = File::open(path)
        .map_err(|e| ModelClientError::config(format!("open catalog {}: {e}", path.display())))?;
    let mut reader = BufReader::with_capacity(4 * 1024, file);
    let mut header = String::new();
    let mut line = String::new();
    for _ in 0..max_lines {
        line.clear();
        let n = reader.read_line(&mut line).map_err(|e| {
            ModelClientError::config(format!("read catalog header {}: {e}", path.display()))
        })?;
        if n == 0 || (!line.starts_with(' ') && line.trim_start().starts_with(section)) {
            break;
        }
        header.push_str(&line);
        if header.len() > max_bytes {
            break;
        }
    }
    if header.trim().is_empty() {
        return Ok(None);
    }
    serde_saphyr::from_str(&header).map(Some).map_err(|e| {
        ModelClientError::config(format!("parse catalog header {}: {e}", path.display()))
    })
}

/// Single streaming YAML visitor for `models:` in `config/models/model-catalog.yaml`.
/// Entries for which `should_read(state, key)` returns `false` are skipped via `IgnoredAny`.
fn visit_catalog_models<S, P, F>(
    path: &Path,
    state: &mut S,
    mut should_read: P,
    mut on_entry: F,
) -> Result<(), ModelClientError>
where
    P: FnMut(&S, &str) -> bool,
    F: FnMut(&mut S, String, CatalogModelEntry),
{
    if !path.is_file() {
        return Ok(());
    }
    let file = File::open(path)
        .map_err(|e| ModelClientError::config(format!("open catalog {}: {e}", path.display())))?;
    let reader = BufReader::with_capacity(16 * 1024, file);

    struct ModelsSeed<'a, S, P, F> {
        state: &'a mut S,
        should_read: &'a mut P,
        on_entry: &'a mut F,
    }
    impl<'de, S, P, F> DeserializeSeed<'de> for ModelsSeed<'_, S, P, F>
    where
        P: FnMut(&S, &str) -> bool,
        F: FnMut(&mut S, String, CatalogModelEntry),
    {
        type Value = ();
        fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<(), D::Error> {
            struct ModelsVisitor<'a, S, P, F> {
                state: &'a mut S,
                should_read: &'a mut P,
                on_entry: &'a mut F,
            }
            impl<'de, S, P, F> Visitor<'de> for ModelsVisitor<'_, S, P, F>
            where
                P: FnMut(&S, &str) -> bool,
                F: FnMut(&mut S, String, CatalogModelEntry),
            {
                type Value = ();
                fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                    f.write_str("catalog models map")
                }
                fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<(), M::Error> {
                    while let Some(key) = map.next_key::<String>()? {
                        if (self.should_read)(self.state, &key) {
                            let entry: CatalogModelEntry = map.next_value()?;
                            (self.on_entry)(self.state, key, entry);
                        } else {
                            let _: IgnoredAny = map.next_value()?;
                        }
                    }
                    Ok(())
                }
            }
            deserializer.deserialize_map(ModelsVisitor {
                state: self.state,
                should_read: self.should_read,
                on_entry: self.on_entry,
            })
        }
    }

    struct RootSeed<'a, S, P, F> {
        state: &'a mut S,
        should_read: &'a mut P,
        on_entry: &'a mut F,
    }
    impl<'de, S, P, F> DeserializeSeed<'de> for RootSeed<'_, S, P, F>
    where
        P: FnMut(&S, &str) -> bool,
        F: FnMut(&mut S, String, CatalogModelEntry),
    {
        type Value = ();
        fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<(), D::Error> {
            struct RootVisitor<'a, S, P, F> {
                state: &'a mut S,
                should_read: &'a mut P,
                on_entry: &'a mut F,
            }
            impl<'de, S, P, F> Visitor<'de> for RootVisitor<'_, S, P, F>
            where
                P: FnMut(&S, &str) -> bool,
                F: FnMut(&mut S, String, CatalogModelEntry),
            {
                type Value = ();
                fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                    f.write_str("catalog root mapping")
                }
                fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<(), M::Error> {
                    while let Some(key) = map.next_key::<String>()? {
                        if key == "models" {
                            map.next_value_seed(ModelsSeed {
                                state: self.state,
                                should_read: self.should_read,
                                on_entry: self.on_entry,
                            })?;
                        } else {
                            let _: IgnoredAny = map.next_value()?;
                        }
                    }
                    Ok(())
                }
            }
            deserializer.deserialize_map(RootVisitor {
                state: self.state,
                should_read: self.should_read,
                on_entry: self.on_entry,
            })
        }
    }

    serde_saphyr::with_deserializer_from_reader(reader, |de| {
        RootSeed {
            state,
            should_read: &mut should_read,
            on_entry: &mut on_entry,
        }
        .deserialize(de)
    })
    .map_err(|e| ModelClientError::config(format!("parse catalog {}: {e}", path.display())))
}

/// Stream `config/models/model-catalog.yaml` once and deserialize ONLY entries whose
/// canonical key is in `wanted` (or whose vendor matches a still-missing `wanted` entry
/// and whose official `aliases` list contains that model ID). All unrelated vendors are
/// skipped via `IgnoredAny`.
pub fn lookup_profiles_streaming(
    path: &Path,
    wanted: &HashSet<String>,
) -> Result<BTreeMap<String, ModelSpec>, ModelClientError> {
    let mut found = BTreeMap::new();
    if wanted.is_empty() || !path.is_file() {
        return Ok(found);
    }
    let mut wanted_vendors: HashSet<&str> = HashSet::new();
    let mut wanted_by_vendor: BTreeMap<&str, Vec<(&str, &str)>> = BTreeMap::new();
    for profile in wanted {
        if let Some((vendor, model_id)) = profile.split_once('/') {
            wanted_vendors.insert(vendor);
            wanted_by_vendor
                .entry(vendor)
                .or_default()
                .push((profile.as_str(), model_id));
        }
    }
    let mut alias_matches: BTreeMap<String, ModelSpec> = BTreeMap::new();
    visit_catalog_models(
        path,
        &mut (&mut found, &mut alias_matches),
        |(found, _), key| {
            if found.len() >= wanted.len() {
                return false;
            }
            if wanted.contains(key) {
                return true;
            }
            key.split_once('/')
                .is_some_and(|(vendor, _)| wanted_vendors.contains(vendor))
        },
        |(found, alias_matches), key, entry| {
            if entry.context_window_tokens == 0
                || entry.max_output_tokens == 0
                || u64::from(entry.max_output_tokens) >= entry.context_window_tokens
            {
                return;
            }
            if wanted.contains(&key) {
                found.insert(key.clone(), entry.to_model_spec());
            }
            if let Some((vendor, _)) = key.split_once('/')
                && let Some(candidates) = wanted_by_vendor.get(vendor)
                && !entry.aliases.is_empty()
            {
                for &(wanted_profile, wanted_model_id) in candidates {
                    if !found.contains_key(wanted_profile)
                        && !alias_matches.contains_key(wanted_profile)
                        && entry
                            .aliases
                            .iter()
                            .any(|alias| alias.eq_ignore_ascii_case(wanted_model_id))
                    {
                        alias_matches.insert(wanted_profile.to_string(), entry.to_model_spec());
                    }
                }
            }
        },
    )?;
    for (profile, spec) in alias_matches {
        found.entry(profile).or_insert(spec);
    }
    Ok(found)
}

/// Stream every `(canonical_id, entry)` in `config/models/model-catalog.yaml` one at a time,
/// dropping each entry immediately after `visit` returns so only one row lives in memory.
pub fn stream_catalog_entries<F>(path: &Path, mut visit: F) -> Result<(), ModelClientError>
where
    F: FnMut(String, CatalogModelEntry),
{
    visit_catalog_models(
        path,
        &mut visit,
        |_, _| true,
        |visit, key, entry| visit(key, entry),
    )
}

/// Stream `config/models/model-catalog.yaml` once to aggregate lightweight per-family
/// summaries without retaining individual model entries in memory.
pub fn summarize_catalog_families_streaming(
    path: &Path,
    query: Option<&str>,
) -> Result<Vec<CatalogFamilySummary>, ModelClientError> {
    if !path.is_file() {
        return Ok(Vec::new());
    }
    let needle = query
        .map(str::trim)
        .filter(|q| !q.is_empty())
        .map(str::to_ascii_lowercase);

    struct Accum {
        model_count: usize,
        max_context: u64,
        family_matched: bool,
        matched_models: Vec<String>,
    }

    let mut groups: BTreeMap<String, Accum> = BTreeMap::new();
    stream_catalog_entries(path, |canonical_id, entry| {
        let Some((family, model_id)) = canonical_id.split_once('/') else {
            return;
        };
        let acc = groups.entry(family.to_string()).or_insert_with(|| {
            let family_matched = needle
                .as_deref()
                .is_none_or(|q| family.to_ascii_lowercase().contains(q));
            Accum {
                model_count: 0,
                max_context: 0,
                family_matched,
                matched_models: Vec::new(),
            }
        });
        acc.model_count += 1;
        if entry.context_window_tokens > acc.max_context {
            acc.max_context = entry.context_window_tokens;
        }
        if let Some(q) = needle.as_deref() {
            let model_hit = model_id.to_ascii_lowercase().contains(q)
                || entry.model_name.to_ascii_lowercase().contains(q)
                || entry
                    .aliases
                    .iter()
                    .any(|alias| alias.to_ascii_lowercase().contains(q));
            if model_hit && acc.matched_models.len() < 4 {
                let label = if entry.model_name.trim().is_empty() {
                    model_id.to_string()
                } else {
                    entry.model_name.trim().to_string()
                };
                if !acc.matched_models.contains(&label) {
                    acc.matched_models.push(label);
                }
            }
        }
    })?;

    Ok(groups
        .into_iter()
        .filter_map(|(family, acc)| {
            if needle.is_some() && !acc.family_matched && acc.matched_models.is_empty() {
                return None;
            }
            Some(CatalogFamilySummary {
                family,
                model_count: acc.model_count,
                max_context_window_tokens: acc.max_context,
                matched_models: acc.matched_models,
            })
        })
        .collect())
}

/// Stream `config/models/model-catalog.yaml` once to return lightweight picker entries
/// (`id`, `name`, `provider`, `contextWindowTokens`, `maxOutputTokens`) for model search UIs.
pub fn list_catalog_model_index_streaming(
    path: &Path,
    query: Option<&str>,
) -> Result<Vec<CatalogModelIndexEntry>, ModelClientError> {
    if !path.is_file() {
        return Ok(Vec::new());
    }
    let needle = query
        .map(str::trim)
        .filter(|q| !q.is_empty())
        .map(str::to_ascii_lowercase);
    let mut entries = Vec::new();
    stream_catalog_entries(path, |canonical_id, entry| {
        if entry.context_window_tokens == 0
            || entry.max_output_tokens == 0
            || u64::from(entry.max_output_tokens) >= entry.context_window_tokens
        {
            return;
        }
        let Some((family, model_id)) = canonical_id.split_once('/') else {
            return;
        };
        if let Some(q) = needle.as_deref() {
            let hit = canonical_id.to_ascii_lowercase().contains(q)
                || entry.model_name.to_ascii_lowercase().contains(q)
                || entry
                    .aliases
                    .iter()
                    .any(|alias| alias.to_ascii_lowercase().contains(q));
            if !hit {
                return;
            }
        }
        let name = if entry.model_name.trim().is_empty() {
            model_id.to_string()
        } else {
            entry.model_name.trim().to_string()
        };
        entries.push(CatalogModelIndexEntry {
            id: canonical_id.clone(),
            name,
            provider: family.to_string(),
            context_window_tokens: entry.context_window_tokens,
            max_output_tokens: entry.max_output_tokens,
        });
    })?;
    Ok(entries)
}

/// Stream `config/models/model-catalog.yaml` once and deserialize ONLY entries belonging
/// to `target_family` (skipping all other entries via `IgnoredAny`).
pub fn load_catalog_family_streaming(
    path: &Path,
    target_family: &str,
) -> Result<Option<ModelFamilySpec>, ModelClientError> {
    if target_family.trim().is_empty() {
        return Ok(None);
    }
    let prefix = format!("{target_family}/");
    let mut models: BTreeMap<String, ModelSpec> = BTreeMap::new();
    visit_catalog_models(
        path,
        &mut models,
        |_, key| key.starts_with(&prefix),
        |models, key, entry| {
            if let Some(model_id) = key.strip_prefix(&prefix)
                && !model_id.trim().is_empty()
            {
                models.insert(model_id.to_string(), entry.to_model_spec());
            }
        },
    )?;

    if models.is_empty() {
        return Ok(None);
    }
    Ok(Some(ModelFamilySpec {
        display_name: None,
        models,
    }))
}

/// Write a built catalog directly to `writer` entry-by-entry via `BufWriter`
/// without allocating a single monolithic YAML string in memory.
pub fn write_catalog_yaml<W: Write>(
    writer: W,
    built: &BuiltCatalog,
) -> Result<(), ModelClientError> {
    let mut out = BufWriter::with_capacity(32 * 1024, writer);
    let io_err = |e: std::io::Error| ModelClientError::config(format!("write catalog YAML: {e}"));
    writeln!(out, "schemaVersion: {}", built.metadata.schema_version).map_err(io_err)?;
    writeln!(
        out,
        "sourceUrl: {}",
        yaml_scalar(&built.metadata.source_url)
    )
    .map_err(io_err)?;
    writeln!(
        out,
        "updatedAt: {}",
        yaml_scalar(&built.metadata.updated_at)
    )
    .map_err(io_err)?;
    if let Some(etag) = built
        .metadata
        .etag
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        writeln!(out, "etag: {}", yaml_scalar(etag)).map_err(io_err)?;
    }
    writeln!(out, "modelCount: {}", built.metadata.model_count).map_err(io_err)?;
    writeln!(out, "models:").map_err(io_err)?;

    for (canonical_id, entry) in &built.models {
        writeln!(out, "  {}:", yaml_scalar(canonical_id)).map_err(io_err)?;
        writeln!(out, "    modelName: {}", yaml_scalar(&entry.model_name)).map_err(io_err)?;
        writeln!(
            out,
            "    contextWindowTokens: {}",
            entry.context_window_tokens
        )
        .map_err(io_err)?;
        writeln!(out, "    maxOutputTokens: {}", entry.max_output_tokens).map_err(io_err)?;
        if let Some(temp) = entry.temperature {
            writeln!(out, "    temperature: {temp}").map_err(io_err)?;
        }
        if let Some(top_p) = entry.top_p {
            writeln!(out, "    topP: {top_p}").map_err(io_err)?;
        }
        if !entry.reasoning.is_empty() {
            writeln!(out, "    reasoning:").map_err(io_err)?;
            if !entry.reasoning.efforts.is_empty() {
                write!(out, "      efforts: [").map_err(io_err)?;
                for (idx, effort) in entry.reasoning.efforts.iter().enumerate() {
                    if idx > 0 {
                        write!(out, ", ").map_err(io_err)?;
                    }
                    write!(out, "{}", effort.as_str()).map_err(io_err)?;
                }
                writeln!(out, "]").map_err(io_err)?;
            }
            if entry.reasoning.default != ReasoningEffort::Auto {
                writeln!(out, "      default: {}", entry.reasoning.default.as_str())
                    .map_err(io_err)?;
            }
            if let Some(summary) = entry.reasoning.summary {
                writeln!(out, "      summary: {}", summary.as_str()).map_err(io_err)?;
            }
        }
        if !entry.capabilities.is_empty() {
            writeln!(out, "    capabilities:").map_err(io_err)?;
            if entry.capabilities.image {
                writeln!(out, "      image: true").map_err(io_err)?;
            }
            if entry.capabilities.audio {
                writeln!(out, "      audio: true").map_err(io_err)?;
            }
            if entry.capabilities.video {
                writeln!(out, "      video: true").map_err(io_err)?;
            }
        }
        if !entry.release_date.is_empty() {
            writeln!(out, "    releaseDate: {}", yaml_scalar(&entry.release_date))
                .map_err(io_err)?;
        }
        if entry.status == "deprecated" {
            writeln!(out, "    status: \"deprecated\"").map_err(io_err)?;
        }
        if !entry.aliases.is_empty() {
            write!(out, "    aliases: [").map_err(io_err)?;
            for (idx, alias) in entry.aliases.iter().enumerate() {
                if idx > 0 {
                    write!(out, ", ").map_err(io_err)?;
                }
                write!(out, "{}", yaml_scalar(alias)).map_err(io_err)?;
            }
            writeln!(out, "]").map_err(io_err)?;
        }
    }
    out.flush().map_err(io_err)?;
    Ok(())
}

fn yaml_scalar(value: &str) -> String {
    serde_json::to_string(value).unwrap_or_else(|_| "\"\"".to_string())
}

/// Parse either a `models.dev/api.json` payload or a pre-built `model-catalog.yaml`
/// from a seekable file handle without loading the raw payload into memory.
pub fn parse_catalog_file(
    mut file: File,
    source_url: &str,
    updated_at: &str,
    etag: Option<String>,
) -> Result<BuiltCatalog, ModelClientError> {
    let mut probe = [0_u8; 256];
    let n = file
        .read(&mut probe)
        .map_err(|e| ModelClientError::config(format!("read catalog source: {e}")))?;
    file.seek(SeekFrom::Start(0))
        .map_err(|e| ModelClientError::config(format!("seek catalog source: {e}")))?;
    let first_non_ws = probe[..n]
        .iter()
        .copied()
        .find(|b| !b.is_ascii_whitespace());
    if first_non_ws == Some(b'{') {
        parse_models_dev_json_reader(file, source_url, updated_at, etag)
    } else {
        parse_catalog_yaml_reader(file, source_url, updated_at, etag)
    }
}

fn parse_catalog_yaml_reader<R: Read>(
    reader: R,
    source_url: &str,
    updated_at: &str,
    etag: Option<String>,
) -> Result<BuiltCatalog, ModelClientError> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct RawCatalogYaml {
        #[serde(default)]
        updated_at: String,
        #[serde(default)]
        models: BTreeMap<String, CatalogModelEntry>,
    }
    let raw: RawCatalogYaml =
        serde_saphyr::from_reader(BufReader::with_capacity(16 * 1024, reader))
            .map_err(|e| ModelClientError::protocol(format!("parse catalog YAML: {e}")))?;
    // Enforce the 15 first-party vendor whitelist even for mirrored YAML sources.
    let mut models = BTreeMap::new();
    for (key, mut entry) in raw.models {
        let Some((vendor_raw, model_id)) = key.split_once('/') else {
            continue;
        };
        let Some(vendor) = normalize_first_party_vendor(vendor_raw) else {
            continue;
        };
        let model_id = model_id.trim();
        if model_id.is_empty() {
            continue;
        }
        if entry.status != "deprecated" {
            entry.status.clear();
        }
        models.insert(format!("{vendor}/{model_id}"), entry);
    }
    let model_count = models.len();
    if model_count == 0 {
        return Err(ModelClientError::protocol(
            "catalog YAML contains zero eligible first-party models",
        ));
    }
    Ok(BuiltCatalog {
        metadata: CatalogMetadata {
            schema_version: MODEL_CATALOG_SCHEMA_VERSION,
            source_url: source_url.to_string(),
            updated_at: if updated_at.is_empty() {
                raw.updated_at
            } else {
                updated_at.to_string()
            },
            etag,
            model_count,
            size_bytes: None,
        },
        models,
    })
}

#[derive(Default, Deserialize)]
struct RawLimits {
    #[serde(default, deserialize_with = "de_opt_u64")]
    context: Option<u64>,
    #[serde(default, deserialize_with = "de_opt_u64")]
    output: Option<u64>,
}

#[derive(Default, Deserialize)]
struct RawModalities {
    #[serde(default)]
    input: Vec<String>,
    #[serde(default)]
    output: Vec<String>,
}

#[derive(Default, Deserialize)]
struct RawReasoningOption {
    #[serde(rename = "type", default)]
    kind: String,
    #[serde(default)]
    values: Vec<String>,
}

#[derive(Default, Deserialize)]
struct RawCapabilities {
    #[serde(default)]
    image: Option<bool>,
    #[serde(default)]
    audio: Option<bool>,
    #[serde(default)]
    video: Option<bool>,
    #[serde(alias = "image_input", alias = "imageInput", default)]
    image_input: Option<String>,
}

/// Stream-parse `models.dev/api.json` via `serde_json::Deserializer::from_reader`,
/// skipping heavy unused fields (`description`, `cost`, `experimental`, etc.) and all
/// non-official third-party providers via `IgnoredAny` so peak RAM stays minimal.
///
/// Parses ONLY the 15 vendors' own official first-party channels (never merging
/// third-party aggregators/resellers or cross-hosted models on multi-vendor clouds).
pub fn parse_models_dev_json_reader<R: Read>(
    reader: R,
    source_url: &str,
    updated_at: &str,
    etag: Option<String>,
) -> Result<BuiltCatalog, ModelClientError> {
    struct Candidate {
        score: (i32, String, u64),
        entry: CatalogModelEntry,
        aliases: BTreeSet<String>,
    }

    let mut candidates: BTreeMap<String, Candidate> = BTreeMap::new();

    struct ProviderModelsSeed<'a> {
        provider_id: &'a str,
        provider_vendor: &'static str,
        candidates: &'a mut BTreeMap<String, Candidate>,
    }
    impl<'de> DeserializeSeed<'de> for ProviderModelsSeed<'_> {
        type Value = ();
        fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<(), D::Error> {
            struct ModelsMapVisitor<'a> {
                provider_id: &'a str,
                provider_vendor: &'static str,
                candidates: &'a mut BTreeMap<String, Candidate>,
            }
            impl<'de> Visitor<'de> for ModelsMapVisitor<'_> {
                type Value = ();
                fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                    f.write_str("provider models map")
                }
                fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<(), M::Error> {
                    while let Some(model_id) = map.next_key::<String>()? {
                        let raw: RawModelsDevModel = map.next_value()?;
                        ingest_raw_model(
                            self.provider_id,
                            self.provider_vendor,
                            &model_id,
                            raw,
                            self.candidates,
                        );
                    }
                    Ok(())
                }
            }
            deserializer.deserialize_map(ModelsMapVisitor {
                provider_id: self.provider_id,
                provider_vendor: self.provider_vendor,
                candidates: self.candidates,
            })
        }
    }

    struct ProviderSeed<'a> {
        provider_id: &'a str,
        provider_vendor: &'static str,
        candidates: &'a mut BTreeMap<String, Candidate>,
    }
    impl<'de> DeserializeSeed<'de> for ProviderSeed<'_> {
        type Value = ();
        fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<(), D::Error> {
            struct ProviderVisitor<'a> {
                provider_id: &'a str,
                provider_vendor: &'static str,
                candidates: &'a mut BTreeMap<String, Candidate>,
            }
            impl<'de> Visitor<'de> for ProviderVisitor<'_> {
                type Value = ();
                fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                    f.write_str("provider object")
                }
                fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<(), M::Error> {
                    while let Some(field) = map.next_key::<String>()? {
                        if field == "models" {
                            map.next_value_seed(ProviderModelsSeed {
                                provider_id: self.provider_id,
                                provider_vendor: self.provider_vendor,
                                candidates: self.candidates,
                            })?;
                        } else {
                            let _: IgnoredAny = map.next_value()?;
                        }
                    }
                    Ok(())
                }
            }
            deserializer.deserialize_map(ProviderVisitor {
                provider_id: self.provider_id,
                provider_vendor: self.provider_vendor,
                candidates: self.candidates,
            })
        }
    }

    struct ApiRootSeed<'a> {
        candidates: &'a mut BTreeMap<String, Candidate>,
    }
    impl<'de> DeserializeSeed<'de> for ApiRootSeed<'_> {
        type Value = ();
        fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<(), D::Error> {
            struct ApiRootVisitor<'a> {
                candidates: &'a mut BTreeMap<String, Candidate>,
            }
            impl<'de> Visitor<'de> for ApiRootVisitor<'_> {
                type Value = ();
                fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                    f.write_str("models.dev api.json root object")
                }
                fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<(), M::Error> {
                    while let Some(provider_id) = map.next_key::<String>()? {
                        if let Some(provider_vendor) =
                            normalize_official_models_dev_provider(&provider_id)
                        {
                            map.next_value_seed(ProviderSeed {
                                provider_id: &provider_id,
                                provider_vendor,
                                candidates: self.candidates,
                            })?;
                        } else {
                            let _: IgnoredAny = map.next_value()?;
                        }
                    }
                    Ok(())
                }
            }
            deserializer.deserialize_map(ApiRootVisitor {
                candidates: self.candidates,
            })
        }
    }

    #[derive(Default, Deserialize)]
    struct RawModelsDevModel {
        #[serde(default)]
        id: Option<String>,
        #[serde(alias = "modelName", alias = "model_name", default)]
        name: Option<String>,
        #[serde(default)]
        canonical_model_id: Option<String>,
        #[serde(rename = "type", default)]
        kind: Option<String>,
        #[serde(default)]
        tool_call: Option<bool>,
        #[serde(default)]
        reasoning: Option<bool>,
        #[serde(default)]
        reasoning_options: Vec<RawReasoningOption>,
        #[serde(alias = "reasoningSummary", default)]
        reasoning_summary: Option<String>,
        /// In models.dev `temperature` is a boolean flag ("supports temperature"),
        /// whereas custom mirrors may emit a numeric default float.
        #[serde(default, deserialize_with = "de_opt_finite_f64_ignoring_bool")]
        temperature: Option<f64>,
        #[serde(
            alias = "topP",
            default,
            deserialize_with = "de_opt_finite_f64_ignoring_bool"
        )]
        top_p: Option<f64>,
        #[serde(default)]
        capabilities: Option<RawCapabilities>,
        #[serde(default)]
        modalities: Option<RawModalities>,
        #[serde(default)]
        limit: Option<RawLimits>,
        #[serde(default)]
        release_date: Option<String>,
        #[serde(default)]
        status: Option<String>,
    }

    fn ingest_raw_model(
        provider_id: &str,
        provider_vendor: &'static str,
        map_key: &str,
        raw: RawModelsDevModel,
        candidates: &mut BTreeMap<String, Candidate>,
    ) {
        let model_id = raw
            .id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| map_key.trim());
        if model_id.is_empty() {
            return;
        }
        // Dwo requires tool calling; non-tool models are excluded completely.
        if raw.tool_call == Some(false) {
            return;
        }
        if let Some(kind) = raw.kind.as_deref()
            && is_non_llm_kind(kind)
        {
            return;
        }
        if let Some(mods) = &raw.modalities
            && !mods.output.is_empty()
            && !mods
                .output
                .iter()
                .any(|m| m.trim().eq_ignore_ascii_case("text"))
        {
            return;
        }

        let raw_ctx = raw.limit.as_ref().and_then(|l| l.context).unwrap_or(0);
        let raw_out = raw.limit.as_ref().and_then(|l| l.output).unwrap_or(0);
        if raw_ctx <= 1 {
            return;
        }
        let context_window_tokens = raw_ctx;
        let max_output_tokens = clamp_max_output(raw_ctx, raw_out);

        // Retain ONLY this official vendor's own models (reject cross-hosted third-party models).
        let Some((vendor, canonical_model)) = resolve_official_canonical(
            provider_vendor,
            model_id,
            raw.canonical_model_id.as_deref(),
        ) else {
            return;
        };
        let canonical_id = format!("{vendor}/{canonical_model}");
        if canonical_id != canonical_id.trim() {
            return;
        }

        let capabilities = parse_capabilities(raw.capabilities.as_ref(), raw.modalities.as_ref());
        let (efforts, default_effort) =
            parse_reasoning(raw.reasoning.unwrap_or(false), &raw.reasoning_options);
        let summary = raw
            .reasoning_summary
            .as_deref()
            .and_then(ReasoningSummary::parse)
            .or_else(|| {
                (!efforts.is_empty() && vendor_defaults_reasoning_summary(vendor))
                    .then_some(ReasoningSummary::Auto)
            });
        let reasoning = ReasoningSpec {
            efforts,
            default: default_effort,
            summary,
        };

        let release_date = raw
            .release_date
            .as_deref()
            .map(str::trim)
            .unwrap_or("")
            .to_string();
        let status_lower = raw
            .status
            .as_deref()
            .map(str::trim)
            .map(str::to_ascii_lowercase)
            .unwrap_or_default();
        let status = if status_lower == "deprecated" {
            "deprecated".to_string()
        } else {
            String::new()
        };
        let model_name = raw
            .name
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(canonical_model)
            .to_string();

        let is_primary = is_primary_first_party_provider(provider_id, vendor);

        let mut points = if is_primary { 600_i32 } else { 400_i32 };
        if status != "deprecated" {
            points += 100;
        }
        if reasoning.efforts.len() > 1 {
            points += 20;
        } else if !reasoning.efforts.is_empty() {
            points += 5;
        }
        if raw_ctx > 0 && raw_out > 0 {
            points += 10;
        }
        if capabilities.image {
            points += 2;
        }

        let score = (points, release_date.clone(), context_window_tokens);
        let entry = CatalogModelEntry {
            model_name,
            context_window_tokens,
            max_output_tokens,
            temperature: raw.temperature,
            top_p: raw.top_p,
            reasoning,
            capabilities,
            release_date,
            status,
            aliases: Vec::new(),
        };

        let alias_lower = model_id.to_ascii_lowercase();
        let canon_lower = canonical_id.to_ascii_lowercase();
        let short_lower = canon_lower
            .split_once('/')
            .map(|(_, rest)| rest)
            .unwrap_or(&canon_lower);
        let record_alias = alias_lower != canon_lower && alias_lower != short_lower;

        match candidates.get_mut(&canonical_id) {
            Some(existing) => {
                if record_alias {
                    existing.aliases.insert(alias_lower);
                }
                if score > existing.score {
                    existing.score = score;
                    existing.entry = entry;
                }
            }
            None => {
                let mut aliases = BTreeSet::new();
                if record_alias {
                    aliases.insert(alias_lower);
                }
                candidates.insert(
                    canonical_id,
                    Candidate {
                        score,
                        entry,
                        aliases,
                    },
                );
            }
        }
    }

    let mut de = serde_json::Deserializer::from_reader(BufReader::with_capacity(16 * 1024, reader));
    ApiRootSeed {
        candidates: &mut candidates,
    }
    .deserialize(&mut de)
    .map_err(|e| ModelClientError::protocol(format!("parse models.dev JSON: {e}")))?;

    let mut models = BTreeMap::new();
    for (canonical_id, mut candidate) in candidates {
        let mut aliases: Vec<String> = candidate.aliases.into_iter().collect();
        aliases.sort_by(|a, b| a.len().cmp(&b.len()).then_with(|| a.cmp(b)));
        aliases.truncate(MAX_ALIASES_PER_MODEL);
        candidate.entry.aliases = aliases;
        models.insert(canonical_id, candidate.entry);
    }

    let model_count = models.len();
    if model_count == 0 {
        return Err(ModelClientError::protocol(
            "models.dev JSON contains zero eligible first-party tool-capable models",
        ));
    }

    Ok(BuiltCatalog {
        metadata: CatalogMetadata {
            schema_version: MODEL_CATALOG_SCHEMA_VERSION,
            source_url: source_url.to_string(),
            updated_at: updated_at.to_string(),
            etag,
            model_count,
            size_bytes: None,
        },
        models,
    })
}

fn resolve_official_canonical<'a>(
    provider_vendor: &'static str,
    model_id: &'a str,
    canonical_model_id: Option<&'a str>,
) -> Option<(&'static str, &'a str)> {
    if let Some(canon) = canonical_model_id.map(str::trim).filter(|s| !s.is_empty())
        && let Some((raw_vendor, rest)) = canon.split_once('/')
    {
        let rest = rest.trim();
        if rest.is_empty() {
            return None;
        }
        // Reject third-party models cross-hosted on an official vendor's cloud
        // (e.g. alibaba-cn hosting deepseek, volcengine hosting glm, tencent-tokenhub hosting kimi).
        if normalize_first_party_vendor(raw_vendor) != Some(provider_vendor) {
            return None;
        }
        return Some((provider_vendor, rest));
    }

    let trimmed_model = model_id.trim();
    if let Some((prefix, rest)) = trimmed_model.split_once('/') {
        let rest = rest.trim();
        if rest.is_empty() {
            return None;
        }
        if normalize_first_party_vendor(prefix) != Some(provider_vendor) {
            return None;
        }
        return Some((provider_vendor, rest));
    }
    (!trimmed_model.is_empty()).then_some((provider_vendor, trimmed_model))
}

/// Download `url` (`models.dev/api.json` or a mirrored `model-catalog.yaml`) into a
/// temporary file on disk (streaming chunks without buffering the full body in RAM),
/// then stream-parse it inside `spawn_blocking`.
pub async fn fetch_models_dev_catalog(
    url: &str,
    existing_etag: Option<&str>,
    updated_at: &str,
) -> Result<CatalogFetchOutcome, ModelClientError> {
    let trimmed = url.trim();
    let parsed = reqwest::Url::parse(trimmed)
        .map_err(|e| ModelClientError::config(format!("invalid catalog URL {trimmed}: {e}")))?;
    if !matches!(parsed.scheme(), "http" | "https") || parsed.host_str().is_none() {
        return Err(ModelClientError::config(format!(
            "catalog URL must use http or https: {trimmed}"
        )));
    }

    crate::ensure_tls_provider();
    let client = Client::builder().timeout(DOWNLOAD_TIMEOUT).build()?;
    let mut req = client
        .get(parsed)
        .header(ACCEPT, "application/json, application/yaml, text/yaml, */*")
        .header(
            USER_AGENT,
            format!("dwo-agent/{}", env!("CARGO_PKG_VERSION")),
        );
    if let Some(etag) = existing_etag.map(str::trim).filter(|s| !s.is_empty()) {
        req = req.header(IF_NONE_MATCH, etag);
    }

    let response = req.send().await?;
    let status = response.status();
    if status == reqwest::StatusCode::NOT_MODIFIED {
        return Ok(CatalogFetchOutcome::NotModified);
    }
    if !status.is_success() {
        let body = response.text().await.unwrap_or_default();
        return Err(crate::base::classify_http_error(status, &body, None));
    }
    let response_etag = response
        .headers()
        .get(ETAG)
        .and_then(|v| v.to_str().ok())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);

    let temp_path = unique_temp_download_path();
    struct TempGuard(PathBuf);
    impl Drop for TempGuard {
        fn drop(&mut self) {
            let _ = std::fs::remove_file(&self.0);
        }
    }
    let guard = TempGuard(temp_path.clone());

    {
        let mut file = tokio::fs::File::create(&guard.0)
            .await
            .map_err(|e| ModelClientError::config(format!("create catalog temp file: {e}")))?;
        let mut stream = response.bytes_stream();
        let mut downloaded = 0_u64;
        while let Some(chunk) = stream.next().await {
            let chunk = chunk?;
            downloaded = downloaded.saturating_add(chunk.len() as u64);
            if downloaded > MAX_DOWNLOAD_BYTES {
                return Err(ModelClientError::protocol(format!(
                    "catalog download exceeded limit ({MAX_DOWNLOAD_BYTES} bytes)"
                )));
            }
            tokio::io::AsyncWriteExt::write_all(&mut file, &chunk)
                .await
                .map_err(|e| ModelClientError::config(format!("write catalog temp file: {e}")))?;
        }
        tokio::io::AsyncWriteExt::flush(&mut file)
            .await
            .map_err(|e| ModelClientError::config(format!("flush catalog temp file: {e}")))?;
    }

    let parse_path = guard.0.clone();
    let url_owned = trimmed.to_string();
    let updated_owned = updated_at.to_string();
    let built = tokio::task::spawn_blocking(move || {
        let file = File::open(&parse_path)
            .map_err(|e| ModelClientError::config(format!("reopen catalog temp file: {e}")))?;
        parse_catalog_file(file, &url_owned, &updated_owned, response_etag)
    })
    .await
    .map_err(|e| ModelClientError::protocol(format!("catalog parse task failed: {e}")))??;

    Ok(CatalogFetchOutcome::Downloaded(built))
}

fn unique_temp_download_path() -> PathBuf {
    let mut random = [0_u8; 8];
    let _ = getrandom::fill(&mut random);
    std::env::temp_dir().join(format!(
        "dwo-model-catalog-{}-{:016x}.tmp",
        std::process::id(),
        u64::from_le_bytes(random)
    ))
}

fn parse_capabilities(
    caps: Option<&RawCapabilities>,
    modalities: Option<&RawModalities>,
) -> ModelCapabilities {
    let mut result = ModelCapabilities::default();
    if let Some(m) = modalities {
        for item in &m.input {
            match item.trim().to_ascii_lowercase().as_str() {
                "image" | "vision" => result.image = true,
                "audio" => result.audio = true,
                "video" => result.video = true,
                _ => {}
            }
        }
    }
    if let Some(c) = caps {
        if let Some(image) = c.image {
            result.image = image;
        } else if let Some(mode_str) = c.image_input.as_deref() {
            result.image = matches!(
                mode_str.trim().to_ascii_lowercase().as_str(),
                "inline" | "fileref" | "file_ref"
            );
        }
        if let Some(audio) = c.audio {
            result.audio = audio;
        }
        if let Some(video) = c.video {
            result.video = video;
        }
    }
    result
}

fn parse_reasoning(
    reasoning_flag: bool,
    options: &[RawReasoningOption],
) -> (Vec<ReasoningEffort>, ReasoningEffort) {
    let mut efforts = Vec::new();
    for opt in options {
        if opt.kind.trim().eq_ignore_ascii_case("effort") {
            for raw in &opt.values {
                if let Some(effort) = map_models_dev_effort(raw)
                    && !efforts.contains(&effort)
                {
                    efforts.push(effort);
                }
            }
            if !efforts.is_empty() {
                break;
            }
        }
    }
    if !efforts.is_empty() {
        let default = choose_default_effort(&efforts, None);
        return (efforts, default);
    }
    if reasoning_flag {
        return (vec![ReasoningEffort::Auto], ReasoningEffort::Auto);
    }
    (Vec::new(), ReasoningEffort::Auto)
}

fn map_models_dev_effort(raw: &str) -> Option<ReasoningEffort> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "none" | "off" | "nonthink" => Some(ReasoningEffort::Off),
        "auto" | "default" => Some(ReasoningEffort::Auto),
        "minimal" | "low" => Some(ReasoningEffort::Low),
        "medium" => Some(ReasoningEffort::Medium),
        "high" => Some(ReasoningEffort::High),
        "xhigh" => Some(ReasoningEffort::XHigh),
        "max" => Some(ReasoningEffort::Max),
        _ => None,
    }
}

fn de_opt_u64<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Option<u64>, D::Error> {
    struct OptU64Visitor;
    impl<'de> Visitor<'de> for OptU64Visitor {
        type Value = Option<u64>;
        fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            f.write_str("optional non-negative integer")
        }
        fn visit_none<E: de::Error>(self) -> Result<Self::Value, E> {
            Ok(None)
        }
        fn visit_unit<E: de::Error>(self) -> Result<Self::Value, E> {
            Ok(None)
        }
        fn visit_u64<E: de::Error>(self, v: u64) -> Result<Self::Value, E> {
            Ok(Some(v))
        }
        fn visit_i64<E: de::Error>(self, v: i64) -> Result<Self::Value, E> {
            Ok(u64::try_from(v).ok())
        }
        fn visit_f64<E: de::Error>(self, v: f64) -> Result<Self::Value, E> {
            Ok((v.is_finite() && v >= 0.0).then_some(v as u64))
        }
        fn visit_str<E: de::Error>(self, v: &str) -> Result<Self::Value, E> {
            Ok(v.trim().parse::<u64>().ok())
        }
    }
    deserializer.deserialize_any(OptU64Visitor)
}

fn de_opt_finite_f64_ignoring_bool<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> Result<Option<f64>, D::Error> {
    struct OptFloatVisitor;
    impl<'de> Visitor<'de> for OptFloatVisitor {
        type Value = Option<f64>;
        fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            f.write_str("optional finite float or ignored bool")
        }
        fn visit_none<E: de::Error>(self) -> Result<Self::Value, E> {
            Ok(None)
        }
        fn visit_unit<E: de::Error>(self) -> Result<Self::Value, E> {
            Ok(None)
        }
        fn visit_bool<E: de::Error>(self, _: bool) -> Result<Self::Value, E> {
            Ok(None)
        }
        fn visit_f64<E: de::Error>(self, v: f64) -> Result<Self::Value, E> {
            Ok(v.is_finite().then_some(v))
        }
        fn visit_u64<E: de::Error>(self, v: u64) -> Result<Self::Value, E> {
            Ok(Some(v as f64))
        }
        fn visit_i64<E: de::Error>(self, v: i64) -> Result<Self::Value, E> {
            Ok(Some(v as f64))
        }
        fn visit_str<E: de::Error>(self, v: &str) -> Result<Self::Value, E> {
            Ok(v.trim().parse::<f64>().ok().filter(|n| n.is_finite()))
        }
    }
    deserializer.deserialize_any(OptFloatVisitor)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn catalog_status_and_upgrades_use_only_the_header() {
        let dir = tempfile::tempdir().unwrap();
        let local = dir.path().join(MODEL_CATALOG_REL_PATH);
        std::fs::create_dir_all(local.parent().unwrap()).unwrap();
        std::fs::write(&local, "models: {}").unwrap();
        let missing = model_catalog_status(dir.path());
        assert_eq!(missing["available"], false);
        assert_eq!(missing["modelCount"], 0);
        assert_eq!(missing["sourceUrl"], DEFAULT_MODELS_DEV_URL);
        let bundle = dir.path().join("bundle.yaml");
        let header = "schemaVersion: 2\nupdatedAt: '2026-01-01'\nmodelCount: 3\nmodels:\n";
        std::fs::write(&bundle, header).unwrap();
        assert!(should_seed_catalog(&bundle, &local));
        std::fs::write(&local, header).unwrap();
        assert!(!should_seed_catalog(&bundle, &local));
        let value = model_catalog_status(dir.path());
        assert_eq!(value["available"], true);
        assert_eq!(value["sizeBytes"], header.len());
        assert_eq!(value["modelCount"], 3);
        std::fs::write(&bundle, header.replace("01-01", "01-02")).unwrap();
        assert!(should_seed_catalog(&bundle, &local));
        std::fs::write(&bundle, header.replace("Version: 2", "Version: 1")).unwrap();
        assert!(!should_seed_catalog(&bundle, &local));
    }

    #[test]
    fn streams_models_dev_json_filters_first_party_drops_no_tool_and_maps_multimodal() {
        let json = r#"{
          "openai": {
            "name": "OpenAI",
            "models": {
              "gpt-test": {
                "id": "gpt-test",
                "name": "GPT Test",
                "description": "Huge description skipped",
                "canonical_model_id": "openai/gpt-test",
                "tool_call": true,
                "reasoning": true,
                "reasoning_options": [
                  {"type": "effort", "values": ["none", "minimal", "low", "medium", "high", "xhigh", "max"]}
                ],
                "temperature": false,
                "top_p": 0.95,
                "modalities": {"input": ["text", "image", "audio"], "output": ["text"]},
                "limit": {"context": 1000000, "output": 128000},
                "release_date": "2026-11-20"
              },
              "text-only-no-tool": {
                "id": "text-only-no-tool",
                "name": "No Tool",
                "canonical_model_id": "openai/text-only-no-tool",
                "tool_call": false,
                "limit": {"context": 128000, "output": 4096},
                "modalities": {"input": ["text"], "output": ["text"]}
              },
              "img-gen": {
                "id": "img-gen",
                "name": "Image Gen",
                "tool_call": false,
                "modalities": {"input": ["text"], "output": ["image"]},
                "limit": {"context": 4096, "output": 1024}
              }
            }
          },
          "volcengine": {
            "name": "Volcengine",
            "models": {
              "doubao-seed-2-0-pro-260215": {
                "id": "doubao-seed-2-0-pro-260215",
                "name": "Seed 2.0 Pro",
                "canonical_model_id": "bytedance-seed/seed-2.0-pro",
                "tool_call": true,
                "modalities": {"input": ["text", "image", "video"], "output": ["text"]},
                "limit": {"context": 256000, "output": 32000}
              },
              "deepseek-v4-1-flash-260910": {
                "id": "deepseek-v4-1-flash-260910",
                "name": "Cross-Hosted DeepSeek",
                "canonical_model_id": "deepseek/deepseek-v4.1-flash",
                "tool_call": true,
                "modalities": {"input": ["text"], "output": ["text"]},
                "limit": {"context": 1000000, "output": 384000}
              }
            }
          },
          "deepseek": {
            "name": "DeepSeek",
            "models": {
              "deepseek-flash": {
                "id": "deepseek-flash",
                "name": "DeepSeek V4.1 Flash 1017",
                "canonical_model_id": "deepseek/deepseek-v4.1-flash-1017",
                "tool_call": true,
                "modalities": {"input": ["text", "image"], "output": ["text"]},
                "limit": {"context": 1048576, "output": 393216},
                "release_date": "2026-10-17"
              }
            }
          },
          "openrouter": {
            "name": "OpenRouter",
            "models": {
              "openai/gpt-test:free": {
                "id": "openai/gpt-test:free",
                "name": "GPT Test Free",
                "canonical_model_id": "openai/gpt-test",
                "tool_call": true,
                "modalities": {"input": ["text", "image"], "output": ["text"]},
                "limit": {"context": 5000000, "output": 32000},
                "release_date": "2026-12-01"
              },
              "deepseek/deepseek-v4.1-flash": {
                "id": "deepseek/deepseek-v4.1-flash",
                "name": "DeepSeek V4.1 Flash Marathon",
                "canonical_model_id": "deepseek/deepseek-v4.1-flash",
                "tool_call": true,
                "modalities": {"input": ["text", "image"], "output": ["text"]},
                "limit": {"context": 5000000, "output": 384000},
                "release_date": "2026-09-10"
              },
              "some-aggregator-only": {
                "id": "some-aggregator-only",
                "name": "Aggregator Junk",
                "tool_call": true,
                "modalities": {"input": ["text"], "output": ["text"]},
                "limit": {"context": 128000, "output": 16000}
              }
            }
          }
        }"#;

        let built = parse_models_dev_json_reader(
            Cursor::new(json.as_bytes()),
            DEFAULT_MODELS_DEV_URL,
            "2026-12-09T09:00:00Z",
            Some("\"abc\"".to_string()),
        )
        .unwrap();

        // Only official first-party channels' own tool-capable models survive;
        // third-party providers (openrouter) and cross-hosted models on official clouds are dropped.
        assert_eq!(built.metadata.schema_version, MODEL_CATALOG_SCHEMA_VERSION);
        assert_eq!(built.metadata.model_count, 3);
        assert!(!built.models.contains_key("openai/text-only-no-tool"));
        assert!(!built.models.contains_key("openai/img-gen"));
        assert!(!built.models.contains_key("openrouter/some-aggregator-only"));
        assert!(!built.models.contains_key("deepseek/deepseek-v4.1-flash"));

        // First-party openai metadata is preserved cleanly with zero third-party alias pollution.
        let gpt = &built.models["openai/gpt-test"];
        assert_eq!(gpt.model_name, "GPT Test");
        assert_eq!(gpt.context_window_tokens, 1_000_000);
        assert_eq!(gpt.max_output_tokens, 128_000);
        assert_eq!(gpt.temperature, None);
        assert_eq!(gpt.top_p, Some(0.95));
        assert_eq!(gpt.reasoning.summary, Some(ReasoningSummary::Auto));
        assert_eq!(
            gpt.reasoning.efforts,
            vec![
                ReasoningEffort::Off,
                ReasoningEffort::Low,
                ReasoningEffort::Medium,
                ReasoningEffort::High,
                ReasoningEffort::XHigh,
                ReasoningEffort::Max,
            ]
        );
        assert_eq!(gpt.reasoning.default, ReasoningEffort::Medium);
        assert!(gpt.capabilities.image);
        assert!(gpt.capabilities.audio);
        assert!(!gpt.capabilities.video);
        assert!(gpt.aliases.is_empty());

        // Official deepseek keeps only its own model + official alias.
        let ds = &built.models["deepseek/deepseek-v4.1-flash-1017"];
        assert_eq!(ds.model_name, "DeepSeek V4.1 Flash 1017");
        assert_eq!(ds.aliases, vec!["deepseek-flash".to_string()]);

        // volcengine normalizes its own bytedance-seed model cleanly to `bytedance`,
        // while dropping cross-hosted deepseek models.
        let seed = &built.models["bytedance/seed-2.0-pro"];
        assert!(seed.capabilities.image);
        assert!(seed.capabilities.video);
        assert_eq!(seed.aliases, vec!["doubao-seed-2-0-pro-260215".to_string()]);

        // Round-trip through YAML file with streaming header/lookup/scan.
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("model-catalog.yaml");
        write_catalog_yaml(File::create(&path).unwrap(), &built).unwrap();

        let meta = read_catalog_metadata(&path).unwrap().unwrap();
        assert_eq!(meta.schema_version, 2);
        assert_eq!(meta.model_count, 3);
        assert_eq!(meta.etag.as_deref(), Some("\"abc\""));
        assert!(meta.size_bytes.unwrap_or(0) > 0);

        let wanted = HashSet::from([
            "openai/gpt-test".to_string(),
            "deepseek/deepseek-flash".to_string(),
        ]);
        let found = lookup_profiles_streaming(&path, &wanted).unwrap();
        assert_eq!(found.len(), 2);
        assert_eq!(found["openai/gpt-test"].max_output_tokens, 128_000);
        assert!(found["openai/gpt-test"].capabilities.image);
        assert_eq!(
            found["openai/gpt-test"].reasoning.summary,
            Some(ReasoningSummary::Auto)
        );
        // Official alias (`deepseek-flash` -> `deepseek/deepseek-v4.1-flash-1017`) resolves cleanly.
        assert_eq!(
            found["deepseek/deepseek-flash"].context_window_tokens,
            1_048_576
        );

        let summaries = summarize_catalog_families_streaming(&path, None).unwrap();
        assert_eq!(summaries.len(), 3);
        assert_eq!(summaries[0].family, "bytedance");
        assert_eq!(summaries[1].family, "deepseek");
        assert_eq!(summaries[2].family, "openai");

        let loaded = load_catalog_family_streaming(&path, "openai")
            .unwrap()
            .unwrap();
        assert_eq!(loaded.models.len(), 1);
        assert!(loaded.models.contains_key("gpt-test"));
        assert!(
            load_catalog_family_streaming(&path, "missing")
                .unwrap()
                .is_none()
        );
    }
}
