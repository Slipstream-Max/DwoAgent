use dwo_model_client::{AgentModelConfig, ModelCatalog, ModelClientConfig};
use serde_json::json;

#[test]
fn retired_timeline_model_does_not_block_older_profiles() {
    for yaml in [
        "narrative: session",
        "narrative: {model: missing/old, reasoning: low}",
    ] {
        let config = AgentModelConfig::from_yaml(yaml).unwrap();
        assert!(config.is_default());
        assert!(
            serde_json::to_value(config)
                .unwrap()
                .get("narrative")
                .is_none()
        );
    }
}

#[test]
fn compact_profile_keeps_explicit_overrides_including_empty_lists() {
    let value = json!({
        "default": {"model": "gateway/test"},
        "providers": {"gateway": {
            "baseUrl": "https://example.com/v1",
            "apiKeyEnv": "TEST_ONLY_KEY",
            "enabled": true,
            "hostedTools": ["web_search"],
            "imageFileUrl": "https://example.com/files",
            "promptCacheKey": "session",
            "headers": {"X-Client": "test"},
            "request": {"requestTimeoutMs": 12000, "streamIdleTimeoutMs": 13000},
            "extraBody": {"providerFlag": true},
            "models": {"Test": {
                "modelId": "test",
                "profile": "deepseek/deepseek-v4.1-flash",
                "capabilities": {},
                "hostedTools": [],
                "reasoning": {},
                "temperature": 0.0,
                "topP": 0.8,
                "compactionTriggerRatio": 0.6,
                "extraBody": {"modelFlag": true}
            }}
        }}
    });
    let config: AgentModelConfig = serde_json::from_value(value.clone()).unwrap();
    config.validate().unwrap();
    assert_eq!(serde_json::to_value(&config).unwrap(), value);
    let yaml = serde_saphyr::to_string(&config).unwrap();
    assert!(!yaml.contains(": null"));
    assert_eq!(AgentModelConfig::from_yaml(&yaml).unwrap(), config);
}

#[test]
fn fallback_skips_empty_disabled_and_missing_env_and_uses_request_id() {
    let mut config = AgentModelConfig::from_yaml(
        r#"
providers:
  empty:
    enabled: true
    baseUrl: http://localhost:1000/v1
  disabled:
    enabled: false
    models: {hidden: {}}
  unconfigured:
    enabled: true
    baseUrl: https://example.org/v1
    apiKeyEnv: DWO_TEST_ABSENT_KEY_1AD734
    models: {remote: {}}
  local:
    enabled: true
    baseUrl: http://localhost:11434/v1
    models:
      Display name:
        modelId: real-id
      second: {}
"#,
    )
    .unwrap();
    config.ensure_default();
    assert_eq!(config.default.as_ref().unwrap().model, "local/real-id");
    config.default.as_mut().unwrap().model = "local/second".into();
    config.ensure_default();
    assert_eq!(config.default.as_ref().unwrap().model, "local/second");
}

#[test]
fn disabled_providers_are_skipped_during_resolution() {
    let config: AgentModelConfig = serde_saphyr::from_str(
        r#"
providers:
  inactive:
    baseUrl: https://example.com/v1
    enabled: false
    models:
      - nonexistent/stale-model
"#,
    )
    .unwrap();
    config.validate().unwrap();
    let catalog = ModelCatalog::default();
    let resolved = ModelClientConfig::resolve(&catalog, &config).unwrap();
    assert!(resolved.providers.is_empty());
    assert!(resolved.models.is_empty());
}

#[test]
fn title_generation_defaults_stay_compact_but_false_is_preserved() {
    let base = json!({
        "default": {"model": "deepseek/deepseek-v4.1-flash"},
        "providers": {"deepseek": {
            "baseUrl": "https://api.deepseek.com",
            "enabled": true,
            "models": {"DeepSeek": {
                "modelId": "deepseek-v4.1-flash",
                "profile": "deepseek/deepseek-v4.1-flash"
            }}
        }}
    });
    for enabled in [None, Some(true), Some(false)] {
        let mut input = base.clone();
        if let Some(enabled) = enabled {
            input["titleGenerationEnabled"] = json!(enabled);
        }
        let config: AgentModelConfig = serde_json::from_value(input).unwrap();
        config.validate().unwrap();
        assert_eq!(config.title_generation_enabled, enabled.unwrap_or(true));

        let mut expected = base.clone();
        if enabled == Some(false) {
            expected["titleGenerationEnabled"] = json!(false);
        }
        let serialized = serde_json::to_value(&config).unwrap();
        assert_eq!(serialized, expected, "input flag: {enabled:?}");
        assert_eq!(
            serde_json::from_value::<AgentModelConfig>(serialized).unwrap(),
            config
        );

        let yaml = serde_saphyr::to_string(&config).unwrap();
        let serialized: serde_json::Value = serde_saphyr::from_str(&yaml).unwrap();
        assert_eq!(
            serialized["titleGenerationEnabled"].as_bool(),
            expected
                .get("titleGenerationEnabled")
                .and_then(|value| value.as_bool()),
            "input flag: {enabled:?}"
        );
        assert_eq!(AgentModelConfig::from_yaml(&yaml).unwrap(), config);
    }
}

#[test]
fn empty_model_config_validates_and_resolves_for_onboarding() {
    let config: AgentModelConfig = serde_saphyr::from_str("{}").unwrap();
    assert!(config.is_default());
    config.validate().unwrap();
    let catalog = ModelCatalog::default();
    let resolved = ModelClientConfig::resolve(&catalog, &config).unwrap();
    assert!(resolved.default_model.is_none());
    assert!(resolved.default_reasoning.is_none());
    assert!(resolved.providers.is_empty());
    assert!(resolved.models.is_empty());
    let client = dwo_model_client::ConfiguredModelClient::from_resolved(resolved).unwrap();
    assert_eq!(client.default_model(), None);
}
