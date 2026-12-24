use std::{sync::Arc, time::Duration};

use dwo_context::{ContentBlock, ContextMessage, MessageContent};
use dwo_model_client::{
    AgentModelConfig, ConfiguredModelClient, ContextConfig, FinishReason, ModelCatalog,
    ModelClient, ModelClientConfig, ModelClientError, ModelSelection, ModelStreamEvent,
};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::oneshot;
use tokio_util::sync::CancellationToken;

async fn one_response_server(response: String) -> (String, oneshot::Receiver<Value>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let (request_tx, request_rx) = oneshot::channel();
    tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let request = read_request(&mut stream).await;
        request_tx.send(request).ok();
        stream.write_all(response.as_bytes()).await.unwrap();
        stream.shutdown().await.unwrap();
    });
    (format!("http://{address}"), request_rx)
}

async fn read_raw_request(stream: &mut TcpStream) -> (String, Vec<u8>) {
    let mut bytes = Vec::new();
    let mut buffer = [0_u8; 4096];
    let (header_end, content_length) = loop {
        let count = stream.read(&mut buffer).await.unwrap();
        assert!(count > 0, "connection closed before HTTP request completed");
        bytes.extend_from_slice(&buffer[..count]);
        if let Some(header_end) = find_bytes(&bytes, b"\r\n\r\n") {
            let headers = String::from_utf8_lossy(&bytes[..header_end]);
            let content_length = headers
                .lines()
                .find_map(|line| {
                    line.to_ascii_lowercase()
                        .strip_prefix("content-length:")
                        .and_then(|value| value.trim().parse::<usize>().ok())
                })
                .unwrap_or_default();
            break (header_end + 4, content_length);
        }
    };
    while bytes.len() < header_end + content_length {
        let count = stream.read(&mut buffer).await.unwrap();
        assert!(count > 0);
        bytes.extend_from_slice(&buffer[..count]);
    }
    (
        String::from_utf8_lossy(&bytes[..header_end]).into_owned(),
        bytes[header_end..header_end + content_length].to_vec(),
    )
}

async fn read_request(stream: &mut TcpStream) -> Value {
    let (_, body) = read_raw_request(stream).await;
    serde_json::from_slice(&body).unwrap()
}

async fn file_ref_server(
    file_id: &str,
    response: String,
) -> (
    String,
    oneshot::Receiver<(String, Vec<u8>)>,
    oneshot::Receiver<Value>,
) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let (upload_tx, upload_rx) = oneshot::channel();
    let (request_tx, request_rx) = oneshot::channel();
    let file_id = file_id.to_string();
    tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let upload = read_raw_request(&mut stream).await;
        upload_tx.send(upload).ok();
        let body = json!({"id": file_id}).to_string();
        let reply = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            body.len(),
            body
        );
        stream.write_all(reply.as_bytes()).await.unwrap();
        stream.shutdown().await.unwrap();

        let (mut stream, _) = listener.accept().await.unwrap();
        let request = read_request(&mut stream).await;
        request_tx.send(request).ok();
        stream.write_all(response.as_bytes()).await.unwrap();
        stream.shutdown().await.unwrap();
    });
    (format!("http://{address}"), upload_rx, request_rx)
}

async fn file_ref_failure_server(response: String) -> (String, oneshot::Receiver<Value>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let (request_tx, request_rx) = oneshot::channel();
    tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let _ = read_raw_request(&mut stream).await;
        let body = "upload rejected";
        let reply = format!(
            "HTTP/1.1 500 Internal Server Error\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            body.len(),
            body
        );
        stream.write_all(reply.as_bytes()).await.unwrap();
        stream.shutdown().await.unwrap();

        let (mut stream, _) = listener.accept().await.unwrap();
        let request = read_request(&mut stream).await;
        request_tx.send(request).ok();
        stream.write_all(response.as_bytes()).await.unwrap();
        stream.shutdown().await.unwrap();
    });
    (format!("http://{address}"), request_rx)
}

fn find_bytes(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack
        .windows(needle.len())
        .position(|window| window == needle)
}

fn catalog() -> &'static str {
    r#"
families:
  test:
    models:
      test-model:
        contextWindowTokens: 100000
        maxOutputTokens: 4096
        capabilities:
          image: true
        reasoning:
          efforts: [off, auto, low, high]
          default: low
          summary: auto
        extraBody:
          extra_body:
            thinking:
              type: enabled
"#
}

fn sample_catalog() -> ModelCatalog {
    ModelCatalog::from_yaml(
        r#"
families:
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
      deepseek-v4.1-flash:
        modelName: DeepSeek V4.1 Flash
        contextWindowTokens: 1000000
        maxOutputTokens: 384000
        capabilities:
          image: true
        reasoning:
          efforts: [low, high, max]
          default: high
  openai:
    models:
      gpt-6.1-sol:
        modelName: GPT 6.1 Sol
        contextWindowTokens: 1050000
        maxOutputTokens: 128000
        capabilities:
          image: true
        reasoning:
          efforts: [low, medium, high, xhigh, max]
          default: medium
          summary: auto
      gpt-5.6-terra:
        modelName: GPT 5.6 Terra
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
      grok-4.6:
        modelName: Grok 4.6
        contextWindowTokens: 500000
        maxOutputTokens: 128000
        capabilities:
          image: true
        reasoning:
          efforts: [low, medium, high, xhigh]
          default: high
          summary: auto
  alibaba:
    models:
      qwen3.8-max:
        modelName: Qwen3.8 Max
        contextWindowTokens: 1000000
        maxOutputTokens: 131072
        capabilities:
          image: true
        reasoning:
          efforts: [low, high, xhigh]
          default: xhigh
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
"#,
    )
    .unwrap()
}

fn agent(endpoint: &str) -> String {
    format!(
        r#"
default:
  model: local/test-model
  reasoning: low
providers:
  local:
    baseUrl: {endpoint}
    enabled: true
    hostedTools: [web_search]
    request:
      requestTimeoutMs: 5000
      streamIdleTimeoutMs: 5000
    extraBody:
      extra_body:
        provider_flag: true
    models:
      Chat:
        modelId: test-model
        profile: test/test-model
        compactionTriggerRatio: 0.8
"#
    )
}

fn agent_with_file_ref(endpoint: &str) -> String {
    format!(
        r#"
default:
  model: local/test-model
  reasoning: low
providers:
  local:
    baseUrl: {endpoint}
    enabled: true
    imageFileUrl: {endpoint}/files
    request:
      requestTimeoutMs: 5000
      streamIdleTimeoutMs: 5000
    models:
      Chat:
        modelId: test-model
        profile: test/test-model
"#
    )
}

fn cache_catalog(family: &str) -> String {
    format!(
        r#"
families:
  {family}:
    models:
      test-model:
        contextWindowTokens: 100000
        maxOutputTokens: 4096
        reasoning:
          efforts: [off, auto, low, high]
          default: low
          summary: auto
"#
    )
}

fn cache_agent_with_key(endpoint: &str, family: &str, prompt_cache_key: Option<&str>) -> String {
    let prompt_cache_key = prompt_cache_key
        .map(|key| format!("    promptCacheKey: {key}\n"))
        .unwrap_or_default();
    format!(
        r#"
default:
  model: local/test-model
  reasoning: low
providers:
  local:
    baseUrl: {endpoint}
    enabled: true
{prompt_cache_key}    models:
      Chat:
        modelId: test-model
        profile: {family}/test-model
"#
    )
}

fn cache_agent(endpoint: &str, family: &str) -> String {
    cache_agent_with_key(endpoint, family, None)
}

fn streamed_response(text: &str) -> String {
    let chunk = json!({
        "type": "response.completed",
        "response": {
            "status": "completed",
            "output": [{
                "type": "message",
                "role": "assistant",
                "content": [{"type": "output_text", "text": text}],
            }],
        },
    })
    .to_string();
    format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\ndata: {chunk}\n\ndata: [DONE]\n\n"
    )
}

#[test]
fn provider_image_file_url_must_be_http_or_https() {
    let agent = r#"
providers:
  local:
    baseUrl: https://example.com/v1
    enabled: true
    imageFileUrl: ftp://example.com/files
"#;
    assert!(AgentModelConfig::from_yaml(agent).is_err());
}

