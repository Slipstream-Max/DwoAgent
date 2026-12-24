//! v7: DeepSeek V4 Pro does not support DeepSeek's hosted online tools.
//!
//! Older presets inherited `deepseek_web_search` and `deepseek_read_url` from
//! the provider. Add an explicit empty per-model override to existing official
//! DeepSeek configurations while preserving every explicit user customization.

use std::path::Path;

use anyhow::Result;
use dwo_agent_service::{
    AgentModelEntry, AgentProviderConfig, PROVIDER_EXTRA_FILE, read_extra_providers,
    serialize_extra_providers,
};

pub async fn run(profile_root: &Path) -> Result<()> {
    let path = profile_root.join(PROVIDER_EXTRA_FILE);
    if !path.is_file() {
        return Ok(());
    }
    let mut providers = read_extra_providers(&path)?;
    let Some(provider) = providers.get_mut("deepseek") else {
        return Ok(());
    };
    if !is_official_deepseek(provider) || provider.hosted_tools.is_empty() {
        return Ok(());
    }

    let mut changed = false;
    for (name, entry) in &mut provider.models {
        if is_v4_pro(name, entry) && entry.hosted_tools.is_none() {
            entry.hosted_tools = Some(Vec::new());
            changed = true;
        }
    }
    if changed {
        let bytes = serialize_extra_providers(&providers)?;
        dwo_platform::atomic_file::write_private(&path, bytes).await?;
    }
    Ok(())
}

fn is_official_deepseek(provider: &AgentProviderConfig) -> bool {
    provider.base_url.as_deref().is_some_and(|url| {
        matches!(
            url.trim().trim_end_matches('/'),
            "https://api.deepseek.com" | "https://api.deepseek.com/v1"
        )
    })
}

fn is_v4_pro(name: &str, entry: &AgentModelEntry) -> bool {
    entry.model_id.as_deref() == Some("deepseek-v4-pro")
        || matches!(
            entry.profile.as_deref(),
            Some("deepseek/deepseek-v4-pro" | "deepseek/deepseek-v4-pro-0813")
        )
        || name == "DeepSeek V4 Pro"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn disables_only_inherited_v4_pro_tools_and_preserves_explicit_choices() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join(PROVIDER_EXTRA_FILE);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(
            &path,
            r#"providers:
  deepseek:
    baseUrl: https://api.deepseek.com
    enabled: true
    hostedTools: [deepseek_web_search, deepseek_read_url]
    models:
      DeepSeek V4 Pro:
        modelId: deepseek-v4-pro
        profile: deepseek/deepseek-v4-pro-0813
      DeepSeek V4 Pro Custom:
        modelId: deepseek-v4-pro
        hostedTools: [deepseek_read_url]
      DeepSeek V4.1 Flash:
        modelId: deepseek-flash
        profile: deepseek/deepseek-v4.1-flash-1017
  gateway:
    baseUrl: https://gateway.example.com/v1
    enabled: true
    hostedTools: [web_search]
    models:
      DeepSeek V4 Pro:
        modelId: deepseek-v4-pro
"#,
        )
        .unwrap();

        run(root.path()).await.unwrap();
        let providers = read_extra_providers(&path).unwrap();
        let models = &providers["deepseek"].models;
        assert_eq!(models["DeepSeek V4 Pro"].hosted_tools, Some(vec![]));
        assert_eq!(
            models["DeepSeek V4 Pro Custom"].hosted_tools,
            Some(vec!["deepseek_read_url".into()])
        );
        assert_eq!(models["DeepSeek V4.1 Flash"].hosted_tools, None);
        assert_eq!(
            providers["gateway"].models["DeepSeek V4 Pro"].hosted_tools,
            None
        );

        let before = std::fs::read(&path).unwrap();
        run(root.path()).await.unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), before);
    }
}
