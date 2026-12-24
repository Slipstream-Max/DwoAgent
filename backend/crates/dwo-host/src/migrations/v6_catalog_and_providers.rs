//! v6: Migrate legacy scattered `config/providers/<id>.yaml` files and v1
//! `config/models/model-extra.yaml` / `model-catalog.yaml` into the unified
//! symmetric Catalog + Extra layout:
//!
//! - `config/models/model-catalog.yaml` (schemaVersion 2, 15 first-party vendors)
//! - `config/models/model-extra.yaml` (no `baseUrl`/`hostedTools`/`promptCacheKey`,
//!   multimodal `capabilities`, grouped `reasoning`, canonical 15-vendor prefixes)
//! - `config/providers/provider-catalog.yaml` (schemaVersion 1, bundled presets)
//! - `config/providers/provider-extra.yaml` (single-file user providers with explicit `enabled`,
//!   endpoint-level `hostedTools`/`imageFileUrl`/`promptCacheKey`, normalized `profile` refs)

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use dwo_agent_service::{
    AgentProviderConfig, MODEL_CATALOG_FILE, MODEL_EXTRA_FILE, ModelCapabilities, ModelFamilySpec,
    ModelSpec, PROVIDER_CATALOG_FILE, PROVIDER_EXTRA_FILE, PROVIDERS_DIR, ReasoningEffort,
    ReasoningSpec, ReasoningSummary, locate_bundled_catalog_path,
    locate_bundled_provider_catalog_path, lookup_profiles_streaming, read_extra_providers,
    read_provider_catalog_at, resolve_catalog_path, serialize_extra_model_families,
    serialize_extra_providers, should_seed_catalog, should_seed_provider_catalog,
};
use indexmap::IndexMap;
use serde_json::{Map, Value};

