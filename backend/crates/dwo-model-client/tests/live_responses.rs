use dwo_context::{ContextManager, ContextMessage, SessionContext, ToolResultRecord};
use dwo_model_client::{
    AgentModelConfig, ConfiguredModelClient, ModelCatalog, ModelClient, ModelSelection,
};
use serde_json::json;
use tokio_util::sync::CancellationToken;

fn grok_client_with_hosted_tool(tool: &str) -> std::sync::Arc<ConfiguredModelClient> {
    let catalog = r#"
families:
  xai:
    models:
      grok-4.5:
        contextWindowTokens: 500000
        maxOutputTokens: 128000
        capabilities:
          image: true
        reasoning:
          efforts: [high]
          default: high
      grok-4.6:
        contextWindowTokens: 500000
        maxOutputTokens: 128000
        capabilities:
          image: true
        reasoning:
          efforts: [high]
          default: high
"#;
    let agent = format!(
        r#"
default:
  model: grok/grok-4.6
providers:
  grok:
    baseUrl: https://api.kkrich.ltd/v1
    apiKeyEnv: GROK_API_KEY
    enabled: true
    hostedTools: [{tool}]
    models:
      - xai/grok-4.5
      - xai/grok-4.6
"#
    );
    ConfiguredModelClient::from_yaml(catalog, &agent).unwrap()
}

fn selection(model: &str) -> ModelSelection {
    ModelSelection {
        model: model.to_string(),
        reasoning: None,
    }
}

fn reasoning_selection(model: &str, reasoning: &str) -> ModelSelection {
    ModelSelection {
        model: model.to_string(),
        reasoning: Some(reasoning.to_string()),
    }
}

