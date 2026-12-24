use std::collections::HashSet;
use std::path::Path;
use std::time::Duration;

use indexmap::IndexMap;
use reqwest::header::{ACCEPT, AUTHORIZATION, HeaderMap, HeaderName, HeaderValue, RETRY_AFTER};
use reqwest::{Client, Url};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::ModelClientError;
use crate::base::{authorization_header, classify_http_error};
use crate::catalog_store::{CatalogModelEntry, stream_catalog_entries};
use crate::config::{
    AgentModelEntry, AgentProviderConfig, ModelCapabilities, ModelCatalog, ModelSpec,
    ProviderConfig, ReasoningEffort, ReasoningSpec, ReasoningSummary,
};

pub const DEFAULT_FALLBACK_CONTEXT_WINDOW_TOKENS: u64 = 128_000;
pub const DEFAULT_FALLBACK_MAX_OUTPUT_TOKENS: u32 = 32_000;
const DISCOVER_MAX_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ModelMatchKind {
    Exact,
    Normalized,
    Fuzzy,
    Unmatched,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ModelMatchSource {
    /// Matched Dwo's built-in curated families or `models/model-extra.yaml`.
    Catalog,
    /// Matched the disk-backed `models/model-catalog.yaml` (`models.dev`).
    ModelCatalog,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpstreamModelMetadata {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub context_window_tokens: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub max_output_tokens: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub capabilities: Option<ModelCapabilities>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning_efforts: Option<Vec<ReasoningEffort>>,
    /// Set when upstream declares a boolean reasoning flag without enumerating
    /// concrete effort levels.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub supports_reasoning: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning_summary: Option<ReasoningSummary>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub temperature: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub top_p: Option<f64>,
}

impl UpstreamModelMetadata {
    pub fn is_empty(&self) -> bool {
        self.context_window_tokens.is_none()
            && self.max_output_tokens.is_none()
            && self.capabilities.is_none()
            && self.reasoning_efforts.is_none()
            && self.supports_reasoning.is_none()
            && self.reasoning_summary.is_none()
            && self.temperature.is_none()
            && self.top_p.is_none()
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveredModel {
    pub id: String,
    pub display_name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub owned_by: Option<String>,
    pub match_kind: ModelMatchKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub match_source: Option<ModelMatchSource>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub matched_profile: Option<String>,
    /// Populated when matched from `config/models/model-catalog.yaml` so UI callers
    /// can display and validate inherited specs without holding the full catalog in RAM.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub base_spec: Option<ModelSpec>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub release_date: Option<String>,
    #[serde(default, skip_serializing_if = "UpstreamModelMetadata::is_empty")]
    pub upstream: UpstreamModelMetadata,
    pub suggested_entry: AgentModelEntry,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoverModelsResult {
    pub endpoint: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub matched_preset_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub suggested_display_name: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub suggested_hosted_tools: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub suggested_image_file_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub suggested_prompt_cache_key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recommended_default_id: Option<String>,
    pub filtered_out_count: usize,
    pub models: Vec<DiscoveredModel>,
}

/// Match a user-provided `base_url` against `provider-catalog.yaml` presets
/// (accepting `/v1` when a bare-host preset like DeepSeek omits it).
pub fn match_provider_preset_by_url<'a>(
    base_url: &str,
    presets: &'a IndexMap<String, AgentProviderConfig>,
) -> Option<(&'a str, &'a AgentProviderConfig)> {
    let normalized = normalize_base_url(base_url);
    for (id, preset) in presets {
        let Some(preset_url) = preset.base_url.as_deref() else {
            continue;
        };
        let preset_norm = normalize_base_url(preset_url);
        if urls_equivalent(&normalized, &preset_norm) {
            return Some((id.as_str(), preset));
        }
    }
    None
}

fn urls_equivalent(a: &str, b: &str) -> bool {
    if a == b {
        return true;
    }
    // Allow `https://api.deepseek.com/v1` to match `https://api.deepseek.com`.
    if let Some(stripped) = a.strip_suffix("/v1")
        && stripped == b
        && Url::parse(b).is_ok_and(|u| u.path().trim_end_matches('/').is_empty())
    {
        return true;
    }
    if let Some(stripped) = b.strip_suffix("/v1")
        && stripped == a
        && Url::parse(a).is_ok_and(|u| u.path().trim_end_matches('/').is_empty())
    {
        return true;
    }
    false
}

/// Fetch `GET {baseUrl}/models`, filter to LLMs, match against `catalog` and
/// optionally `catalog_file_path` (`config/models/model-catalog.yaml`), and
/// build ready-to-import `suggested_entry` drafts.
pub async fn discover_models_with_catalog(
    provider: &ProviderConfig,
    catalog: &ModelCatalog,
    provider_id: Option<&str>,
    catalog_file_path: Option<&Path>,
    provider_presets: Option<&IndexMap<String, AgentProviderConfig>>,
) -> Result<DiscoverModelsResult, ModelClientError> {
    provider.validate(provider_id.unwrap_or("discover"))?;
    let endpoint = provider.models_endpoint()?;
    let mut headers = HeaderMap::new();
    headers.insert(ACCEPT, HeaderValue::from_static("application/json"));
    for (name, value) in &provider.headers {
        let name = HeaderName::from_bytes(name.as_bytes()).map_err(|error| {
            ModelClientError::config(format!("invalid provider header {name}: {error}"))
        })?;
        let value = HeaderValue::from_str(value).map_err(|error| {
            ModelClientError::config(format!("invalid provider header value: {error}"))
        })?;
        headers.insert(name, value);
    }
    if let Some(api_key) = provider.resolve_api_key()? {
        headers.insert(AUTHORIZATION, authorization_header(&api_key)?);
    }

    let timeout = provider.request.request_timeout().min(DISCOVER_MAX_TIMEOUT);
    crate::ensure_tls_provider();
    let http = Client::builder().timeout(timeout).build()?;
    let response = http.get(endpoint.clone()).headers(headers).send().await?;
    let status = response.status();
    if !status.is_success() {
        let retry_after_ms = response
            .headers()
            .get(RETRY_AFTER)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.trim().parse::<u64>().ok())
            .map(|seconds| seconds.saturating_mul(1_000));
        let body = response.text().await.unwrap_or_default();
        return Err(classify_http_error(status, &body, retry_after_ms));
    }

    let payload: Value = response.json().await.map_err(|error| {
        ModelClientError::protocol(format!("parse /models JSON response: {error}"))
    })?;
    let matched_preset = provider_presets
        .and_then(|presets| match_provider_preset_by_url(&provider.base_url, presets));
    let effective_provider_id = provider_id
        .map(str::trim)
        .filter(|id| !id.is_empty())
        .or_else(|| matched_preset.map(|(id, _)| id));
    let mut result = discover_models_from_payload_with_catalog(
        &payload,
        catalog,
        effective_provider_id,
        catalog_file_path,
    )?;
    result.endpoint = endpoint.to_string();
    if let Some((preset_id, preset_spec)) = matched_preset {
        result.matched_preset_id = Some(preset_id.to_string());
        result.suggested_display_name = preset_spec
            .display_name
            .clone()
            .or_else(|| Some(preset_id.to_string()));
        result.suggested_hosted_tools = preset_spec.hosted_tools.clone();
        result.suggested_image_file_url = preset_spec.image_file_url.clone();
        result.suggested_prompt_cache_key = preset_spec.prompt_cache_key.clone();
    }
    Ok(result)
}

/// Pure offline parser and matcher for `/models` JSON payloads.
pub fn discover_models_from_payload(
    payload: &Value,
    catalog: &ModelCatalog,
    provider_id: Option<&str>,
) -> Result<DiscoverModelsResult, ModelClientError> {
    discover_models_from_payload_with_catalog(payload, catalog, provider_id, None)
}

/// Offline parser and matcher that also streams `catalog_file_path`
/// (`config/models/model-catalog.yaml`) once without keeping all entries in memory.
pub fn discover_models_from_payload_with_catalog(
    payload: &Value,
    catalog: &ModelCatalog,
    provider_id: Option<&str>,
    catalog_file_path: Option<&Path>,
) -> Result<DiscoverModelsResult, ModelClientError> {
    struct PendingModel {
        id: String,
        owned_by: Option<String>,
        upstream_name: Option<String>,
        upstream: UpstreamModelMetadata,
        match_kind: ModelMatchKind,
        match_source: Option<ModelMatchSource>,
        matched_profile: Option<String>,
        catalog_entry: Option<CatalogModelEntry>,
    }

    let raw_items = extract_model_list(payload)?;
    let catalog_index = CatalogIndex::build(catalog);
    let preferred_family = provider_id.and_then(|id| {
        if let Some(mapped) = map_vendor_alias(&id.to_ascii_lowercase()) {
            Some(mapped)
        } else if catalog.families.contains_key(id) {
            Some(id)
        } else {
            id.split_once('-')
                .and_then(|(prefix, _)| map_vendor_alias(&prefix.to_ascii_lowercase()))
        }
    });

    let mut seen_ids = HashSet::new();
    let mut filtered_out_count = 0usize;
    let mut pending = Vec::new();

    for raw in raw_items {
        let Some(id) = extract_model_id(raw) else {
            continue;
        };
        if !seen_ids.insert(id.clone()) {
            continue;
        }
        if is_non_llm_model(&id, raw) {
            filtered_out_count += 1;
            continue;
        }

        let owned_by = first_string(raw, &["owned_by", "ownedBy", "provider", "vendor"]);
        let upstream_name = first_string(raw, &["name", "display_name", "displayName"])
            .filter(|name| !name.eq_ignore_ascii_case(&id));
        let upstream = extract_upstream_metadata(raw);
        let (match_kind, matched_profile) =
            catalog_index.match_model(&id, owned_by.as_deref(), preferred_family);
        let match_source = matched_profile
            .is_some()
            .then_some(ModelMatchSource::Catalog);

        pending.push(PendingModel {
            id,
            owned_by,
            upstream_name,
            upstream,
            match_kind,
            match_source,
            matched_profile,
            catalog_entry: None,
        });
    }

    if let Some(path) = catalog_file_path.filter(|p| p.is_file()) {
        struct UnmatchedQuery {
            pending_idx: usize,
            query: ModelQuery,
            best_match: Option<(
                (u8, i32, u8, String),
                ModelMatchKind,
                String,
                CatalogModelEntry,
            )>,
            tied_fuzzy: bool,
        }

        let mut queries: Vec<UnmatchedQuery> = pending
            .iter()
            .enumerate()
            .filter(|(_, item)| item.matched_profile.is_none())
            .map(|(idx, item)| UnmatchedQuery {
                pending_idx: idx,
                query: ModelQuery::new(&item.id, item.owned_by.as_deref(), preferred_family, true),
                best_match: None,
                tied_fuzzy: false,
            })
            .collect();

        if !queries.is_empty() {
            stream_catalog_entries(path, |canonical_id, entry| {
                let canon_lower = canonical_id.to_ascii_lowercase();
                let (canon_vendor, short_lower) = canon_lower
                    .split_once('/')
                    .unwrap_or(("", canon_lower.as_str()));
                let short_stripped = strip_routing_and_release_affixes(short_lower);
                let canon_norm = canonical_tokens(&short_stripped);
                let canon_versions = extract_version_tokens(&canon_norm);
                let canon_vendor_norm = normalize_vendor_key(canon_vendor);
                let non_deprecated = u8::from(entry.status != "deprecated");
                let candidate = MatchCandidateRef {
                    canon_lower: &canon_lower,
                    short_lower,
                    aliases: &entry.aliases,
                    vendor_key: &canon_vendor_norm,
                    norm_tokens: &canon_norm,
                    version_tokens: &canon_versions,
                };

                for q in &mut queries {
                    let Some((tier, score, kind)) = q.query.score_candidate(&candidate, true, true)
                    else {
                        continue;
                    };

                    let rank = (tier, score, non_deprecated, entry.release_date.clone());
                    match &q.best_match {
                        None => {
                            q.best_match = Some((rank, kind, canonical_id.clone(), entry.clone()));
                            q.tied_fuzzy = false;
                        }
                        Some((best_rank, _, _, _)) => {
                            if rank > *best_rank {
                                q.best_match =
                                    Some((rank, kind, canonical_id.clone(), entry.clone()));
                                q.tied_fuzzy = false;
                            } else if tier == 1 && best_rank.0 == 1 && score == best_rank.1 {
                                q.tied_fuzzy = true;
                            }
                        }
                    }
                }
            })?;

            for q in queries {
                let item = &mut pending[q.pending_idx];
                if let Some((rank, kind, canonical_id, entry)) = q.best_match {
                    if rank.0 == 1 && q.tied_fuzzy {
                        continue;
                    }
                    item.match_kind = kind;
                    item.match_source = Some(ModelMatchSource::ModelCatalog);
                    item.matched_profile = Some(canonical_id);
                    item.catalog_entry = Some(entry);
                }
            }
        }
    }

    let mut models = Vec::new();
    let mut best_default: Option<((u8, u8, String, u64), String)> = None;

    for item in pending {
        let catalog_spec_owned = item
            .catalog_entry
            .as_ref()
            .map(CatalogModelEntry::to_model_spec);
        let release_date = item
            .catalog_entry
            .as_ref()
            .map(|e| e.release_date.trim())
            .filter(|s| !s.is_empty())
            .map(str::to_owned);
        let is_deprecated = item
            .catalog_entry
            .as_ref()
            .is_some_and(|e| e.status == "deprecated");

        let matched_spec: Option<&ModelSpec> = if let Some(spec) = catalog_spec_owned.as_ref() {
            Some(spec)
        } else if let Some(profile) = item.matched_profile.as_deref()
            && let Some((family, model_id)) = profile.split_once('/')
        {
            catalog
                .families
                .get(family)
                .and_then(|spec| spec.models.get(model_id))
        } else {
            None
        };

        let suggested_entry = build_suggested_entry(
            &item.id,
            item.matched_profile.as_deref(),
            matched_spec,
            &item.upstream,
        );

        let display_name = item
            .upstream_name
            .or_else(|| {
                matched_spec
                    .and_then(|spec| spec.model_name.as_deref())
                    .map(str::trim)
                    .filter(|name| !name.is_empty())
                    .map(str::to_owned)
            })
            .unwrap_or_else(|| item.id.clone());

        let eff_ctx = suggested_entry
            .context_window_tokens
            .or_else(|| matched_spec.map(|s| s.context_window_tokens))
            .unwrap_or(DEFAULT_FALLBACK_CONTEXT_WINDOW_TOKENS);
        let source_rank = match item.match_source {
            Some(ModelMatchSource::Catalog) => 2_u8,
            Some(ModelMatchSource::ModelCatalog) => 1_u8,
            None => 0_u8,
        };
        let default_rank = (
            source_rank,
            u8::from(!is_deprecated),
            release_date.clone().unwrap_or_default(),
            eff_ctx,
        );
        if best_default
            .as_ref()
            .is_none_or(|(best, _)| default_rank > *best)
        {
            best_default = Some((default_rank, item.id.clone()));
        }

        let base_spec = if item.match_source == Some(ModelMatchSource::ModelCatalog) {
            catalog_spec_owned
        } else {
            None
        };

        models.push(DiscoveredModel {
            id: item.id,
            display_name,
            owned_by: item.owned_by,
            match_kind: item.match_kind,
            match_source: item.match_source,
            matched_profile: item.matched_profile,
            base_spec,
            release_date,
            upstream: item.upstream,
            suggested_entry,
        });
    }

    Ok(DiscoverModelsResult {
        endpoint: String::new(),
        matched_preset_id: None,
        suggested_display_name: None,
        suggested_hosted_tools: Vec::new(),
        suggested_image_file_url: None,
        suggested_prompt_cache_key: None,
        recommended_default_id: best_default.map(|(_, id)| id),
        filtered_out_count,
        models,
    })
}

fn build_suggested_entry(
    model_id: &str,
    matched_profile: Option<&str>,
    matched_spec: Option<&ModelSpec>,
    upstream: &UpstreamModelMetadata,
) -> AgentModelEntry {
    if let (Some(profile), Some(spec)) = (matched_profile, matched_spec) {
        let mut entry = AgentModelEntry::default();
        entry.model_id = Some(model_id.to_string());
        entry.profile = Some(profile.to_string());

        let eff_ctx = upstream
            .context_window_tokens
            .unwrap_or(spec.context_window_tokens);
        if upstream.context_window_tokens.is_some() && eff_ctx != spec.context_window_tokens {
            entry.context_window_tokens = Some(eff_ctx);
        }

        let desired_out = upstream.max_output_tokens.unwrap_or(spec.max_output_tokens);
        let eff_out = clamp_max_output(eff_ctx, u64::from(desired_out));
        if (upstream.max_output_tokens.is_some() || eff_out != desired_out)
            && eff_out != spec.max_output_tokens
        {
            entry.max_output_tokens = Some(eff_out);
        }

        if let Some(caps) = upstream.capabilities
            && caps != spec.capabilities
        {
            entry.capabilities = Some(caps);
        }

        if let Some(temp) = upstream.temperature
            && spec.temperature != Some(temp)
        {
            entry.temperature = Some(temp);
        }
        if let Some(top_p) = upstream.top_p
            && spec.top_p != Some(top_p)
        {
            entry.top_p = Some(top_p);
        }

        let next_efforts = if let Some(efforts) = &upstream.reasoning_efforts {
            Some(efforts.clone())
        } else if upstream.supports_reasoning == Some(false) && !spec.reasoning.efforts.is_empty() {
            Some(Vec::new())
        } else if upstream.supports_reasoning == Some(true) && spec.reasoning.efforts.is_empty() {
            Some(vec![ReasoningEffort::Auto])
        } else {
            None
        };
        let next_summary = upstream.reasoning_summary.or(spec.reasoning.summary);
        let efforts_changed = next_efforts
            .as_ref()
            .is_some_and(|e| e != &spec.reasoning.efforts);
        let summary_changed = next_summary != spec.reasoning.summary;
        if efforts_changed || summary_changed {
            let efforts = next_efforts.unwrap_or_else(|| spec.reasoning.efforts.clone());
            let default = choose_default_effort(&efforts, Some(spec.reasoning.default));
            entry.reasoning = Some(ReasoningSpec {
                efforts,
                default,
                summary: next_summary,
            });
        }

        return entry;
    }

    // Unmatched LLM: standalone entry with upstream metadata taking precedence
    // over conservative 128k / 32k / no-thinking / no-vision defaults.
    let ctx = upstream
        .context_window_tokens
        .unwrap_or(DEFAULT_FALLBACK_CONTEXT_WINDOW_TOKENS);
    let out = clamp_max_output(
        ctx,
        u64::from(
            upstream
                .max_output_tokens
                .unwrap_or(DEFAULT_FALLBACK_MAX_OUTPUT_TOKENS),
        ),
    );
    let efforts = match (&upstream.reasoning_efforts, upstream.supports_reasoning) {
        (Some(list), _) => list.clone(),
        (None, Some(true)) => vec![ReasoningEffort::Auto],
        (None, _) => Vec::new(),
    };
    let default = choose_default_effort(&efforts, None);
    let reasoning = ReasoningSpec {
        efforts,
        default,
        summary: upstream.reasoning_summary,
    };
    let capabilities = upstream.capabilities.unwrap_or_default();

    AgentModelEntry {
        model_id: Some(model_id.to_string()),
        profile: None,
        context_window_tokens: Some(ctx),
        max_output_tokens: Some(out),
        reasoning: (!reasoning.is_empty()).then_some(reasoning),
        capabilities: (!capabilities.is_empty()).then_some(capabilities),
        image_file_url: None,
        prompt_cache_key: None,
        hosted_tools: None,
        temperature: upstream.temperature,
        top_p: upstream.top_p,
        compaction_trigger_ratio: None,
        extra_body: Map::new(),
    }
}

pub(crate) fn choose_default_effort(
    efforts: &[ReasoningEffort],
    preferred: Option<ReasoningEffort>,
) -> ReasoningEffort {
    if efforts.is_empty() {
        return ReasoningEffort::Auto;
    }
    if let Some(pref) = preferred
        && efforts.contains(&pref)
    {
        return pref;
    }
    for candidate in [
        ReasoningEffort::Auto,
        ReasoningEffort::Medium,
        ReasoningEffort::High,
    ] {
        if efforts.contains(&candidate) {
            return candidate;
        }
    }
    efforts
        .iter()
        .copied()
        .find(|e| *e != ReasoningEffort::Off)
        .unwrap_or(efforts[0])
}

pub(crate) fn clamp_max_output(context_window: u64, desired_output: u64) -> u32 {
    if desired_output > 0
        && desired_output < context_window
        && let Ok(out) = u32::try_from(desired_output)
    {
        return out;
    }
    let half = (context_window / 2).min(u64::from(DEFAULT_FALLBACK_MAX_OUTPUT_TOKENS));
    let bounded = half.min(context_window.saturating_sub(1)).max(1);
    u32::try_from(bounded).unwrap_or(DEFAULT_FALLBACK_MAX_OUTPUT_TOKENS)
}

fn normalize_base_url(value: &str) -> String {
    let trimmed = value.trim().trim_end_matches('/');
    let Ok(url) = Url::parse(trimmed) else {
        return trimmed.to_ascii_lowercase();
    };
    let scheme = url.scheme().to_ascii_lowercase();
    let host = url.host_str().unwrap_or_default().to_ascii_lowercase();
    let port = url
        .port()
        .map(|port| format!(":{port}"))
        .unwrap_or_default();
    let path = url.path().trim_end_matches('/');
    format!("{scheme}://{host}{port}{path}")
}

fn extract_model_list(payload: &Value) -> Result<&[Value], ModelClientError> {
    if let Some(items) = payload.as_array() {
        return Ok(items);
    }
    if let Some(items) = payload.get("data").and_then(Value::as_array) {
        return Ok(items);
    }
    if let Some(items) = payload.get("models").and_then(Value::as_array) {
        return Ok(items);
    }
    Err(ModelClientError::protocol(
        "/models response must be a JSON array or contain a data/models array",
    ))
}

fn extract_model_id(raw: &Value) -> Option<String> {
    if let Some(id) = raw.as_str() {
        let trimmed = id.trim();
        return (!trimmed.is_empty()).then(|| trimmed.to_string());
    }
    first_string(raw, &["id", "model", "model_id", "modelId"])
}

fn first_string(value: &Value, keys: &[&str]) -> Option<String> {
    let obj = value.as_object()?;
    for key in keys {
        if let Some(text) = obj
            .get(*key)
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|text| !text.is_empty())
        {
            return Some(text.to_string());
        }
    }
    None
}

fn parse_positive_u64(value: &Value) -> Option<u64> {
    if let Some(num) = value.as_u64() {
        return (num > 0).then_some(num);
    }
    if let Some(num) = value.as_i64() {
        return (num > 0).then_some(num as u64);
    }
    if let Some(text) = value.as_str() {
        if let Ok(num) = text.trim().parse::<u64>() {
            return (num > 0).then_some(num);
        }
    }
    None
}

fn lookup_path<'a, T>(
    raw: &'a Value,
    paths: &[&[&str]],
    mut extract: impl FnMut(&'a Value) -> Option<T>,
) -> Option<T> {
    for path in paths {
        let mut cursor = raw;
        let mut found = true;
        for key in *path {
            match cursor.get(*key) {
                Some(next) => cursor = next,
                None => {
                    found = false;
                    break;
                }
            }
        }
        if found && let Some(value) = extract(cursor) {
            return Some(value);
        }
    }
    None
}

fn lookup_u64(raw: &Value, paths: &[&[&str]], min_value: u64) -> Option<u64> {
    lookup_path(raw, paths, |v| {
        parse_positive_u64(v).filter(|&num| num >= min_value)
    })
}

fn lookup_string_array(raw: &Value, paths: &[&[&str]]) -> Option<Vec<String>> {
    lookup_path(raw, paths, |v| {
        let values: Vec<String> = v
            .as_array()?
            .iter()
            .filter_map(Value::as_str)
            .map(|s| s.trim().to_ascii_lowercase())
            .filter(|s| !s.is_empty())
            .collect();
        (!values.is_empty()).then_some(values)
    })
}

fn lookup_bool(raw: &Value, paths: &[&[&str]]) -> Option<bool> {
    lookup_path(raw, paths, Value::as_bool)
}

fn extract_upstream_metadata(raw: &Value) -> UpstreamModelMetadata {
    if !raw.is_object() {
        return UpstreamModelMetadata::default();
    }

    let context_window_tokens = lookup_u64(
        raw,
        &[
            &["context_length"],
            &["context_window"],
            &["context_window_tokens"],
            &["contextWindowTokens"],
            &["max_context_length"],
            &["max_model_len"],
            &["input_token_limit"],
            &["top_provider", "context_length"],
            &["limit", "context"],
            &["limits", "context"],
            &["limits", "context_window"],
        ],
        1024,
    );

    let max_output_tokens = lookup_u64(
        raw,
        &[
            &["max_output_tokens"],
            &["maxOutputTokens"],
            &["max_completion_tokens"],
            &["output_token_limit"],
            &["top_provider", "max_completion_tokens"],
            &["top_provider", "max_output_tokens"],
            &["limit", "output"],
            &["limits", "output"],
            &["limits", "max_output_tokens"],
            &["max_tokens"],
        ],
        64,
    )
    .and_then(|value| u32::try_from(value).ok());

    let capabilities = extract_upstream_capabilities(raw);
    let (reasoning_efforts, supports_reasoning) = extract_upstream_reasoning(raw);
    let reasoning_summary = lookup_string(
        raw,
        &[
            &["reasoning", "summary"],
            &["reasoningSummary"],
            &["reasoning_summary"],
            &["capabilities", "reasoningSummary"],
            &["capabilities", "reasoning_summary"],
        ],
    )
    .as_deref()
    .and_then(ReasoningSummary::parse);
    let temperature = lookup_f64_ignoring_bool(
        raw,
        &[
            &["temperature"],
            &["default_temperature"],
            &["defaultTemperature"],
        ],
    );
    let top_p = lookup_f64_ignoring_bool(
        raw,
        &[&["topP"], &["top_p"], &["default_top_p"], &["defaultTopP"]],
    );

    UpstreamModelMetadata {
        context_window_tokens,
        max_output_tokens,
        capabilities,
        reasoning_efforts,
        supports_reasoning,
        reasoning_summary,
        temperature,
        top_p,
    }
}

fn lookup_string(raw: &Value, paths: &[&[&str]]) -> Option<String> {
    lookup_path(raw, paths, |v| {
        v.as_str()
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .map(str::to_string)
    })
}

fn lookup_f64_ignoring_bool(raw: &Value, paths: &[&[&str]]) -> Option<f64> {
    lookup_path(raw, paths, |v| {
        if v.is_boolean() {
            return None;
        }
        v.as_f64().filter(|n| n.is_finite()).or_else(|| {
            v.as_str()
                .and_then(|s| s.trim().parse::<f64>().ok())
                .filter(|n| n.is_finite())
        })
    })
}

fn extract_upstream_capabilities(raw: &Value) -> Option<ModelCapabilities> {
    if let Some(modalities) = lookup_string_array(
        raw,
        &[
            &["architecture", "input_modalities"],
            &["input_modalities"],
            &["modalities", "input"],
        ],
    ) {
        let mut caps = ModelCapabilities::default();
        for item in &modalities {
            match item.as_str() {
                "image" | "vision" => caps.image = true,
                "audio" => caps.audio = true,
                "video" => caps.video = true,
                _ => {}
            }
        }
        return Some(caps);
    }

    if let Some(modality) = raw
        .get("architecture")
        .and_then(|arch| arch.get("modality"))
        .and_then(Value::as_str)
        .or_else(|| raw.get("modality").and_then(Value::as_str))
    {
        let input_side = modality
            .split_once("->")
            .map(|(left, _)| left)
            .unwrap_or(modality)
            .to_ascii_lowercase();
        if !input_side.is_empty() {
            return Some(ModelCapabilities {
                image: input_side.contains("image") || input_side.contains("vision"),
                audio: input_side.contains("audio"),
                video: input_side.contains("video"),
            });
        }
    }

    if let Some(caps_obj) = raw.get("capabilities").and_then(Value::as_object) {
        let img = caps_obj
            .get("image")
            .and_then(Value::as_bool)
            .or_else(|| caps_obj.get("vision").and_then(Value::as_bool))
            .or_else(|| {
                caps_obj
                    .get("imageInput")
                    .or_else(|| caps_obj.get("image_input"))
                    .and_then(|v| {
                        v.as_bool().or_else(|| {
                            v.as_str().map(|s| {
                                matches!(
                                    s.trim().to_ascii_lowercase().as_str(),
                                    "inline" | "fileref" | "file_ref"
                                )
                            })
                        })
                    })
            });
        let audio = caps_obj.get("audio").and_then(Value::as_bool);
        let video = caps_obj.get("video").and_then(Value::as_bool);
        if img.is_some() || audio.is_some() || video.is_some() {
            return Some(ModelCapabilities {
                image: img.unwrap_or(false),
                audio: audio.unwrap_or(false),
                video: video.unwrap_or(false),
            });
        }
    }

    lookup_bool(
        raw,
        &[&["supports_vision"], &["supportsVision"], &["vision"]],
    )
    .map(|image| ModelCapabilities {
        image,
        audio: false,
        video: false,
    })
}

fn extract_upstream_reasoning(raw: &Value) -> (Option<Vec<ReasoningEffort>>, Option<bool>) {
    if let Some(items) = lookup_string_array(
        raw,
        &[
            &["reasoning_efforts"],
            &["reasoningEfforts"],
            &["supported_reasoning_efforts"],
            &["capabilities", "reasoning_efforts"],
            &["capabilities", "reasoningEfforts"],
        ],
    ) {
        let mut efforts = Vec::new();
        for item in items {
            if let Some(effort) = ReasoningEffort::parse(&item)
                && !efforts.contains(&effort)
            {
                efforts.push(effort);
            }
        }
        return (Some(efforts), None);
    }

    if let Some(flag) = lookup_bool(
        raw,
        &[
            &["capabilities", "reasoning"],
            &["capabilities", "thinking"],
            &["supports_reasoning"],
            &["supportsReasoning"],
            &["reasoning"],
            &["thinking"],
        ],
    ) {
        return (None, Some(flag));
    }

    if let Some(params) = lookup_string_array(raw, &[&["supported_parameters"]]) {
        let has_reasoning = params.iter().any(|param| {
            matches!(
                param.as_str(),
                "reasoning" | "reasoning_effort" | "include_reasoning"
            )
        });
        if has_reasoning {
            return (None, Some(true));
        }
    }

    (None, None)
}

pub(crate) fn is_non_llm_kind(kind: &str) -> bool {
    matches!(
        kind.trim().to_ascii_lowercase().as_str(),
        "embedding"
            | "embeddings"
            | "rerank"
            | "reranker"
            | "audio"
            | "tts"
            | "stt"
            | "asr"
            | "transcription"
            | "speech"
            | "image"
            | "image_generation"
            | "video"
            | "video_generation"
            | "moderation"
            | "ocr"
    )
}

fn is_non_llm_model(id: &str, raw: &Value) -> bool {
    if let Some(kind) = first_string(raw, &["type", "model_type", "modelType", "mode"])
        && is_non_llm_kind(&kind)
    {
        return true;
    }

    if let Some(outputs) = lookup_string_array(
        raw,
        &[
            &["architecture", "output_modalities"],
            &["output_modalities"],
            &["modalities", "output"],
        ],
    ) && !outputs.iter().any(|item| item == "text")
    {
        return true;
    }

    if let Some(modality) = raw
        .get("architecture")
        .and_then(|arch| arch.get("modality"))
        .and_then(Value::as_str)
        .or_else(|| raw.get("modality").and_then(Value::as_str))
        && let Some((_, output_side)) = modality.split_once("->")
        && !output_side.to_ascii_lowercase().contains("text")
    {
        return true;
    }

    let lower = id.to_ascii_lowercase();
    const NON_LLM_SUBSTRINGS: &[&str] = &[
        "dall-e",
        "gpt-image",
        "stable-diffusion",
        "text-embedding",
        "omni-moderation",
        "llama-guard",
        "shieldgemma",
        "image-gen",
        "text-to-image",
        "text-to-video",
        "text-to-speech",
        "speech-to-text",
        "audio-preview",
        "video-gen",
        "gpt-4o-transcribe",
        "gpt-4o-mini-tts",
        "gpt-4o-mini-transcribe",
    ];
    if NON_LLM_SUBSTRINGS
        .iter()
        .any(|needle| lower.contains(needle))
    {
        return true;
    }

    const NON_LLM_TOKENS: &[&str] = &[
        "embedding",
        "embeddings",
        "embed",
        "rerank",
        "reranker",
        "whisper",
        "tts",
        "stt",
        "asr",
        "transcribe",
        "transcription",
        "moderation",
        "dalle",
        "imagen",
        "flux",
        "sdxl",
        "midjourney",
        "sora",
        "veo",
        "wanx",
        "cogview",
        "cogvideo",
        "cogvideox",
        "seedream",
        "seedance",
        "kling",
        "paraformer",
        "cosyvoice",
        "sensevoice",
        "bge",
        "m3e",
        "ocr",
        "davinci",
        "babbage",
        "curie",
        "ada",
        "realtime",
        "lyria",
        "chirp",
        "speech",
    ];
    lower
        .split(|ch: char| !ch.is_ascii_alphanumeric())
        .filter(|token| !token.is_empty())
        .any(|token| NON_LLM_TOKENS.contains(&token))
}

struct MatchCandidateRef<'a> {
    canon_lower: &'a str,
    short_lower: &'a str,
    aliases: &'a [String],
    vendor_key: &'a str,
    norm_tokens: &'a [String],
    version_tokens: &'a [String],
}

struct ModelQuery {
    lower_id: String,
    norm_tokens: Vec<String>,
    fuzzy_set: HashSet<String>,
    version_tokens: Vec<String>,
    vendor_hint: Option<String>,
}

impl ModelQuery {
    fn new(
        remote_id: &str,
        owned_by: Option<&str>,
        preferred_family: Option<&str>,
        broad_vendor: bool,
    ) -> Self {
        let lower_id = remote_id.trim().to_ascii_lowercase();
        let stripped = strip_routing_and_release_affixes(&lower_id);
        let norm_tokens = canonical_tokens(&stripped);
        let fuzzy_tokens = expand_abbreviations(&norm_tokens);
        let version_tokens = extract_version_tokens(&fuzzy_tokens);
        let vendor_hint = if broad_vendor {
            infer_catalog_vendor_hint(&lower_id, owned_by, preferred_family)
        } else {
            infer_family_hint(&lower_id, owned_by, preferred_family)
        };
        Self {
            lower_id,
            norm_tokens,
            fuzzy_set: fuzzy_tokens.into_iter().collect(),
            version_tokens,
            vendor_hint,
        }
    }

    /// Unified 3-tier matcher: Exact (tier 3) -> Normalized (tier 2) -> Fuzzy (tier 1).
    fn score_candidate(
        &self,
        cand: &MatchCandidateRef<'_>,
        allow_fuzzy: bool,
        require_version_for_fuzzy: bool,
    ) -> Option<(u8, i32, ModelMatchKind)> {
        let vendor_bonus = if self
            .vendor_hint
            .as_deref()
            .is_some_and(|h| !cand.vendor_key.is_empty() && h == cand.vendor_key)
        {
            5
        } else {
            0
        };

        if cand.canon_lower == self.lower_id
            || cand.short_lower == self.lower_id
            || cand.aliases.iter().any(|a| a == &self.lower_id)
        {
            let exact_bonus = if cand.canon_lower == self.lower_id {
                10
            } else {
                0
            };
            return Some((3, exact_bonus + vendor_bonus, ModelMatchKind::Exact));
        }

        if !cand.norm_tokens.is_empty() && cand.norm_tokens == self.norm_tokens {
            return Some((2, vendor_bonus, ModelMatchKind::Normalized));
        }

        if allow_fuzzy
            && (!require_version_for_fuzzy || !cand.version_tokens.is_empty())
            && cand.version_tokens == self.version_tokens
            && !cand.norm_tokens.is_empty()
            && cand.norm_tokens.iter().all(|t| self.fuzzy_set.contains(t))
        {
            let cand_set: HashSet<&str> = cand.norm_tokens.iter().map(String::as_str).collect();
            let extras: Vec<&str> = self
                .fuzzy_set
                .iter()
                .map(String::as_str)
                .filter(|t| !cand_set.contains(t))
                .collect();
            if extras.iter().all(|t| is_harmless_extra_token(t)) {
                let score = (cand_set.len() as i32) * 10 - (extras.len() as i32) * 2 + vendor_bonus;
                return Some((1, score, ModelMatchKind::Fuzzy));
            }
        }

        None
    }
}

struct CatalogCandidate {
    family: String,
    profile: String,
    canon_lower: String,
    short_lower: String,
    normalized_tokens: Vec<String>,
    version_tokens: Vec<String>,
}

struct CatalogIndex {
    candidates: Vec<CatalogCandidate>,
}

impl CatalogIndex {
    fn build(catalog: &ModelCatalog) -> Self {
        let mut candidates = Vec::new();
        for (family, spec) in &catalog.families {
            for model_id in spec.models.keys() {
                let profile = format!("{family}/{model_id}");
                let normalized_tokens = canonical_tokens(model_id);
                let version_tokens = extract_version_tokens(&normalized_tokens);
                candidates.push(CatalogCandidate {
                    family: family.clone(),
                    canon_lower: profile.to_ascii_lowercase(),
                    short_lower: model_id.to_ascii_lowercase(),
                    profile,
                    normalized_tokens,
                    version_tokens,
                });
            }
        }
        Self { candidates }
    }

    fn match_model(
        &self,
        remote_id: &str,
        owned_by: Option<&str>,
        preferred_family: Option<&str>,
    ) -> (ModelMatchKind, Option<String>) {
        let query = ModelQuery::new(remote_id, owned_by, preferred_family, false);
        let mut best: Option<(u8, i32, ModelMatchKind, &CatalogCandidate)> = None;
        let mut tied_fuzzy = false;

        for candidate in &self.candidates {
            let cand_ref = MatchCandidateRef {
                canon_lower: &candidate.canon_lower,
                short_lower: &candidate.short_lower,
                aliases: &[],
                vendor_key: &candidate.family,
                norm_tokens: &candidate.normalized_tokens,
                version_tokens: &candidate.version_tokens,
            };
            let Some((tier, score, kind)) = query.score_candidate(&cand_ref, true, false) else {
                continue;
            };
            match best {
                None => {
                    best = Some((tier, score, kind, candidate));
                    tied_fuzzy = false;
                }
                Some((best_tier, best_score, _, _)) => {
                    if (tier, score) > (best_tier, best_score) {
                        best = Some((tier, score, kind, candidate));
                        tied_fuzzy = false;
                    } else if tier == 1 && best_tier == 1 && score == best_score {
                        tied_fuzzy = true;
                    }
                }
            }
        }

        match best {
            Some((1, _, _, _)) if tied_fuzzy => (ModelMatchKind::Unmatched, None),
            Some((_, _, kind, cand)) => (kind, Some(cand.profile.clone())),
            None => (ModelMatchKind::Unmatched, None),
        }
    }
}

fn infer_family_hint(
    remote_lower: &str,
    owned_by: Option<&str>,
    preferred_family: Option<&str>,
) -> Option<String> {
    if let Some((prefix, _)) = remote_lower.split_once('/')
        && let Some(family) = map_vendor_alias(prefix)
    {
        return Some(family.to_string());
    }
    if let Some(owner) = owned_by
        && let Some(family) = map_vendor_alias(&owner.to_ascii_lowercase())
    {
        return Some(family.to_string());
    }
    preferred_family.map(str::to_string)
}

fn infer_catalog_vendor_hint(
    remote_lower: &str,
    owned_by: Option<&str>,
    preferred_family: Option<&str>,
) -> Option<String> {
    if let Some((prefix, _)) = remote_lower.split_once('/') {
        let norm = normalize_vendor_key(prefix);
        if !norm.is_empty() {
            return Some(norm);
        }
    }
    if let Some(owner) = owned_by {
        let norm = normalize_vendor_key(&owner.to_ascii_lowercase());
        if !norm.is_empty() {
            return Some(norm);
        }
    }
    preferred_family.map(normalize_vendor_key)
}

fn normalize_vendor_key(raw: &str) -> String {
    let trimmed = raw.trim().to_ascii_lowercase();
    if let Some(alias) = map_vendor_alias(&trimmed) {
        return alias.to_string();
    }
    match trimmed.as_str() {
        "meta-llama" | "meta" | "llama" => "meta".to_string(),
        "mistralai" | "mistral" => "mistral".to_string(),
        "minimax-cn" | "minimax" => "minimax".to_string(),
        "stepfun-ai" | "stepfun" => "stepfun".to_string(),
        "bytedance" | "volcengine" | "doubao" | "byteplus" => "bytedance".to_string(),
        "cohere" => "cohere".to_string(),
        other => other.to_string(),
    }
}

fn map_vendor_alias(vendor: &str) -> Option<&'static str> {
    match vendor.trim() {
        "anthropic" | "claude" => Some("anthropic"),
        "openai" => Some("openai"),
        "google" | "gemini" => Some("google"),
        "deepseek" | "ds" => Some("deepseek"),
        "x-ai" | "xai" | "grok" => Some("xai"),
        "qwen" | "alibaba" | "aliyun" | "dashscope" => Some("alibaba"),
        "moonshot" | "moonshotai" | "kimi" => Some("moonshotai"),
        "zhipu" | "zhipuai" | "z-ai" | "zai" | "bigmodel" | "glm" => Some("zhipuai"),
        "tencent" | "hunyuan" => Some("tencent"),
        "meta-llama" | "meta" | "llama" => Some("meta"),
        "mistralai" | "mistral" => Some("mistral"),
        "minimax-cn" | "minimax" => Some("minimax"),
        "stepfun-ai" | "stepfun" => Some("stepfun"),
        "bytedance" | "bytedance-seed" | "volcengine" | "doubao" | "byteplus" => Some("bytedance"),
        "xiaomi" | "mimo" => Some("xiaomi"),
        _ => None,
    }
}

