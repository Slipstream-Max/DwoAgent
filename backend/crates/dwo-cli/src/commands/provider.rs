use crate::*;

pub(crate) async fn run_provider(command: ProviderCommand, config_path: &Path) -> Result<()> {
    match command {
        ProviderCommand::List => {
            let value = ipc::request("provider.list.all", json!({})).await?;
            render::write_value(&value["providers"])?;
        }
        ProviderCommand::Show { provider, json } => {
            let value = provider_entry(&provider).await?;
            if json {
                output::line(format_args!("{}", serde_json::to_string_pretty(&value)?))?;
            } else {
                render::write_value(&value)?;
            }
        }
        ProviderCommand::Set {
            provider,
            name,
            url,
            api_key_stdin,
            api_key_env,
            models,
            default,
            default_reasoning,
            subagent,
        } => {
            anyhow::ensure!(
                !models.is_empty(),
                "provider set requires at least one --model; use provider apply for complex specs"
            );
            let mut payload = provider_base_payload(&provider).await?;
            if let Some(name) = name {
                payload["displayName"] = json!(name);
            }
            if let Some(url) = url {
                payload["baseUrl"] = json!(url);
            }
            payload["models"] = provider_models_value(models)?;
            if let Some(env) = api_key_env {
                payload["apiKeyEnv"] = json!(env);
            }
            if api_key_stdin {
                if let Some(object) = payload.as_object_mut() {
                    object.remove("apiKeyEnv");
                    object.remove("apiKeyRef");
                }
                payload["apiKey"] = json!(read_secret_stdin()?);
            }
            provider_upsert(&provider, payload, default, default_reasoning, subagent).await?;
        }
        ProviderCommand::Default {
            model,
            reasoning,
            subagent,
            subagent_reasoning,
        } => {
            anyhow::ensure!(
                model.is_some()
                    || reasoning.is_some()
                    || subagent.is_some()
                    || subagent_reasoning.is_some(),
                "provider default requires a model, --reasoning, --subagent or --subagent-reasoning"
            );
            let mut models = serde_json::Map::new();
            if model.is_some() || reasoning.is_some() {
                let mut def = serde_json::Map::new();
                if let Some(model) = model {
                    def.insert("model".to_string(), json!(model));
                }
                if let Some(reasoning) = reasoning {
                    def.insert("reasoning".to_string(), json!(reasoning));
                }
                models.insert("default".to_string(), Value::Object(def));
            }
            if subagent.is_some() || subagent_reasoning.is_some() {
                let Some(sub_model) = subagent else {
                    anyhow::bail!("--subagent-reasoning requires --subagent");
                };
                models.insert(
                    "subagent".to_string(),
                    json!({"model": sub_model, "reasoning": subagent_reasoning}),
                );
            }
            let value =
                ipc::request("config.set", json!({ "models": Value::Object(models) })).await?;
            render::write_value(&value["models"])?;
        }
        ProviderCommand::SetKey { provider } => {
            let value = ipc::request(
                "provider.set",
                json!({ "id": provider, "apiKey": read_secret_stdin()? }),
            )
            .await?;
            render::write_value(&value)?;
        }
        ProviderCommand::ClearKey { provider } => {
            let value = ipc::request(
                "provider.set",
                json!({ "id": provider, "apiKey": Value::Null }),
            )
            .await?;
            render::write_value(&value)?;
        }
        ProviderCommand::Remove { provider } => {
            let value = ipc::request("provider.del", json!({"id": provider})).await?;
            render::write_value(&value)?;
        }
        ProviderCommand::Apply { file } => {
            let source = std::fs::read_to_string(&file)
                .with_context(|| format!("read provider spec {}", file.display()))?;
            let spec: ProviderSpec = serde_saphyr::from_str(&source)
                .with_context(|| format!("parse provider spec {}", file.display()))?;
            let provider = spec.id.clone();
            let default = spec.default.clone();
            let subagent = spec.subagent.clone();
            let payload = spec.into_payload()?;
            provider_upsert(&provider, payload, default, None, subagent).await?;
        }
        ProviderCommand::Export {
            provider,
            output: path,
        } => {
            let value = provider_entry(&provider).await?;
            let spec = provider_spec_value(&provider, &value)?;
            let rendered = serde_saphyr::to_string(&spec)?;
            if let Some(path) = path {
                std::fs::write(&path, rendered)
                    .with_context(|| format!("write provider spec {}", path.display()))?;
            } else {
                output::line(format_args!("{rendered}"))?;
            }
        }
        ProviderCommand::Discover {
            provider,
            url,
            api_key_stdin,
            api_key_env,
            apply,
            models: selected_ids,
            json,
        } => {
            anyhow::ensure!(apply || selected_ids.is_empty(), "--model requires --apply");
            let stdin_key = if api_key_stdin {
                Some(read_secret_stdin()?)
            } else {
                None
            };
            let mut discover_params = serde_json::Map::new();
            discover_params.insert("id".to_string(), json!(provider));
            if let Some(url) = &url {
                discover_params.insert("baseUrl".to_string(), json!(url));
            }
            if let Some(key) = &stdin_key {
                discover_params.insert("apiKey".to_string(), json!(key));
            }
            if let Some(env) = &api_key_env {
                discover_params.insert("apiKeyEnv".to_string(), json!(env));
            }
            let discovered =
                ipc::request("provider.add.autofill", Value::Object(discover_params)).await?;

            if !apply {
                if json {
                    output::line(format_args!(
                        "{}",
                        serde_json::to_string_pretty(&discovered)?
                    ))?;
                } else {
                    render::write_value(&discovered)?;
                }
                return Ok(());
            }

            let added = apply_discovered_models(
                &provider,
                url.as_deref(),
                stdin_key.as_deref(),
                api_key_env.as_deref(),
                &discovered,
                &selected_ids,
            )
            .await?;
            let summary = json!({
                "provider": provider,
                "endpoint": discovered["endpoint"],
                "added": added,
                "filteredOutCount": discovered["filteredOutCount"],
            });
            if json {
                output::line(format_args!("{}", serde_json::to_string_pretty(&summary)?))?;
            } else {
                render::write_value(&summary)?;
            }
        }
        ProviderCommand::Catalog { command } => match command {
            CatalogCommand::Status { json } => {
                let value = match ipc::request("model.catalog.get", json!({})).await {
                    Ok(v) => v,
                    Err(_) => {
                        let profile_root = config_path.parent().unwrap_or(config_path);
                        dwo_model_client::catalog_store::model_catalog_status(profile_root)
                    }
                };
                if json {
                    output::line(format_args!("{}", serde_json::to_string_pretty(&value)?))?;
                } else {
                    render::write_value(&value)?;
                }
            }
            CatalogCommand::Update {
                url,
                force,
                from_file,
                output,
                json,
            } => {
                let value = if from_file.is_some() || output.is_some() {
                    let source_url = url
                        .as_deref()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .unwrap_or(dwo_model_client::DEFAULT_MODELS_DEV_URL)
                        .to_string();
                    let updated_at =
                        chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true);
                    let built = if let Some(input_path) = from_file {
                        let src_url = source_url.clone();
                        let ts = updated_at.clone();
                        tokio::task::spawn_blocking(move || {
                            let file = std::fs::File::open(&input_path).with_context(|| {
                                format!("open input catalog {}", input_path.display())
                            })?;
                            dwo_model_client::parse_catalog_file(file, &src_url, &ts, None)
                                .map_err(anyhow::Error::from)
                        })
                        .await
                        .context("catalog parse task failed")??
                    } else {
                        match dwo_model_client::fetch_models_dev_catalog(
                            &source_url,
                            None,
                            &updated_at,
                        )
                        .await?
                        {
                            dwo_model_client::CatalogFetchOutcome::NotModified => {
                                anyhow::bail!("unexpected 304 without conditional request")
                            }
                            dwo_model_client::CatalogFetchOutcome::Downloaded(built) => built,
                        }
                    };
                    let target = output.unwrap_or_else(|| {
                        config_path
                            .parent()
                            .unwrap_or(config_path)
                            .join(dwo_model_client::MODEL_CATALOG_REL_PATH)
                    });
                    let meta = built.metadata.clone();
                    let write_target = target.clone();
                    tokio::task::spawn_blocking(move || {
                        dwo_platform::atomic_file::write_sync_with(&write_target, |writer| {
                            dwo_model_client::write_catalog_yaml(writer, &built)?;
                            Ok(())
                        })
                    })
                    .await
                    .context("catalog write task failed")??;
                    let size_bytes = std::fs::metadata(&target).map(|m| m.len()).unwrap_or(0);
                    json!({
                        "updated": true,
                        "notModified": false,
                        "path": target.display().to_string(),
                        "schemaVersion": meta.schema_version,
                        "sourceUrl": meta.source_url,
                        "updatedAt": meta.updated_at,
                        "modelCount": meta.model_count,
                        "sizeBytes": size_bytes,
                    })
                } else {
                    let mut params = serde_json::Map::new();
                    if let Some(url) = url.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                        params.insert("url".to_string(), json!(url));
                    }
                    if force {
                        params.insert("force".to_string(), json!(true));
                    }
                    ipc::request("model.catalog.sync", Value::Object(params)).await?
                };
                if json {
                    output::line(format_args!("{}", serde_json::to_string_pretty(&value)?))?;
                } else {
                    render::write_value(&value)?;
                }
            }
        },
    }
    Ok(())
}