#[tokio::test]
async fn file_ref_uploads_image_once_and_sends_file_id() {
    let (endpoint, upload_rx, request_rx) =
        file_ref_server("file-uploaded", streamed_response("ok")).await;
    let client =
        ConfiguredModelClient::from_yaml(catalog(), &agent_with_file_ref(&endpoint)).unwrap();
    let messages = vec![
        ContextMessage::system("system"),
        ContextMessage::user(MessageContent::blocks(vec![
            ContentBlock::text("what is this"),
            ContentBlock::image("image/png", "aGVsbG8="),
        ])),
    ];
    let reply = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &messages.into(),
            None,
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap();
    assert_eq!(reply.content, "ok");

    let (headers, upload_body) = upload_rx.await.unwrap();
    assert!(headers.starts_with("POST /files"));
    let upload_body = String::from_utf8_lossy(&upload_body);
    assert!(upload_body.contains("hello"));
    assert!(upload_body.contains("user_data"));

    let request = request_rx.await.unwrap();
    assert_eq!(request["input"][1]["content"][1]["type"], "input_image");
    assert_eq!(
        request["input"][1]["content"][1]["file_id"],
        "file-uploaded"
    );
    assert!(request["input"][1]["content"][1].get("image_url").is_none());
}

#[tokio::test]
async fn file_ref_upload_failure_falls_back_to_inline_image() {
    let (endpoint, request_rx) = file_ref_failure_server(streamed_response("ok")).await;
    let client =
        ConfiguredModelClient::from_yaml(catalog(), &agent_with_file_ref(&endpoint)).unwrap();
    let messages = vec![
        ContextMessage::system("system"),
        ContextMessage::user(MessageContent::blocks(vec![
            ContentBlock::text("what is this"),
            ContentBlock::image("image/png", "aGVsbG8="),
        ])),
    ];
    let (event_tx, mut event_rx) = tokio::sync::mpsc::channel(8);
    let reply = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &messages.into(),
            None,
            Some(event_tx),
            CancellationToken::new(),
        )
        .await
        .unwrap();
    assert_eq!(reply.content, "ok");

    let request = request_rx.await.unwrap();
    let image = &request["input"][1]["content"][1];
    assert_eq!(image["type"], "input_image");
    assert!(
        image["image_url"]
            .as_str()
            .is_some_and(|url| url.starts_with("data:image/png;base64,"))
    );
    assert!(image.get("file_id").is_none());
    let notice = event_rx.recv().await.unwrap();
    match notice {
        ModelStreamEvent::Notice(notice) => {
            assert_eq!(notice.category, "image_file_ref_fallback");
            assert_eq!(notice.data["count"], 1);
        }
        other => panic!("expected notice, got {other:?}"),
    }
}

#[tokio::test]
async fn hosted_search_keeps_its_start_position_when_completion_is_delayed() {
    let first = json!({"type":"message", "content":[{"type":"output_text", "text":"先查🔎"}]});
    let search = json!({"type":"web_search_call", "id":"ws1", "status":"completed"});
    let last = json!({"type":"message", "content":[{"type":"output_text", "text":"结论"}]});
    let chunks = [
        json!({"type":"response.output_text.delta", "delta":"先查🔎"}),
        json!({"type":"response.output_item.done", "output_index":0, "item":first}),
        json!({"type":"response.output_item.added", "output_index":1,
            "item":{"type":"web_search_call", "id":"ws1", "status":"in_progress"}}),
        json!({"type":"response.output_text.delta", "delta":"结论"}),
        json!({"type":"response.output_item.done", "output_index":2, "item":last}),
        json!({"type":"response.output_item.done", "output_index":1, "item":search}),
        json!({"type":"response.completed", "response":{"output":[first, search, last]}}),
    ];
    let sse = chunks
        .iter()
        .map(|chunk| format!("data: {chunk}\n\n"))
        .collect::<String>();
    let (endpoint, _request_rx) = one_response_server(format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{sse}"
    ))
    .await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    let (tx, mut rx) = tokio::sync::mpsc::channel(64);
    let reply = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &dwo_context::ContextMessages::from(vec![
                ContextMessage::system("system prompt"),
                ContextMessage::user("search"),
            ]),
            None,
            Some(tx),
            CancellationToken::new(),
        )
        .await
        .unwrap();
    let mut hosted = None;
    while let Some(event) = rx.recv().await {
        if let ModelStreamEvent::ToolCall(call) = event {
            hosted = Some(call);
        }
    }
    assert_eq!(hosted.unwrap().raw_input["_dwo_text_offset"], 4);
    assert_eq!(
        reply.remote_tool_calls[0]["arguments"]["_dwo_text_offset"],
        4
    );
    assert_eq!(reply.content, "先查🔎结论");
}

#[tokio::test]
async fn hosted_search_captures_interleaved_reasoning_offsets_during_stream_and_merged_output() {
    let ws1 =
        json!({"type":"web_search_call", "id":"ws1", "kind":"deep_search", "status":"completed"});
    let ws2 =
        json!({"type":"web_search_call", "id":"ws2", "kind":"deep_search", "status":"completed"});
    let merged_reasoning = json!({
        "type":"reasoning",
        "content":[{"type":"reasoning_text", "text":"第一段🔎\n\n第二段\n\n第三段"}]
    });
    let msg = json!({"type":"message", "content":[{"type":"output_text", "text":"最终回答"}]});
    let chunks = [
        json!({"type":"response.reasoning_text.delta", "item_id":"rs1", "output_index":0, "content_index":0, "delta":"第一段🔎"}),
        json!({"type":"response.output_item.added", "output_index":1,
            "item":{"type":"web_search_call", "id":"ws1", "kind":"deep_search", "status":"in_progress"}}),
        json!({"type":"response.output_item.done", "output_index":1, "item":ws1}),
        json!({"type":"response.reasoning_text.delta", "item_id":"rs2", "output_index":2, "content_index":0, "delta":"第二段"}),
        json!({"type":"response.output_item.added", "output_index":3,
            "item":{"type":"web_search_call", "id":"ws2", "kind":"deep_search", "status":"in_progress"}}),
        json!({"type":"response.output_item.done", "output_index":3, "item":ws2}),
        json!({"type":"response.reasoning_text.delta", "item_id":"rs3", "output_index":4, "content_index":0, "delta":"第三段"}),
        json!({"type":"response.output_text.delta", "delta":"最终回答"}),
        // Even if the provider collapses all reasoning into a single output item
        // ahead of the search calls in `response.completed`, stream offsets preserve
        // the true chronological cut points.
        json!({"type":"response.completed", "response":{"output":[merged_reasoning, ws1, ws2, msg]}}),
    ];
    let sse = chunks
        .iter()
        .map(|chunk| format!("data: {chunk}\n\n"))
        .collect::<String>();
    let (endpoint, _request_rx) = one_response_server(format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{sse}"
    ))
    .await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    let (tx, mut rx) = tokio::sync::mpsc::channel(64);
    let reply = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: Some("low".to_string()),
            },
            &dwo_context::ContextMessages::from(vec![
                ContextMessage::system("system prompt"),
                ContextMessage::user("search"),
            ]),
            None,
            Some(tx),
            CancellationToken::new(),
        )
        .await
        .unwrap();
    let mut streamed_calls = Vec::new();
    while let Some(event) = rx.recv().await {
        if let ModelStreamEvent::ToolCall(call) = event {
            streamed_calls.push(call);
        }
    }
    assert_eq!(streamed_calls.len(), 2);
    assert_eq!(streamed_calls[0].raw_input["_dwo_reasoning_offset"], 5);
    assert_eq!(streamed_calls[1].raw_input["_dwo_reasoning_offset"], 10);
    assert_eq!(
        reply.remote_tool_calls[0]["arguments"]["_dwo_reasoning_offset"],
        5
    );
    assert_eq!(
        reply.remote_tool_calls[1]["arguments"]["_dwo_reasoning_offset"],
        10
    );
    assert_eq!(reply.content, "最终回答");
    assert_eq!(reply.output_items, vec![merged_reasoning, ws1, ws2, msg]);
}