pub async fn run(profile_root: &Path) -> Result<()> {
    // Capture any pre-v6 `model-catalog.yaml` before replacing it with the bundled v2 seed,
    // so active providers referencing non-first-party catalog entries can snapshot their specs.
    let model_catalog_dst = profile_root.join(MODEL_CATALOG_FILE);
    let legacy_catalog_raw = if model_catalog_dst.is_file() {
        let is_legacy = dwo_agent_service::read_catalog_metadata(&model_catalog_dst)
            .ok()
            .flatten()
            .is_none_or(|meta| {
                meta.schema_version < dwo_agent_service::MODEL_CATALOG_SCHEMA_VERSION
            });
        if is_legacy {
            std::fs::read_to_string(&model_catalog_dst).ok()
        } else {
            None
        }
    } else {
        None
    };

    // 1. Seed bundled v2 model catalog and v1 provider catalog if available on disk.
    if let Some(bundled_models) = locate_bundled_catalog_path()
        && should_seed_catalog(&bundled_models, &model_catalog_dst)
    {
        if let Some(parent) = model_catalog_dst.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let _ = std::fs::copy(&bundled_models, &model_catalog_dst);
    }
    let provider_catalog_dst = profile_root.join(PROVIDER_CATALOG_FILE);
    if let Some(bundled_providers) = locate_bundled_provider_catalog_path()
        && should_seed_provider_catalog(&bundled_providers, &provider_catalog_dst)
    {
        if let Some(parent) = provider_catalog_dst.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let _ = std::fs::copy(&bundled_providers, &provider_catalog_dst);
    }

    let provider_catalog = read_provider_catalog_at(Some(profile_root)).unwrap_or_default();

    // 2. Migrate `config/models/model-extra.yaml`.
    let model_extra_path = profile_root.join(MODEL_EXTRA_FILE);
    let had_model_extra = model_extra_path.is_file();
    let mut extra_families = migrate_model_extra_file(&model_extra_path)?;

    // 3. Migrate scattered `config/providers/<id>.yaml` -> `config/providers/provider-extra.yaml`.
    let provider_extra_path = profile_root.join(PROVIDER_EXTRA_FILE);
    let mut providers_extra = read_extra_providers(&provider_extra_path).unwrap_or_default();
    let legacy_provider_files = collect_legacy_provider_files(&profile_root.join(PROVIDERS_DIR))?;
    let mut migrated_provider_count = 0usize;

    for file_path in &legacy_provider_files {
        let Some(id) = file_path.file_stem().and_then(|s| s.to_str()) else {
            continue;
        };
        if providers_extra.contains_key(id) {
            continue;
        }
        let raw = std::fs::read_to_string(file_path)
            .with_context(|| format!("read legacy provider file {}", file_path.display()))?;
        let parsed: Value = if raw.trim().is_empty() {
            Value::Object(Map::new())
        } else {
            serde_saphyr::from_str(&raw)
                .with_context(|| format!("parse legacy provider file {}", file_path.display()))?
        };
        let preset = lookup_provider_preset(id, &provider_catalog);
        let migrated = migrate_provider_value(id, parsed, preset.as_ref())
            .with_context(|| format!("migrate legacy provider {id}"))?;
        providers_extra.insert(id.to_string(), migrated);
        migrated_provider_count += 1;
    }

    // 4. Preserve any referenced profiles that are missing from both `model-extra.yaml` and the
    //    new v2 `model-catalog.yaml`, recovering their definition from the old v1 catalog if possible.
    let mut referenced_profiles = HashSet::new();
    for provider in providers_extra.values() {
        if !provider.enabled {
            continue;
        }
        for entry in provider.models.values() {
            if let Some(profile) = entry.profile.as_deref() {
                let already_in_extra = profile
                    .split_once('/')
                    .and_then(|(fam, mid)| extra_families.get(fam).and_then(|f| f.models.get(mid)))
                    .is_some();
                if !already_in_extra {
                    referenced_profiles.insert(profile.to_string());
                }
            }
        }
    }
    if !referenced_profiles.is_empty() {
        let found_in_new: HashSet<String> = resolve_catalog_path(Some(profile_root))
            .as_deref()
            .and_then(|path| lookup_profiles_streaming(path, &referenced_profiles).ok())
            .map(|map| map.into_keys().collect())
            .unwrap_or_default();
        let missing: HashSet<String> = referenced_profiles
            .into_iter()
            .filter(|p| !found_in_new.contains(p))
            .collect();
        if !missing.is_empty()
            && let Some(raw_legacy) = legacy_catalog_raw.as_deref()
        {
            recover_missing_profiles_from_legacy_catalog(raw_legacy, &missing, &mut extra_families);
        }
    }

    // 5. Deduplicate models in `model-extra.yaml` that are already identical in the new catalog.
    if !extra_families.is_empty()
        && let Some(catalog_path) = resolve_catalog_path(Some(profile_root))
    {
        prune_identical_catalog_entries(&catalog_path, &mut extra_families);
    }

    // 6. Atomically write migrated files before deleting legacy scattered provider YAMLs.
    if !extra_families.is_empty() {
        let bytes = serialize_extra_model_families(&extra_families)?;
        dwo_platform::atomic_file::write_private(&model_extra_path, bytes).await?;
    } else if had_model_extra {
        let _ = tokio::fs::remove_file(&model_extra_path).await;
    }

    if !providers_extra.is_empty() {
        let bytes = serialize_extra_providers(&providers_extra)?;
        dwo_platform::atomic_file::write_private(&provider_extra_path, bytes).await?;
    }

    for file_path in &legacy_provider_files {
        let _ = tokio::fs::remove_file(file_path).await;
    }

    if migrated_provider_count > 0 || had_model_extra {
        tracing::info!(
            providers = migrated_provider_count,
            model_families = extra_families.len(),
            "migrated profile to v6 unified catalog + extra layout"
        );
    }
    Ok(())
}

fn collect_legacy_provider_files(dir: &Path) -> Result<Vec<PathBuf>> {
    if !dir.is_dir() {
        return Ok(Vec::new());
    }
    let mut files = Vec::new();
    for entry in std::fs::read_dir(dir)? {
        let path = entry?.path();
        if !path.is_file() {
            continue;
        }
        let Some(ext) = path.extension().and_then(|e| e.to_str()) else {
            continue;
        };
        if !matches!(ext, "yaml" | "yml") {
            continue;
        }
        let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        if name.eq_ignore_ascii_case("provider-catalog.yaml")
            || name.eq_ignore_ascii_case("provider-extra.yaml")
        {
            continue;
        }
        files.push(path);
    }
    files.sort();
    Ok(files)
}

fn canonical_preset_id(id: &str) -> &str {
    match id {
        "claude" => "anthropic",
        "grok" => "xai",
        other => other,
    }
}

fn lookup_provider_preset(
    id: &str,
    catalog: &IndexMap<String, AgentProviderConfig>,
) -> Option<AgentProviderConfig> {
    let key = canonical_preset_id(id);
    if let Some(found) = catalog.get(key) {
        return Some(found.clone());
    }
    // Fallback metadata for legacy diff files when `provider-catalog.yaml` is not bundled
    // (for example inside isolated unit tests).
    fallback_legacy_preset(key)
}