pub(crate) fn read_secret_stdin() -> Result<String> {
    let mut key = String::new();
    std::io::stdin()
        .read_line(&mut key)
        .context("read API key from stdin")?;
    let key = key.trim().to_owned();
    anyhow::ensure!(!key.is_empty(), "API key from stdin is empty");
    Ok(key)
}

pub(crate) async fn provider_entry(provider: &str) -> Result<Value> {
    let value = ipc::request("provider.get", json!({"id": provider})).await?;
    value
        .get("provider")
        .cloned()
        .ok_or_else(|| anyhow::anyhow!("provider not found: {provider}"))
}

pub(crate) async fn provider_base_payload(provider: &str) -> Result<Value> {
    match provider_entry(provider).await {
        Ok(mut value) => {
            strip_provider_status(&mut value);
            Ok(value)
        }
        Err(_) => Ok(json!({})),
    }
}

pub(crate) fn strip_provider_status(value: &mut Value) {
    if let Some(object) = value.as_object_mut() {
        object.remove("active");
        object.remove("apiKeyConfigured");
        object.remove("apiKeySource");
    }
}

pub(crate) async fn provider_upsert(
    provider: &str,
    provider_value: Value,
    default: Option<String>,
    default_reasoning: Option<String>,
    subagent: Option<String>,
) -> Result<()> {
    let exists = ipc::request("provider.get", json!({"id": provider}))
        .await
        .is_ok();
    let mut params = provider_value.as_object().cloned().unwrap_or_default();
    params.insert("id".to_string(), json!(provider));
    if let Some(default) = default {
        params.insert("default".to_string(), json!(default));
    }
    if let Some(default_reasoning) = default_reasoning {
        params.insert("defaultReasoning".to_string(), json!(default_reasoning));
    }
    if let Some(subagent) = subagent {
        params.insert("subagent".to_string(), json!(subagent));
    }
    let method = if exists {
        "provider.set"
    } else {
        "provider.add"
    };
    let value = ipc::request(method, Value::Object(params)).await?;
    render::write_value(&value)
}