#[tokio::test]
async fn stream_duration_excludes_ttft_and_hosted_tool_pauses() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let ws_done = json!({
        "type": "web_search_call",
        "id": "ws1",
        "kind": "deep_search",
        "status": "completed"
    });
    let msg_done = json!({
        "type": "message",
        "id": "msg1",
        "role": "assistant",
        "status": "completed",
        "content": [{"type": "output_text", "text": "hello world", "annotations": []}]
    });
    let completed = json!({
        "type": "response.completed",
        "response": {
            "output": [ws_done, msg_done],
            "usage": {"input_tokens": 100, "output_tokens": 40, "total_tokens": 140}
        }
    });
    tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let _ = read_request(&mut stream).await;
        stream
            .write_all(
                b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n",
            )
            .await
            .unwrap();
        async fn send(stream: &mut TcpStream, value: Value) {
            let frame = format!("data: {value}\n\n");
            stream.write_all(frame.as_bytes()).await.unwrap();
            stream.flush().await.unwrap();
        }
        send(&mut stream, json!({"type": "response.created"})).await;
        // Prefill / TTFT wait before the first token arrives (must be excluded).
        tokio::time::sleep(std::time::Duration::from_millis(200)).await;
        // Active stream segment 1 (~70ms).
        send(
            &mut stream,
            json!({"type": "response.reasoning_text.delta", "item_id": "rs1", "output_index": 0, "content_index": 0, "delta": "先想"}),
        )
        .await;
        tokio::time::sleep(std::time::Duration::from_millis(70)).await;
        // Hosted tool execution + post-tool re-prefill (must be excluded).
        send(
            &mut stream,
            json!({"type": "response.output_item.added", "output_index": 1, "item": {"type": "web_search_call", "id": "ws1", "status": "in_progress"}}),
        )
        .await;
        tokio::time::sleep(std::time::Duration::from_millis(120)).await;
        send(
            &mut stream,
            json!({"type": "response.output_item.done", "output_index": 1, "item": {"type": "web_search_call", "id": "ws1", "status": "completed"}}),
        )
        .await;
        tokio::time::sleep(std::time::Duration::from_millis(80)).await;
        // Active stream segment 2 (~70ms).
        send(
            &mut stream,
            json!({"type": "response.output_text.delta", "delta": "hello "}),
        )
        .await;
        tokio::time::sleep(std::time::Duration::from_millis(70)).await;
        send(
            &mut stream,
            json!({"type": "response.output_text.delta", "delta": "world"}),
        )
        .await;
        send(&mut stream, completed).await;
        stream.shutdown().await.unwrap();
    });

    let client =
        ConfiguredModelClient::from_yaml(catalog(), &agent(&format!("http://{address}"))).unwrap();
    let started = std::time::Instant::now();
    let reply = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: Some("low".to_string()),
            },
            &dwo_context::ContextMessages::from(vec![
                ContextMessage::system("system prompt"),
                ContextMessage::user("hi"),
            ]),
            None,
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap();
    let wall_ms = started.elapsed().as_millis() as u64;
    let stream_ms = reply
        .stream_duration_ms
        .expect("streamed reply should record active stream duration");
    assert!(
        stream_ms >= 100,
        "expected active stream duration >= 100ms, got {stream_ms}ms (wall {wall_ms}ms)"
    );
    assert!(
        stream_ms + 250 < wall_ms,
        "expected TTFT + hosted-tool pauses to be excluded: stream={stream_ms}ms wall={wall_ms}ms"
    );
}

#[tokio::test]
async fn streaming_citation_repro_distinguishes_marker_from_short_final_frame() {
    let prefix = "A2UI is not an extension of Markdown.";
    let middle = "In the product, an AssistantTurn may interleave text and surfaces.";
    let tail = " Tool, questionnaire and channel integration.";
    let short = format!("{prefix}{tail}");

    for marker in ["", "\u{e200}cite\u{e202}turn123search0\u{e201}"] {
        let long = format!("{prefix}{marker}\n\n{middle}{tail}");
        for shrink_final in [false, true] {
            let final_text = if shrink_final { &short } else { &long };
            let message = |text: &str| {
                json!({"type":"message","id":"msg-1","role":"assistant","status":"completed",
                    "content":[{"type":"output_text","text":text,"annotations":[]}]})
            };
            let search = json!({"type":"web_search_call","id":"search-1","status":"completed"});
            let mut frames =
                vec![json!({"type":"response.output_item.done","output_index":0,"item":search})];
            for delta in [prefix, marker, "\n\n", middle, tail] {
                if !delta.is_empty() {
                    frames.push(
                        json!({"type":"response.output_text.delta","item_id":"msg-1",
                        "output_index":1,"content_index":0,"delta":delta}),
                    );
                }
            }
            frames.extend([
                json!({"type":"response.output_text.done","item_id":"msg-1","output_index":1,
                    "content_index":0,"text":long}),
                json!({"type":"response.output_item.done","output_index":1,"item":message(&long)}),
                json!({"type":"response.completed","response":{"status":"completed",
                    "output":[search,message(final_text)]}}),
            ]);
            let sse = frames
                .iter()
                .map(|frame| format!("data: {frame}\n\n"))
                .collect::<String>();
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{sse}"
            );
            let (endpoint, _request_rx) = one_response_server(response).await;
            let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
            let (events_tx, mut events_rx) = tokio::sync::mpsc::channel(64);
            let reply = client
                .request(
                    ModelSelection {
                        model: "local/test-model".to_string(),
                        reasoning: None,
                    },
                    &dwo_context::ContextMessages::from(vec![
                        ContextMessage::system("Answer the user's question."),
                        ContextMessage::user("Compare A2UI and Markdown."),
                    ]),
                    None,
                    Some(events_tx),
                    CancellationToken::new(),
                )
                .await
                .unwrap();
            let mut streamed = String::new();
            while let Ok(event) = events_rx.try_recv() {
                if let ModelStreamEvent::TextDelta(delta) = event {
                    streamed.push_str(&delta);
                }
            }
            assert_eq!(streamed, long);
            assert_eq!(&reply.content, final_text);
            assert_eq!(streamed != reply.content, shrink_final);
        }
    }
}

#[tokio::test]
async fn streaming_turn_emits_deltas_and_assembles_tool_calls() {
    let chunks = [
        json!({"type":"response.reasoning_summary_text.delta","item_id":"reason-1","output_index":0,"summary_index":0,"delta":"think "}).to_string(),
        json!({"type":"response.reasoning_summary_text.delta","item_id":"reason-1","output_index":0,"summary_index":0,"delta":"more"}).to_string(),
        json!({"type":"response.reasoning_summary_text.delta","item_id":"reason-1","output_index":0,"summary_index":1,"delta":"next"}).to_string(),
        json!({"type":"response.output_text.delta","delta":"working"}).to_string(),
        json!({"type":"response.output_item.added","output_index":0,"item":{"type":"file_search_call","id":"fs-1","status":"in_progress"}}).to_string(),
        json!({"type":"response.file_search_call.searching","output_index":0,"item_id":"fs-1"}).to_string(),
        json!({"type":"response.file_search_call.completed","output_index":0,"item_id":"fs-1"}).to_string(),
        json!({"type":"response.output_item.done","output_index":0,"item":{"type":"file_search_call","id":"fs-1","status":"completed","results":[]}}).to_string(),
        json!({"type":"response.output_item.added","output_index":1,"item":{"type":"function_call","call_id":"call-1","name":"terminal","arguments":""}}).to_string(),
        json!({"type":"response.function_call_arguments.delta","output_index":1,"delta":"{\"action\":\"run\",\"comm"}).to_string(),
        json!({"type":"response.function_call_arguments.delta","output_index":1,"delta":"and\":\"echo hi\"}"}).to_string(),
        json!({"type":"response.function_call_arguments.done","output_index":1,"arguments":"{\"action\":\"run\",\"command\":\"echo hi\"}"}).to_string(),
        json!({"type":"response.output_item.done","output_index":1,"item":{"type":"function_call","call_id":"call-1","name":"terminal","arguments":"{\"action\":\"run\",\"command\":\"echo hi\"}"}}).to_string(),
        json!({"type":"response.completed","response":{"status":"completed","output":[{"type":"reasoning","summary":[{"type":"summary_text","text":"think more"},{"type":"summary_text","text":"next"}]},{"type":"file_search_call","id":"fs-1","status":"completed","results":[]},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"working"}]},{"type":"function_call","call_id":"call-1","name":"terminal","arguments":"{\"action\":\"run\",\"command\":\"echo hi\"}"}],"usage":{"input_tokens":10,"output_tokens":4,"total_tokens":14}}}).to_string(),
    ];
    let sse = chunks
        .iter()
        .map(|chunk| format!("data: {chunk}\n\n"))
        .collect::<String>()
        + "data: [DONE]\n\n";
    let response = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{sse}"
    );
    let (endpoint, request_rx) = one_response_server(response).await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    let limits = client.model_limits("local/test-model").unwrap();
    assert_eq!(limits.context_window_tokens, 100_000);
    assert_eq!(limits.max_output_tokens, 4_096);
    assert_eq!(limits.max_input_tokens, 95_904);
    assert_eq!(limits.compact_trigger_tokens, 76_723);
    assert_eq!(client.default_model(), Some("local/test-model"));
    assert!(client.supports_image_input("local/test-model").unwrap());
    let (events_tx, mut events_rx) = tokio::sync::mpsc::channel(64);
    let messages = dwo_context::ContextMessages::from(vec![
        ContextMessage::system("system prompt"),
        ContextMessage::user(MessageContent::blocks(vec![
            ContentBlock::text("hello"),
            ContentBlock::image("image/png", "aGVsbG8="),
        ])),
    ]);
    let tools = vec![json!({"type":"function","function":{"name":"terminal"}})];
    let cancellation = CancellationToken::new();
    let reply = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: Some("low".to_string()),
            },
            &messages,
            Some(&tools),
            Some(events_tx),
            cancellation,
        )
        .await
        .unwrap();

    assert_eq!(
        events_rx.recv().await.unwrap(),
        ModelStreamEvent::ReasoningDelta("think ".to_string())
    );
    assert_eq!(
        events_rx.recv().await.unwrap(),
        ModelStreamEvent::ReasoningDelta("more".to_string())
    );
    assert_eq!(
        events_rx.recv().await.unwrap(),
        ModelStreamEvent::ReasoningDelta("\n\n".to_string())
    );
    assert_eq!(
        events_rx.recv().await.unwrap(),
        ModelStreamEvent::ReasoningDelta("next".to_string())
    );
    assert_eq!(
        events_rx.recv().await.unwrap(),
        ModelStreamEvent::TextDelta("working".to_string())
    );
    let ModelStreamEvent::ToolCall(hosted) = events_rx.recv().await.unwrap() else {
        panic!("expected completed hosted tool call");
    };
    assert_eq!(hosted.tool_call_id, "fs-1");
    assert_eq!(hosted.tool_name, "file_search");
    assert_eq!(hosted.status, "completed");
    assert_eq!(hosted.raw_input["results"], json!([]));
    assert_eq!(hosted.raw_input["_dwo_text_offset"], 7);
    let ModelStreamEvent::ToolCall(started) = events_rx.recv().await.unwrap() else {
        panic!("expected streamed tool call start");
    };
    assert_eq!(started.tool_call_id, "call-1");
    assert_eq!(started.status, "pending");
    assert_eq!(started.raw_input["command"], "echo hi");
    assert!(events_rx.try_recv().is_err());
    assert_eq!(reply.content, "working");
    assert_eq!(reply.reasoning.as_deref(), Some("think more\n\nnext"));
    assert_eq!(reply.reasoning_content, None);
    assert_eq!(reply.finish_reason, FinishReason::ToolCalls);
    assert_eq!(reply.tool_calls[0]["id"], "call-1");
    assert_eq!(reply.tool_calls[0]["name"], "terminal");
    assert_eq!(reply.tool_calls[0]["arguments"]["command"], "echo hi");
    assert_eq!(reply.remote_tool_calls[0]["id"], "fs-1");
    assert_eq!(reply.usage.total_tokens, 14);

    let request = request_rx.await.unwrap();
    assert_eq!(request["stream"], true);
    assert_eq!(request["model"], "test-model");
    assert_eq!(request["max_output_tokens"], 4096);
    assert_eq!(request["input"][0]["role"], "system");
    assert_eq!(request["input"][1]["content"][0]["type"], "input_text");
    assert_eq!(
        request["input"][1]["content"][1]["image_url"],
        "data:image/png;base64,aGVsbG8="
    );
    assert_eq!(request["tools"].as_array().unwrap().len(), 2);
    assert_eq!(request["tools"][0]["type"], "web_search");
    assert_eq!(request["tools"][1]["name"], "terminal");
    assert_eq!(request["reasoning"]["effort"], "low");
    assert_eq!(request["reasoning"]["summary"], "auto");
    assert_eq!(request["extra_body"]["provider_flag"], true);
    assert_eq!(request["extra_body"]["thinking"]["type"], "enabled");
}

