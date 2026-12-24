use std::collections::BTreeMap;
use std::sync::Arc;

use anyhow::{Context, Result};
use serde::Deserialize;
use serde_json::{Map, Value, json};

use super::Host;
use super::profile_store::model_selection_value;

const PROVIDER_META_KEYS: &[&str] = &[
    "id",
    "default",
    "defaultReasoning",
    "subagent",
    "active",
    "apiKeyConfigured",
];

fn opt_trimmed(raw: Option<&str>) -> Option<String> {
    raw.map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
}

fn req_str(params: &Value, key: &str, label: &str) -> Result<String> {
    params
        .get(key)
        .and_then(Value::as_str)
        .map(str::to_owned)
        .with_context(|| format!("{label} is required"))
}

fn filter_map_value(
    value: Value,
    needle: Option<&str>,
    keep: impl Fn(&str, &Value, &str) -> bool,
) -> Value {
    let Some(q) = needle else {
        return value;
    };
    let filtered = value
        .as_object()
        .map(|map| {
            map.iter()
                .filter(|(k, v)| keep(k, v, q))
                .map(|(k, v)| (k.clone(), v.clone()))
                .collect()
        })
        .unwrap_or_default();
    Value::Object(filtered)
}

fn matches_provider_query(id: &str, value: &Value, needle: &str) -> bool {
    id.to_ascii_lowercase().contains(needle)
        || ["displayName", "baseUrl"].iter().any(|field| {
            value
                .get(*field)
                .and_then(Value::as_str)
                .is_some_and(|s| s.to_ascii_lowercase().contains(needle))
        })
}

fn query_needle(params: &Value) -> Option<String> {
    opt_trimmed(params.get("query").and_then(Value::as_str)).map(|s| s.to_ascii_lowercase())
}

fn validate_provider_id(id: &str) -> Result<()> {
    anyhow::ensure!(!id.trim().is_empty(), "provider id is required");
    anyhow::ensure!(
        !id.contains(['/', '\\']),
        "provider id must not contain path separators"
    );
    Ok(())
}

impl Host {
    pub(crate) async fn dispatch_model(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        match method {
            "provider.list.active" => self.provider_list_active(query_needle(&params)),
            "provider.list.all" => self.provider_list_all(query_needle(&params)),
            "provider.get" => {
                let id = req_str(&params, "id", "provider id")?;
                validate_provider_id(&id)?;
                self.provider_get(&id)
            }
            "provider.add" => self.provider_add_or_set(params, false).await,
            "provider.set" => self.provider_add_or_set(params, true).await,
            "provider.del" => {
                self.provider_del(req_str(&params, "id", "provider id")?)
                    .await
            }
            "provider.add.autofill" => {
                self.provider_autofill(serde_json::from_value(params)?)
                    .await
            }
            "model.list.available" => self.model_list_available(),
            "model.family.list.active" => self.model_family_list_active(query_needle(&params)),
            "model.family.list.all" => {
                self.model_family_list_all(opt_trimmed(params.get("query").and_then(Value::as_str)))
                    .await
            }
            "model.family.get" => {
                let family = req_str(&params, "family", "model family")?;
                super::validate_resource_name(&family)?;
                self.model_family_get(family).await
            }
            "model.family.add" | "model.family.set" => {
                let family = req_str(&params, "family", "model family")?;
                super::validate_resource_name(&family)?;
                let spec: dwo_agent_service::ModelFamilySpec = serde_json::from_value(
                    params
                        .get("spec")
                        .cloned()
                        .context("model family spec is required")?,
                )?;
                let is_set = method == "model.family.set";
                let replace_models = is_set
                    && params
                        .get("replaceModels")
                        .and_then(Value::as_bool)
                        .unwrap_or(false);
                self.model_family_write(family, spec, replace_models, is_set)
                    .await
            }
            "model.family.del" => {
                self.model_family_del(req_str(&params, "family", "model family")?)
                    .await
            }
            "model.catalog.get" => Ok(self.model_catalog_status_value()),
            "model.catalog.sync" => {
                let url = opt_trimmed(params.get("url").and_then(Value::as_str));
                let force = params
                    .get("force")
                    .and_then(Value::as_bool)
                    .unwrap_or(false);
                self.model_catalog_sync(url, force).await
            }
            _ => anyhow::bail!("unknown model/provider method: {method}"),
        }
    }

    pub(crate) fn model_list_available(&self) -> Result<Value> {
        let profile = self.profile.read();
        Ok(json!({
            "default": model_selection_value(profile.config.model.default.as_ref()),
            "models": profile.available_models.clone(),
        }))
    }

    pub(crate) fn provider_list_active(&self, needle: Option<String>) -> Result<Value> {
        let model = self.profile.read().config.model.clone();
        let all = self.redacted_providers(&model)?;
        let active = filter_map_value(all, Some(needle.as_deref().unwrap_or("")), |id, v, q| {
            v.get("enabled").and_then(Value::as_bool) == Some(true)
                && (q.is_empty() || matches_provider_query(id, v, q))
        });
        Ok(json!({ "providers": active }))
    }

    pub(crate) fn provider_list_all(&self, needle: Option<String>) -> Result<Value> {
        let (model, catalog) = {
            let profile = self.profile.read();
            (profile.config.model.clone(), profile.catalog.clone())
        };
        let presets = load_expanded_provider_presets(&self.profile_root, catalog.as_ref());
        let presets_val = serde_json::to_value(&presets)?;
        let q = needle.as_deref();
        Ok(json!({
            "providers": filter_map_value(self.redacted_providers(&model)?, q, matches_provider_query),
            "presets": filter_map_value(presets_val, q, matches_provider_query),
        }))
    }

    pub(crate) fn provider_get(&self, id: &str) -> Result<Value> {
        let (model, catalog) = {
            let profile = self.profile.read();
            (profile.config.model.clone(), profile.catalog.clone())
        };
        let presets = load_expanded_provider_presets(&self.profile_root, catalog.as_ref());
        let redacted = self.redacted_providers(&model)?;
        let Some(provider) = redacted.get(id).cloned() else {
            return Err(dwo_protocol::TypedRpcError::not_found(format!(
                "provider not found: {id}"
            ))
            .into());
        };
        let preset = presets
            .get(id)
            .map(serde_json::to_value)
            .transpose()?
            .unwrap_or(Value::Null);
        Ok(json!({
            "id": id,
            "provider": provider,
            "preset": preset,
        }))
    }

    async fn provider_autofill(&self, params: AutofillProviderParams) -> Result<Value> {
        let provider_id = opt_trimmed(params.id.as_deref());
        if let Some(name) = &provider_id {
            validate_provider_id(name)?;
        }
        let inline_key = opt_trimmed(params.api_key.as_deref());
        let env_key = opt_trimmed(params.api_key_env.as_deref());
        anyhow::ensure!(
            inline_key.is_none() || env_key.is_none(),
            "choose either apiKey or apiKeyEnv"
        );

        let (catalog, existing) = {
            let profile = self.profile.read();
            let existing = provider_id
                .as_deref()
                .and_then(|id| profile.config.model.providers.get(id).cloned());
            (profile.catalog.clone(), existing)
        };
        let provider_catalog =
            dwo_agent_service::read_provider_catalog_at(Some(&self.profile_root))
                .unwrap_or_default();
        let preset = provider_id
            .as_deref()
            .and_then(|id| provider_catalog.get(id));

        let base_url = opt_trimmed(params.base_url.as_deref())
            .or_else(|| existing.as_ref().and_then(|p| p.base_url.clone()))
            .or_else(|| preset.and_then(|p| p.base_url.clone()))
            .ok_or_else(|| anyhow::anyhow!("baseUrl is required to discover models"))?;

        let mut headers = existing
            .as_ref()
            .map(|provider| provider.headers.clone())
            .unwrap_or_default();
        if let Some(extra_headers) = params.headers {
            headers.extend(extra_headers);
        }

        let (api_key, api_key_env, api_key_ref) = if let Some(key) = inline_key {
            (Some(key), None, None)
        } else if let Some(env_name) = env_key {
            (None, Some(env_name), None)
        } else if let Some(existing) = &existing {
            if let Some(key) = existing
                .api_key
                .as_deref()
                .map(str::trim)
                .filter(|key| !key.is_empty())
            {
                (Some(key.to_owned()), None, None)
            } else if let Some(reference) = existing
                .api_key_ref
                .as_deref()
                .map(str::trim)
                .filter(|r| !r.is_empty())
            {
                let secret_path = provider_secret_path(&self.profile_root, reference);
                match tokio::fs::read(&secret_path).await {
                    Ok(envelope) => {
                        let plain = dwo_platform::secret::unprotect(&envelope)
                            .with_context(|| format!("decrypt provider secret {reference}"))?;
                        let key = String::from_utf8(plain)
                            .with_context(|| format!("decode provider secret {reference}"))?;
                        let key = key.trim().to_owned();
                        if key.is_empty() {
                            (None, None, Some(reference.to_owned()))
                        } else {
                            (Some(key), None, None)
                        }
                    }
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                        (None, None, Some(reference.to_owned()))
                    }
                    Err(error) => {
                        return Err(error)
                            .with_context(|| format!("read provider secret {reference}"));
                    }
                }
            } else {
                (None, existing.api_key_env.clone(), None)
            }
        } else {
            (
                None,
                preset.and_then(|preset| preset.api_key_env.clone()),
                None,
            )
        };

        let request = existing
            .as_ref()
            .map(|provider| provider.request)
            .unwrap_or_default();
        let provider_config = dwo_agent_service::ProviderConfig {
            base_url,
            api_key_env,
            api_key_ref,
            api_key,
            headers,
            request,
            extra_body: serde_json::Map::new(),
        };