fn strip_routing_and_release_affixes(lower: &str) -> String {
    // Take the final path segment when routed through prefixes like `openai/...`
    // or `aws/bedrock/...`.
    let mut s = lower.rsplit('/').next().unwrap_or(lower).trim().to_string();

    // Strip channel tags after `:` (e.g. `:free`, `:beta`, `:extended`, `-v1:0`).
    if let Some((head, _)) = s.split_once(':') {
        s = head.to_string();
    }

    // Strip leading dotted cloud/vendor namespaces (e.g. `us.anthropic.claude-...`).
    loop {
        let Some((prefix, rest)) = s.split_once('.') else {
            break;
        };
        if matches!(
            prefix,
            "us" | "eu"
                | "ap"
                | "global"
                | "anthropic"
                | "openai"
                | "google"
                | "deepseek"
                | "xai"
                | "qwen"
                | "moonshot"
                | "zhipu"
                | "tencent"
                | "meta"
                | "bedrock"
                | "vertex"
                | "azure"
        ) {
            s = rest.to_string();
        } else {
            break;
        }
    }

    // Repeatedly strip trailing date/release/version-deployment suffixes.
    loop {
        let before = s.clone();
        s = strip_trailing_date_or_tag(&s);
        if s == before {
            break;
        }
    }

    s
}