async fn stream(
    client: &ConfiguredModelClient,
    model: &str,
    messages: &dwo_context::ContextMessages,
    tools: &[serde_json::Value],
) -> dwo_model_client::ModelReply {
    client
        .request(
            selection(model),
            messages,
            Some(tools),
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap()
}

async fn stream_with_reasoning(
    client: &ConfiguredModelClient,
    model: &str,
    reasoning: &str,
    messages: &dwo_context::ContextMessages,
    tools: &[serde_json::Value],
) -> dwo_model_client::ModelReply {
    client
        .request(
            reasoning_selection(model, reasoning),
            messages,
            Some(tools),
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap()
}

#[tokio::test]
#[ignore = "requires DEEPSEEK_API_KEY and consumes API quota"]
async fn deepseek_responses_usage_calibrates_context_tokens() {
    let catalog = ModelCatalog::from_yaml(
        r#"
families:
  deepseek:
    models:
      deepseek-v4.1-flash:
        contextWindowTokens: 1000000
        maxOutputTokens: 384000
        capabilities:
          image: true
        reasoning:
          efforts: [low, high, max]
          default: high
"#,
    )
    .unwrap();
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: deepseek/deepseek-v4-flash
providers:
  deepseek:
    baseUrl: https://api.deepseek.com
    apiKeyEnv: DEEPSEEK_API_KEY
    enabled: true
    models:
      deepseek-v4-flash:
        profile: deepseek/deepseek-v4.1-flash
        maxOutputTokens: 2048
        reasoning:
          efforts: [low, high, max]
          default: low
        hostedTools: []
"#,
    )
    .unwrap();
    let client = ConfiguredModelClient::new(&catalog, &agent).unwrap();
    let messages = dwo_context::ContextMessages::from(vec![
        ContextMessage::system("Follow the user's instruction."),
        ContextMessage::user("Reply with exactly OK."),
    ]);
    let reply = stream(&client, "deepseek/deepseek-v4-flash", &messages, &[]).await;
    assert!(reply.usage.input_tokens > 0);
    assert!(reply.usage.output_tokens > 0);
    assert_eq!(
        reply.usage.total_tokens,
        reply.usage.input_tokens + reply.usage.output_tokens
    );
    let mut context = ContextManager::new(SessionContext {
        messages,
        ..SessionContext::default()
    });
    context
        .normalize_for_selection("deepseek/deepseek", None, true)
        .unwrap();
    context.append_response_items("deepseek/deepseek", reply.context_output_items());
    context.record_model_usage(reply.usage.total_tokens, &[]);
    let snapshot = context.checkpoint(&[]);
    assert_eq!(snapshot.usage.current_tokens, reply.usage.total_tokens);
    let restored = serde_json::from_value(serde_json::to_value(snapshot).unwrap()).unwrap();
    assert_eq!(
        ContextManager::new(restored).refresh_usage(&[]),
        reply.usage.total_tokens
    );
    println!("DeepSeek Responses usage: {:?}", reply.usage);
}

fn live_catalog() -> ModelCatalog {
    ModelCatalog::from_yaml(
        r#"
families:
  deepseek:
    models:
      deepseek-v4.1-flash:
        contextWindowTokens: 1000000
        maxOutputTokens: 384000
        capabilities:
          image: true
        reasoning:
          efforts: [low, high, max]
          default: high
  openai:
    models:
      gpt-5.6-sol:
        contextWindowTokens: 1050000
        maxOutputTokens: 128000
        capabilities:
          image: true
        reasoning:
          efforts: [low, medium, high, xhigh, max]
          default: medium
          summary: auto
  xai:
    models:
      grok-4.5:
        contextWindowTokens: 500000
        maxOutputTokens: 128000
        capabilities:
          image: true
        reasoning:
          efforts: [low, medium, high]
          default: high
          summary: auto
      grok-4.6:
        contextWindowTokens: 500000
        maxOutputTokens: 128000
        capabilities:
          image: true
        reasoning:
          efforts: [low, medium, high, xhigh]
          default: high
          summary: auto
"#,
    )
    .unwrap()
}

#[tokio::test]
#[ignore = "requires DEEPSEEK_API_KEY and consumes API quota"]
async fn deepseek_responses_supports_hosted_search_and_local_function_round_trip() {
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: deepseek/deepseek-v4-flash
providers:
  deepseek:
    baseUrl: https://api.deepseek.com
    apiKeyEnv: DEEPSEEK_API_KEY
    enabled: true
    hostedTools: [deepseek_web_search, deepseek_read_url]
    models:
      deepseek-v4-flash:
        profile: deepseek/deepseek-v4.1-flash
"#,
    )
    .unwrap();
    let client = ConfiguredModelClient::new(&live_catalog(), &agent).unwrap();

    let searched = stream(
        &client,
        "deepseek/deepseek-v4-flash",
        &[
            ContextMessage::system("Use the hosted web search tool when explicitly requested."),
            ContextMessage::user(
                "Search the web for the current DeepSeek API docs homepage title. Reply briefly.",
            ),
        ]
        .into(),
        &[],
    )
    .await;
    assert!(!searched.content.trim().is_empty());
    assert!(
        searched
            .remote_tool_calls
            .iter()
            .any(|call| call["name"] == "web_search")
    );

    let tools = [json!({
        "type":"function",
        "function":{
            "name":"lookup_code",
            "description":"Look up a short code. Always call this function when asked for a code.",
            "parameters":{
                "type":"object",
                "properties":{"name":{"type":"string"}},
                "required":["name"],
                "additionalProperties":false
            },
            "strict":true
        }
    })];
    let mut messages = dwo_context::ContextMessages::from(vec![
        ContextMessage::system("You must call lookup_code for code lookup requests."),
        ContextMessage::user("Use lookup_code to get the code for alpha."),
    ]);
    let called = stream(&client, "deepseek/deepseek-v4-flash", &messages, &tools).await;
    assert_eq!(called.tool_calls.len(), 1);
    let call_id = called.tool_calls[0]["id"].as_str().unwrap().to_string();
    let mut context = ContextManager::new(SessionContext {
        messages,
        ..SessionContext::default()
    });
    context.append_response_items("deepseek", called.context_output_items());
    context.append_tool(ToolResultRecord {
        tool_call_id: call_id,
        tool_name: "lookup_code".to_string(),
        output: json!({"code":"A-17"}),
        model: String::new(),
        model_context: Vec::new(),
    });
    messages = context.into_context().messages;
    let completed = stream(&client, "deepseek/deepseek-v4-flash", &messages, &tools).await;
    assert!(completed.content.contains("A-17"));
}