#[tokio::test]
async fn builtin_tencent_hy4_uses_streaming_responses_and_local_tools() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let (request_tx, request_rx) = oneshot::channel();
    tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let (headers, body) = read_raw_request(&mut stream).await;
        request_tx
            .send((headers, serde_json::from_slice::<Value>(&body).unwrap()))
            .ok();
        stream
            .write_all(streamed_response("done").as_bytes())
            .await
            .unwrap();
        stream.shutdown().await.unwrap();
    });

    let endpoint = format!("http://{address}");
    let agent = AgentModelConfig::from_yaml(&format!(
        r#"
default:
  model: tencent/hy4
providers:
  tencent:
    baseUrl: {endpoint}/v1
    apiKey: local-test-token
    enabled: true
    models:
      - tencent/hy4
"#
    ))
    .unwrap();
    let client = ConfiguredModelClient::new(&sample_catalog(), &agent).unwrap();
    let limits = client.model_limits("tencent/hy4").unwrap();
    assert_eq!(limits.context_window_tokens, 1_048_576);
    assert_eq!(limits.max_output_tokens, 65_536);
    assert_eq!(limits.max_input_tokens, 983_040);
    assert!(client.supports_image_input("tencent/hy4").unwrap());
    assert_eq!(
        client.reasoning_modes("tencent/hy4").unwrap(),
        vec!["off", "high"]
    );

    let messages = dwo_context::ContextMessages::from([
        ContextMessage::system("You are a helpful assistant."),
        ContextMessage::user("你好"),
    ]);
    let tools = [json!({
        "type": "function",
        "function": {
            "name": "lookup",
            "description": "Look up a value.",
            "parameters": {
                "type": "object",
                "properties": {},
                "additionalProperties": false
            }
        }
    })];
    let reply = client
        .request(
            ModelSelection {
                model: "tencent/hy4".to_string(),
                reasoning: None,
            },
            &messages,
            Some(&tools),
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap();
    assert_eq!(reply.content, "done");

    let (headers, request) = request_rx.await.unwrap();
    assert!(headers.starts_with("POST /v1/responses "));
    assert!(
        headers
            .to_ascii_lowercase()
            .contains("authorization: bearer local-test-token")
    );
    assert_eq!(request["model"], "hy4");
    assert_eq!(request["stream"], true);
    assert_eq!(request["max_output_tokens"], 65_536);
    assert_eq!(request["input"][0]["role"], "system");
    assert_eq!(request["input"][1]["content"][0]["text"], "你好");
    assert_eq!(request["tools"][0]["type"], "function");
    assert_eq!(request["tools"][0]["name"], "lookup");
    assert_eq!(request["reasoning"]["effort"], "high");
}

#[tokio::test]
async fn streaming_turn_preserves_plaintext_reasoning_content() {
    let chunks = [
        json!({"type":"response.reasoning_text.delta","item_id":"reason-1","output_index":0,"content_index":0,"delta":"inspect "}).to_string(),
        json!({"type":"response.reasoning_text.delta","item_id":"reason-1","output_index":0,"content_index":0,"delta":"files"}).to_string(),
        json!({"type":"response.output_text.delta","delta":"done"}).to_string(),
        json!({"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"done"}]}],"usage":{"input_tokens":3,"output_tokens":2,"total_tokens":5}}}).to_string(),
    ];
    let sse = chunks
        .iter()
        .map(|chunk| format!("data: {chunk}\n\n"))
        .collect::<String>()
        + "data: [DONE]\n\n";
    let response = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{sse}"
    );
    let (endpoint, _request_rx) = one_response_server(response).await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    let (events_tx, mut events_rx) = tokio::sync::mpsc::channel(64);
    let messages = dwo_context::ContextMessages::from([
        ContextMessage::system("system prompt"),
        ContextMessage::user("inspect"),
    ]);
    let reply = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: Some("low".to_string()),
            },
            &messages,
            Some(&[]),
            Some(events_tx),
            CancellationToken::new(),
        )
        .await
        .unwrap();

    assert_eq!(
        events_rx.recv().await.unwrap(),
        ModelStreamEvent::ReasoningDelta("inspect ".to_string())
    );
    assert_eq!(
        events_rx.recv().await.unwrap(),
        ModelStreamEvent::ReasoningDelta("files".to_string())
    );
    assert_eq!(reply.reasoning, None);
    assert_eq!(reply.reasoning_content.as_deref(), Some("inspect files"));
    assert_eq!(
        reply.transcript_reasoning().as_deref(),
        Some("inspect files")
    );
    let output = reply.context_output_items();
    assert_eq!(output.len(), 2);
    assert_eq!(output[0]["type"], "reasoning");
    assert_eq!(output[0]["content"][0]["text"], "inspect files");
    assert_eq!(output[1]["type"], "message");
}