pub(crate) fn provider_models_value(models: Vec<String>) -> Result<Value> {
    let mut result = serde_json::Map::new();
    for model in models {
        let (left, reference) = model.split_once('=').ok_or_else(|| {
            anyhow::anyhow!("invalid --model {model}: expected DISPLAY=FAMILY/MODEL")
        })?;
        let (display, request_id) = match left.split_once('/') {
            Some((display, request)) => (display, Some(request)),
            None => (left, None),
        };
        anyhow::ensure!(
            !display.is_empty(),
            "invalid --model {model}: empty display name"
        );
        let (family, family_model) = reference.split_once('/').ok_or_else(|| {
            anyhow::anyhow!("invalid --model {model}: expected FAMILY/FAMILY_MODEL")
        })?;
        anyhow::ensure!(
            !family.is_empty() && !family_model.is_empty(),
            "invalid --model {model}: empty family or model"
        );
        let model_id = request_id.unwrap_or(family_model);
        anyhow::ensure!(
            !model_id.is_empty(),
            "invalid --model {model}: empty request model id"
        );
        let mut entry = serde_json::Map::new();
        entry.insert("modelId".to_string(), json!(model_id));
        entry.insert(
            "profile".to_string(),
            json!(format!("{family}/{family_model}")),
        );

        anyhow::ensure!(
            result
                .insert(display.to_string(), Value::Object(entry))
                .is_none(),
            "duplicate --model display name: {display}"
        );
    }
    Ok(Value::Object(result))
}