fn strip_trailing_date_or_tag(s: &str) -> String {
    // `-YYYY-MM-DD` (11 chars)
    if s.len() > 11 {
        let suffix = &s[s.len() - 11..];
        let bytes = suffix.as_bytes();
        if matches!(bytes[0], b'-' | b'_')
            && bytes[1] == b'2'
            && bytes[2] == b'0'
            && bytes[3].is_ascii_digit()
            && bytes[4].is_ascii_digit()
            && bytes[5] == b'-'
            && bytes[6].is_ascii_digit()
            && bytes[7].is_ascii_digit()
            && bytes[8] == b'-'
            && bytes[9].is_ascii_digit()
            && bytes[10].is_ascii_digit()
        {
            return s[..s.len() - 11].to_string();
        }
    }

    // `-YYYYMMDD` (9 chars)
    if s.len() > 9 {
        let suffix = &s[s.len() - 9..];
        let bytes = suffix.as_bytes();
        if matches!(bytes[0], b'-' | b'_')
            && bytes[1] == b'2'
            && bytes[2] == b'0'
            && bytes[3..9].iter().all(u8::is_ascii_digit)
        {
            return s[..s.len() - 9].to_string();
        }
    }

    // `-v1`, `-v2` Bedrock deployment suffix (only when preceded by `-` or `_`
    // and not directly making `deepseek-v4` lose its model version!)
    for tag in [
        "-latest",
        "_latest",
        "-preview",
        "_preview",
        "-experimental",
        "-exp",
        "-beta",
        "-free",
        "-v1",
    ] {
        if let Some(stripped) = s.strip_suffix(tag)
            && !stripped.is_empty()
        {
            return stripped.to_string();
        }
    }

    s.to_string()
}