#[tokio::test]
async fn completed_stream_restores_reasoning_in_order_without_replaying_extra_calls() {
    let call = json!({"type":"function_call","call_id":"c","name":"terminal","arguments":"{}"});
    let native = json!({
        "type":"reasoning","id":"r1","status":"completed",
        "content":[{"type":"reasoning_text","text":"完整正文"}],
        "summary":[], "encrypted_content":"opaque"
    });
    let msg =
        json!({"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]});
    let events = [
        json!({"type":"response.reasoning_text.delta","output_index":0,"content_index":0,"delta":"完整"}),
        json!({"type":"response.output_item.done","output_index":0,"item":native}),
        json!({"type":"response.output_item.done","output_index":1,"item":call}),
        json!({"type":"response.reasoning_summary_text.delta","output_index":2,"summary_index":0,"delta":"第一"}),
        json!({"type":"response.reasoning_summary_text.delta","output_index":2,"summary_index":0,"delta":"段"}),
        json!({"type":"response.reasoning_summary_text.delta","output_index":2,"summary_index":1,"delta":"第二段"}),
        json!({"type":"response.reasoning_text.delta","output_index":2,"content_index":0,"delta":"🔎检查"}),
        json!({"type":"response.output_item.done","output_index":4,
            "item":{"type":"function_call","call_id":"discard","name":"terminal","arguments":"{}"}}),
        json!({"type":"response.completed","response":{"output":[call,msg]}}),
    ];
    let reply = reasoning_stream_request(&events).await.unwrap();
    assert_eq!(
        reply.transcript_reasoning().as_deref(),
        Some("完整正文\n\n🔎检查")
    );
    assert_eq!(reply.reasoning.as_deref(), Some("第一段\n\n第二段"));
    assert_eq!(reply.tool_calls.len(), 1);
    assert_eq!(
        reply.context_output_items(),
        vec![
            native,
            call,
            json!({
                "type":"reasoning",
                "content":[{"type":"reasoning_text","text":"🔎检查"}],
                "summary":[{"type":"summary_text","text":"第一段"},{"type":"summary_text","text":"第二段"}]
            }),
            msg
        ]
    );
}

async fn reasoning_stream_request(
    events: &[Value],
) -> Result<dwo_model_client::ModelReply, ModelClientError> {
    let sse: String = events.iter().map(|e| format!("data: {e}\n\n")).collect();
    let (endpoint, _request_rx) = one_response_server(format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{sse}"
    ))
    .await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    client
        .request(
            ModelSelection {
                model: "local/test-model".into(),
                reasoning: None,
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("test"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
        )
        .await
}

#[tokio::test]
async fn reasoning_item_done_does_not_commit_an_interrupted_response() {
    let done = json!({"type":"response.output_item.done","output_index":0,
        "item":{"type":"reasoning","content":[{"type":"reasoning_text","text":"partial"}]}});
    assert!(matches!(
        reasoning_stream_request(std::slice::from_ref(&done)).await,
        Err(ModelClientError::StreamInterrupted { .. })
    ));
    for (event, status) in [
        ("response.incomplete", "incomplete"),
        ("response.completed", "incomplete"),
    ] {
        let reply = reasoning_stream_request(&[
            done.clone(),
            json!({"type":event,"response":{"status":status,"output":[]}}),
        ])
        .await
        .unwrap();
        assert_eq!(reply.finish_reason, FinishReason::Length);
        assert!(reply.context_output_items().is_empty());
    }
}

#[tokio::test]
async fn streamed_function_call_waits_for_complete_output_item_without_arguments_done() {
    let chunks = [
        json!({"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","call_id":"call-1","name":"terminal","arguments":""}}).to_string(),
        json!({"type":"response.function_call_arguments.delta","output_index":0,"delta":"{\"command\":\"echo hi\"}"}).to_string(),
        json!({"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","call_id":"call-1","name":"terminal","arguments":"{\"command\":\"echo hi\"}"}}).to_string(),
        json!({"type":"response.completed","response":{"status":"completed","output":[{"type":"function_call","call_id":"call-1","name":"terminal","arguments":"{\"command\":\"echo hi\"}"}],"usage":{"input_tokens":1,"output_tokens":1,"total_tokens":2}}}).to_string(),
    ];
    let sse = chunks
        .iter()
        .map(|chunk| format!("data: {chunk}\n\n"))
        .collect::<String>()
        + "data: [DONE]\n\n";
    let response = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{sse}"
    );
    let (endpoint, _request_rx) = one_response_server(response).await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    let (events_tx, mut events_rx) = tokio::sync::mpsc::channel(64);

    let reply = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &[
                ContextMessage::system("system prompt"),
                ContextMessage::user("run it"),
            ]
            .into(),
            Some(&[json!({"type":"function","function":{"name":"terminal"}})]),
            Some(events_tx),
            CancellationToken::new(),
        )
        .await
        .unwrap();

    let ModelStreamEvent::ToolCall(call) = events_rx.recv().await.unwrap() else {
        panic!("expected complete streamed tool call");
    };
    assert_eq!(call.tool_call_id, "call-1");
    assert_eq!(call.raw_input["command"], "echo hi");
    assert!(events_rx.try_recv().is_err());
    assert_eq!(reply.tool_calls[0]["arguments"]["command"], "echo hi");
}

#[tokio::test]
async fn tool_less_request_streams_without_tools() {
    let chunks = [
        json!({"type":"response.output_text.delta","delta":"summary "}).to_string(),
        json!({"type":"response.output_text.delta","delta":"text"}).to_string(),
        json!({"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"summary text"}]}],"usage":{"input_tokens":20,"output_tokens":3,"total_tokens":23}}}).to_string(),
    ];
    let sse = chunks
        .iter()
        .map(|chunk| format!("data: {chunk}\n\n"))
        .collect::<String>()
        + "data: [DONE]\n\n";
    let response = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{sse}"
    );
    let (endpoint, request_rx) = one_response_server(response).await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    let messages = dwo_context::ContextMessages::from(vec![
        ContextMessage::system("compact instruction"),
        ContextMessage::user("history"),
    ]);
    let reply = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &messages,
            None,
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap();
    assert_eq!(reply.content, "summary text");
    assert_eq!(reply.usage.total_tokens, 23);

    let request = request_rx.await.unwrap();
    assert_eq!(request["stream"], true);
    assert!(request.get("tools").is_none());
    assert_eq!(
        request["input"][0]["content"][0]["text"],
        "compact instruction"
    );
    assert_eq!(request["input"][1]["content"][0]["text"], "history");
}

#[tokio::test]
async fn auto_reasoning_omits_effort_but_keeps_model_summary() {
    let (endpoint, request_rx) = one_response_server(streamed_response("done")).await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: Some("auto".to_string()),
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("hello"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap();

    let request = request_rx.await.unwrap();
    assert!(request["reasoning"].get("effort").is_none());
    assert_eq!(request["reasoning"]["summary"], "auto");
}

#[tokio::test]
async fn off_reasoning_maps_to_none_and_keeps_model_summary() {
    let (endpoint, request_rx) = one_response_server(streamed_response("done")).await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: Some("off".to_string()),
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("hello"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap();

    let request = request_rx.await.unwrap();
    assert_eq!(request["reasoning"]["effort"], "none");
    assert_eq!(request["reasoning"]["summary"], "auto");
}

#[tokio::test]
async fn responses_always_uses_max_output_tokens() {
    let (endpoint, request_rx) = one_response_server(streamed_response("done")).await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("hello"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap();

    let request = request_rx.await.unwrap();
    assert_eq!(request["max_output_tokens"], 4096);
    assert!(request.get("max_tokens").is_none());
    assert!(request.get("max_completion_tokens").is_none());
}

#[tokio::test]
async fn cancellation_interrupts_an_in_flight_request() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let (mut stream, _) = listener.accept().await.unwrap();
        let _ = read_request(&mut stream).await;
        tokio::time::sleep(Duration::from_secs(5)).await;
    });
    let client =
        ConfiguredModelClient::from_yaml(catalog(), &agent(&format!("http://{address}"))).unwrap();
    let cancellation = CancellationToken::new();
    let cancel = cancellation.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(50)).await;
        cancel.cancel();
    });
    let messages = dwo_context::ContextMessages::from(vec![
        ContextMessage::system("system"),
        ContextMessage::user("hello"),
    ]);
    let error = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &messages,
            Some(&[]),
            None,
            cancellation,
        )
        .await
        .unwrap_err();
    assert!(matches!(error, ModelClientError::Cancelled));
}

#[test]
fn config_rejects_reserved_extra_body_overrides() {
    let invalid = r#"
families:
  local:
    models:
      test:
        contextWindowTokens: 100000
        maxOutputTokens: 4096
        extraBody:
          input: []
"#;
    let error = ModelCatalog::from_yaml(invalid).unwrap_err();
    assert!(error.to_string().contains("reserved field input"));
}

#[test]
fn provider_resolves_endpoint_tools_image_file_url_and_context_policy() {
    let catalog = sample_catalog();
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: deepseek/deepseek-v4-pro
  reasoning: high
providers:
  deepseek:
    baseUrl: https://api.deepseek.com
    apiKeyEnv: DEEPSEEK_API_KEY
    enabled: true
    hostedTools: [deepseek_web_search, deepseek_read_url]
    imageFileUrl: https://api.deepseek.com/files
    models:
      DeepSeek V4 Pro:
        modelId: deepseek-v4-pro
        profile: deepseek/deepseek-v4-pro
      DeepSeek V4.1 Flash:
        modelId: deepseek-v4.1-flash
        profile: deepseek/deepseek-v4.1-flash
"#,
    )
    .unwrap();
    let resolved = ModelClientConfig::resolve_with_secret_loader(
        &catalog,
        &agent,
        &ContextConfig {
            compaction_trigger_ratio: 0.5,
            ..ContextConfig::default()
        },
        |_, _| Ok(None),
    )
    .unwrap();

    assert_eq!(resolved.providers.len(), 1);
    assert_eq!(
        resolved.providers["deepseek"].base_url,
        "https://api.deepseek.com"
    );
    assert_eq!(
        resolved.default_model.as_deref(),
        Some("deepseek/deepseek-v4-pro")
    );
    assert_eq!(resolved.default_reasoning.as_deref(), Some("high"));
    let model = &resolved.models["deepseek/deepseek-v4-pro"];
    assert_eq!(model.model_name, "DeepSeek V4 Pro");
    assert_eq!(model.max_input_tokens().unwrap(), 616_000);
    assert_eq!(model.compaction_trigger_ratio, 0.5);
    assert_eq!(model.hosted_tools.len(), 2);
    assert_eq!(
        model.image_file_url.as_deref(),
        Some("https://api.deepseek.com/files")
    );
}

