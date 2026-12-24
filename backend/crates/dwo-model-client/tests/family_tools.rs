use dwo_model_client::{AgentModelConfig, ModelCapabilities, ModelCatalog, ModelFamilySpec};
use serde_json::json;

fn family() -> serde_json::Value {
    json!({
        "models": {
            "a": {"contextWindowTokens": 10000, "maxOutputTokens": 1000},
            "b": {
                "contextWindowTokens": 10000,
                "maxOutputTokens": 1000,
                "capabilities": {"image": true}
            }
        }
    })
}

#[test]
fn family_display_name_changes_without_changing_profile_keys() {
    let mut catalog =
        ModelCatalog::from_yaml(&json!({"families": {"custom": family()}}).to_string()).unwrap();
    let mut renamed = catalog.families["custom"].clone();
    renamed.display_name = Some("My Models".to_string());
    catalog.merge_family("custom".to_string(), renamed).unwrap();
    let partial: ModelFamilySpec = serde_json::from_value(family()).unwrap();
    catalog.merge_family("custom".to_string(), partial).unwrap();
    let loaded = ModelCatalog::from_yaml(&serde_saphyr::to_string(&catalog).unwrap()).unwrap();
    assert_eq!(
        loaded.families["custom"].display_name.as_deref(),
        Some("My Models")
    );
    assert!(loaded.families["custom"].models.contains_key("a"));
    assert!(!loaded.families.contains_key("My Models"));
}

#[test]
fn hosted_tools_belong_on_providers_not_model_families() {
    let source = json!({
        "families": {
            "test": {
                "models": {
                    "a": {
                        "contextWindowTokens": 10000,
                        "maxOutputTokens": 1000,
                        "hostedTools": ["web_search"]
                    }
                }
            }
        }
    });
    assert!(ModelCatalog::from_yaml(&source.to_string()).is_err());

    let duplicate_provider_tools = json!({
        "providers": {
            "p": {
                "baseUrl": "https://example.com/v1",
                "enabled": true,
                "hostedTools": ["web_search", "web_search"]
            }
        }
    });
    assert!(AgentModelConfig::from_yaml(&duplicate_provider_tools.to_string()).is_err());

    let valid_provider = json!({
        "providers": {
            "p": {
                "baseUrl": "https://example.com/v1",
                "enabled": true,
                "hostedTools": ["web_search", "web_extractor"],
                "promptCacheKey": "session",
                "imageFileUrl": "https://example.com/files"
            }
        }
    });
    assert!(AgentModelConfig::from_yaml(&valid_provider.to_string()).is_ok());
}

#[test]
fn multimodal_capabilities_serialize_compactly() {
    let empty = ModelCapabilities::default();
    assert!(empty.is_empty());
    assert_eq!(serde_json::to_value(empty).unwrap(), json!({}));

    let caps: ModelCapabilities =
        serde_json::from_value(json!({"image": true, "video": true})).unwrap();
    assert!(caps.image);
    assert!(!caps.audio);
    assert!(caps.video);
    assert_eq!(
        serde_json::to_value(caps).unwrap(),
        json!({"image": true, "video": true})
    );
}