pub(crate) async fn apply_discovered_models(
    provider: &str,
    url: Option<&str>,
    api_key: Option<&str>,
    api_key_env: Option<&str>,
    discovered: &Value,
    requested_ids: &[String],
) -> Result<Vec<String>> {
    let models = discovered
        .get("models")
        .and_then(Value::as_array)
        .ok_or_else(|| anyhow::anyhow!("discover response is missing models"))?;

    let mut chosen = Vec::new();
    if requested_ids.is_empty() {
        for item in models {
            if item.get("alreadyConfigured").and_then(Value::as_bool) != Some(true) {
                chosen.push(item);
            }
        }
    } else {
        for wanted in requested_ids {
            let found = models
                .iter()
                .find(|item| item.get("id").and_then(Value::as_str) == Some(wanted.as_str()))
                .ok_or_else(|| {
                    anyhow::anyhow!("discovered models do not include model id: {wanted}")
                })?;
            chosen.push(found);
        }
    }

    if chosen.is_empty() {
        return Ok(Vec::new());
    }

    let mut custom_family_models = serde_json::Map::new();
    for item in &chosen {
        let suggested = item
            .get("suggestedEntry")
            .and_then(Value::as_object)
            .ok_or_else(|| anyhow::anyhow!("discovered model is missing suggestedEntry"))?;
        let has_profile = suggested
            .get("profile")
            .and_then(Value::as_str)
            .is_some_and(|p| !p.trim().is_empty());
        if has_profile {
            continue;
        }
        let id = item
            .get("id")
            .and_then(Value::as_str)
            .ok_or_else(|| anyhow::anyhow!("discovered model is missing id"))?;
        let display_name = item
            .get("displayName")
            .and_then(Value::as_str)
            .unwrap_or(id);
        let mut spec = serde_json::Map::new();
        spec.insert("modelName".to_string(), json!(display_name));
        for key in [
            "contextWindowTokens",
            "maxOutputTokens",
            "capabilities",
            "reasoning",
            "temperature",
            "topP",
        ] {
            if let Some(val) = suggested.get(key)
                && !val.is_null()
            {
                spec.insert(key.to_string(), val.clone());
            }
        }
        custom_family_models.insert(id.to_string(), Value::Object(spec));
    }

    if !custom_family_models.is_empty() {
        let existing_resp = ipc::request("model.family.get", json!({"family": provider}))
            .await
            .ok();
        let family_exists = existing_resp.is_some();
        let existing_family = existing_resp
            .as_ref()
            .and_then(|v| v.get("spec"))
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default();
        let mut merged_family_models = existing_family
            .get("models")
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default();
        for (id, spec) in custom_family_models {
            merged_family_models.insert(id, spec);
        }
        let mut family_spec = existing_family;
        family_spec.remove("baseUrl");
        family_spec.insert("models".to_string(), Value::Object(merged_family_models));
        ipc::request(
            if family_exists {
                "model.family.set"
            } else {
                "model.family.add"
            },
            json!({
                "family": provider,
                "spec": Value::Object(family_spec),
            }),
        )
        .await?;
    }

    let mut payload = provider_base_payload(provider).await?;
    if let Some(url) = url {
        payload["baseUrl"] = json!(url);
    }
    if let Some(env) = api_key_env {
        if let Some(object) = payload.as_object_mut() {
            object.remove("apiKey");
            object.remove("apiKeyRef");
        }
        payload["apiKeyEnv"] = json!(env);
    }
    if let Some(key) = api_key {
        if let Some(object) = payload.as_object_mut() {
            object.remove("apiKeyEnv");
            object.remove("apiKeyRef");
        }
        payload["apiKey"] = json!(key);
    }

    let mut models_map = match payload.get("models").and_then(Value::as_object) {
        Some(existing) => existing.clone(),
        None => {
            let mut materialized = serde_json::Map::new();
            if let Ok(family_resp) =
                ipc::request("model.family.get", json!({"family": provider})).await
                && let Some(family_models) = family_resp
                    .get("spec")
                    .and_then(|f| f.get("models"))
                    .and_then(Value::as_object)
            {
                for id in family_models.keys() {
                    materialized.insert(
                        id.clone(),
                        json!({"modelId": id, "profile": format!("{provider}/{id}")}),
                    );
                }
            }
            materialized
        }
    };

    let mut added_ids = Vec::new();
    for item in chosen {
        let id = item
            .get("id")
            .and_then(Value::as_str)
            .ok_or_else(|| anyhow::anyhow!("discovered model is missing id"))?;
        let display_base = item
            .get("displayName")
            .and_then(Value::as_str)
            .unwrap_or(id)
            .trim();
        let suggested = item
            .get("suggestedEntry")
            .and_then(Value::as_object)
            .ok_or_else(|| anyhow::anyhow!("discovered model is missing suggestedEntry"))?;
        let has_profile = suggested
            .get("profile")
            .and_then(Value::as_str)
            .is_some_and(|p| !p.trim().is_empty());

        let entry = if has_profile {
            Value::Object(suggested.clone())
        } else {
            json!({
                "modelId": id,
                "profile": format!("{provider}/{id}"),
            })
        };

        // Remove any prior entry with the same effective modelId so we update cleanly.
        models_map.retain(|name, existing| {
            existing
                .get("modelId")
                .and_then(Value::as_str)
                .unwrap_or(name.as_str())
                != id
        });

        let mut name = if display_base.is_empty() {
            id.to_string()
        } else {
            display_base.to_string()
        };
        let mut suffix = 2usize;
        while models_map.contains_key(&name) {
            name = format!("{display_base} ({suffix})");
            suffix += 1;
        }
        models_map.insert(name, entry);
        added_ids.push(id.to_string());
    }

    payload["models"] = Value::Object(models_map);
    let exists = ipc::request("provider.get", json!({"id": provider}))
        .await
        .is_ok();
    let mut params = payload.as_object().cloned().unwrap_or_default();
    params.insert("id".to_string(), json!(provider));
    ipc::request(
        if exists {
            "provider.set"
        } else {
            "provider.add"
        },
        Value::Object(params),
    )
    .await?;
    Ok(added_ids)
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct ProviderSpec {
    id: String,
    #[serde(default)]
    display_name: Option<String>,
    #[serde(default)]
    base_url: Option<String>,
    #[serde(default)]
    api_key_ref: Option<String>,
    #[serde(default)]
    api_key_env: Option<String>,
    #[serde(default)]
    models: Vec<ProviderModelSpec>,
    #[serde(default)]
    default: Option<String>,
    #[serde(default)]
    subagent: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct ProviderModelSpec {
    name: String,
    #[serde(default)]
    request_id: Option<String>,
    family: String,
}

impl ProviderSpec {
    fn into_payload(self) -> Result<Value> {
        anyhow::ensure!(
            !self.models.is_empty(),
            "provider spec must contain at least one model"
        );
        anyhow::ensure!(
            self.api_key_ref.is_none() || self.api_key_env.is_none(),
            "provider spec must choose at most one of apiKeyRef and apiKeyEnv"
        );
        let mut models = serde_json::Map::new();
        for model in self.models {
            let (family, family_model) = model.family.split_once('/').ok_or_else(|| {
                anyhow::anyhow!("model {} family must be FAMILY/FAMILY_MODEL", model.name)
            })?;
            anyhow::ensure!(
                !family.is_empty() && !family_model.is_empty(),
                "model {} family must be FAMILY/FAMILY_MODEL",
                model.name
            );
            let model_id = model.request_id.as_deref().unwrap_or(family_model);
            anyhow::ensure!(
                !model_id.is_empty(),
                "model {} requestId must not be empty",
                model.name
            );
            anyhow::ensure!(
                models
                    .insert(
                        model.name.clone(),
                        json!({
                            "modelId": model_id,
                            "profile": format!("{family}/{family_model}"),
                        }),
                    )
                    .is_none(),
                "duplicate model name: {}",
                model.name
            );
        }
        let mut payload = json!({"models": models});
        if let Some(display_name) = self.display_name {
            payload["displayName"] = json!(display_name);
        }
        if let Some(base_url) = self.base_url {
            payload["baseUrl"] = json!(base_url);
        }
        if let Some(env) = self.api_key_env {
            payload["apiKeyEnv"] = json!(env);
        } else {
            payload["apiKeyRef"] = json!(self.api_key_ref.unwrap_or_else(|| self.id.clone()));
        }
        Ok(payload)
    }
}

pub(crate) fn provider_spec_value(provider: &str, value: &Value) -> Result<Value> {
    let object = value
        .as_object()
        .ok_or_else(|| anyhow::anyhow!("provider {provider} is not an object"))?;
    let mut models = Vec::new();
    for (name, entry) in object
        .get("models")
        .and_then(Value::as_object)
        .into_iter()
        .flatten()
    {
        let model_id = entry.get("modelId").and_then(Value::as_str).unwrap_or(name);
        let family = entry
            .get("profile")
            .and_then(Value::as_str)
            .map(str::to_owned)
            .unwrap_or_else(|| format!("{provider}/{model_id}"));
        models.push(json!({
            "name": name,
            "requestId": model_id,
            "family": family,
        }));
    }
    let mut spec = json!({"id": provider, "models": models});
    for key in ["displayName", "baseUrl", "apiKeyRef", "apiKeyEnv"] {
        if let Some(value) = object.get(key) {
            spec[key] = value.clone();
        }
    }
    Ok(spec)
}