#[test]
fn subagent_model_defaults_resolve_and_validate() {
    let catalog = sample_catalog();
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: deepseek/deepseek-v4-pro
  reasoning: max
subagent:
  model: deepseek/deepseek-v4.1-flash
  reasoning: low
providers:
  deepseek:
    baseUrl: https://api.deepseek.com
    apiKeyEnv: DEEPSEEK_API_KEY
    enabled: true
    models:
      - deepseek/deepseek-v4-pro
      - deepseek/deepseek-v4.1-flash
"#,
    )
    .unwrap();
    let resolved = ModelClientConfig::resolve(&catalog, &agent).unwrap();
    let subagent = resolved.subagent.expect("subagent defaults resolved");
    assert_eq!(subagent.model, "deepseek/deepseek-v4.1-flash");
    assert_eq!(subagent.reasoning.as_deref(), Some("low"));

    // Without `subagent` new subsessions keep inheriting their parent.
    let inheriting = AgentModelConfig::from_yaml(
        r#"
default:
  model: deepseek/deepseek-v4-pro
providers:
  deepseek:
    baseUrl: https://api.deepseek.com
    enabled: true
    models:
      - deepseek/deepseek-v4-pro
"#,
    )
    .unwrap();
    assert!(
        ModelClientConfig::resolve(&catalog, &inheriting)
            .unwrap()
            .subagent
            .is_none()
    );

    let unknown = AgentModelConfig::from_yaml(
        r#"
default:
  model: deepseek/deepseek-v4-pro
subagent:
  model: deepseek/deepseek-v9
providers:
  deepseek:
    baseUrl: https://api.deepseek.com
    enabled: true
    models:
      - deepseek/deepseek-v4-pro
"#,
    )
    .unwrap();
    let error = ModelClientConfig::resolve(&catalog, &unknown).unwrap_err();
    assert!(error.to_string().contains("model.subagent.model"));

    let unsupported = AgentModelConfig::from_yaml(
        r#"
default:
  model: deepseek/deepseek-v4-pro
subagent:
  model: deepseek/deepseek-v4.1-flash
  reasoning: xhigh
providers:
  deepseek:
    baseUrl: https://api.deepseek.com
    enabled: true
    models:
      - deepseek/deepseek-v4-pro
      - deepseek/deepseek-v4.1-flash
"#,
    )
    .unwrap();
    let error = ModelClientConfig::resolve(&catalog, &unsupported).unwrap_err();
    assert!(
        error
            .to_string()
            .contains("does not support reasoning effort")
    );
}

#[test]
fn custom_provider_maps_display_names_and_multiple_families() {
    let catalog = sample_catalog();
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: newapi/ds-v4-pro
providers:
  newapi:
    baseUrl: https://gateway.example.com/v1
    apiKeyEnv: NEW_API_KEY
    enabled: true
    models:
      "5.6 Terra":
        modelId: gpt-5.6-terra
        profile: openai/gpt-5.6-terra
      "Grok 4.6":
        modelId: grok-4.6
        profile: xai/grok-4.6
        compactionTriggerRatio: 0.5
      "DeepSeek V4 Pro":
        modelId: ds-v4-pro
        profile: deepseek/deepseek-v4-pro
"#,
    )
    .unwrap();
    let resolved = ModelClientConfig::resolve(&catalog, &agent).unwrap();

    assert_eq!(resolved.providers.len(), 1);
    assert_eq!(resolved.models.len(), 3);
    assert_eq!(
        resolved.models["newapi/ds-v4-pro"].model_name,
        "DeepSeek V4 Pro"
    );
    assert_eq!(resolved.models["newapi/ds-v4-pro"].model_id, "ds-v4-pro");
    assert_eq!(
        resolved.models["newapi/gpt-5.6-terra"].context_owner_id(),
        "newapi/openai"
    );
    assert_eq!(
        resolved.models["newapi/grok-4.6"].context_owner_id(),
        "newapi/xai"
    );
    assert_eq!(
        resolved.models["newapi/grok-4.6"].compaction_trigger_ratio,
        0.5
    );
    assert_eq!(
        resolved.models["newapi/gpt-5.6-terra"].compaction_trigger_ratio,
        0.8
    );

    let client = ConfiguredModelClient::new(&catalog, &agent).unwrap();
    assert_eq!(
        client.context_owner_id("newapi/gpt-5.6-terra").unwrap(),
        "newapi/openai"
    );
    assert_eq!(
        client.context_owner_id("newapi/grok-4.6").unwrap(),
        "newapi/xai"
    );
    assert_eq!(client.provider_id("newapi/grok-4.6").unwrap(), "newapi");
    assert_eq!(
        client
            .model_limits("newapi/grok-4.6")
            .unwrap()
            .compact_trigger_tokens,
        186_000
    );
    assert_eq!(
        client
            .model_limits("newapi/gpt-5.6-terra")
            .unwrap()
            .compact_trigger_tokens,
        737_600
    );
}

#[test]
fn provider_model_entry_overrides_or_inherits_prompt_cache_key() {
    let catalog = sample_catalog();
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: gateway/gpt-5.6-terra
providers:
  gateway:
    baseUrl: https://gateway.example.com/v1
    enabled: true
    promptCacheKey: session
    models:
      "Shared cache":
        modelId: gpt-5.6-terra-shared
        profile: openai/gpt-5.6-terra
        promptCacheKey: team-cache
      "No cache":
        modelId: gpt-5.6-terra-off
        profile: openai/gpt-5.6-terra
        promptCacheKey: off
      "Inherited cache":
        modelId: gpt-5.6-terra
        profile: openai/gpt-5.6-terra
"#,
    )
    .unwrap();
    let resolved = ModelClientConfig::resolve(&catalog, &agent).unwrap();

    assert_eq!(
        resolved.models["gateway/gpt-5.6-terra-shared"]
            .prompt_cache_key
            .as_deref(),
        Some("team-cache")
    );
    assert_eq!(
        resolved.models["gateway/gpt-5.6-terra-off"]
            .prompt_cache_key
            .as_deref(),
        Some("off")
    );
    assert_eq!(
        resolved.models["gateway/gpt-5.6-terra"]
            .prompt_cache_key
            .as_deref(),
        Some("session")
    );
}

#[test]
fn provider_model_prompt_cache_key_is_validated() {
    let key = "x".repeat(65);
    let error = AgentModelConfig::from_yaml(&format!(
        r#"
default:
  model: gateway/gpt-5.6-terra
providers:
  gateway:
    baseUrl: https://gateway.example.com/v1
    enabled: true
    models:
      GPT:
        modelId: gpt-5.6-terra
        profile: openai/gpt-5.6-terra
        promptCacheKey: {key}
"#
    ))
    .unwrap_err();
    assert!(error.to_string().contains("promptCacheKey"));
}

#[test]
fn model_compaction_trigger_ratio_must_be_in_range() {
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: openai/gpt-5.6-terra
providers:
  openai:
    baseUrl: https://api.openai.com/v1
    enabled: true
    models:
      "5.6 Terra":
        modelId: gpt-5.6-terra
        profile: openai/gpt-5.6-terra
        compactionTriggerRatio: 0
"#,
    )
    .unwrap_err();
    assert!(agent.to_string().contains("compactionTriggerRatio"));

    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: openai/gpt-5.6-terra
providers:
  openai:
    baseUrl: https://api.openai.com/v1
    enabled: true
    models:
      "5.6 Terra":
        modelId: gpt-5.6-terra
        profile: openai/gpt-5.6-terra
        compactionTriggerRatio: 1.1
"#,
    )
    .unwrap_err();
    assert!(agent.to_string().contains("compactionTriggerRatio"));
}