/// Split into contiguous alphabetic or numeric segments so `.`, `-`, `_` and
/// letter/digit boundaries normalize identically (`qwen3.8-max` == `qwen-3-8-max`,
/// `claude-opus-4.8` == `claude-opus-4-8`).
fn canonical_tokens(value: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    let mut current_is_digit: Option<bool> = None;

    for ch in value.chars() {
        if ch.is_ascii_alphanumeric() {
            let is_digit = ch.is_ascii_digit();
            if let Some(prev) = current_is_digit
                && prev != is_digit
                && !current.is_empty()
            {
                tokens.push(std::mem::take(&mut current));
            }
            current.push(ch.to_ascii_lowercase());
            current_is_digit = Some(is_digit);
        } else if !current.is_empty() {
            tokens.push(std::mem::take(&mut current));
            current_is_digit = None;
        }
    }
    if !current.is_empty() {
        tokens.push(current);
    }
    tokens
}

fn expand_abbreviations(tokens: &[String]) -> Vec<String> {
    tokens
        .iter()
        .map(|token| match token.as_str() {
            "ds" => "deepseek".to_string(),
            "hunyuan" => "hy".to_string(),
            "chatgpt" => "gpt".to_string(),
            _ => token.clone(),
        })
        .collect()
}

fn extract_version_tokens(tokens: &[String]) -> Vec<String> {
    tokens
        .iter()
        .filter(|token| token.chars().all(|ch| ch.is_ascii_digit()))
        .cloned()
        .collect()
}