        let catalog_file = dwo_agent_service::resolve_catalog_path(Some(&self.profile_root));
        let discovered = dwo_agent_service::discover_models_with_catalog(
            &provider_config,
            catalog.as_ref(),
            provider_id.as_deref(),
            catalog_file.as_deref(),
            Some(&provider_catalog),
        )
        .await?;

        let configured_ids =
            dwo_agent_service::configured_model_ids_for_provider(existing.as_ref());
        let models = discovered
            .models
            .into_iter()
            .map(|model| {
                let already_configured = configured_ids.contains(&model.id);
                let mut value = serde_json::to_value(&model)?;
                if let Some(obj) = value.as_object_mut() {
                    obj.insert(
                        "alreadyConfigured".to_string(),
                        Value::Bool(already_configured),
                    );
                }
                Ok(value)
            })
            .collect::<Result<Vec<_>>>()?;

        let mut response = json!({
            "endpoint": discovered.endpoint,
            "filteredOutCount": discovered.filtered_out_count,
            "models": models,
        });
        if let Some(obj) = response.as_object_mut() {
            if let Some(preset_id) = discovered.matched_preset_id {
                obj.insert("matchedPresetId".to_string(), Value::String(preset_id));
            }
            if let Some(display_name) = discovered.suggested_display_name {
                obj.insert(
                    "suggestedDisplayName".to_string(),
                    Value::String(display_name),
                );
            }
            if let Some(default_id) = discovered.recommended_default_id {
                obj.insert(
                    "recommendedDefaultId".to_string(),
                    Value::String(default_id),
                );
            }
            if !discovered.suggested_hosted_tools.is_empty() {
                obj.insert(
                    "suggestedHostedTools".to_string(),
                    serde_json::to_value(&discovered.suggested_hosted_tools)?,
                );
            }
            if let Some(image_file_url) = discovered.suggested_image_file_url {
                obj.insert(
                    "suggestedImageFileUrl".to_string(),
                    Value::String(image_file_url),
                );
            }
            if let Some(prompt_cache_key) = discovered.suggested_prompt_cache_key {
                obj.insert(
                    "suggestedPromptCacheKey".to_string(),
                    Value::String(prompt_cache_key),
                );
            }
        }
        Ok(response)
    }

    /// Unified implementation for `provider.add` (`must_exist = false`) and
    /// `provider.set` (`must_exist = true`). Both accept flat camelCase fields
    /// (`{ id, displayName?, baseUrl?, enabled?, apiKey?, apiKeyEnv?, hostedTools?,
    /// imageFileUrl?, promptCacheKey?, headers?, models?, ... }`).
    async fn provider_add_or_set(
        self: &Arc<Self>,
        params: Value,
        must_exist: bool,
    ) -> Result<Value> {
        let incoming = params
            .as_object()
            .context("provider params must be a JSON object")?;
        let id = incoming
            .get("id")
            .and_then(Value::as_str)
            .context("provider id is required")?
            .to_string();
        validate_provider_id(&id)?;
        let default = incoming
            .get("default")
            .and_then(Value::as_str)
            .map(str::to_owned);
        let default_reasoning = incoming
            .get("defaultReasoning")
            .and_then(Value::as_str)
            .map(str::to_owned);
        let subagent = incoming
            .get("subagent")
            .and_then(Value::as_str)
            .map(str::to_owned);
        let explicit_enabled = incoming.get("enabled").and_then(Value::as_bool);

        let has_inline_key = incoming.get("apiKey").is_some_and(|v| !v.is_null());
        let has_env_key = incoming.get("apiKeyEnv").is_some_and(|v| !v.is_null());
        anyhow::ensure!(
            !(has_inline_key && has_env_key),
            "choose either apiKey or apiKeyEnv"
        );
        let non_empty_incoming_key = incoming
            .get("apiKey")
            .and_then(Value::as_str)
            .is_some_and(|s| !s.trim().is_empty())
            || incoming
                .get("apiKeyEnv")
                .and_then(Value::as_str)
                .is_some_and(|s| !s.trim().is_empty());
        let preserve_key = !incoming.contains_key("apiKey");

        let _guard = self.profile.lock_reload().await;
        self.reload_profile_locked().await?;

        let (existing, catalog) = {
            let profile = self.profile.read();
            (
                profile.config.model.providers.get(&id).cloned(),
                profile.catalog.clone(),
            )
        };

        if must_exist && existing.is_none() {
            return Err(dwo_protocol::TypedRpcError::not_found(format!(
                "provider not found: {id}"
            ))
            .into());
        }
        if !must_exist && existing.is_some() {
            return Err(dwo_protocol::TypedRpcError::conflict(format!(
                "provider already exists: {id}"
            ))
            .into());
        }

        let presets = load_expanded_provider_presets(&self.profile_root, catalog.as_ref());
        let mut base_map = if must_exist {
            serde_json::to_value(existing.as_ref().expect("checked above"))?
                .as_object()
                .cloned()
                .unwrap_or_default()
        } else if let Some(preset) = presets.get(&id) {
            serde_json::to_value(preset)?
                .as_object()
                .cloned()
                .unwrap_or_default()
        } else {
            Map::new()
        };

        if has_inline_key {
            base_map.remove("apiKeyEnv");
            base_map.remove("apiKeyRef");
        } else if has_env_key {
            base_map.remove("apiKey");
            base_map.remove("apiKeyRef");
        }

        for (key, value) in incoming {
            if PROVIDER_META_KEYS.contains(&key.as_str()) {
                continue;
            }
            if value.is_null() {
                base_map.remove(key);
            } else {
                base_map.insert(key.clone(), value.clone());
            }
        }

        let mut provider: dwo_agent_service::AgentProviderConfig =
            serde_json::from_value(Value::Object(base_map))?;
        anyhow::ensure!(
            provider.api_key.is_none() || provider.api_key_env.is_none(),
            "choose only one of apiKey, apiKeyEnv or apiKeyRef"
        );
        provider.enabled = match explicit_enabled {
            Some(flag) => flag,
            None if !must_exist => true,
            None => existing.as_ref().is_some_and(|e| e.enabled) || non_empty_incoming_key,
        };

        let secret_path = provider_secret_path(&self.profile_root, &id);
        // None leaves credentials untouched; Some(None) removes the saved key.
        let secret_update = if let Some(key) = provider
            .api_key
            .take()
            .map(|key| key.trim().to_owned())
            .filter(|key| !key.is_empty())
        {
            let protected = dwo_platform::secret::protect(key.as_bytes())?;
            provider.api_key_ref = Some(id.clone());
            provider.api_key_env = None;
            Some(Some(protected))
        } else if provider.api_key_env.is_some() {
            provider.api_key_ref = None;
            Some(None)
        } else if preserve_key {
            if provider.api_key_ref.is_none() {
                provider.api_key_ref = existing
                    .as_ref()
                    .and_then(|existing| existing.api_key_ref.clone());
            }
            if provider.api_key_ref.is_none() && provider.api_key.is_none() {
                provider.api_key = existing
                    .as_ref()
                    .and_then(|existing| existing.api_key.clone());
            }
            None
        } else {
            provider.api_key_ref = None;
            Some(None)
        };

        let previous_secret = if let Some(next) = &secret_update {
            let previous = match tokio::fs::read(&secret_path).await {
                Ok(contents) => Some(contents),
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
                Err(error) => return Err(error).context("read previous provider secret"),
            };
            replace_provider_secret(&secret_path, next.clone()).await?;
            previous
        } else {
            None
        };

        let result = self
            .edit_profile_locked(|profile| {
                profile.model.providers.insert(id.clone(), provider.clone());
                if let Some(default) = default.clone() {
                    let changed = profile
                        .model
                        .default
                        .as_ref()
                        .is_none_or(|current| current.model != default);
                    let reasoning = if changed {
                        default_reasoning.clone()
                    } else {
                        default_reasoning.clone().or_else(|| {
                            profile
                                .model
                                .default
                                .as_ref()
                                .and_then(|current| current.reasoning.clone())
                        })
                    };
                    profile.model.default = Some(dwo_agent_service::DefaultModelConfig {
                        model: default,
                        reasoning,
                    });
                }
                if let Some(subagent) = subagent.clone() {
                    profile.model.subagent = Some(dwo_agent_service::DefaultModelConfig {
                        model: subagent,
                        reasoning: None,
                    });
                }
                profile.model.reconcile_selections(
                    Some(&id),
                    default.is_none(),
                    subagent.is_none(),
                );
                Ok(())
            })
            .await;

        if let Err(error) = result {
            if secret_update.is_some() {
                replace_provider_secret(&secret_path, previous_secret)
                    .await
                    .with_context(|| {
                        format!("restore provider secret after rejected edit: {error:#}")
                    })?;
            }
            return Err(error);
        }
        if secret_update.is_some_and(|next| next.is_some()) {
            tracing::info!(provider = %id, "provider secret stored");
        }
        if must_exist {
            Ok(json!({ "id": id, "updated": true }))
        } else {
            Ok(json!({ "id": id, "added": true }))
        }
    }

    pub(crate) async fn provider_del(self: &Arc<Self>, id: String) -> Result<Value> {
        validate_provider_id(&id)?;
        let is_catalog = dwo_agent_service::read_provider_catalog_at(Some(&self.profile_root))
            .ok()
            .is_some_and(|catalog| catalog.contains_key(&id));
        let _guard = self.profile.lock_reload().await;
        self.edit_profile_locked(|profile| {
            if profile.model.providers.shift_remove(&id).is_none() {
                return Err(dwo_protocol::TypedRpcError::not_found(format!(
                    "provider not found: {id}"
                ))
                .into());
            }
            profile.model.reconcile_selections(None, true, true);
            Ok(())
        })
        .await?;
        remove_provider_secret(&provider_secret_path(&self.profile_root, &id)).await?;
        Ok(json!({
            "id": id,
            "deleted": true,
            "reset": is_catalog,
        }))
    }

    pub(super) fn all_referenced_catalog_specs(
        &self,
        config: &dwo_agent_service::AgentProfileConfig,
        extra_catalog: &dwo_agent_service::ModelCatalog,
    ) -> BTreeMap<String, dwo_agent_service::ModelSpec> {
        let mut wanted = config.missing_catalog_profiles(extra_catalog);
        if let Ok(presets) = dwo_agent_service::read_provider_catalog_at(Some(&self.profile_root)) {
            for provider in presets.values() {
                for entry in provider.models.values() {
                    if let Some(profile) = entry.profile.as_deref() {
                        let in_extra = profile.split_once('/').is_some_and(|(fam, mid)| {
                            extra_catalog
                                .families
                                .get(fam)
                                .is_some_and(|f| f.models.contains_key(mid))
                        });
                        if !in_extra {
                            wanted.insert(profile.to_string());
                        }
                    }
                }
            }
        }
        if wanted.is_empty() {
            return BTreeMap::new();
        }
        let Some(path) = dwo_agent_service::resolve_catalog_path(Some(&self.profile_root)) else {
            return BTreeMap::new();
        };
        dwo_agent_service::lookup_profiles_streaming(&path, &wanted).unwrap_or_default()
    }

    pub(super) fn catalog_model_index(
        &self,
        needle: Option<&str>,
    ) -> Vec<dwo_agent_service::CatalogModelIndexEntry> {
        dwo_agent_service::resolve_catalog_path(Some(&self.profile_root))
            .as_deref()
            .and_then(|path| {
                dwo_agent_service::list_catalog_model_index_streaming(path, needle).ok()
            })
            .unwrap_or_default()
    }

    pub(crate) fn model_family_list_active(&self, needle: Option<String>) -> Result<Value> {
        let (active_families, custom_families, custom_models, catalog_refs) = {
            let profile = self.profile.read();
            let active = self.active_families_value(&profile)?;
            let refs = self.all_referenced_catalog_specs(&profile.config, &profile.catalog);
            (
                active,
                profile.custom_families.clone(),
                profile.custom_models.clone(),
                refs,
            )
        };
        let catalog_models = self.catalog_model_index(needle.as_deref());
        let families = filter_map_value(active_families, needle.as_deref(), |family, spec, q| {
            family.to_ascii_lowercase().contains(q)
                || spec
                    .get("displayName")
                    .and_then(Value::as_str)
                    .is_some_and(|s| s.to_ascii_lowercase().contains(q))
                || spec
                    .get("models")
                    .and_then(Value::as_object)
                    .is_some_and(|models| {
                        models.iter().any(|(mid, mspec)| {
                            mid.to_ascii_lowercase().contains(q)
                                || mspec
                                    .get("modelName")
                                    .and_then(Value::as_str)
                                    .is_some_and(|n| n.to_ascii_lowercase().contains(q))
                        })
                    })
        });
        Ok(json!({
            "families": families,
            "customFamilies": custom_families,
            "customModels": custom_models,
            "catalogRefs": catalog_refs,
            "catalogModels": catalog_models,
        }))
    }

    /// Stream family summaries across `config/models/model-extra.yaml` and the
    /// disk-backed `config/models/model-catalog.yaml` on demand (zero idle RAM).
    pub(crate) async fn model_family_list_all(&self, query: Option<String>) -> Result<Value> {
        let (active_catalog, custom_set) = {
            let profile = self.profile.read();
            (
                profile.catalog.clone(),
                profile
                    .custom_families
                    .iter()
                    .cloned()
                    .collect::<std::collections::HashSet<_>>(),
            )
        };
        let catalog_path = dwo_agent_service::resolve_catalog_path(Some(&self.profile_root));
        let query_bg = query.clone();
        let disk_summaries = tokio::task::spawn_blocking(move || {
            catalog_path
                .as_deref()
                .map(|path| {
                    dwo_agent_service::summarize_catalog_families_streaming(
                        path,
                        query_bg.as_deref(),
                    )
                })
                .transpose()
        })
        .await
        .context("join catalog family browse task")??
        .unwrap_or_default();

        let needle = query
            .as_deref()
            .map(str::trim)
            .filter(|q| !q.is_empty())
            .map(str::to_ascii_lowercase);

        #[derive(serde::Serialize)]
        #[serde(rename_all = "camelCase")]
        struct FamilyBrowseEntry {
            family: String,
            display_name: String,
            model_count: usize,
            max_context_window_tokens: u64,
            source: &'static str,
            modified: bool,
            #[serde(skip_serializing_if = "Vec::is_empty")]
            matched_models: Vec<String>,
        }

        let mut merged: BTreeMap<String, FamilyBrowseEntry> = BTreeMap::new();
        // 1. Disk catalog families (`config/models/model-catalog.yaml`).
        for item in disk_summaries {
            let modified = custom_set.contains(&item.family);
            merged.insert(
                item.family.clone(),
                FamilyBrowseEntry {
                    display_name: item.family.clone(),
                    family: item.family,
                    model_count: item.model_count,
                    max_context_window_tokens: item.max_context_window_tokens,
                    source: "catalog",
                    modified,
                    matched_models: item.matched_models,
                },
            );
        }

        // 2. `model-extra.yaml` families (user modifications and custom families).
        for (family, spec) in &active_catalog.families {
            let display_name = spec
                .display_name
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or(family)
                .to_string();
            let mut matched_models = Vec::new();
            let mut hit = needle.is_none();
            if let Some(q) = needle.as_deref() {
                if family.to_ascii_lowercase().contains(q)
                    || display_name.to_ascii_lowercase().contains(q)
                {
                    hit = true;
                }
                for (model_id, model_spec) in &spec.models {
                    let name_hit = model_spec
                        .model_name
                        .as_deref()
                        .is_some_and(|n| n.to_ascii_lowercase().contains(q));
                    if model_id.to_ascii_lowercase().contains(q) || name_hit {
                        hit = true;
                        if matched_models.len() < 4 {
                            let label = model_spec
                                .model_name
                                .as_deref()
                                .map(str::trim)
                                .filter(|s| !s.is_empty())
                                .unwrap_or(model_id)
                                .to_string();
                            if !matched_models.contains(&label) {
                                matched_models.push(label);
                            }
                        }
                    }
                }
            }
            let max_ctx = spec
                .models
                .values()
                .map(|m| m.context_window_tokens)
                .max()
                .unwrap_or(0);
            if let Some(existing) = merged.get_mut(family) {
                if !display_name.eq_ignore_ascii_case(family) {
                    existing.display_name = display_name;
                }
                existing.modified = true;
                existing.model_count += spec.models.len();
                existing.max_context_window_tokens =
                    existing.max_context_window_tokens.max(max_ctx);
                for m in matched_models {
                    if existing.matched_models.len() < 4 && !existing.matched_models.contains(&m) {
                        existing.matched_models.push(m);
                    }
                }
            } else if hit {
                merged.insert(
                    family.clone(),
                    FamilyBrowseEntry {
                        family: family.clone(),
                        display_name,
                        model_count: spec.models.len(),
                        max_context_window_tokens: max_ctx,
                        source: "custom",
                        modified: true,
                        matched_models,
                    },
                );
            }
        }

        let mut list: Vec<FamilyBrowseEntry> = merged.into_values().collect();
        // Order: modified / custom first, then disk catalog alphabetically.
        list.sort_by(|a, b| {
            let rank = |e: &FamilyBrowseEntry| -> u8 {
                if e.source == "custom" {
                    0
                } else if e.modified {
                    1
                } else {
                    2
                }
            };
            rank(a).cmp(&rank(b)).then_with(|| a.family.cmp(&b.family))
        });

        Ok(json!({ "families": list }))
    }

    /// Load a single family's full spec on demand (merging `model-catalog.yaml`
    /// base with any `config/models/model-extra.yaml` user overrides).
    pub(crate) async fn model_family_get(&self, family: String) -> Result<Value> {
        let extra_path = self.profile_root.join(dwo_agent_service::MODEL_EXTRA_FILE);
        let extra = dwo_agent_service::read_extra_model_families(&extra_path).unwrap_or_default();
        let extra_spec = extra.get(&family).cloned();

        let catalog_path = dwo_agent_service::resolve_catalog_path(Some(&self.profile_root));
        let fam_bg = family.clone();
        let disk_spec = tokio::task::spawn_blocking(move || {
            catalog_path
                .as_deref()
                .map(|p| dwo_agent_service::load_catalog_family_streaming(p, &fam_bg))
                .transpose()
        })
        .await
        .context("join catalog family load task")??
        .flatten();

        let is_catalog = disk_spec.is_some();
        let catalog_model_ids: std::collections::HashSet<String> = disk_spec
            .as_ref()
            .map(|spec| spec.models.keys().cloned().collect())
            .unwrap_or_default();
        let merged = match (disk_spec, extra_spec.clone()) {
            (Some(mut base), Some(override_spec)) => {
                if override_spec.display_name.is_some() {
                    base.display_name = override_spec.display_name;
                }
                for (model_id, model_spec) in override_spec.models {
                    // Legacy overlays may still contain modified base models.
                    // Catalog entries are authoritative and read-only; only
                    // genuinely new ids are merged from model-extra.
                    if !base.models.contains_key(&model_id) {
                        base.models.insert(model_id, model_spec);
                    }
                }
                base
            }
            (Some(base), None) => base,
            (None, Some(custom)) => custom,
            (None, None) => {
                return Err(dwo_protocol::TypedRpcError::not_found(format!(
                    "model family not found: {family}"
                ))
                .into());
            }
        };

        let custom_models: Vec<String> = extra_spec
            .as_ref()
            .map(|s| {
                s.models
                    .keys()
                    .filter(|id| !catalog_model_ids.contains(*id))
                    .cloned()
                    .collect()
            })
            .unwrap_or_default();
        let modified = extra_spec.as_ref().is_some_and(|spec| {
            spec.display_name.is_some()
                || spec.models.keys().any(|id| !catalog_model_ids.contains(id))
        });
        let source = if is_catalog { "catalog" } else { "custom" };

        Ok(json!({
            "family": family,
            "spec": merged,
            "source": source,
            "modified": modified,
            "resettable": is_catalog,
            "customModels": custom_models,
        }))
    }

    pub(crate) fn model_catalog_status_value(&self) -> Value {
        dwo_agent_service::model_catalog_status(&self.profile_root)
    }

    pub(crate) async fn model_catalog_sync(
        self: &Arc<Self>,
        url: Option<String>,
        force: bool,
    ) -> Result<Value> {
        let target_path = self
            .profile_root
            .join(dwo_agent_service::MODEL_CATALOG_FILE);
        let existing_meta = dwo_agent_service::resolve_catalog_path(Some(&self.profile_root))
            .as_deref()
            .and_then(|p| dwo_agent_service::read_catalog_metadata(p).ok().flatten());
        let effective_url =
            url.unwrap_or_else(|| dwo_agent_service::DEFAULT_MODELS_DEV_URL.to_string());
        let existing_etag = if !force {
            existing_meta.as_ref().and_then(|meta| {
                (meta.source_url == effective_url)
                    .then(|| meta.etag.clone())
                    .flatten()
            })
        } else {
            None
        };
        let updated_at = chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
        let outcome = dwo_agent_service::fetch_models_dev_catalog(
            &effective_url,
            existing_etag.as_deref(),
            &updated_at,
        )
        .await?;
        let built = match outcome {
            dwo_agent_service::CatalogFetchOutcome::NotModified => {
                return Ok(json!({
                    "updated": false,
                    "notModified": true,
                    "preservedProfiles": Vec::<String>::new(),
                    "catalog": self.model_catalog_status_value(),
                }));
            }
            dwo_agent_service::CatalogFetchOutcome::Downloaded(built) => built,
        };

        let _guard = self.profile.lock_reload().await;
        let current = self.profile.snapshot();
        // If any enabled provider references a catalog profile that was dropped/renamed upstream,
        // snapshot its previous definition into `config/models/model-extra.yaml` before replacing
        // `config/models/model-catalog.yaml` so existing providers keep loading cleanly.
        let mut preserved = Vec::new();
        let missing_in_base = current.config.missing_catalog_profiles(&current.catalog);
        let dropped: std::collections::HashSet<String> = missing_in_base
            .into_iter()
            .filter(|profile| !built.models.contains_key(profile))
            .collect();
        if !dropped.is_empty()
            && let Some(prev_path) =
                dwo_agent_service::resolve_catalog_path(Some(&self.profile_root))
        {
            let prev_specs = dwo_agent_service::lookup_profiles_streaming(&prev_path, &dropped)
                .unwrap_or_default();
            if !prev_specs.is_empty() {
                let extra_path = self.profile_root.join(dwo_agent_service::MODEL_EXTRA_FILE);
                let mut extra = dwo_agent_service::read_extra_model_families(&extra_path)?;
                for (profile, spec) in prev_specs {
                    if let Some((family, model_id)) = profile.split_once('/') {
                        let fam = extra.entry(family.to_string()).or_insert_with(|| {
                            dwo_agent_service::ModelFamilySpec {
                                display_name: None,
                                models: BTreeMap::new(),
                            }
                        });
                        fam.models.entry(model_id.to_string()).or_insert(spec);
                        preserved.push(profile);
                    }
                }
                if !preserved.is_empty() {
                    let bytes = dwo_agent_service::serialize_extra_model_families(&extra)?;
                    self.profile
                        .write_resource(&extra_path, bytes, |_| Ok(()))
                        .await?;
                }
            }
        }

        let write_path = target_path.clone();
        tokio::task::spawn_blocking(move || {
            dwo_platform::atomic_file::write_sync_with(&write_path, |writer| {
                dwo_agent_service::write_catalog_yaml(writer, &built)?;
                Ok(())
            })
        })
        .await
        .context("catalog write task failed")??;

        let _ = self.reload_profile_locked().await?;
        preserved.sort();
        Ok(json!({
            "updated": true,
            "notModified": false,
            "preservedProfiles": preserved,
            "catalog": self.model_catalog_status_value(),
        }))
    }

    async fn model_family_write(
        self: &Arc<Self>,
        family: String,
        mut spec: dwo_agent_service::ModelFamilySpec,
        replace_models: bool,
        must_exist: bool,
    ) -> Result<Value> {
        let _guard = self.profile.lock_reload().await;
        super::validate_resource_name(&family)?;
        let extra_path = self.profile_root.join(dwo_agent_service::MODEL_EXTRA_FILE);
        let mut extra = dwo_agent_service::read_extra_model_families(&extra_path)?;
        let mut catalog = dwo_agent_service::ModelCatalog::default();
        for (fam, fam_spec) in &extra {
            catalog.merge_family(fam.clone(), fam_spec.clone())?;
        }
        let disk_base = dwo_agent_service::resolve_catalog_path(Some(&self.profile_root))
            .as_deref()
            .and_then(|p| {
                dwo_agent_service::load_catalog_family_streaming(p, &family)
                    .ok()
                    .flatten()
            });
        let exists = extra.contains_key(&family) || disk_base.is_some();
        if must_exist && !exists {
            return Err(dwo_protocol::TypedRpcError::not_found(format!(
                "model family not found: {family}"
            ))
            .into());
        }
        if !must_exist && exists {
            return Err(dwo_protocol::TypedRpcError::conflict(format!(
                "model family already exists: {family}"
            ))
            .into());
        }
        if let Some(base) = &disk_base {
            for (model_id, base_model) in &base.models {
                match spec.models.get(model_id) {
                    Some(incoming) if incoming == base_model => {}
                    Some(_) => {
                        return Err(dwo_protocol::TypedRpcError::conflict(format!(
                            "catalog model is read-only: {family}/{model_id}"
                        ))
                        .into());
                    }
                    None if replace_models => {
                        return Err(dwo_protocol::TypedRpcError::conflict(format!(
                            "catalog model is read-only and cannot be deleted: {family}/{model_id}"
                        ))
                        .into());
                    }
                    None => {}
                }
            }
            let mut effective = base.clone();
            if let Some(overlay) = catalog.families.get(&family) {
                if overlay.display_name.is_some() {
                    effective.display_name = overlay.display_name.clone();
                }
                for (model_id, model) in &overlay.models {
                    if !effective.models.contains_key(model_id) {
                        effective.models.insert(model_id.clone(), model.clone());
                    }
                }
            }
            catalog.families.insert(family.clone(), effective);
        }
        if replace_models {
            catalog.families.insert(family.clone(), spec.clone());
            catalog.validate()?;
        } else {
            catalog.merge_family(family.clone(), spec.clone())?;
            spec = catalog.families[&family].clone();
        }
        let current_config = self.profile.read().config.clone();
        current_config.resolve_models_at(&catalog, Some(&self.profile_root))?;

        // Official base models never belong in model-extra. Store only user
        // additions so future catalog updates remain authoritative.
        let mut extra_spec = spec;
        if let Some(base) = &disk_base {
            extra_spec
                .models
                .retain(|model_id, _| !base.models.contains_key(model_id));
        }
        let matches_base = disk_base.is_some()
            && extra_spec.models.is_empty()
            && extra_spec.display_name.is_none();
        if matches_base {
            extra.remove(&family);
        } else {
            extra.insert(family.clone(), extra_spec);
        }
        if extra.is_empty() {
            self.profile.remove_resource_file(&extra_path).await?;
        } else {
            let bytes = dwo_agent_service::serialize_extra_model_families(&extra)?;
            self.profile
                .write_resource(&extra_path, bytes, |_| Ok(()))
                .await?;
        }
        self.reload_profile_locked().await?;
        if must_exist {
            Ok(json!({"family": family, "updated": true}))
        } else {
            Ok(json!({"family": family, "added": true}))
        }
    }

    pub(crate) async fn model_family_del(self: &Arc<Self>, family: String) -> Result<Value> {
        let _guard = self.profile.lock_reload().await;
        super::validate_resource_name(&family)?;
        let disk_has_family = dwo_agent_service::resolve_catalog_path(Some(&self.profile_root))
            .as_deref()
            .and_then(|p| {
                dwo_agent_service::load_catalog_family_streaming(p, &family)
                    .ok()
                    .flatten()
            })
            .is_some();
        let reset = disk_has_family;
        let current = self.profile.snapshot();
        let mut candidate = current.catalog.as_ref().clone();
        if !disk_has_family && candidate.families.remove(&family).is_none() {
            return Err(dwo_protocol::TypedRpcError::not_found(format!(
                "model family not found: {family}"
            ))
            .into());
        } else if disk_has_family {
            candidate.families.remove(&family);
        }
        // Validate references before modifying `config/models/model-extra.yaml`, including custom models
        // that would disappear when a catalog family is reset.
        current
            .config
            .resolve_models_at(&candidate, Some(&self.profile_root))
            .with_context(|| {
                format!(
                    "无法{}模型家族 {family}：请先修改引用它的模型配置",
                    if reset { "重置" } else { "删除" }
                )
            })?;
        let extra_path = self.profile_root.join(dwo_agent_service::MODEL_EXTRA_FILE);
        let mut extra = dwo_agent_service::read_extra_model_families(&extra_path)?;
        let removed = extra.remove(&family).is_some();
        if removed {
            if extra.is_empty() {
                self.profile.remove_resource_file(&extra_path).await?;
            } else {
                let bytes = dwo_agent_service::serialize_extra_model_families(&extra)?;
                self.profile
                    .write_resource(&extra_path, bytes, |_| Ok(()))
                    .await?;
            }
            self.reload_profile_locked().await?;
        }
        Ok(json!({"family": family, "deleted": removed, "reset": reset}))
    }
}