fn fallback_legacy_preset(id: &str) -> Option<AgentProviderConfig> {
    let make = |name: &str,
                url: &str,
                hosted: &[&str],
                image_file_url: Option<&str>,
                cache_key: Option<&str>| AgentProviderConfig {
        display_name: Some(name.to_string()),
        base_url: Some(url.to_string()),
        enabled: false,
        hosted_tools: hosted.iter().map(|s| (*s).to_string()).collect(),
        image_file_url: image_file_url.map(str::to_string),
        prompt_cache_key: cache_key.map(str::to_string),
        ..AgentProviderConfig::default()
    };
    match id {
        "deepseek" => Some(make(
            "DeepSeek",
            "https://api.deepseek.com",
            &["deepseek_web_search", "deepseek_read_url"],
            Some("https://api.deepseek.com/files"),
            None,
        )),
        "openai" => Some(make(
            "OpenAI",
            "https://api.openai.com/v1",
            &["web_search"],
            None,
            Some("session"),
        )),
        "anthropic" => Some(make(
            "Anthropic",
            "https://api.anthropic.com/v1",
            &[],
            None,
            None,
        )),
        "qwen" => Some(make(
            "通义千问",
            "https://dashscope.aliyuncs.com/compatible-mode/v1",
            &["web_search", "web_extractor"],
            None,
            None,
        )),
        "qwen-intl" => Some(make(
            "通义千问国际",
            "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
            &["web_search", "web_extractor"],
            None,
            None,
        )),
        "xai" => Some(make(
            "xAI",
            "https://api.x.ai/v1",
            &["web_search", "x_search"],
            None,
            None,
        )),
        "zhipu" => Some(make(
            "智谱",
            "https://open.bigmodel.cn/api/v1",
            &[],
            None,
            None,
        )),
        "zhipu-coding" => Some(make(
            "智谱 Coding",
            "https://open.bigmodel.cn/api/coding/v1",
            &[],
            None,
            None,
        )),
        "zhipu-intl" => Some(make("智谱国际", "https://api.z.ai/api/v1", &[], None, None)),
        "tencent" => Some(make(
            "腾讯 TokenHub",
            "https://tokenhub.tencentmaas.com/v1",
            &[],
            None,
            None,
        )),
        "minimax" => Some(make(
            "MiniMax",
            "https://api.minimaxi.com/v1",
            &[],
            None,
            None,
        )),
        "stepfun" => Some(make(
            "阶跃星辰",
            "https://api.stepfun.com/v1",
            &[],
            None,
            None,
        )),
        "volcengine" => Some(make(
            "火山方舟",
            "https://ark.cn-beijing.volces.com/api/v3",
            &[],
            None,
            None,
        )),
        "openrouter" => Some(make(
            "OpenRouter",
            "https://openrouter.ai/api/v1",
            &[],
            None,
            None,
        )),
        "ollama" => Some(make("Ollama", "http://127.0.0.1:11434/v1", &[], None, None)),
        _ => None,
    }
}

pub(crate) fn canonical_family_name(raw: &str) -> String {
    match raw.trim().to_ascii_lowercase().as_str() {
        "claude" | "anthropic" => "anthropic".to_string(),
        "gemini" | "google" => "google".to_string(),
        "qwen" | "alibaba" | "alibaba-cn" | "alibaba-coding-plan" | "alibaba-coding-plan-cn" => {
            "alibaba".to_string()
        }
        "kimi" | "moonshot" | "moonshotai" | "moonshotai-cn" => "moonshotai".to_string(),
        "grok" | "xai" | "x-ai" => "xai".to_string(),
        "zhipu" | "zhipuai" | "zhipuai-coding-plan" | "zai" | "zai-coding-plan" => {
            "zhipuai".to_string()
        }
        "bytedance" | "bytedance-seed" => "bytedance".to_string(),
        "minimax" | "minimax-cn" | "minimax-coding-plan" | "minimax-cn-coding-plan" => {
            "minimax".to_string()
        }
        "stepfun" | "stepfun-step-plan" => "stepfun".to_string(),
        "tencent" | "tencent-coding-plan" => "tencent".to_string(),
        "mistral" | "mistralai" => "mistral".to_string(),
        "meta" | "meta-llama" => "meta".to_string(),
        _ => raw.trim().to_string(),
    }
}

pub(crate) fn canonical_model_id(canonical_family: &str, raw_model_id: &str) -> String {
    let trimmed = raw_model_id.trim();
    if canonical_family == "deepseek" && trimmed == "deepseek-flash" {
        return "deepseek-v4.1-flash".to_string();
    }
    if canonical_family == "anthropic" {
        for prefix in [
            "claude-fable-",
            "claude-opus-",
            "claude-sonnet-",
            "claude-haiku-",
            "claude-mythos-",
        ] {
            if let Some(rest) = trimmed.strip_prefix(prefix)
                && let Some((major, minor)) = rest.split_once('.')
                && !major.is_empty()
                && !minor.is_empty()
                && major.bytes().all(|b| b.is_ascii_digit())
                && minor.bytes().all(|b| b.is_ascii_digit())
            {
                return format!("{prefix}{major}-{minor}");
            }
        }
    }
    trimmed.to_string()
}

