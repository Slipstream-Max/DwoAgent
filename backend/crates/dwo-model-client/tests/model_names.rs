use dwo_model_client::{ModelCatalog, ModelFamilySpec};
use serde_json::json;

#[test]
fn model_name_is_optional_and_editable_without_changing_model_id() {
    let mut source = json!({"families": {"custom": {"models": {
        "my-model": {"contextWindowTokens": 10000, "maxOutputTokens": 1000}
    }}}});
    let catalog = ModelCatalog::from_yaml(&source.to_string()).unwrap();
    assert!(
        catalog.families["custom"].models["my-model"]
            .model_name
            .is_none()
    );
    let wire = serde_json::to_value(&catalog).unwrap();
    assert!(
        wire["families"]["custom"]["models"]["my-model"]
            .get("modelName")
            .is_none()
    );

    source["families"]["custom"]["models"]["my-model"]["modelName"] = json!("My Model");
    let catalog = ModelCatalog::from_yaml(&source.to_string()).unwrap();
    assert_eq!(
        catalog.families["custom"].models["my-model"]
            .model_name
            .as_deref(),
        Some("My Model")
    );
    let loaded = ModelCatalog::from_yaml(&serde_saphyr::to_string(&catalog).unwrap()).unwrap();
    assert_eq!(loaded, catalog);
}

#[test]
fn partial_family_override_inherits_model_name_unless_explicitly_set() {
    let base = json!({"families": {"openai": {"models": {
        "gpt-6-astra": {
            "modelName": "GPT 6 Astra",
            "contextWindowTokens": 1050000,
            "maxOutputTokens": 128000
        }
    }}}});
    let mut catalog = ModelCatalog::from_yaml(&base.to_string()).unwrap();
    let mut source = json!({"models": {
        "gpt-6-astra": {"contextWindowTokens": 10000, "maxOutputTokens": 1000}
    }});
    let override_spec: ModelFamilySpec = serde_json::from_value(source.clone()).unwrap();
    catalog
        .merge_family("openai".into(), override_spec)
        .unwrap();
    assert_eq!(
        catalog.families["openai"].models["gpt-6-astra"]
            .model_name
            .as_deref(),
        Some("GPT 6 Astra")
    );

    source["models"]["gpt-6-astra"]["modelName"] = json!("My Astra");
    let override_spec: ModelFamilySpec = serde_json::from_value(source).unwrap();
    catalog
        .merge_family("openai".into(), override_spec)
        .unwrap();
    assert_eq!(
        catalog.families["openai"].models["gpt-6-astra"]
            .model_name
            .as_deref(),
        Some("My Astra")
    );
}