fn load_expanded_provider_presets(
    profile_root: &std::path::Path,
    extra_catalog: &dwo_agent_service::ModelCatalog,
) -> indexmap::IndexMap<String, dwo_agent_service::AgentProviderConfig> {
    let mut presets =
        dwo_agent_service::read_provider_catalog_at(Some(profile_root)).unwrap_or_default();
    if presets.is_empty() {
        return presets;
    }
    let mut wanted = std::collections::HashSet::new();
    for provider in presets.values() {
        for (display, entry) in &provider.models {
            if let Some(profile) = entry.profile.as_deref() {
                let effective_id = entry.model_id.as_deref().unwrap_or(display.as_str());
                if display == effective_id {
                    wanted.insert(profile.to_string());
                }
            }
        }
    }
    if wanted.is_empty() {
        return presets;
    }
    let mut resolved_names: std::collections::HashMap<String, String> =
        std::collections::HashMap::new();
    if let Some(catalog_path) = dwo_agent_service::resolve_catalog_path(Some(profile_root))
        && let Ok(disk_specs) = dwo_agent_service::lookup_profiles_streaming(&catalog_path, &wanted)
    {
        for (profile, spec) in disk_specs {
            if let Some(name) = spec.model_name.filter(|s| !s.trim().is_empty()) {
                resolved_names.insert(profile, name);
            }
        }
    }
    for (family, fam_spec) in &extra_catalog.families {
        for (model_id, spec) in &fam_spec.models {
            let key = format!("{family}/{model_id}");
            if wanted.contains(&key)
                && let Some(name) = spec.model_name.as_deref().filter(|s| !s.trim().is_empty())
            {
                resolved_names.insert(key, name.to_string());
            }
        }
    }
    if resolved_names.is_empty() {
        return presets;
    }
    for provider in presets.values_mut() {
        let models = std::mem::take(&mut provider.models);
        let mut renamed = indexmap::IndexMap::with_capacity(models.len());
        for (display, entry) in models {
            let new_key = entry
                .profile
                .as_deref()
                .filter(|_| {
                    entry.model_id.as_deref().unwrap_or(display.as_str()) == display.as_str()
                })
                .and_then(|profile| resolved_names.get(profile).cloned())
                .filter(|name| !renamed.contains_key(name))
                .unwrap_or(display);
            renamed.insert(new_key, entry);
        }
        provider.models = renamed;
    }
    presets
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct AutofillProviderParams {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    base_url: Option<String>,
    #[serde(default)]
    api_key: Option<String>,
    #[serde(default)]
    api_key_env: Option<String>,
    #[serde(default)]
    headers: Option<BTreeMap<String, String>>,
}

fn provider_secret_path(root: &std::path::Path, provider: &str) -> std::path::PathBuf {
    root.join("secrets/providers")
        .join(format!("{provider}.secret"))
}

async fn replace_provider_secret(path: &std::path::Path, contents: Option<Vec<u8>>) -> Result<()> {
    match contents {
        Some(contents) => dwo_platform::atomic_file::write_private(path, contents).await,
        None => remove_provider_secret(path).await,
    }
}

async fn remove_provider_secret(path: &std::path::Path) -> Result<()> {
    let _permit = dwo_platform::file_guard::permit_file(path);
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => {
            Err(error).with_context(|| format!("remove provider secret {}", path.display()))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::tests::write_test_profile;

    #[tokio::test]
    async fn provider_and_model_removal_reconcile_defaults_and_allow_empty_profile() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        host.handle_method(
            "provider.add",
            json!({
                "id": "gateway",
                "baseUrl": "https://example.com/v1",
                "models": {
                    "Flash": {"modelId": "flash", "profile": "deepseek/deepseek-flash"},
                    "Pro": {"modelId": "pro", "profile": "deepseek/deepseek-v4-pro"}
                }
            }),
        )
        .await
        .unwrap();
        // Adding a second provider does not hijack the existing default model.
        assert_eq!(
            host.config_get()["models"]["default"]["model"],
            "deepseek/deepseek-v4-pro"
        );
        host.handle_method(
            "config.set",
            json!({"models": {"subagent": {"model": "deepseek/deepseek-v4-pro"}}}),
        )
        .await
        .unwrap();
        // Deleting the default provider shifts default to the remaining provider and clears subagent.
        let del = host.provider_del("deepseek".into()).await.unwrap();
        assert_eq!(del["deleted"], true);
        assert_eq!(del["reset"], true);
        assert!(
            host.provider_list_all(None).unwrap()["providers"]
                .get("deepseek")
                .is_none()
        );
        let cfg = host.config_get();
        assert_eq!(cfg["models"]["default"]["model"], "gateway/flash");
        assert!(cfg["models"]["default"]["reasoning"].is_null());
        assert!(cfg["models"]["subagent"].is_null());

        // Removing the current default model via `provider.set` shifts default to the remaining model.
        host.handle_method(
            "provider.set",
            json!({
                "id": "gateway",
                "models": {
                    "Pro": {"modelId": "pro", "profile": "deepseek/deepseek-v4-pro"}
                }
            }),
        )
        .await
        .unwrap();
        assert_eq!(
            host.config_get()["models"]["default"]["model"],
            "gateway/pro"
        );

        // Removing the last provider clears default to null and persists cleanly.
        let del_gw = host.provider_del("gateway".into()).await.unwrap();
        assert_eq!(del_gw["deleted"], true);
        assert_eq!(del_gw["reset"], false);
        assert!(
            host.provider_list_all(None).unwrap()["providers"]
                .as_object()
                .unwrap()
                .is_empty()
        );
        assert!(host.config_get()["models"]["default"].is_null());
        assert!(
            host.create_session(crate::HostSessionOptions::default())
                .await
                .is_err()
        );
        host.shutdown().await;

        let restarted = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        assert!(
            restarted.provider_list_all(None).unwrap()["providers"]
                .as_object()
                .unwrap()
                .is_empty()
        );
        assert!(restarted.config_get()["models"]["default"].is_null());
        // Adding a custom family and then the first provider without `default` auto-selects its first model.
        restarted
            .handle_method(
                "model.family.add",
                json!({
                    "family": "local-llm",
                    "spec": {
                        "models": {
                            "qwen-local": {
                                "modelName": "Qwen Local",
                                "contextWindowTokens": 128000,
                                "maxOutputTokens": 8192
                            }
                        }
                    }
                }),
            )
            .await
            .unwrap();
        restarted
            .handle_method(
                "provider.add",
                json!({
                    "id": "local-llm",
                    "displayName": "Local LLM",
                    "baseUrl": "http://127.0.0.1:11434/v1",
                    "models": {
                        "Qwen Local": {
                            "modelId": "qwen-local",
                            "profile": "local-llm/qwen-local"
                        }
                    }
                }),
            )
            .await
            .unwrap();
        assert_eq!(
            restarted.config_get()["models"]["default"]["model"],
            "local-llm/qwen-local"
        );
        restarted.shutdown().await;
    }

    #[tokio::test]
    async fn family_reset_and_delete_validate_references_before_removing_files() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let loaded = host
            .handle_method("model.family.get", json!({"family": "alibaba"}))
            .await
            .unwrap();
        assert_eq!(loaded["source"], "catalog");
        assert_eq!(loaded["resettable"], true);
        let mut spec = loaded["spec"].clone();
        let original_model = spec["models"]["qwen3.8-max"].clone();
        spec["models"]["custom-model"] = original_model.clone();
        host.handle_method(
            "model.family.set",
            json!({"family": "alibaba", "spec": spec}),
        )
        .await
        .unwrap();
        host.handle_method(
            "provider.add",
            json!({
                "id": "gateway",
                "baseUrl": "https://gateway.example.com/v1",
                "models": {
                    "Custom": {"modelId": "custom", "profile": "alibaba/custom-model"}
                }
            }),
        )
        .await
        .unwrap();
        let family_path = root.path().join("config/models/model-extra.yaml");
        let source = std::fs::read_to_string(&family_path).unwrap();
        assert!(host.model_family_del("alibaba".into()).await.is_err());
        assert_eq!(std::fs::read_to_string(&family_path).unwrap(), source);
        host.provider_del("gateway".into()).await.unwrap();
        assert_eq!(
            host.model_family_del("alibaba".into()).await.unwrap()["reset"],
            true
        );
        assert!(!family_path.exists());
        assert!(
            host.model_family_list_active(None).unwrap()["families"]
                .get("alibaba")
                .is_none()
        );
        let custom_spec = json!({"models": {"custom": original_model}});
        host.handle_method(
            "model.family.add",
            json!({"family": "custom", "spec": custom_spec}),
        )
        .await
        .unwrap();
        host.handle_method(
            "provider.add",
            json!({
                "id": "gateway",
                "baseUrl": "https://gateway.example.com/v1",
                "models": {
                    "Custom": {"modelId": "custom", "profile": "custom/custom"}
                }
            }),
        )
        .await
        .unwrap();
        let family_path = root.path().join("config/models/model-extra.yaml");
        assert!(host.model_family_del("custom".into()).await.is_err());
        assert!(family_path.exists());
        host.provider_del("gateway".into()).await.unwrap();
        host.model_family_del("custom".into()).await.unwrap();
        assert!(
            host.model_family_list_active(None).unwrap()["families"]
                .get("custom")
                .is_none()
        );
        host.shutdown().await;
        let restarted = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        assert!(
            restarted.model_family_list_active(None).unwrap()["families"]
                .get("custom")
                .is_none()
        );
        let reloaded = restarted
            .handle_method("model.family.get", json!({"family": "alibaba"}))
            .await
            .unwrap();
        assert_eq!(reloaded["modified"], false);
        assert_eq!(reloaded["spec"], loaded["spec"]);
        restarted.shutdown().await;
    }

    #[tokio::test]
    async fn provider_and_model_hosted_tools_persist_and_override() {
        let root = tempfile::tempdir().unwrap();
        let config_path = write_test_profile(root.path());
        let host = Host::build(&config_path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        host.handle_method(
            "provider.add",
            json!({
                "id": "private",
                "baseUrl": "https://private.example.com/v1",
                "hostedTools": ["web_search"],
                "models": {
                    "Inherited": {
                        "modelId": "inherited",
                        "profile": "alibaba/qwen3.8-max"
                    },
                    "Custom": {
                        "modelId": "custom",
                        "profile": "alibaba/qwen3.8-max",
                        "hostedTools": ["private_search"]
                    },
                    "Disabled": {
                        "modelId": "disabled",
                        "profile": "alibaba/qwen3.8-max",
                        "hostedTools": []
                    }
                }
            }),
        )
        .await
        .unwrap();
        let available = host
            .handle_method("model.list.available", json!({}))
            .await
            .unwrap();
        let models = available["models"].as_array().unwrap();
        let inherited = models
            .iter()
            .find(|m| m["id"] == "private/inherited")
            .unwrap();
        let custom = models.iter().find(|m| m["id"] == "private/custom").unwrap();
        let disabled = models
            .iter()
            .find(|m| m["id"] == "private/disabled")
            .unwrap();
        assert_eq!(
            inherited["capabilities"]["hostedTools"],
            json!(["web_search"])
        );
        assert_eq!(
            custom["capabilities"]["hostedTools"],
            json!(["private_search"])
        );
        assert_eq!(disabled["capabilities"]["hostedTools"], json!([]));
        host.shutdown().await;
        let restarted = Host::build(&config_path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let providers = restarted
            .handle_method("provider.list.active", json!({}))
            .await
            .unwrap()["providers"]
            .clone();
        assert_eq!(providers["private"]["hostedTools"], json!(["web_search"]));
        assert_eq!(
            providers["private"]["models"]["Custom"]["hostedTools"],
            json!(["private_search"])
        );
        restarted.shutdown().await;
    }

    #[tokio::test]
    async fn provider_can_be_saved_disabled_and_toggled_without_losing_key() {
        let root = tempfile::tempdir().unwrap();
        let config_path = write_test_profile(root.path());
        let host = Host::build(&config_path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        host.handle_method(
            "provider.add",
            json!({
                "id": "staging",
                "baseUrl": "https://staging.example.com/v1",
                "apiKey": "staging-secret",
                "enabled": false,
                "models": {
                    "Staging GPT": {
                        "modelId": "staging-gpt",
                        "profile": "openai/gpt-5.6-terra"
                    }
                }
            }),
        )
        .await
        .unwrap();
        let active = host
            .handle_method("provider.list.active", json!({}))
            .await
            .unwrap()["providers"]
            .clone();
        assert!(active.get("staging").is_none());
        let all = host
            .handle_method("provider.list.all", json!({}))
            .await
            .unwrap()["providers"]
            .clone();
        assert_eq!(all["staging"]["enabled"], false);
        assert_eq!(all["staging"]["apiKeyConfigured"], true);
        let available = host
            .handle_method("model.list.available", json!({}))
            .await
            .unwrap()["models"]
            .as_array()
            .unwrap()
            .clone();
        assert!(!available.iter().any(|m| m["id"] == "staging/staging-gpt"));

        // Enable later — key is preserved and model becomes available.
        host.handle_method("provider.set", json!({"id": "staging", "enabled": true}))
            .await
            .unwrap();
        let available_after = host
            .handle_method("model.list.available", json!({}))
            .await
            .unwrap()["models"]
            .as_array()
            .unwrap()
            .clone();
        assert!(
            available_after
                .iter()
                .any(|m| m["id"] == "staging/staging-gpt")
        );
        host.shutdown().await;
    }

    #[tokio::test]
    async fn catalog_base_models_are_read_only_and_extra_models_are_incremental() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let loaded = host
            .handle_method("model.family.get", json!({"family": "alibaba"}))
            .await
            .unwrap();
        let original = loaded["spec"].clone();
        let original_model = original["models"]["qwen3.8-max"].clone();

        let mut modified = original.clone();
        modified["models"]["qwen3.8-max"]["maxOutputTokens"] = json!(12345);
        let error = host
            .handle_method(
                "model.family.set",
                json!({"family": "alibaba", "spec": modified.clone(), "replaceModels": true}),
            )
            .await
            .expect_err("catalog parameters cannot be overridden");
        assert!(error.to_string().contains("read-only"));
        let error = host
            .handle_method(
                "model.family.set",
                json!({"family": "alibaba", "spec": modified}),
            )
            .await
            .expect_err("merge writes cannot override catalog parameters either");
        assert!(error.to_string().contains("read-only"));

        let mut deleted = original.clone();
        deleted["models"]
            .as_object_mut()
            .unwrap()
            .remove("qwen3.8-max");
        let error = host
            .handle_method(
                "model.family.set",
                json!({"family": "alibaba", "spec": deleted, "replaceModels": true}),
            )
            .await
            .expect_err("catalog models cannot be deleted");
        assert!(error.to_string().contains("cannot be deleted"));

        let mut added = original.clone();
        added["models"]["custom-model"] = original_model.clone();
        host.handle_method(
            "model.family.set",
            json!({"family": "alibaba", "spec": added.clone(), "replaceModels": true}),
        )
        .await
        .unwrap();
        let extra = dwo_agent_service::read_extra_model_families(
            root.path().join("config/models/model-extra.yaml"),
        )
        .unwrap();
        assert_eq!(extra["alibaba"].models.len(), 1);
        assert!(extra["alibaba"].models.contains_key("custom-model"));
        assert!(!extra["alibaba"].models.contains_key("qwen3.8-max"));
        let with_custom = host
            .handle_method("model.family.get", json!({"family": "alibaba"}))
            .await
            .unwrap();
        assert_eq!(with_custom["customModels"], json!(["custom-model"]));
        assert_eq!(with_custom["modified"], true);
        assert_eq!(with_custom["spec"]["models"]["qwen3.8-max"], original_model);

        added["models"]["custom-model"]["maxOutputTokens"] = json!(8192);
        host.handle_method(
            "model.family.set",
            json!({"family": "alibaba", "spec": added, "replaceModels": true}),
        )
        .await
        .unwrap();
        host.handle_method(
            "model.family.set",
            json!({"family": "alibaba", "spec": original, "replaceModels": true}),
        )
        .await
        .expect("user additions can be removed while base models stay intact");
        let after_remove = host
            .handle_method("model.family.get", json!({"family": "alibaba"}))
            .await
            .unwrap();
        assert_eq!(after_remove["modified"], false);
        assert_eq!(after_remove["customModels"], json!([]));
        host.shutdown().await;
    }

    #[tokio::test]
    async fn provider_list_reports_a_configured_key_without_exposing_it() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        host.handle_method(
            "provider.add",
            json!({
                "id": "private",
                "baseUrl": "https://private.example.com/v1",
                "apiKey": "secret",
                "models": {
                    "Private GPT": {
                        "modelId": "private-gpt",
                        "profile": "openai/gpt-5.6-terra"
                    }
                }
            }),
        )
        .await
        .unwrap();

        let providers = host
            .handle_method("provider.list.active", json!({}))
            .await
            .unwrap()["providers"]
            .clone();
        assert_eq!(providers["private"]["apiKeyConfigured"], true);
        assert!(providers["private"].get("apiKey").is_none());
        assert!(
            root.path()
                .join("secrets/providers/private.secret")
                .is_file()
        );
        let profile = std::fs::read_to_string(root.path().join("profile.yaml")).unwrap();
        assert!(!profile.contains("secret"));
        let provider =
            std::fs::read_to_string(root.path().join("config/providers/provider-extra.yaml"))
                .unwrap();
        assert!(provider.contains("apiKeyRef: private"));
        host.shutdown().await;
    }

    #[tokio::test]
    async fn provider_auth_modes_clear_keys_and_keep_redacted_updates() {
        let root = tempfile::tempdir().unwrap();
        let profile_path = write_test_profile(root.path());
        let host = Host::build(&profile_path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        host.handle_method(
            "provider.add",
            json!({
                "id": "private",
                "displayName": "My Gateway",
                "baseUrl": "https://private.example.com/v1",
                "apiKey": "sample-secret",
                "models": {"Private GPT": {"modelId": "private-gpt", "profile": "openai/gpt-5.6-terra"}}
            }),
        )
        .await
        .unwrap();
        let got = host
            .handle_method("provider.get", json!({"id": "private"}))
            .await
            .unwrap()["provider"]
            .clone();
        assert_eq!(got["apiKeyConfigured"], true);
        assert_eq!(got["displayName"], "My Gateway");

        // Partial set without apiKey preserves stored secret!
        host.handle_method(
            "provider.set",
            json!({"id": "private", "displayName": "Renamed Gateway"}),
        )
        .await
        .unwrap();
        assert_eq!(
            host.handle_method("provider.get", json!({"id": "private"}))
                .await
                .unwrap()["provider"]["apiKeyConfigured"],
            true
        );
        // Explicit null clears; omission above preserves.
        host.handle_method("provider.set", json!({"id": "private", "apiKey": null}))
            .await
            .unwrap();
        assert_eq!(
            host.handle_method("provider.get", json!({"id": "private"}))
                .await
                .unwrap()["provider"]["apiKeyConfigured"],
            false
        );
        host.handle_method(
            "provider.set",
            json!({"id": "private", "apiKey": "replacement"}),
        )
        .await
        .unwrap();
        // Switching to env clears a previously stored key even without apiKey.
        let env_name = if cfg!(windows) { "TEMP" } else { "PATH" };
        host.handle_method(
            "provider.set",
            json!({"id": "private", "apiKeyEnv": env_name}),
        )
        .await
        .unwrap();
        let listed = host
            .handle_method("provider.get", json!({"id": "private"}))
            .await
            .unwrap()["provider"]
            .clone();
        assert_eq!(listed["apiKeyConfigured"], false);
        assert_eq!(listed["apiKeyEnv"], env_name);
        assert!(
            host.handle_method(
                "provider.set",
                json!({"id": "private", "apiKey": "invalid-dual-source", "apiKeyEnv": env_name})
            )
            .await
            .is_err()
        );
        host.handle_method(
            "provider.set",
            json!({"id": "private", "apiKeyEnv": null, "apiKey": "final-secret"}),
        )
        .await
        .unwrap();
        host.shutdown().await;
        let restarted = Host::build(&profile_path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let listed = restarted
            .handle_method("provider.get", json!({"id": "private"}))
            .await
            .unwrap()["provider"]
            .clone();
        assert_eq!(listed["displayName"], "Renamed Gateway");
        assert_eq!(listed["apiKeyConfigured"], true);
        assert!(listed.get("apiKeyEnv").is_none());
        assert!(listed.get("apiKey").is_none());
        assert_eq!(
            restarted.profile.read().model_config.providers["private"]
                .api_key
                .as_deref(),
            Some("final-secret")
        );
        restarted.shutdown().await;
    }

    #[tokio::test]
    async fn provider_overrides_persist_and_null_restores_family_defaults() {
        let root = tempfile::tempdir().unwrap();
        let profile_path = write_test_profile(root.path());
        let host = Host::build(&profile_path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let mut models = json!({
            "My Qwen": {
                "modelId": "aliased",
                "profile": "alibaba/qwen3.8-max",
                "contextWindowTokens": 512000,
                "maxOutputTokens": 32768,
                "compactionTriggerRatio": 0.7,
                "hostedTools": [],
                "reasoning": {
                    "efforts": ["auto", "high"],
                    "default": "high"
                }
            }
        });
        host.handle_method(
            "provider.add",
            json!({
                "id": "gateway",
                "baseUrl": "https://private.example.com/v1",
                "apiKey": "test-key",
                "models": models
            }),
        )
        .await
        .unwrap();
        host.shutdown().await;
        let host = Host::build(&profile_path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        {
            let profile = host.profile.read();
            let model = &profile.model_config.models["gateway/aliased"];
            assert_eq!(model.family, "alibaba");
            assert_eq!(model.model_name, "My Qwen");
            assert_eq!(model.context_window_tokens, 512000);
            assert_eq!(model.max_output_tokens, 32768);
            assert_eq!(model.compaction_trigger_ratio, 0.7);
            assert!(model.hosted_tools.is_empty());
            assert_eq!(model.reasoning.efforts.len(), 2);
        }
        for key in [
            "contextWindowTokens",
            "maxOutputTokens",
            "compactionTriggerRatio",
            "hostedTools",
            "reasoning",
        ] {
            models["My Qwen"][key] = Value::Null;
        }
        host.handle_method("provider.set", json!({"id": "gateway", "models": models}))
            .await
            .unwrap();
        {
            let loaded_family = host
                .handle_method("model.family.get", json!({"family": "alibaba"}))
                .await
                .unwrap();
            let base: dwo_agent_service::ModelSpec =
                serde_json::from_value(loaded_family["spec"]["models"]["qwen3.8-max"].clone())
                    .unwrap();
            let profile = host.profile.read();
            let model = &profile.model_config.models["gateway/aliased"];
            assert_eq!(model.context_window_tokens, base.context_window_tokens);
            assert_eq!(model.max_output_tokens, base.max_output_tokens);
            assert!(model.hosted_tools.is_empty());
            assert_eq!(model.reasoning.efforts, base.reasoning.efforts);
            assert_eq!(
                model.compaction_trigger_ratio,
                profile.config.context.compaction_trigger_ratio
            );
        }
        host.shutdown().await;
    }

    #[tokio::test]
    async fn subagent_defaults_round_trip_through_config_api() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();

        let before = host.handle_method("config.get", json!({})).await.unwrap();
        assert!(before["models"]["subagent"].is_null());

        let updated = host
            .handle_method(
                "config.set",
                json!({"models": {"subagent": {"model": "deepseek/deepseek-flash", "reasoning": "low"}}}),
            )
            .await
            .unwrap();
        assert_eq!(
            updated["models"]["subagent"]["model"],
            "deepseek/deepseek-flash"
        );
        assert_eq!(updated["models"]["subagent"]["reasoning"], "low");

        // Clearing goes back to inheriting the parent session.
        let cleared = host
            .handle_method("config.set", json!({"models": {"subagent": null}}))
            .await
            .unwrap();
        assert!(cleared["models"]["subagent"].is_null());

        // Unknown models are rejected without sticking.
        let error = host
            .handle_method(
                "config.set",
                json!({"models": {"subagent": {"model": "deepseek/deepseek-v9"}}}),
            )
            .await
            .unwrap_err();
        assert!(error.to_string().contains("subagent"));
        host.shutdown().await;
    }

    #[tokio::test]
    async fn provider_autofill_supports_draft_and_saved_secrets() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            for _ in 0..2 {
                let (mut stream, _) = listener.accept().await.unwrap();
                let mut buf = [0_u8; 4096];
                let n = stream.read(&mut buf).await.unwrap();
                let req = String::from_utf8_lossy(&buf[..n]);
                let authorized = req.contains("authorization: Bearer secret-draft-key")
                    || req.contains("Authorization: Bearer secret-draft-key")
                    || req.contains("authorization: Bearer stored-secret-key")
                    || req.contains("Authorization: Bearer stored-secret-key");
                let (status, body) = if authorized {
                    (
                        "200 OK",
                        json!({
                            "data": [
                                {"id": "text-embedding-3-small"},
                                {"id": "anthropic/claude-opus-4-8-20260514", "context_length": 200000},
                                {"id": "ds-v4-pro"},
                                {"id": "ep-private-01"}
                            ]
                        })
                        .to_string(),
                    )
                } else {
                    (
                        "401 Unauthorized",
                        r#"{"error":"unauthorized"}"#.to_string(),
                    )
                };
                let response = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                stream.write_all(response.as_bytes()).await.unwrap();
            }
        });

        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();

        let base_url = format!("http://{addr}/v1");
        let draft = host
            .handle_method(
                "provider.add.autofill",
                json!({
                    "id": "my-gateway",
                    "baseUrl": base_url,
                    "apiKey": "secret-draft-key"
                }),
            )
            .await
            .unwrap();
        assert_eq!(draft["filteredOutCount"], 1);
        let models = draft["models"].as_array().unwrap();
        assert_eq!(models.len(), 3);
        assert_eq!(models[0]["matchedProfile"], "anthropic/claude-opus-4-8");
        assert_eq!(models[0]["suggestedEntry"]["contextWindowTokens"], 200_000);
        assert_eq!(models[1]["matchedProfile"], "deepseek/deepseek-v4-pro");
        assert_eq!(models[2]["matchKind"], "unmatched");
        assert_eq!(models[2]["suggestedEntry"]["contextWindowTokens"], 128_000);
        assert_eq!(models[2]["suggestedEntry"]["maxOutputTokens"], 32_000);

        host.handle_method(
            "provider.add",
            json!({
                "id": "my-gateway",
                "baseUrl": format!("http://{addr}/v1"),
                "apiKey": "stored-secret-key",
                "models": {
                    "DeepSeek V4 Pro": {
                        "modelId": "ds-v4-pro",
                        "profile": "deepseek/deepseek-v4-pro",
                        "capabilities": {"image": true}
                    }
                }
            }),
        )
        .await
        .unwrap();

        let saved = host
            .handle_method("provider.add.autofill", json!({"id": "my-gateway"}))
            .await
            .unwrap();
        let saved_models = saved["models"].as_array().unwrap();
        assert_eq!(saved_models[0]["alreadyConfigured"], false);
        assert_eq!(saved_models[1]["alreadyConfigured"], true);

        server.await.unwrap();
        host.shutdown().await;
    }

    #[tokio::test]
    async fn model_catalog_sync_supports_etag_304_and_preserves_dropped_profiles() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let v1 = json!({
                "minimax": {
                    "models": {
                        "m2": {
                            "id": "m2",
                            "name": "MiniMax M2",
                            "canonical_model_id": "minimax/m2",
                            "tool_call": true,
                            "reasoning": true,
                            "reasoning_options": [{"type": "effort", "values": ["low", "high"]}],
                            "limit": {"context": 256000, "output": 32000},
                            "modalities": {"input": ["text", "image"], "output": ["text"]},
                            "release_date": "2026-10-01"
                        }
                    }
                }
            })
            .to_string();
            let v2 = json!({
                "minimax": {
                    "models": {
                        "m3": {
                            "id": "m3",
                            "name": "MiniMax M3",
                            "canonical_model_id": "minimax/m3",
                            "tool_call": true,
                            "limit": {"context": 512000, "output": 65536},
                            "modalities": {"input": ["text"], "output": ["text"]},
                            "release_date": "2026-12-01"
                        }
                    }
                }
            })
            .to_string();
            for step in 0..3 {
                let (mut stream, _) = listener.accept().await.unwrap();
                let mut buf = [0_u8; 4096];
                let n = stream.read(&mut buf).await.unwrap();
                let req = String::from_utf8_lossy(&buf[..n]);
                let resp = match step {
                    0 => format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nETag: \"v1\"\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{v1}",
                        v1.len()
                    ),
                    1 => {
                        assert!(
                            req.to_ascii_lowercase().contains("if-none-match: \"v1\""),
                            "expected If-None-Match header in {req}"
                        );
                        "HTTP/1.1 304 Not Modified\r\nETag: \"v1\"\r\nConnection: close\r\n\r\n"
                            .to_string()
                    }
                    _ => format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nETag: \"v2\"\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{v2}",
                        v2.len()
                    ),
                };
                stream.write_all(resp.as_bytes()).await.unwrap();
            }
        });

        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let url = format!("http://{addr}/api.json");

        let first = host
            .handle_method("model.catalog.sync", json!({"url": url}))
            .await
            .unwrap();
        assert_eq!(first["updated"], true);
        assert_eq!(first["notModified"], false);
        assert_eq!(first["catalog"]["modelCount"], 1);
        assert!(
            root.path()
                .join("config/models/model-catalog.yaml")
                .is_file()
        );

        let second = host
            .handle_method("model.catalog.sync", json!({"url": url}))
            .await
            .unwrap();
        assert_eq!(second["updated"], false);
        assert_eq!(second["notModified"], true);

        host.handle_method(
            "provider.add",
            json!({
                "id": "gw",
                "baseUrl": "https://gw.example.com/v1",
                "models": {
                    "MiniMax M2": {
                        "modelId": "minimax/m2",
                        "profile": "minimax/m2",
                        "hostedTools": []
                    }
                }
            }),
        )
        .await
        .unwrap();
        let extra_before = dwo_agent_service::read_extra_model_families(
            root.path().join("config/models/model-extra.yaml"),
        )
        .unwrap();
        assert!(!extra_before.contains_key("minimax"));

        let third = host
            .handle_method("model.catalog.sync", json!({"url": url, "force": true}))
            .await
            .unwrap();
        assert_eq!(third["updated"], true);
        let preserved = third["preservedProfiles"].as_array().unwrap();
        assert!(preserved.iter().any(|p| p == "minimax/m2"));
        assert!(root.path().join("config/models/model-extra.yaml").is_file());

        let status = host
            .handle_method("model.catalog.get", json!({}))
            .await
            .unwrap();
        assert_eq!(status["available"], true);
        assert_eq!(status["schemaVersion"], 2);

        server.await.unwrap();
        host.shutdown().await;
    }

    #[tokio::test]
    async fn model_family_list_all_and_get_stream_disk_catalog_and_support_customize_reset() {
        let root = tempfile::tempdir().unwrap();
        let profile = write_test_profile(root.path());
        std::fs::create_dir_all(root.path().join("config/models")).unwrap();
        std::fs::write(
            root.path().join("config/models/model-catalog.yaml"),
            r#"schemaVersion: 2
sourceUrl: https://models.dev/api.json
updatedAt: "2026-12-08T00:00:00Z"
modelCount: 3
models:
  deepseek/deepseek-v4-pro:
    modelName: DeepSeek V4 Pro
    contextWindowTokens: 1000000
    maxOutputTokens: 65536
  deepseek/deepseek-flash:
    modelName: DeepSeek Flash
    contextWindowTokens: 1000000
    maxOutputTokens: 65536
  minimax/m2:
    modelName: MiniMax M2
    contextWindowTokens: 204800
    maxOutputTokens: 32768
"#,
        )
        .unwrap();

        let host = Host::build(&profile, dwo_channel_api::noop_factory())
            .await
            .unwrap();

        let list = host
            .handle_method("model.family.list.all", json!({}))
            .await
            .unwrap();
        let families = list["families"].as_array().unwrap();
        let minimax = families.iter().find(|f| f["family"] == "minimax").unwrap();
        assert_eq!(minimax["source"], "catalog");
        assert_eq!(minimax["modified"], false);
        assert_eq!(minimax["modelCount"], 1);
        assert_eq!(minimax["maxContextWindowTokens"], 204800);

        let searched = host
            .handle_method("model.family.list.all", json!({"query": "MiniMax M2"}))
            .await
            .unwrap();
        let hits = searched["families"].as_array().unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0]["family"], "minimax");
        assert_eq!(hits[0]["matchedModels"], json!(["MiniMax M2"]));

        let loaded = host
            .handle_method("model.family.get", json!({"family": "minimax"}))
            .await
            .unwrap();
        assert_eq!(loaded["source"], "catalog");
        assert_eq!(loaded["modified"], false);
        assert_eq!(loaded["resettable"], true);
        assert!(loaded["spec"]["models"].get("m2").is_some());

        host.handle_method(
            "model.family.set",
            json!({"family": "minimax", "spec": loaded["spec"], "replaceModels": true}),
        )
        .await
        .unwrap();
        let extra_before = dwo_agent_service::read_extra_model_families(
            root.path().join("config/models/model-extra.yaml"),
        )
        .unwrap();
        assert!(!extra_before.contains_key("minimax"));

        let mut edited = loaded["spec"].clone();
        edited["models"]["m2"]["maxOutputTokens"] = json!(65536);
        host.handle_method(
            "model.family.set",
            json!({"family": "minimax", "spec": edited, "replaceModels": true}),
        )
        .await
        .expect_err("official catalog models are read-only");
        assert!(!root.path().join("config/models/model-extra.yaml").is_file());

        let mut added = loaded["spec"].clone();
        added["models"]["m2-custom"] = json!({
            "modelName": "Custom M2",
            "contextWindowTokens": 128000,
            "maxOutputTokens": 8192
        });
        host.handle_method(
            "model.family.set",
            json!({"family": "minimax", "spec": added, "replaceModels": true}),
        )
        .await
        .unwrap();
        let after_edit = host
            .handle_method("model.family.get", json!({"family": "minimax"}))
            .await
            .unwrap();
        assert_eq!(after_edit["modified"], true);
        assert_eq!(after_edit["customModels"], json!(["m2-custom"]));
        let list = host
            .handle_method("model.family.list.all", json!({}))
            .await
            .unwrap();
        let minimax = list["families"]
            .as_array()
            .unwrap()
            .iter()
            .find(|f| f["family"] == "minimax")
            .unwrap();
        assert_eq!(minimax["modelCount"], 2);

        let reset = host
            .handle_method("model.family.del", json!({"family": "minimax"}))
            .await
            .unwrap();
        assert_eq!(reset["deleted"], true);
        assert_eq!(reset["reset"], true);
        let extra_before = dwo_agent_service::read_extra_model_families(
            root.path().join("config/models/model-extra.yaml"),
        )
        .unwrap();
        assert!(!extra_before.contains_key("minimax"));
        host.shutdown().await;
    }

    #[tokio::test]
    async fn model_family_list_active_includes_preset_catalog_refs_and_catalog_index() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "You are helpful.").unwrap();
        let profile = root.path().join("profile.yaml");
        std::fs::write(&profile, "policyMode: confirm\n").unwrap();
        let catalog_dir = root.path().join("config/models");
        std::fs::create_dir_all(&catalog_dir).unwrap();
        std::fs::write(
            catalog_dir.join("model-catalog.yaml"),
            r#"schemaVersion: 2
sourceUrl: "https://models.dev/api.json"
updatedAt: "2026-12-09T00:00:00Z"
modelCount: 2
models:
  "deepseek/deepseek-v4-pro":
    modelName: "DeepSeek V4 Pro"
    contextWindowTokens: 1050000
    maxOutputTokens: 384000
  "anthropic/claude-sonnet-5-5":
    modelName: "Claude Sonnet 5.5"
    contextWindowTokens: 1000000
    maxOutputTokens: 64000
"#,
        )
        .unwrap();
        let provider_dir = root.path().join("config/providers");
        std::fs::create_dir_all(&provider_dir).unwrap();
        std::fs::write(
            provider_dir.join("provider-catalog.yaml"),
            r#"schemaVersion: 1
updatedAt: "2026-12-09T00:00:00Z"
providers:
  deepseek:
    displayName: DeepSeek
    baseUrl: https://api.deepseek.com
    apiKeyEnv: DEEPSEEK_API_KEY
    models:
      - deepseek/deepseek-v4-pro
"#,
        )
        .unwrap();

        let host = Host::build(&profile, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let active = host
            .handle_method("model.family.list.active", json!({}))
            .await
            .unwrap();
        assert!(active["families"].as_object().unwrap().is_empty());
        assert_eq!(
            active["catalogRefs"]["deepseek/deepseek-v4-pro"]["contextWindowTokens"],
            1050000
        );
        let catalog_models = active["catalogModels"].as_array().unwrap();
        assert_eq!(catalog_models.len(), 2);
        assert!(
            catalog_models
                .iter()
                .any(|m| m["id"] == "anthropic/claude-sonnet-5-5"
                    && m["name"] == "Claude Sonnet 5.5"
                    && m["provider"] == "anthropic")
        );
        host.shutdown().await;
    }
}