#[test]
fn per_model_hosted_tools_and_image_file_url_override_provider_defaults() {
    let catalog = sample_catalog();
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: openai/gpt-5.6-terra
providers:
  openai:
    baseUrl: https://compatible.example.com/v1
    enabled: true
    hostedTools: [web_search]
    imageFileUrl: https://compatible.example.com/files
    models:
      "5.6 Terra":
        modelId: gpt-5.6-terra
        profile: openai/gpt-5.6-terra
        hostedTools: []
        imageFileUrl: ""
"#,
    )
    .unwrap();
    let resolved = ModelClientConfig::resolve(&catalog, &agent).unwrap();

    assert_eq!(resolved.models.len(), 1);
    let model = &resolved.models["openai/gpt-5.6-terra"];
    assert_eq!(model.model_name, "5.6 Terra");
    assert!(model.hosted_tools.is_empty());
    assert!(model.capabilities.image);
    assert!(model.image_file_url.is_none());
    assert_eq!(
        resolved.providers["openai"].base_url,
        "https://compatible.example.com/v1"
    );
}

#[test]
fn enabled_provider_requires_base_url_and_valid_model_specs() {
    let catalog = sample_catalog();
    for source in [
        r#"
default:
  model: custom/test
providers:
  custom:
    enabled: true
    models:
      Test:
        modelId: test
        profile: openai/gpt-5.6-terra
"#,
        r#"
default:
  model: custom/test
providers:
  custom:
    baseUrl: https://example.com/v1
    enabled: true
"#,
        r#"
default:
  model: custom/test
providers:
  custom:
    baseUrl: https://example.com/v1
    enabled: true
    models:
      Test:
        modelId: test
"#,
    ] {
        let agent = AgentModelConfig::from_yaml(source).unwrap();
        assert!(ModelClientConfig::resolve(&catalog, &agent).is_err());
    }
}

#[test]
fn duplicate_upstream_model_ids_are_rejected() {
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: custom/same
providers:
  custom:
    baseUrl: https://example.com/v1
    enabled: true
    models:
      First:
        modelId: same
        profile: openai/gpt-5.6-terra
      Second:
        modelId: same
        profile: xai/grok-4.6
"#,
    )
    .unwrap();
    let error = ModelClientConfig::resolve(&sample_catalog(), &agent).unwrap_err();
    assert!(error.to_string().contains("duplicate modelId same"));
}

#[test]
fn custom_extra_file_adds_a_family() {
    let directory = tempfile::tempdir().unwrap();
    let extra_path = directory.path().join("model-extra.yaml");
    std::fs::write(
        &extra_path,
        r#"
families:
  minimax:
    models:
      minimax-m2.5:
        contextWindowTokens: 200000
        maxOutputTokens: 32000
        reasoning:
          efforts: [high]
          default: high
"#,
    )
    .unwrap();

    let mut catalog = ModelCatalog::default();
    catalog.merge_extra_file(&extra_path).unwrap();
    assert!(catalog.families.contains_key("minimax"));

    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: gateway/minimax-m2.5
providers:
  gateway:
    baseUrl: https://gateway.example.com/v1
    enabled: true
    models:
      "MiniMax M2.5":
        modelId: minimax-m2.5
        profile: minimax/minimax-m2.5
"#,
    )
    .unwrap();
    let resolved = ModelClientConfig::resolve(&catalog, &agent).unwrap();
    assert_eq!(
        resolved.models["gateway/minimax-m2.5"].model_name,
        "MiniMax M2.5"
    );
}

#[tokio::test]
async fn interrupted_stream_reports_stream_interrupted_error() {
    let chunks = [
        json!({"type":"response.output_text.delta","delta":"hello "}).to_string(),
        json!({"type":"response.output_text.delta","delta":"world"}).to_string(),
    ];
    let sse = chunks
        .iter()
        .map(|chunk| format!("data: {chunk}\n\n"))
        .collect::<String>();
    let response = format!(
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{sse}"
    );
    let (endpoint, _request_rx) = one_response_server(response).await;
    let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
    let (events_tx, mut events_rx) = tokio::sync::mpsc::channel(64);
    let messages = dwo_context::ContextMessages::from(vec![
        ContextMessage::system("system"),
        ContextMessage::user("hello"),
    ]);
    let cancellation = CancellationToken::new();
    let error = client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &messages,
            Some(&[]),
            Some(events_tx),
            cancellation,
        )
        .await
        .unwrap_err();
    assert!(matches!(
        error,
        ModelClientError::StreamInterrupted {
            text_chars: 11,
            has_tool_calls: false
        }
    ));
    assert!(error.is_stream_interrupted());
    assert_eq!(
        events_rx.recv().await.unwrap(),
        ModelStreamEvent::TextDelta("hello ".to_string())
    );
    assert_eq!(
        events_rx.recv().await.unwrap(),
        ModelStreamEvent::TextDelta("world".to_string())
    );
}