pub(crate) fn canonical_profile_ref(raw: &str) -> String {
    let Some((raw_family, raw_model)) = raw.split_once('/') else {
        return raw.trim().to_string();
    };
    let family = canonical_family_name(raw_family);
    let model = canonical_model_id(&family, raw_model);
    format!("{family}/{model}")
}

fn migrate_provider_value(
    _id: &str,
    raw: Value,
    preset: Option<&AgentProviderConfig>,
) -> Result<AgentProviderConfig> {
    let mut obj = raw.as_object().cloned().unwrap_or_default();

    // Strip obsolete preset/display metadata fields that no longer exist in v6.
    for obsolete in [
        "brandGroup",
        "brandLabel",
        "channelLabel",
        "brandOrder",
        "channelOrder",
    ] {
        obj.remove(obsolete);
    }

    // Backfill missing top-level fields from catalog preset (handles legacy diff files
    // such as `deepseek.yaml` which omitted `baseUrl`, `displayName`, `hostedTools`, etc.).
    if let Some(preset) = preset {
        if !obj.contains_key("displayName")
            && let Some(name) = &preset.display_name
        {
            obj.insert("displayName".to_string(), Value::String(name.clone()));
        }
        if !obj.contains_key("baseUrl")
            && let Some(url) = &preset.base_url
        {
            obj.insert("baseUrl".to_string(), Value::String(url.clone()));
        }
        if !obj.contains_key("hostedTools") && !preset.hosted_tools.is_empty() {
            obj.insert(
                "hostedTools".to_string(),
                Value::Array(
                    preset
                        .hosted_tools
                        .iter()
                        .cloned()
                        .map(Value::String)
                        .collect(),
                ),
            );
        }
        if !obj.contains_key("imageFileUrl")
            && let Some(url) = &preset.image_file_url
        {
            obj.insert("imageFileUrl".to_string(), Value::String(url.clone()));
        }
        if !obj.contains_key("promptCacheKey")
            && let Some(key) = &preset.prompt_cache_key
        {
            obj.insert("promptCacheKey".to_string(), Value::String(key.clone()));
        }
        if !obj.contains_key("models") && !preset.models.is_empty() {
            obj.insert("models".to_string(), serde_json::to_value(&preset.models)?);
        }
    }

    // Any existing legacy provider file was actively configured by the user.
    if !obj.contains_key("enabled") {
        obj.insert("enabled".to_string(), Value::Bool(true));
    }

    let provider_has_hosted_tools = obj
        .get("hostedTools")
        .and_then(Value::as_array)
        .is_some_and(|arr| !arr.is_empty());
    let provider_image_file_url = obj
        .get("imageFileUrl")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);

    if let Some(models_obj) = obj.get_mut("models").and_then(Value::as_object_mut) {
        for entry_val in models_obj.values_mut() {
            if let Some(entry) = entry_val.as_object_mut() {
                migrate_provider_model_entry(
                    entry,
                    provider_has_hosted_tools,
                    provider_image_file_url.as_deref(),
                );
            }
        }
    }

    serde_json::from_value(Value::Object(obj)).context("deserialize migrated provider")
}