fn is_harmless_extra_token(token: &str) -> bool {
    matches!(
        token,
        "thinking"
            | "think"
            | "nothinking"
            | "reasoning"
            | "fast"
            | "chat"
            | "instruct"
            | "online"
            | "search"
            | "vip"
            | "svip"
            | "official"
            | "api"
            | "v"
    )
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use super::*;
    use crate::config::ModelFamilySpec;
    use serde_json::json;

    fn sample_catalog() -> ModelCatalog {
        let yaml = r#"
families:
  anthropic:
    models:
      claude-opus-4-8:
        modelName: Claude Opus 4.8
        contextWindowTokens: 1000000
        maxOutputTokens: 128000
        capabilities:
          image: true
        reasoning:
          efforts: [low, medium, high, xhigh, max]
          default: high
  deepseek:
    models:
      deepseek-v4-pro:
        modelName: DeepSeek V4 Pro
        contextWindowTokens: 1000000
        maxOutputTokens: 384000
        capabilities:
          image: true
        reasoning:
          efforts: [low, high, max]
          default: high
  google:
    models:
      gemini-4-neon:
        modelName: Gemini 4 Neon
        contextWindowTokens: 1048576
        maxOutputTokens: 65536
        capabilities:
          image: true
        reasoning:
          efforts: [low, medium, high]
          default: medium
          summary: auto
  openai:
    models:
      gpt-6.2-sol:
        modelName: GPT 6.2 Sol
        contextWindowTokens: 1050000
        maxOutputTokens: 128000
        capabilities:
          image: true
        reasoning:
          efforts: [low, medium, high, xhigh, max]
          default: medium
          summary: auto
  alibaba:
    models:
      qwen4-max:
        modelName: Qwen4 Max
        contextWindowTokens: 1000000
        maxOutputTokens: 262144
        capabilities:
          image: true
        reasoning:
          efforts: [low, high, xhigh]
          default: high
  tencent:
    models:
      hy4:
        modelName: Hy4
        contextWindowTokens: 1048576
        maxOutputTokens: 65536
        capabilities:
          image: true
        reasoning:
          efforts: [off, high]
          default: high
  zhipuai:
    models:
      glm-5.3:
        modelName: GLM 5.3
        contextWindowTokens: 1048576
        maxOutputTokens: 128000
        reasoning:
          efforts: [low, high, max]
          default: max
"#;
        ModelCatalog::from_yaml(yaml).unwrap()
    }

    #[test]
    fn filters_non_llm_models_and_keeps_multimodal_and_opaque_llms() {
        let catalog = sample_catalog();
        let payload = json!({
            "data": [
                {"id": "text-embedding-3-large"},
                {"id": "bge-reranker-v2-m3"},
                {"id": "whisper-1"},
                {"id": "tts-1-hd"},
                {"id": "dall-e-3"},
                {"id": "gpt-image-2"},
                {"id": "omni-moderation-latest"},
                {"id": "sora-2"},
                {"id": "flux-pro", "architecture": {"output_modalities": ["image"]}},
                {"id": "custom-embed", "type": "embedding"},
                {"id": "qwen3-vl-72b"},
                {"id": "ep-20261203-prod-01"},
                {"id": "openai/gpt-6.2-sol"}
            ]
        });

        let result = discover_models_from_payload(&payload, &catalog, Some("gateway")).unwrap();
        assert_eq!(result.filtered_out_count, 10);
        let ids: Vec<&str> = result.models.iter().map(|m| m.id.as_str()).collect();
        assert_eq!(
            ids,
            vec!["qwen3-vl-72b", "ep-20261203-prod-01", "openai/gpt-6.2-sol"]
        );
    }

    #[test]
    fn matches_renamed_gateway_ids_without_cross_version_false_positives() {
        let catalog = sample_catalog();
        let payload = json!([
            {"id": "openai/gpt-6.2-sol"},
            {"id": "anthropic/claude-opus-4-8-20260514"},
            {"id": "us.anthropic.claude-opus-4-8-20260514-v1:0"},
            {"id": "google/gemini-4-neon:free"},
            {"id": "z-ai/glm-5_3-preview"},
            {"id": "ds-v4-pro"},
            {"id": "claude-4.8-opus-thinking"},
            {"id": "tencent/hunyuan-4"},
            {"id": "deepseek-v4.5-preview"},
            {"id": "qwen3-coder-480b-a35b"},
            {"id": "ep-20261203-prod-01"}
        ]);

        let result = discover_models_from_payload(&payload, &catalog, Some("gateway")).unwrap();
        let by_id: BTreeMap<&str, &DiscoveredModel> =
            result.models.iter().map(|m| (m.id.as_str(), m)).collect();

        assert_eq!(
            by_id["openai/gpt-6.2-sol"].match_kind,
            ModelMatchKind::Exact
        );
        assert_eq!(
            by_id["openai/gpt-6.2-sol"].matched_profile.as_deref(),
            Some("openai/gpt-6.2-sol")
        );

        assert_eq!(
            by_id["anthropic/claude-opus-4-8-20260514"].match_kind,
            ModelMatchKind::Normalized
        );
        assert_eq!(
            by_id["anthropic/claude-opus-4-8-20260514"]
                .matched_profile
                .as_deref(),
            Some("anthropic/claude-opus-4-8")
        );

        assert_eq!(
            by_id["us.anthropic.claude-opus-4-8-20260514-v1:0"].match_kind,
            ModelMatchKind::Normalized
        );
        assert_eq!(
            by_id["us.anthropic.claude-opus-4-8-20260514-v1:0"]
                .matched_profile
                .as_deref(),
            Some("anthropic/claude-opus-4-8")
        );

        assert_eq!(
            by_id["google/gemini-4-neon:free"]
                .matched_profile
                .as_deref(),
            Some("google/gemini-4-neon")
        );
        assert_eq!(
            by_id["z-ai/glm-5_3-preview"].matched_profile.as_deref(),
            Some("zhipuai/glm-5.3")
        );

        assert_eq!(by_id["ds-v4-pro"].match_kind, ModelMatchKind::Fuzzy);
        assert_eq!(
            by_id["ds-v4-pro"].matched_profile.as_deref(),
            Some("deepseek/deepseek-v4-pro")
        );

        assert_eq!(
            by_id["claude-4.8-opus-thinking"].match_kind,
            ModelMatchKind::Fuzzy
        );
        assert_eq!(
            by_id["claude-4.8-opus-thinking"].matched_profile.as_deref(),
            Some("anthropic/claude-opus-4-8")
        );

        assert_eq!(by_id["tencent/hunyuan-4"].match_kind, ModelMatchKind::Fuzzy);
        assert_eq!(
            by_id["tencent/hunyuan-4"].matched_profile.as_deref(),
            Some("tencent/hy4")
        );

        // Version guard prevents false matches for newer/different models.
        assert_eq!(
            by_id["deepseek-v4.5-preview"].match_kind,
            ModelMatchKind::Unmatched
        );
        assert_eq!(
            by_id["qwen3-coder-480b-a35b"].match_kind,
            ModelMatchKind::Unmatched
        );
        assert_eq!(
            by_id["ep-20261203-prod-01"].match_kind,
            ModelMatchKind::Unmatched
        );
    }

    #[test]
    fn applies_upstream_metadata_precedence_for_matched_and_unmatched() {
        let catalog = sample_catalog();
        let payload = json!({
            "data": [
                {
                    "id": "ds-v4-pro",
                    "context_length": 128000
                },
                {
                    "id": "qwen3-coder-480b",
                    "name": "Qwen3 Coder 480B",
                    "context_length": 262144,
                    "top_provider": {"max_completion_tokens": 65536},
                    "architecture": {"input_modalities": ["text", "image"]},
                    "supported_parameters": ["reasoning"]
                },
                {
                    "id": "ep-unknown-01"
                }
            ]
        });

        let result = discover_models_from_payload(&payload, &catalog, Some("my-gateway")).unwrap();

        // 1. Matched DeepSeek: applies upstream context 128k and clamps maxOutputTokens.
        let ds = &result.models[0];
        assert_eq!(ds.suggested_entry.hosted_tools, None);
        assert_eq!(ds.suggested_entry.capabilities, None);
        assert_eq!(ds.suggested_entry.context_window_tokens, Some(128_000));
        assert!(
            ds.suggested_entry
                .max_output_tokens
                .is_some_and(|out| u64::from(out) < 128_000)
        );

        // 2. Unmatched model WITH upstream metadata: upstream values win!
        let coder = &result.models[1];
        assert_eq!(coder.display_name, "Qwen3 Coder 480B");
        assert_eq!(coder.suggested_entry.profile, None);
        assert_eq!(coder.suggested_entry.context_window_tokens, Some(262_144));
        assert_eq!(coder.suggested_entry.max_output_tokens, Some(65_536));
        assert_eq!(
            coder.suggested_entry.capabilities,
            Some(ModelCapabilities {
                image: true,
                audio: false,
                video: false,
            })
        );
        assert_eq!(
            coder.suggested_entry.reasoning.as_ref().map(|r| &r.efforts),
            Some(&vec![ReasoningEffort::Auto])
        );
        assert_eq!(coder.suggested_entry.hosted_tools, None);

        // 3. Unmatched model WITHOUT upstream metadata: 128k / 32k / no thinking / no vision.
        let unknown = &result.models[2];
        assert_eq!(unknown.suggested_entry.profile, None);
        assert_eq!(unknown.suggested_entry.context_window_tokens, Some(128_000));
        assert_eq!(unknown.suggested_entry.max_output_tokens, Some(32_000));
        assert_eq!(unknown.suggested_entry.capabilities, None);
        assert_eq!(unknown.suggested_entry.reasoning, None);
        assert_eq!(unknown.suggested_entry.hosted_tools, None);
    }

    #[test]
    fn streams_model_catalog_yaml_and_matches_provider_preset_by_url() {
        use crate::catalog_store::{
            DEFAULT_MODELS_DEV_URL, parse_models_dev_json_reader, write_catalog_yaml,
        };
        use std::io::Cursor;

        let catalog_json = r#"{
          "minimax": {
            "models": {
              "minimax-m2.5": {
                "id": "minimax-m2.5",
                "name": "MiniMax M2.5",
                "canonical_model_id": "minimax/minimax-m2.5",
                "tool_call": true,
                "reasoning": true,
                "reasoning_options": [{"type": "effort", "values": ["low", "high", "max"]}],
                "reasoning_summary": "auto",
                "temperature": 0.6,
                "top_p": 0.9,
                "modalities": {"input": ["text", "image"], "output": ["text"]},
                "limit": {"context": 512000, "output": 65536},
                "release_date": "2026-11-15"
              },
              "minimax-legacy-no-tool": {
                "id": "minimax-legacy-no-tool",
                "name": "MiniMax Legacy",
                "canonical_model_id": "minimax/minimax-legacy-no-tool",
                "tool_call": false,
                "limit": {"context": 64000, "output": 8192},
                "modalities": {"input": ["text"], "output": ["text"]}
              }
            }
          }
        }"#;
        let built = parse_models_dev_json_reader(
            Cursor::new(catalog_json.as_bytes()),
            DEFAULT_MODELS_DEV_URL,
            "2026-12-09T09:00:00Z",
            None,
        )
        .unwrap();
        let dir = tempfile::tempdir().unwrap();
        let catalog_path = dir.path().join("model-catalog.yaml");
        write_catalog_yaml(std::fs::File::create(&catalog_path).unwrap(), &built).unwrap();

        let catalog = ModelCatalog::default();
        let payload = json!({
            "data": [
                {"id": "minimax/minimax-m2.5", "name": "minimax/minimax-m2.5"},
                {
                    "id": "custom-upstream",
                    "context_length": 256000,
                    "max_output_tokens": 16384,
                    "temperature": 0.4,
                    "top_p": 0.85,
                    "reasoningSummary": "auto",
                    "extraBody": {"ignored": 1}
                }
            ]
        });

        let result = discover_models_from_payload_with_catalog(
            &payload,
            &catalog,
            Some("openrouter"),
            Some(&catalog_path),
        )
        .unwrap();
        assert_eq!(result.models.len(), 2);
        assert_eq!(
            result.recommended_default_id.as_deref(),
            Some("minimax/minimax-m2.5")
        );

        let mm = &result.models[0];
        assert_eq!(mm.display_name, "MiniMax M2.5");
        assert_eq!(mm.match_kind, ModelMatchKind::Exact);
        assert_eq!(mm.match_source, Some(ModelMatchSource::ModelCatalog));
        assert_eq!(mm.matched_profile.as_deref(), Some("minimax/minimax-m2.5"));
        let base = mm.base_spec.as_ref().expect("baseSpec must be attached");
        assert_eq!(base.context_window_tokens, 512_000);
        assert_eq!(base.max_output_tokens, 65_536);
        assert_eq!(base.reasoning.summary, Some(ReasoningSummary::Auto));
        assert!(base.capabilities.image);
        assert_eq!(base.temperature, Some(0.6));
        assert_eq!(base.top_p, Some(0.9));
        assert!(mm.suggested_entry.hosted_tools.is_none());
        assert!(mm.suggested_entry.capabilities.is_none());

        let custom = &result.models[1];
        assert_eq!(custom.suggested_entry.temperature, Some(0.4));
        assert_eq!(custom.suggested_entry.top_p, Some(0.85));
        assert_eq!(
            custom
                .suggested_entry
                .reasoning
                .as_ref()
                .and_then(|r| r.summary),
            Some(ReasoningSummary::Auto)
        );
        assert!(custom.suggested_entry.extra_body.is_empty());

        let mut presets = IndexMap::new();
        presets.insert(
            "deepseek".to_string(),
            AgentProviderConfig {
                display_name: Some("DeepSeek".to_string()),
                base_url: Some("https://api.deepseek.com".to_string()),
                hosted_tools: vec!["deepseek_web_search".to_string()],
                image_file_url: Some("https://api.deepseek.com/files".to_string()),
                ..AgentProviderConfig::default()
            },
        );
        let (matched_id, matched_spec) =
            match_provider_preset_by_url("https://api.deepseek.com/v1/", &presets).unwrap();
        assert_eq!(matched_id, "deepseek");
        assert_eq!(
            matched_spec.image_file_url.as_deref(),
            Some("https://api.deepseek.com/files")
        );
        let _ = ModelFamilySpec {
            display_name: None,
            models: BTreeMap::new(),
        };
    }
}