#[tokio::test]
#[ignore = "requires NEW_API_KEY and consumes API quota"]
async fn newapi_responses_supports_hosted_web_search() {
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: newapi/gpt-5.6-sol
providers:
  newapi:
    baseUrl: https://api.kkrich.ltd/v1
    apiKeyEnv: NEW_API_KEY
    enabled: true
    hostedTools: [web_search]
    models:
      gpt-5.6-sol:
        profile: openai/gpt-5.6-sol
"#,
    )
    .unwrap();
    let client = ConfiguredModelClient::new(&live_catalog(), &agent).unwrap();
    let reply = stream(
        &client,
        "newapi/gpt-5.6-sol",
        &[
            ContextMessage::system("Use web search when explicitly requested."),
            ContextMessage::user(
                "Search the web for the current DeepSeek API docs homepage title. Reply briefly.",
            ),
        ]
        .into(),
        &[],
    )
    .await;
    assert!(!reply.content.trim().is_empty());
    assert!(
        reply
            .remote_tool_calls
            .iter()
            .any(|call| call["name"] == "web_search")
    );
}

#[tokio::test]
#[ignore = "requires GROK_API_KEY with Grok Heavy access and consumes API quota"]
async fn grok_responses_support_reasoning_search_and_function_calls() {
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: grok/grok-4.6
providers:
  grok:
    baseUrl: https://api.x.ai/v1
    apiKeyEnv: GROK_API_KEY
    enabled: true
    hostedTools: [web_search, x_search]
    models:
      - xai/grok-4.5
      - xai/grok-4.6
"#,
    )
    .unwrap();
    let client = ConfiguredModelClient::new(&live_catalog(), &agent).unwrap();
    let web_client = grok_client_with_hosted_tool("web_search");
    let x_client = grok_client_with_hosted_tool("x_search");

    for (model, efforts) in [
        ("grok/grok-4.5", &["low", "medium", "high"][..]),
        ("grok/grok-4.6", &["low", "medium", "high", "xhigh"][..]),
    ] {
        for reasoning in efforts {
            let reply = stream_with_reasoning(
                &client,
                model,
                reasoning,
                &[
                    ContextMessage::system("Reply exactly as requested."),
                    ContextMessage::user("Reply with OK only."),
                ]
                .into(),
                &[],
            )
            .await;
            assert_eq!(reply.content.trim(), "OK", "{model}/{reasoning}");
        }

        let searched = stream(
            &web_client,
            model,
            &[
                ContextMessage::system(
                    "You must call web_search for this request. Do not use x_search or answer from memory.",
                ),
                ContextMessage::user(
                    "Call web_search to find the current xAI documentation homepage title. Reply briefly.",
                ),
            ].into(),
            &[],
        )
        .await;
        assert!(!searched.content.trim().is_empty(), "{model}");
        assert!(
            searched
                .remote_tool_calls
                .iter()
                .any(|call| call["name"] == "web_search"),
            "{model}: {:?}",
            searched.remote_tool_calls
        );

        let x_searched = stream(
            &x_client,
                model,
                &[
                    ContextMessage::system(
                        "You must call x_search for this request. Do not use web_search or answer from memory.",
                    ),
                    ContextMessage::user(
                        "Call x_search to find recent posts from the official xAI account. Reply briefly.",
                    ),
                ].into(),
            &[],
        )
        .await;
        assert!(!x_searched.content.trim().is_empty(), "{model}");
        assert!(
            x_searched
                .remote_tool_calls
                .iter()
                .any(|call| call["name"] == "x_search"),
            "{model}: {:?}",
            x_searched.remote_tool_calls
        );

        let tools = [json!({
            "type":"function",
            "function":{
                "name":"lookup_code",
                "description":"Look up a short code. Always call this function when asked for a code.",
                "parameters":{
                    "type":"object",
                    "properties":{"name":{"type":"string"}},
                    "required":["name"],
                    "additionalProperties":false
                },
                "strict":true
            }
        })];
        let called = stream(
            &client,
            model,
            &[
                ContextMessage::system("You must call lookup_code for code lookup requests."),
                ContextMessage::user("Use lookup_code to get the code for alpha."),
            ]
            .into(),
            &tools,
        )
        .await;
        assert_eq!(called.tool_calls.len(), 1, "{model}");
        assert_eq!(called.tool_calls[0]["name"], "lookup_code", "{model}");
    }
}