fn migrate_provider_model_entry(
    entry: &mut Map<String, Value>,
    provider_has_hosted_tools: bool,
    provider_image_file_url: Option<&str>,
) {
    if let Some(profile) = entry
        .get("profile")
        .and_then(Value::as_str)
        .map(canonical_profile_ref)
    {
        entry.insert("profile".to_string(), Value::String(profile));
    }

    // Strip redundant `hostedTools: []` when the provider itself defines no hostedTools.
    if !provider_has_hosted_tools
        && entry
            .get("hostedTools")
            .and_then(Value::as_array)
            .is_some_and(|arr| arr.is_empty())
    {
        entry.remove("hostedTools");
    }

    // Migrate legacy `capabilities.imageInput` / `capabilities.imageFileUrl`.
    if let Some(caps) = entry
        .get("capabilities")
        .and_then(Value::as_object)
        .cloned()
        && let Some(mode) = caps.get("imageInput").and_then(Value::as_str)
    {
        let mut next_caps = Map::new();
        for key in ["audio", "video"] {
            if caps.get(key).and_then(Value::as_bool) == Some(true) {
                next_caps.insert(key.to_string(), Value::Bool(true));
            }
        }
        match mode {
            "fileRef" => {
                next_caps.insert("image".to_string(), Value::Bool(true));
                if let Some(url) = caps
                    .get("imageFileUrl")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    && provider_image_file_url != Some(url)
                {
                    entry.insert("imageFileUrl".to_string(), Value::String(url.to_string()));
                }
                entry.insert("capabilities".to_string(), Value::Object(next_caps));
            }
            "inline" => {
                next_caps.insert("image".to_string(), Value::Bool(true));
                if provider_image_file_url.is_some() && !entry.contains_key("imageFileUrl") {
                    // Explicitly override provider-level fileRef back to inline.
                    entry.insert("imageFileUrl".to_string(), Value::String(String::new()));
                }
                entry.insert("capabilities".to_string(), Value::Object(next_caps));
            }
            "none" => {
                // Explicitly disable image input even if the catalog entry has `image: true`.
                entry.insert("capabilities".to_string(), Value::Object(next_caps));
            }
            _ => {
                entry.remove("capabilities");
            }
        }
    }

    // Migrate legacy flat reasoning fields -> grouped `reasoning: { efforts, default, summary }`.
    migrate_reasoning_fields(entry);
}

fn migrate_reasoning_fields(entry: &mut Map<String, Value>) {
    let legacy_efforts = entry.remove("reasoningEfforts");
    let legacy_default = entry.remove("defaultReasoningEffort");
    let legacy_summary = entry.remove("reasoningSummary");

    if entry.contains_key("reasoning") {
        return;
    }
    if legacy_efforts.is_none() && legacy_default.is_none() && legacy_summary.is_none() {
        return;
    }
    let mut reasoning = Map::new();
    if let Some(efforts) = legacy_efforts
        && !efforts.is_null()
    {
        reasoning.insert("efforts".to_string(), efforts);
    }
    if let Some(default) = legacy_default
        && !default.is_null()
    {
        reasoning.insert("default".to_string(), default);
    }
    if let Some(summary) = legacy_summary
        && !summary.is_null()
    {
        reasoning.insert("summary".to_string(), summary);
    }
    if !reasoning.is_empty() {
        entry.insert("reasoning".to_string(), Value::Object(reasoning));
    }
}

fn migrate_model_extra_file(path: &Path) -> Result<BTreeMap<String, ModelFamilySpec>> {
    if !path.is_file() {
        return Ok(BTreeMap::new());
    }
    let raw = std::fs::read_to_string(path)
        .with_context(|| format!("read legacy model-extra {}", path.display()))?;
    if raw.trim().is_empty() {
        return Ok(BTreeMap::new());
    }
    let doc: Value = serde_saphyr::from_str(&raw)
        .with_context(|| format!("parse legacy model-extra {}", path.display()))?;
    let Some(raw_families) = doc.get("families").and_then(Value::as_object) else {
        return Ok(BTreeMap::new());
    };

    let mut out: BTreeMap<String, ModelFamilySpec> = BTreeMap::new();
    for (raw_family, fam_val) in raw_families {
        let Some(fam_obj) = fam_val.as_object() else {
            continue;
        };
        let canonical_fam = canonical_family_name(raw_family);
        let raw_display = fam_obj
            .get("displayName")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty());
        // Drop case-only redundant displayName (e.g. `Gemini` for `gemini`/`google`, `Kimi` for `kimi`/`moonshotai`)
        // so catalog rows stay uniform single-line items.
        let cleaned_display = raw_display
            .filter(|name| {
                !name.eq_ignore_ascii_case(raw_family) && !name.eq_ignore_ascii_case(&canonical_fam)
            })
            .map(str::to_string);

        let entry = out
            .entry(canonical_fam.clone())
            .or_insert_with(|| ModelFamilySpec {
                display_name: cleaned_display.clone(),
                models: BTreeMap::new(),
            });
        if entry.display_name.is_none() && cleaned_display.is_some() {
            entry.display_name = cleaned_display;
        }
        if let Some(models_obj) = fam_obj.get("models").and_then(Value::as_object) {
            for (raw_model_id, model_val) in models_obj {
                let Some(spec) = migrate_model_spec_value(model_val) else {
                    continue;
                };
                let canonical_id = canonical_model_id(&canonical_fam, raw_model_id);
                entry.models.insert(canonical_id, spec);
            }
        }
    }
    out.retain(|_, fam| !fam.models.is_empty());
    Ok(out)
}