#[tokio::test]
async fn request_upload_preserves_escaped_json_and_releases_history_when_cancelled() {
    use std::sync::Arc;

    for cancel in [false, true] {
        let text = Arc::new("汉字\\\"\n\0😀".repeat(if cancel { 1_048_576 } else { 65_536 }));
        let history = Arc::downgrade(&text);
        let expected = (!cancel).then(|| text.as_str().to_owned());
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let endpoint = format!("http://{}", listener.local_addr().unwrap());
        let (headers_tx, headers_rx) = oneshot::channel();
        let (release_tx, release_rx) = oneshot::channel();
        let server = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let mut bytes = Vec::new();
            let mut buffer = [0_u8; 8192];
            let (offset, length) = loop {
                let count = stream.read(&mut buffer).await.unwrap();
                assert!(count > 0);
                bytes.extend_from_slice(&buffer[..count]);
                if let Some(end) = find_bytes(&bytes, b"\r\n\r\n") {
                    let headers = String::from_utf8_lossy(&bytes[..end]).to_ascii_lowercase();
                    assert!(!headers.contains("transfer-encoding:"));
                    let length = headers
                        .lines()
                        .find_map(|line| line.strip_prefix("content-length:"))
                        .unwrap()
                        .trim()
                        .parse::<usize>()
                        .unwrap();
                    break (end + 4, length);
                }
            };
            headers_tx.send(()).unwrap();
            if cancel {
                // Keep the TCP peer open and stop reading while cancellation
                // must release the encoder and its shared history references.
                let _ = release_rx.await;
                return None;
            }
            while bytes.len() < offset + length {
                tokio::time::sleep(Duration::from_millis(1)).await;
                let count = stream.read(&mut buffer).await.unwrap();
                assert!(count > 0);
                bytes.extend_from_slice(&buffer[..count]);
            }
            let request: Value = serde_json::from_slice(&bytes[offset..offset + length]).unwrap();
            stream
                .write_all(streamed_response("done").as_bytes())
                .await
                .unwrap();
            Some(request)
        });
        let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
        let cancellation = CancellationToken::new();
        let token = cancellation.clone();
        let mut task = tokio::spawn(async move {
            let messages = dwo_context::ContextMessages::from([
                ContextMessage::system("system"),
                ContextMessage::user(MessageContent::blocks(vec![ContentBlock::Text {
                    text,
                    annotations: None,
                    meta: None,
                }])),
            ]);
            client
                .request(
                    ModelSelection {
                        model: "local/test-model".into(),
                        reasoning: None,
                    },
                    &messages,
                    None,
                    None,
                    token,
                )
                .await
        });
        tokio::select! {
            headers = tokio::time::timeout(Duration::from_secs(5), headers_rx) => headers.unwrap().unwrap(),
            result = &mut task => panic!("request finished before upload headers: {result:?}"),
        }
        if cancel {
            tokio::time::sleep(Duration::from_millis(50)).await;
            cancellation.cancel();
            assert!(matches!(
                tokio::time::timeout(Duration::from_secs(1), task)
                    .await
                    .unwrap()
                    .unwrap(),
                Err(ModelClientError::Cancelled)
            ));
        } else {
            assert_eq!(task.await.unwrap().unwrap().content, "done");
        }
        tokio::time::timeout(Duration::from_secs(2), async {
            while history.upgrade().is_some() {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("request encoder retained the shared history");
        let _ = release_tx.send(());
        let request = server.await.unwrap();
        if let Some(expected) = expected {
            assert_eq!(request.unwrap()["input"][1]["content"][0]["text"], expected);
        }
    }
}

#[tokio::test]
async fn bounded_stream_preserves_unicode_and_cancels_while_the_consumer_is_stalled() {
    for cancel in [false, true] {
        let text = "大段流式文本".repeat(8192);
        let mut response = streamed_response(&text);
        let body = response.find("\r\n\r\n").unwrap() + 4;
        response.insert_str(
            body,
            &format!(
                "data: {}\n\n",
                json!({"type":"response.output_text.delta","delta":text})
            ),
        );
        let (endpoint, _request) = one_response_server(response).await;
        let client = ConfiguredModelClient::from_yaml(catalog(), &agent(&endpoint)).unwrap();
        let (tx, mut rx) = tokio::sync::mpsc::channel(1);
        let cancellation = CancellationToken::new();
        let token = cancellation.clone();
        let task = tokio::spawn(async move {
            client
                .request(
                    ModelSelection {
                        model: "local/test-model".into(),
                        reasoning: None,
                    },
                    &[
                        ContextMessage::system("system"),
                        ContextMessage::user("question"),
                    ]
                    .into(),
                    None,
                    Some(tx),
                    token,
                )
                .await
        });
        tokio::time::timeout(Duration::from_secs(5), async {
            while rx.is_empty() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        if cancel {
            cancellation.cancel();
            assert!(matches!(
                tokio::time::timeout(Duration::from_secs(1), task)
                    .await
                    .unwrap()
                    .unwrap(),
                Err(ModelClientError::Cancelled)
            ));
        } else {
            let mut received = String::new();
            while let Some(event) = rx.recv().await {
                let ModelStreamEvent::TextDelta(chunk) = event else {
                    panic!("unexpected event")
                };
                assert!(chunk.len() <= 16 * 1024);
                received.push_str(&chunk);
                tokio::task::yield_now().await;
            }
            assert_eq!(received, text);
            assert_eq!(task.await.unwrap().unwrap().content, text);
        }
    }
}

#[tokio::test]
async fn openai_requests_forward_a_stable_prompt_cache_key() {
    let (endpoint, request_rx) = one_response_server(streamed_response("done")).await;
    let client = ConfiguredModelClient::from_yaml(
        &cache_catalog("openai"),
        &cache_agent_with_key(&endpoint, "openai", Some("session")),
    )
    .unwrap();
    client
        .request_with_cache_key(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("hello"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
            Some("session-cache-key"),
        )
        .await
        .unwrap();

    let request = request_rx.await.unwrap();
    assert_eq!(request["prompt_cache_key"], "session-cache-key");
}

#[tokio::test]
async fn non_openai_requests_do_not_receive_openai_prompt_cache_key() {
    let (endpoint, request_rx) = one_response_server(streamed_response("done")).await;
    let client = ConfiguredModelClient::from_yaml(
        &cache_catalog("deepseek"),
        &cache_agent(&endpoint, "deepseek"),
    )
    .unwrap();
    client
        .request_with_cache_key(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("hello"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
            Some("session-cache-key"),
        )
        .await
        .unwrap();

    let request = request_rx.await.unwrap();
    assert!(request.get("prompt_cache_key").is_none());
}

#[tokio::test]
async fn prompt_cache_key_session_works_for_any_family() {
    let (endpoint, request_rx) = one_response_server(streamed_response("done")).await;
    let client = ConfiguredModelClient::from_yaml(
        &cache_catalog("deepseek"),
        &cache_agent_with_key(&endpoint, "deepseek", Some("session")),
    )
    .unwrap();
    client
        .request_with_cache_key(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("hello"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
            Some("session-cache-key"),
        )
        .await
        .unwrap();

    let request = request_rx.await.unwrap();
    assert_eq!(request["prompt_cache_key"], "session-cache-key");
}

#[tokio::test]
async fn fixed_prompt_cache_key_is_sent_as_configured() {
    let (endpoint, request_rx) = one_response_server(streamed_response("done")).await;
    let client = ConfiguredModelClient::from_yaml(
        &cache_catalog("deepseek"),
        &cache_agent_with_key(&endpoint, "deepseek", Some("team-cache")),
    )
    .unwrap();
    client
        .request_with_cache_key(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("hello"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
            Some("session-cache-key"),
        )
        .await
        .unwrap();

    let request = request_rx.await.unwrap();
    assert_eq!(request["prompt_cache_key"], "team-cache");
}

#[tokio::test]
async fn session_prompt_cache_key_is_omitted_without_a_session() {
    let (endpoint, request_rx) = one_response_server(streamed_response("done")).await;
    let client = ConfiguredModelClient::from_yaml(
        &cache_catalog("openai"),
        &cache_agent_with_key(&endpoint, "openai", Some("session")),
    )
    .unwrap();
    client
        .request(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("hello"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
        )
        .await
        .unwrap();

    let request = request_rx.await.unwrap();
    assert!(request.get("prompt_cache_key").is_none());
}

#[tokio::test]
async fn off_prompt_cache_key_sends_nothing() {
    let (endpoint, request_rx) = one_response_server(streamed_response("done")).await;
    let client = ConfiguredModelClient::from_yaml(
        &cache_catalog("openai"),
        &cache_agent_with_key(&endpoint, "openai", Some("off")),
    )
    .unwrap();
    client
        .request_with_cache_key(
            ModelSelection {
                model: "local/test-model".to_string(),
                reasoning: None,
            },
            &[
                ContextMessage::system("system"),
                ContextMessage::user("hello"),
            ]
            .into(),
            None,
            None,
            CancellationToken::new(),
            Some("session-cache-key"),
        )
        .await
        .unwrap();

    let request = request_rx.await.unwrap();
    assert!(request.get("prompt_cache_key").is_none());
}

#[test]
fn prompt_cache_key_must_fit_the_provider_limit() {
    let key = "x".repeat(65);
    let result = ConfiguredModelClient::from_yaml(
        &cache_catalog("openai"),
        &cache_agent_with_key("http://127.0.0.1:1", "openai", Some(&key)),
    );
    assert!(result.is_err());
}

fn background_compaction_agent(window: u64, output: u32, _lead: u64) -> AgentModelConfig {
    AgentModelConfig::from_yaml(&format!(
        r#"
default:
  model: gateway/main
providers:
  gateway:
    baseUrl: https://gateway.example.com/v1
    enabled: true
    models:
      Main:
        modelId: main
        profile: alibaba/qwen3.8-max
        contextWindowTokens: {window}
        maxOutputTokens: {output}
"#
    ))
    .unwrap()
}

/// 压缩开关在 `context` 段，模型配置里不再有；运行时把两半合起来。
fn background_compaction_client(window: u64, output: u32, lead: u64) -> Arc<ConfiguredModelClient> {
    let config = ModelClientConfig::resolve_with_secret_loader(
        &sample_catalog(),
        &background_compaction_agent(window, output, lead),
        &ContextConfig {
            compaction_trigger_ratio: 0.7,
            background_compaction: true,
            background_compaction_lead_tokens: lead,
        },
        |_, _| Ok(None),
    )
    .unwrap();
    ConfiguredModelClient::from_resolved(config).unwrap()
}

#[test]
fn background_compaction_starts_a_lead_ahead_of_the_hard_trigger() {
    let client = background_compaction_client(200_000, 32_000, 20_000);
    let limits = client.model_limits("gateway/main").unwrap();
    assert_eq!(limits.max_input_tokens, 168_000);
    assert_eq!(limits.compact_trigger_tokens, 117_599);
    assert_eq!(
        limits.compact_soft_trigger_tokens,
        Some(limits.compact_trigger_tokens - 20_000)
    );
}

#[test]
fn background_compaction_is_off_without_the_switch() {
    let agent = AgentModelConfig::from_yaml(
        r#"
default:
  model: gateway/main
providers:
  gateway:
    baseUrl: https://gateway.example.com/v1
    enabled: true
    models:
      Main:
        modelId: main
        profile: alibaba/qwen3.8-max
        contextWindowTokens: 200000
        maxOutputTokens: 32000
"#,
    )
    .unwrap();
    let client = ConfiguredModelClient::new(&sample_catalog(), &agent).unwrap();
    let limits = client.model_limits("gateway/main").unwrap();
    // No ratio in the profile: the struct default of 0.8 applies.
    assert_eq!(limits.compact_trigger_tokens, 134_400);
    assert_eq!(limits.compact_soft_trigger_tokens, None);
}

#[test]
fn background_compaction_needs_room_ahead_of_the_hard_trigger() {
    // Windows below 64k are refused outright.
    let small = background_compaction_client(32_000, 4_096, 20_000);
    assert_eq!(
        small
            .model_limits("gateway/main")
            .unwrap()
            .compact_soft_trigger_tokens,
        None
    );

    // A 20k lead cannot leave a usable line on a 64k window with 32k output.
    let tight = background_compaction_client(64_000, 32_000, 20_000);
    assert_eq!(
        tight
            .model_limits("gateway/main")
            .unwrap()
            .compact_soft_trigger_tokens,
        None
    );

    // The same window with a realistic output budget keeps the lead.
    let roomy = background_compaction_client(64_000, 8_000, 20_000);
    let roomy = roomy.model_limits("gateway/main").unwrap();
    assert_eq!(
        roomy.compact_soft_trigger_tokens,
        Some(roomy.compact_trigger_tokens - 20_000)
    );
}

#[test]
fn background_compaction_lead_must_be_positive() {
    let error = ContextConfig {
        background_compaction: true,
        background_compaction_lead_tokens: 0,
        ..ContextConfig::default()
    }
    .validate()
    .unwrap_err();
    assert!(error.to_string().contains("backgroundCompactionLeadTokens"));
}
