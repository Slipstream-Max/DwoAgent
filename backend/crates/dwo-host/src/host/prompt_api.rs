use std::path::PathBuf;

use anyhow::{Context, Result};
use serde_json::{Value, json};

use super::Host;

impl Host {
    pub(crate) async fn dispatch_prompt_resource(
        self: &std::sync::Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        let action = method
            .strip_prefix("prompt.")
            .with_context(|| format!("invalid prompt method: {method}"))?;
        match action {
            "list" => self.prompt_list().await,
            "get" => {
                let name = normalize_prompt_name(params.get("name").and_then(Value::as_str));
                self.prompt_get(name).await
            }
            "set" => {
                let name = normalize_prompt_name(params.get("name").and_then(Value::as_str));
                let content = params
                    .get("content")
                    .and_then(Value::as_str)
                    .context("content is required")?
                    .to_string();
                self.prompt_set(name, content).await
            }
            _ => anyhow::bail!("unknown prompt action: {action}"),
        }
    }

    pub(crate) async fn prompt_list(&self) -> Result<Value> {
        let prompts = self.profile.read().prompts.clone();
        let files = prompts.keys().cloned().collect::<Vec<_>>();
        Ok(json!({
            "files": files,
            "prompts": prompts,
        }))
    }

    pub(crate) async fn prompt_get(&self, name: String) -> Result<Value> {
        let name = normalize_prompt_name(Some(&name));
        self.prompt_path(&name)?;
        let content = self
            .profile
            .read()
            .prompts
            .get(&name)
            .cloned()
            .unwrap_or_default();
        Ok(json!({
            "name": name,
            "content": content,
        }))
    }

    pub(crate) async fn prompt_set(
        self: &std::sync::Arc<Self>,
        name: String,
        content: String,
    ) -> Result<Value> {
        let name = normalize_prompt_name(Some(&name));
        let _guard = self.profile.lock_reload().await;
        let path = self.prompt_path(&name)?;
        self.profile
            .write_resource(&path, content.into_bytes(), |_| Ok(()))
            .await?;
        self.reload_profile_locked().await?;
        Ok(json!({"name": name, "updated": true}))
    }

    fn prompt_path(&self, name: &str) -> Result<PathBuf> {
        let name = normalize_prompt_name(Some(name));
        super::validate_markdown_name(&name)?;
        Ok(self
            .profile_root
            .join(dwo_agent_service::AGENTS_DIR)
            .join(name))
    }
}

fn normalize_prompt_name(raw: Option<&str>) -> String {
    let trimmed = raw.map(str::trim).unwrap_or_default();
    if trimmed.is_empty() || trimmed.eq_ignore_ascii_case("System.md") {
        "SYSTEM.md".to_string()
    } else if trimmed.eq_ignore_ascii_case("AGENTS.md") {
        "AGENTS.md".to_string()
    } else {
        trimmed.to_string()
    }
}