fn migrate_model_spec_value(raw: &Value) -> Option<ModelSpec> {
    let obj = raw.as_object()?;
    let context_window_tokens = obj.get("contextWindowTokens").and_then(Value::as_u64)?;
    let max_output_tokens = obj
        .get("maxOutputTokens")
        .and_then(Value::as_u64)
        .and_then(|v| u32::try_from(v).ok())?;
    if context_window_tokens == 0 || max_output_tokens == 0 {
        return None;
    }
    let model_name = obj
        .get("modelName")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let temperature = obj.get("temperature").and_then(Value::as_f64);
    let top_p = obj.get("topP").and_then(Value::as_f64);
    let extra_body = obj
        .get("extraBody")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();

    let reasoning = if let Some(r) = obj.get("reasoning") {
        serde_json::from_value::<ReasoningSpec>(r.clone()).unwrap_or_default()
    } else {
        let efforts: Vec<ReasoningEffort> = obj
            .get("reasoningEfforts")
            .and_then(|v| serde_json::from_value(v.clone()).ok())
            .unwrap_or_default();
        let default = obj
            .get("defaultReasoningEffort")
            .and_then(|v| serde_json::from_value::<ReasoningEffort>(v.clone()).ok())
            .unwrap_or_else(|| efforts.first().copied().unwrap_or(ReasoningEffort::Auto));
        let summary: Option<ReasoningSummary> = obj
            .get("reasoningSummary")
            .and_then(|v| serde_json::from_value(v.clone()).ok());
        ReasoningSpec {
            efforts,
            default,
            summary,
        }
    };

    let capabilities = if let Some(caps) = obj.get("capabilities").and_then(Value::as_object) {
        let image = caps
            .get("image")
            .and_then(Value::as_bool)
            .unwrap_or_else(|| {
                matches!(
                    caps.get("imageInput").and_then(Value::as_str),
                    Some("inline" | "fileRef")
                )
            });
        let audio = caps.get("audio").and_then(Value::as_bool).unwrap_or(false);
        let video = caps.get("video").and_then(Value::as_bool).unwrap_or(false);
        ModelCapabilities {
            image,
            audio,
            video,
        }
    } else {
        ModelCapabilities::default()
    };

    Some(ModelSpec {
        model_name,
        context_window_tokens,
        max_output_tokens,
        temperature,
        top_p,
        extra_body,
        reasoning,
        capabilities,
    })
}

fn recover_missing_profiles_from_legacy_catalog(
    raw_legacy_catalog: &str,
    missing: &HashSet<String>,
    extra_families: &mut BTreeMap<String, ModelFamilySpec>,
) {
    let Ok(doc) = serde_saphyr::from_str::<Value>(raw_legacy_catalog) else {
        return;
    };
    let Some(models) = doc.get("models").and_then(Value::as_object) else {
        return;
    };
    let mut by_canonical: HashMap<String, &Value> = HashMap::new();
    for (key, val) in models {
        let canon = canonical_profile_ref(key);
        if missing.contains(&canon) {
            by_canonical.entry(canon).or_insert(val);
        }
    }
    for profile in missing {
        let Some(raw_val) = by_canonical.get(profile).copied() else {
            continue;
        };
        let Some(spec) = migrate_model_spec_value(raw_val) else {
            continue;
        };
        if let Some((family, model_id)) = profile.split_once('/') {
            let fam = extra_families
                .entry(family.to_string())
                .or_insert_with(|| ModelFamilySpec {
                    display_name: None,
                    models: BTreeMap::new(),
                });
            fam.models.entry(model_id.to_string()).or_insert(spec);
        }
    }
}

fn prune_identical_catalog_entries(
    catalog_path: &Path,
    extra_families: &mut BTreeMap<String, ModelFamilySpec>,
) {
    let mut wanted = HashSet::new();
    for (family, spec) in extra_families.iter() {
        for model_id in spec.models.keys() {
            wanted.insert(format!("{family}/{model_id}"));
        }
    }
    if wanted.is_empty() {
        return;
    }
    let Ok(catalog_specs) = lookup_profiles_streaming(catalog_path, &wanted) else {
        return;
    };
    for (family, spec) in extra_families.iter_mut() {
        spec.models.retain(|model_id, model_spec| {
            let key = format!("{family}/{model_id}");
            catalog_specs.get(&key) != Some(model_spec)
        });
    }
    extra_families.retain(|_, fam| !fam.models.is_empty() || fam.display_name.is_some());
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn migrates_scattered_providers_legacy_diff_and_model_extra() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join("config/providers")).unwrap();
        std::fs::create_dir_all(root.path().join("config/models")).unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "test").unwrap();
        std::fs::write(
            root.path().join("profile.yaml"),
            "policyMode: full_access\nmodel:\n  default:\n    model: deepseek/deepseek-flash\n    reasoning: max\n",
        )
        .unwrap();

        // Plant a v2 model catalog so migrated profiles resolve cleanly.
        std::fs::write(
            root.path().join(MODEL_CATALOG_FILE),
            r#"schemaVersion: 2
sourceUrl: https://models.dev/api.json
updatedAt: "2026-12-09T00:00:00Z"
modelCount: 6
models:
  deepseek/deepseek-v4-pro:
    modelName: DeepSeek V4 Pro
    contextWindowTokens: 1000000
    maxOutputTokens: 65536
    reasoning:
      efforts: [off, low, medium, high, max]
      default: medium
    capabilities:
      image: true
  deepseek/deepseek-v4.1-flash:
    modelName: DeepSeek V4.1 Flash
    contextWindowTokens: 1000000
    maxOutputTokens: 65536
    reasoning:
      efforts: [off, low, medium, high, max]
      default: medium
    capabilities:
      image: true
  anthropic/claude-opus-4-8:
    modelName: Claude Opus 4.8
    contextWindowTokens: 1000000
    maxOutputTokens: 128000
    capabilities:
      image: true
  alibaba/qwen3.8-max:
    modelName: Qwen 3.8 Max
    contextWindowTokens: 1000000
    maxOutputTokens: 65536
  zhipuai/glm-5.3-flash:
    modelName: GLM 5.3 Flash
    contextWindowTokens: 204800
    maxOutputTokens: 65536
  google/gemini-4-neon:
    modelName: Gemini 4 Neon
    contextWindowTokens: 1048576
    maxOutputTokens: 65536
    reasoning:
      efforts: [low, medium, high, xhigh]
      default: high
      summary: auto
    capabilities:
      image: true
"#,
        )
        .unwrap();

        // Legacy diff file without baseUrl (real user `deepseek.yaml` shape).
        std::fs::write(
            root.path().join("config/providers/deepseek.yaml"),
            r#"apiKeyRef: deepseek
models:
  DeepSeek V4 Pro:
    modelId: deepseek-v4-pro
    profile: deepseek/deepseek-v4-pro
    capabilities:
      imageInput: fileRef
      imageFileUrl: https://api.deepseek.com/files
  DeepSeek V4.1 Flash:
    modelId: deepseek-flash
    profile: deepseek/deepseek-flash
    capabilities:
      imageInput: fileRef
      imageFileUrl: https://api.deepseek.com/files
"#,
        )
        .unwrap();

        // Legacy third-party relay with claude/qwen/zhipu/deepseek-flash + redundant hostedTools: [].
        std::fs::write(
            root.path().join("config/providers/ai2you.yaml"),
            r#"displayName: AI2YOU
baseUrl: https://www.ai2you.xyz:5318/v1
apiKeyRef: ai2you
models:
  Claude Opus 4.8:
    modelId: T-C-3-jy
    profile: claude/claude-opus-4.8
    compactionTriggerRatio: 0.4
  Qwen 3.8 Max:
    modelId: qwen-3.8-max-b
    profile: qwen/qwen3.8-max
    hostedTools: []
  GLM 5.3 Flash:
    modelId: glm-5-3-flash
    profile: zhipu/glm-5.3-flash
  DeepSeek Flash:
    modelId: ds-flash
    profile: deepseek/deepseek-flash
    capabilities:
      imageInput: inline
    hostedTools: []
"#,
        )
        .unwrap();

        // Legacy Opendesign with apiKeyEnv.
        std::fs::write(
            root.path().join("config/providers/Opendesign.yaml"),
            r#"displayName: OpenDesign
baseUrl: https://amr-link.open-design.ai/v1
apiKeyEnv: OD_API_KEY
models:
  Deepseek Flash:
    modelId: deepseek-v4.1-flash
    profile: deepseek/deepseek-flash
    capabilities:
      imageInput: inline
    hostedTools: []
"#,
        )
        .unwrap();

        // Legacy model-extra.yaml with `gemini` (identical to catalog -> pruned) + `kimi` (kept).
        std::fs::write(
            root.path().join(MODEL_EXTRA_FILE),
            r#"families:
  gemini:
    displayName: Gemini
    baseUrl: null
    models:
      gemini-4-neon:
        modelName: Gemini 4 Neon
        contextWindowTokens: 1048576
        maxOutputTokens: 65536
        temperature: null
        topP: null
        extraBody: {}
        hostedTools: []
        reasoningEfforts: [low, medium, high, xhigh]
        defaultReasoningEffort: high
        reasoningSummary: auto
        capabilities:
          imageInput: inline
  kimi:
    displayName: Kimi
    baseUrl: null
    models:
      kimi-k3:
        modelName: Kimi K3
        contextWindowTokens: 1048576
        maxOutputTokens: 131072
        hostedTools: []
        reasoningEfforts: [low, high, max]
        defaultReasoningEffort: max
        reasoningSummary: auto
        capabilities:
          imageInput: inline
"#,
        )
        .unwrap();

        run(root.path()).await.unwrap();

        // Legacy scattered files are gone; single provider-extra.yaml exists.
        assert!(!root.path().join("config/providers/deepseek.yaml").exists());
        assert!(!root.path().join("config/providers/ai2you.yaml").exists());
        assert!(
            !root
                .path()
                .join("config/providers/Opendesign.yaml")
                .exists()
        );
        assert!(root.path().join(PROVIDER_EXTRA_FILE).is_file());

        let providers = read_extra_providers(root.path().join(PROVIDER_EXTRA_FILE)).unwrap();
        assert_eq!(providers.len(), 3);

        let ds = &providers["deepseek"];
        assert!(ds.enabled);
        assert_eq!(ds.display_name.as_deref(), Some("DeepSeek"));
        assert_eq!(ds.base_url.as_deref(), Some("https://api.deepseek.com"));
        assert_eq!(ds.hosted_tools.len(), 2);
        assert_eq!(
            ds.image_file_url.as_deref(),
            Some("https://api.deepseek.com/files")
        );
        let ds_models = &ds.models;
        assert_eq!(
            ds_models["DeepSeek V4.1 Flash"].profile.as_deref(),
            Some("deepseek/deepseek-v4.1-flash")
        );
        // Same imageFileUrl as provider is inherited, not duplicated per model.
        assert!(ds_models["DeepSeek V4.1 Flash"].image_file_url.is_none());
        assert_eq!(
            ds_models["DeepSeek V4.1 Flash"].capabilities,
            Some(ModelCapabilities {
                image: true,
                audio: false,
                video: false,
            })
        );

        let ai2you = &providers["ai2you"];
        assert!(ai2you.enabled);
        let ai_models = &ai2you.models;
        assert_eq!(
            ai_models["Claude Opus 4.8"].profile.as_deref(),
            Some("anthropic/claude-opus-4-8")
        );
        assert_eq!(
            ai_models["Qwen 3.8 Max"].profile.as_deref(),
            Some("alibaba/qwen3.8-max")
        );
        // Redundant `hostedTools: []` stripped on non-hosted-tool provider.
        assert!(ai_models["Qwen 3.8 Max"].hosted_tools.is_none());
        assert_eq!(
            ai_models["GLM 5.3 Flash"].profile.as_deref(),
            Some("zhipuai/glm-5.3-flash")
        );
        assert_eq!(
            ai_models["DeepSeek Flash"].profile.as_deref(),
            Some("deepseek/deepseek-v4.1-flash")
        );

        let opendesign = &providers["Opendesign"];
        assert!(opendesign.enabled);
        assert_eq!(opendesign.api_key_env.as_deref(), Some("OD_API_KEY"));

        // `gemini` matched catalog identically so it was pruned; `kimi` moved to `moonshotai` without displayName.
        let extra_models =
            dwo_agent_service::read_extra_model_families(root.path().join(MODEL_EXTRA_FILE))
                .unwrap();
        assert!(!extra_models.contains_key("gemini"));
        assert!(!extra_models.contains_key("google"));
        assert!(!extra_models.contains_key("kimi"));
        let moonshot = &extra_models["moonshotai"];
        assert!(moonshot.display_name.is_none());
        let k3 = &moonshot.models["kimi-k3"];
        assert_eq!(k3.reasoning.default, ReasoningEffort::Max);
        assert_eq!(k3.reasoning.summary, Some(ReasoningSummary::Auto));
        assert!(k3.capabilities.image);

        // Full profile loads cleanly with zero errors!
        let loaded = dwo_agent_service::LoadedAgentProfile::load(root.path()).unwrap();
        assert!(loaded.models.models.contains_key("deepseek/deepseek-flash"));
        assert!(loaded.models.models.contains_key("ai2you/T-C-3-jy"));
        assert!(
            loaded
                .models
                .models
                .contains_key("Opendesign/deepseek-v4.1-flash")
        );
        assert_eq!(
            loaded.models.models["deepseek/deepseek-flash"]
                .image_file_url
                .as_deref(),
            Some("https://api.deepseek.com/files")
        );
        assert!(
            loaded.models.models["ai2you/ds-flash"]
                .image_file_url
                .is_none()
        );
    }
}
