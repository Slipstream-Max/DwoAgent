use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant as StdInstant};

use anyhow::{Context, Result, bail};
use futures::{SinkExt, StreamExt};
use serde::Serialize;
use serde_json::{Value, json};
use tokio::sync::{Mutex, OwnedSemaphorePermit, Semaphore, mpsc};
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tokio_util::sync::CancellationToken;
use url::Url;

use super::event::bind_identity;
use super::pbbp2::{
    self, FRAME_METHOD_CONTROL, FRAME_METHOD_DATA, FramePackageBuffer, assemble_frame,
};
use crate::core::manager::FEISHU_BASE_URL;
use crate::shared::transport;

pub(super) const PAYLOAD_BYTES: usize = 256 * 1024;
pub(super) const PAYLOAD_QUEUE_BYTES: usize = 1024 * 1024;
const WS_IDLE_TIMEOUT: Duration = Duration::from_secs(120);

#[derive(Debug, Default)]
struct TenantTokenCache {
    token: Option<String>,
    expires_at: Option<StdInstant>,
}

#[derive(Clone, Debug)]
pub struct FeishuClient {
    app_id: String,
    app_secret: String,
    base_url: String,
    http: reqwest::Client,
    token_cache: Arc<Mutex<TenantTokenCache>>,
}

impl FeishuClient {
    pub fn new(app_id: String, app_secret: String) -> Self {
        transport::ensure_tls_provider();
        let http = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(30))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());
        Self {
            app_id,
            app_secret,
            base_url: FEISHU_BASE_URL.trim_end_matches('/').to_string(),
            http,
            token_cache: Arc::new(Mutex::new(TenantTokenCache::default())),
        }
    }

    #[cfg(test)]
    pub(super) fn with_base_url(app_id: String, app_secret: String, base_url: &str) -> Self {
        transport::ensure_tls_provider();
        let http = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(10))
            .build()
            .expect("build test Feishu HTTP client");
        Self {
            app_id,
            app_secret,
            base_url: base_url.trim_end_matches('/').to_string(),
            http,
            token_cache: Arc::new(Mutex::new(TenantTokenCache::default())),
        }
    }

    async fn tenant_access_token(&self) -> Result<String> {
        let now = StdInstant::now();
        {
            let guard = self.token_cache.lock().await;
            if let (Some(token), Some(expires_at)) = (&guard.token, guard.expires_at)
                && now + Duration::from_secs(120) < expires_at
            {
                return Ok(token.clone());
            }
        }
        self.refresh_tenant_access_token().await
    }

    async fn refresh_tenant_access_token(&self) -> Result<String> {
        let mut guard = self.token_cache.lock().await;
        let now = StdInstant::now();
        if let (Some(token), Some(expires_at)) = (&guard.token, guard.expires_at)
            && now + Duration::from_secs(120) < expires_at
        {
            return Ok(token.clone());
        }
        let response = self
            .http
            .post(format!(
                "{}/open-apis/auth/v3/tenant_access_token/internal",
                self.base_url
            ))
            .json(&json!({
                "app_id": self.app_id,
                "app_secret": self.app_secret,
            }))
            .send()
            .await
            .context("request Feishu tenant_access_token")?;
        let status = response.status();
        let body: Value = response
            .json()
            .await
            .with_context(|| format!("decode Feishu tenant_access_token response ({status})"))?;
        let code = body["code"].as_i64().unwrap_or(-1);
        if !status.is_success() || code != 0 {
            let msg = body["msg"].as_str().unwrap_or("unknown error");
            bail!("Feishu tenant_access_token failed ({status}, code={code}): {msg}");
        }
        let token = body["tenant_access_token"]
            .as_str()
            .filter(|t| !t.is_empty())
            .context("Feishu response omitted tenant_access_token")?
            .to_string();
        let expire = body["expire"].as_u64().unwrap_or(7200);
        guard.token = Some(token.clone());
        guard.expires_at = Some(StdInstant::now() + Duration::from_secs(expire));
        Ok(token)
    }

    async fn invalidate_tenant_access_token(&self, failed_token: &str) {
        let mut guard = self.token_cache.lock().await;
        if guard.token.as_deref() == Some(failed_token) {
            guard.token = None;
            guard.expires_at = None;
        }
    }

    pub async fn validate_credentials(&self) -> Result<()> {
        self.refresh_tenant_access_token()
            .await
            .context("validate Feishu application credentials")?;
        Ok(())
    }

    pub(super) async fn create_message(
        &self,
        open_id: &str,
        msg_type: &str,
        content: String,
    ) -> Result<String> {
        let url = format!(
            "{}/open-apis/im/v1/messages?receive_id_type=open_id",
            self.base_url
        );
        let payload = json!({
            "receive_id": open_id,
            "msg_type": msg_type,
            "content": content,
        });
        for attempt in 0..2 {
            let token = self.tenant_access_token().await?;
            let response = self
                .http
                .post(&url)
                .bearer_auth(&token)
                .json(&payload)
                .send()
                .await
                .context("send Feishu message")?;
            match decode_feishu_api_attempt("create message", response).await? {
                FeishuApiOutcome::Ok(data) => {
                    return Ok(data["message_id"].as_str().unwrap_or_default().to_string());
                }
                FeishuApiOutcome::TokenInvalid(_) if attempt == 0 => {
                    self.invalidate_tenant_access_token(&token).await;
                }
                FeishuApiOutcome::TokenInvalid(err) | FeishuApiOutcome::Err(err) => {
                    return Err(err);
                }
            }
        }
        unreachable!("loop returns on second attempt")
    }

    pub(super) async fn patch_card(&self, message_id: &str, content: String) -> Result<()> {
        let url = format!("{}/open-apis/im/v1/messages/{message_id}", self.base_url);
        let payload = json!({ "content": content });
        for attempt in 0..2 {
            let token = self.tenant_access_token().await?;
            let response = self
                .http
                .patch(&url)
                .bearer_auth(&token)
                .json(&payload)
                .send()
                .await
                .context("patch Feishu card")?;
            match decode_feishu_api_attempt("patch card", response).await? {
                FeishuApiOutcome::Ok(_) => return Ok(()),
                FeishuApiOutcome::TokenInvalid(_) if attempt == 0 => {
                    self.invalidate_tenant_access_token(&token).await;
                }
                FeishuApiOutcome::TokenInvalid(err) | FeishuApiOutcome::Err(err) => {
                    return Err(err);
                }
            }
        }
        unreachable!("loop returns on second attempt")
    }

    pub(super) async fn get_message_resource(
        &self,
        message_id: &str,
        file_key: &str,
        resource_type: &str,
    ) -> Result<Vec<u8>> {
        let url = format!(
            "{}/open-apis/im/v1/messages/{message_id}/resources/{file_key}?type={resource_type}",
            self.base_url
        );
        for attempt in 0..2 {
            let token = self.tenant_access_token().await?;
            let response = self
                .http
                .get(&url)
                .timeout(Duration::from_secs(60))
                .bearer_auth(&token)
                .send()
                .await
                .context("download Feishu message resource")?;
            let status = response.status();
            if status == reqwest::StatusCode::UNAUTHORIZED && attempt == 0 {
                self.invalidate_tenant_access_token(&token).await;
                continue;
            }
            if !status.is_success() {
                let raw = response.bytes().await.unwrap_or_default();
                let code = serde_json::from_slice::<Value>(&raw)
                    .ok()
                    .and_then(|body| body["code"].as_i64())
                    .unwrap_or(-1);
                if attempt == 0 && is_feishu_token_invalid(status, code) {
                    self.invalidate_tenant_access_token(&token).await;
                    continue;
                }
                bail!("Feishu message resource download failed ({status})");
            }
            let bytes = response
                .bytes()
                .await
                .context("read Feishu message resource bytes")?;
            return Ok(bytes.to_vec());
        }
        unreachable!("loop returns on second attempt")
    }

    pub(super) async fn upload_file(&self, file_name: String, bytes: Vec<u8>) -> Result<String> {
        let url = format!("{}/open-apis/im/v1/files", self.base_url);
        let file_type = infer_feishu_file_type(&file_name);
        for attempt in 0..2 {
            let token = self.tenant_access_token().await?;
            let part = reqwest::multipart::Part::bytes(bytes.clone()).file_name(file_name.clone());
            let form = reqwest::multipart::Form::new()
                .text("file_type", file_type)
                .text("file_name", file_name.clone())
                .part("file", part);
            let response = self
                .http
                .post(&url)
                .timeout(Duration::from_secs(120))
                .bearer_auth(&token)
                .multipart(form)
                .send()
                .await
                .context("upload Feishu file")?;
            match decode_feishu_api_attempt("upload file", response).await? {
                FeishuApiOutcome::Ok(data) => {
                    return data["file_key"]
                        .as_str()
                        .filter(|key| !key.is_empty())
                        .map(str::to_string)
                        .context("Feishu file upload omitted file_key");
                }
                FeishuApiOutcome::TokenInvalid(_) if attempt == 0 => {
                    self.invalidate_tenant_access_token(&token).await;
                }
                FeishuApiOutcome::TokenInvalid(err) | FeishuApiOutcome::Err(err) => {
                    return Err(err);
                }
            }
        }
        unreachable!("loop returns on second attempt")
    }

    pub(super) async fn get_ws_endpoint(&self) -> Result<(String, i32, Duration)> {
        let response = self
            .http
            .post(format!("{}/callback/ws/endpoint", self.base_url))
            .header("locale", "zh")
            .json(&json!({
                "AppID": self.app_id,
                "AppSecret": self.app_secret,
            }))
            .send()
            .await
            .context("query Feishu WebSocket endpoint")?;
        let data = decode_feishu_api("ws endpoint", response).await?;
        let conn_url = data["URL"]
            .as_str()
            .filter(|url| !url.is_empty())
            .context("Feishu ws endpoint omitted URL")?
            .to_string();
        let parsed = Url::parse(&conn_url).context("parse Feishu WebSocket URL")?;
        let service_id = parsed
            .query_pairs()
            .find_map(|(k, v)| (k == "service_id").then(|| v.parse::<i32>().ok()).flatten())
            .context("Feishu WebSocket URL omitted service_id")?;
        let ping_secs = data["ClientConfig"]["PingInterval"]
            .as_i64()
            .unwrap_or(120)
            .max(1) as u64;
        Ok((conn_url, service_id, Duration::from_secs(ping_secs)))
    }
}

enum FeishuApiOutcome {
    Ok(Value),
    TokenInvalid(anyhow::Error),
    Err(anyhow::Error),
}

fn is_feishu_token_invalid(status: reqwest::StatusCode, code: i64) -> bool {
    status == reqwest::StatusCode::UNAUTHORIZED
        || matches!(code, 99991661 | 99991663 | 99991664 | 99991668 | 99991671)
}

async fn decode_feishu_api_attempt(
    action: &str,
    response: reqwest::Response,
) -> Result<FeishuApiOutcome> {
    let status = response.status();
    let raw = response
        .text()
        .await
        .with_context(|| format!("read Feishu {action} response ({status})"))?;
    let body: Value = match serde_json::from_str(&raw) {
        Ok(body) => body,
        Err(error) => {
            if status == reqwest::StatusCode::UNAUTHORIZED {
                return Ok(FeishuApiOutcome::TokenInvalid(anyhow::anyhow!(
                    "Feishu {action} unauthorized ({status})"
                )));
            }
            return Err(error)
                .with_context(|| format!("decode Feishu {action} response ({status})"));
        }
    };
    let code = body["code"].as_i64().unwrap_or(-1);
    if !status.is_success() || code != 0 {
        let msg = body["msg"].as_str().unwrap_or("unknown error");
        let err = anyhow::anyhow!("Feishu {action} failed ({status}, code={code}): {msg}");
        if is_feishu_token_invalid(status, code) {
            return Ok(FeishuApiOutcome::TokenInvalid(err));
        }
        return Ok(FeishuApiOutcome::Err(err));
    }
    Ok(FeishuApiOutcome::Ok(body["data"].clone()))
}

async fn decode_feishu_api(action: &str, response: reqwest::Response) -> Result<Value> {
    match decode_feishu_api_attempt(action, response).await? {
        FeishuApiOutcome::Ok(data) => Ok(data),
        FeishuApiOutcome::TokenInvalid(err) | FeishuApiOutcome::Err(err) => Err(err),
    }
}

fn infer_feishu_file_type(file_name: &str) -> &'static str {
    let ext = Path::new(file_name)
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase());
    match ext.as_deref() {
        Some("opus") => "opus",
        Some("mp4") => "mp4",
        Some("pdf") => "pdf",
        Some("doc" | "docx") => "doc",
        Some("xls" | "xlsx") => "xls",
        Some("ppt" | "pptx") => "ppt",
        _ => "stream",
    }
}

pub(crate) struct QueuedPayload {
    pub data: Vec<u8>,
    _permit: OwnedSemaphorePermit,
}

#[derive(Clone)]
pub(crate) struct PayloadHandler {
    sender: mpsc::Sender<QueuedPayload>,
    budget: Arc<Semaphore>,
    bind_code: Option<String>,
}

impl PayloadHandler {
    pub(crate) fn enqueue(&self, payload: &[u8]) -> Result<()> {
        if payload.len() > PAYLOAD_BYTES {
            bail!("Feishu event exceeds 256 KiB");
        }
        if self
            .bind_code
            .as_ref()
            .is_some_and(|code| bind_identity(payload, code).is_none())
        {
            return Ok(());
        }
        // Returning Err causes the WS loop to send a 500 ACK so Feishu retries
        // rather than silently dropping an event or stalling heartbeats.
        let slot = self
            .sender
            .try_reserve()
            .map_err(|_| anyhow::anyhow!("Feishu event queue is full or closed"))?;
        let permit = self
            .budget
            .clone()
            .try_acquire_many_owned(payload.len().max(1) as u32)
            .map_err(|_| anyhow::anyhow!("Feishu event byte budget is full"))?;
        slot.send(QueuedPayload {
            data: payload.to_vec(),
            _permit: permit,
        });
        Ok(())
    }
}

pub(crate) fn payload_channel(
    bind_code: Option<String>,
) -> (PayloadHandler, mpsc::Receiver<QueuedPayload>) {
    let (sender, receiver) = mpsc::channel(32);
    let handler = PayloadHandler {
        sender,
        budget: Arc::new(Semaphore::new(PAYLOAD_QUEUE_BYTES)),
        bind_code,
    };
    (handler, receiver)
}

#[derive(Serialize)]
struct EventAck {
    code: u16,
    headers: HashMap<String, String>,
    data: Vec<u8>,
}

pub(super) fn handle_ws_data_frame(
    mut frame: pbbp2::Frame,
    handler: &PayloadHandler,
) -> Option<pbbp2::Frame> {
    let msg_type = frame.header("type").unwrap_or_default().to_string();
    let payload = frame.payload.take()?;
    match msg_type.as_str() {
        // Handle both standard events (`event`) and interactive card callbacks (`card`).
        "event" | "card" | "" => {
            let started = StdInstant::now();
            let ok = handler.enqueue(&payload).is_ok();
            let elapsed_ms = started.elapsed().as_millis().to_string();
            let mut headers = HashMap::new();
            headers.insert("biz_rt".to_string(), elapsed_ms.clone());
            let ack = EventAck {
                code: if ok { 200 } else { 500 },
                headers,
                data: Vec::new(),
            };
            frame.headers.push(pbbp2::Header {
                key: "biz_rt".to_string(),
                value: elapsed_ms,
            });
            frame.payload = Some(
                serde_json::to_vec(&ack)
                    .unwrap_or_else(|_| br#"{"code":500,"headers":{},"data":[]}"#.to_vec()),
            );
            Some(frame)
        }
        other => {
            tracing::debug!(frame_type = other, "ignoring unknown Feishu WS data frame");
            None
        }
    }
}

fn build_ping_frame(service_id: i32) -> pbbp2::Frame {
    pbbp2::Frame {
        seq_id: 0,
        log_id: 0,
        service: service_id,
        method: FRAME_METHOD_CONTROL,
        headers: vec![pbbp2::Header {
            key: "type".to_string(),
            value: "ping".to_string(),
        }],
        payload_encoding: None,
        payload_type: None,
        payload: None,
        log_id_new: None,
    }
}

pub(super) async fn run_ws_once(
    client: &FeishuClient,
    handler: &PayloadHandler,
    cancel: &CancellationToken,
) -> Result<()> {
    let (conn_url, service_id, ping_interval_dur) = tokio::select! {
        _ = cancel.cancelled() => return Ok(()),
        result = client.get_ws_endpoint() => result?,
    };
    let ws = tokio::select! {
        _ = cancel.cancelled() => return Ok(()),
        result = transport::dial(&conn_url, None) => result?,
    };
    run_ws_session(ws, service_id, ping_interval_dur, handler, cancel).await
}

pub(super) async fn run_ws_session(
    mut ws: transport::Ws,
    service_id: i32,
    mut ping_interval_dur: Duration,
    handler: &PayloadHandler,
    cancel: &CancellationToken,
) -> Result<()> {
    let mut buffers: HashMap<String, FramePackageBuffer> = HashMap::new();
    let mut ping_interval = tokio::time::interval(ping_interval_dur);
    ping_interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let mut idle_check = tokio::time::interval(Duration::from_secs(5));
    let mut last_activity = StdInstant::now();

    loop {
        tokio::select! {
            _ = cancel.cancelled() => {
                let _ = ws.close(None).await;
                return Ok(());
            }
            _ = ping_interval.tick() => {
                let bytes = pbbp2::encode_frame(&build_ping_frame(service_id));
                ws.send(WsMessage::Binary(bytes.into())).await?;
            }
            _ = idle_check.tick() => {
                if last_activity.elapsed() > WS_IDLE_TIMEOUT {
                    let _ = ws.close(None).await;
                    bail!("Feishu WebSocket heartbeat timed out");
                }
            }
            item = ws.next() => {
                let Some(message) = item else {
                    bail!("Feishu WebSocket closed");
                };
                match message? {
                    WsMessage::Binary(data) => {
                        last_activity = StdInstant::now();
                        let frame = pbbp2::decode_frame(&data)?;
                        match frame.method {
                            FRAME_METHOD_CONTROL => {
                                if frame.header("type") == Some("pong")
                                    && let Some(payload) = frame.payload.as_deref()
                                    && let Ok(cfg) = serde_json::from_slice::<Value>(payload)
                                    && let Some(secs) = cfg["PingInterval"].as_i64()
                                {
                                    let next = Duration::from_secs(secs.max(1) as u64);
                                    if next != ping_interval_dur {
                                        ping_interval_dur = next;
                                        ping_interval = tokio::time::interval_at(
                                            tokio::time::Instant::now() + next,
                                            next,
                                        );
                                        ping_interval.set_missed_tick_behavior(
                                            tokio::time::MissedTickBehavior::Delay,
                                        );
                                    }
                                }
                            }
                            FRAME_METHOD_DATA => {
                                if let Some(assembled) = assemble_frame(&mut buffers, frame)
                                    && let Some(reply) = handle_ws_data_frame(assembled, handler)
                                {
                                    let bytes = pbbp2::encode_frame(&reply);
                                    ws.send(WsMessage::Binary(bytes.into())).await?;
                                }
                            }
                            other => {
                                tracing::debug!(method = other, "ignoring unknown Feishu WS frame method");
                            }
                        }
                    }
                    WsMessage::Ping(payload) => {
                        last_activity = StdInstant::now();
                        ws.send(WsMessage::Pong(payload)).await?;
                    }
                    WsMessage::Pong(_) => {
                        last_activity = StdInstant::now();
                    }
                    WsMessage::Close(_) => bail!("Feishu WebSocket closed by peer"),
                    _ => {}
                }
            }
        }
    }
}

pub(super) async fn run_connection(
    client: FeishuClient,
    handler: PayloadHandler,
    cancel: CancellationToken,
) {
    let mut retry_delay = Duration::from_secs(2);
    loop {
        if cancel.is_cancelled() {
            break;
        }
        let started = StdInstant::now();
        let result = run_ws_once(&client, &handler, &cancel).await;
        if cancel.is_cancelled() {
            break;
        }
        if started.elapsed() >= Duration::from_secs(30) {
            retry_delay = Duration::from_secs(2);
        }
        tracing::warn!(
            event = "channel.connection_stopped",
            channel = "feishu",
            result = ?result,
            "channel connection stopped"
        );
        tokio::select! {
            _ = cancel.cancelled() => break,
            _ = tokio::time::sleep(retry_delay) => {}
        }
        retry_delay = (retry_delay * 2).min(Duration::from_secs(30));
    }
}

#[cfg(test)]
mod contract_tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;
    use crate::adapters::mock_http::{MockResponse, MockServer, loopback_ws_pair};

    #[tokio::test]
    async fn feishu_client_http_token_cache_messages_card_patch_upload_and_ws_endpoint_contract() {
        let token_calls = Arc::new(AtomicUsize::new(0));
        let token_calls_ref = token_calls.clone();

        let server = MockServer::start(move |req| match (req.method.as_str(), req.path.as_str()) {
            ("POST", "/open-apis/auth/v3/tenant_access_token/internal") => {
                token_calls_ref.fetch_add(1, Ordering::SeqCst);
                let body = req.json_body();
                assert_eq!(body["app_id"], "cli_a");
                assert_eq!(body["app_secret"], "sec_b");
                MockResponse::json(
                    200,
                    json!({ "code": 0, "tenant_access_token": "t-feishu-1", "expire": 7200 }),
                )
            }
            ("POST", "/open-apis/im/v1/messages") => {
                assert_eq!(req.query.as_deref(), Some("receive_id_type=open_id"));
                assert_eq!(req.header("authorization"), Some("Bearer t-feishu-1"));
                let body = req.json_body();
                assert_eq!(body["receive_id"], "ou_123");
                assert_eq!(body["msg_type"], "interactive");
                MockResponse::json(200, json!({ "code": 0, "data": { "message_id": "om_9" } }))
            }
            ("PATCH", "/open-apis/im/v1/messages/om_9") => {
                assert_eq!(req.header("authorization"), Some("Bearer t-feishu-1"));
                assert_eq!(req.json_body()["content"], r#"{"updated":true}"#);
                MockResponse::json(200, json!({ "code": 0, "data": {} }))
            }
            ("POST", "/open-apis/im/v1/files") => {
                assert_eq!(req.header("authorization"), Some("Bearer t-feishu-1"));
                let ct = req.header("content-type").unwrap_or_default();
                assert!(ct.starts_with("multipart/form-data;"), "ct={ct}");
                let text = req.text_body();
                assert!(text.contains("name=\"file_type\""), "missing file_type");
                assert!(text.contains("pdf"), "expected pdf file_type");
                assert!(
                    text.contains("name=\"file\"; filename=\"spec.pdf\""),
                    "missing file part: {text}"
                );
                assert!(text.contains("%PDF-1.7"), "missing file bytes");
                MockResponse::json(200, json!({ "code": 0, "data": { "file_key": "fk_77" } }))
            }
            ("GET", "/open-apis/im/v1/messages/om_9/resources/img_1") => {
                assert_eq!(req.query.as_deref(), Some("type=image"));
                assert_eq!(req.header("authorization"), Some("Bearer t-feishu-1"));
                MockResponse::bytes(200, b"\x89PNG\r\n\x1a\nraw".to_vec())
            }
            ("POST", "/callback/ws/endpoint") => {
                let body = req.json_body();
                assert_eq!(body["AppID"], "cli_a");
                assert_eq!(body["AppSecret"], "sec_b");
                MockResponse::json(
                    200,
                    json!({
                        "code": 0,
                        "data": {
                            "URL": "wss://frontier.feishu.cn/ws/v2?service_id=42",
                            "ClientConfig": { "PingInterval": 45 }
                        }
                    }),
                )
            }
            other => panic!("unexpected Feishu mock request: {other:?}"),
        })
        .await;

        let client = FeishuClient::with_base_url("cli_a".into(), "sec_b".into(), &server.base_url);
        let msg_id = client
            .create_message("ou_123", "interactive", r#"{"card":1}"#.into())
            .await
            .unwrap();
        assert_eq!(msg_id, "om_9");
        client
            .patch_card("om_9", r#"{"updated":true}"#.into())
            .await
            .unwrap();

        let file_key = client
            .upload_file("spec.pdf".into(), b"%PDF-1.7-body".to_vec())
            .await
            .unwrap();
        assert_eq!(file_key, "fk_77");

        let img = client
            .get_message_resource("om_9", "img_1", "image")
            .await
            .unwrap();
        assert_eq!(img, b"\x89PNG\r\n\x1a\nraw");

        // All 4 authenticated calls shared the single cached tenant_access_token.
        assert_eq!(token_calls.load(Ordering::SeqCst), 1);

        let (url, service_id, ping_interval) = client.get_ws_endpoint().await.unwrap();
        assert_eq!(url, "wss://frontier.feishu.cn/ws/v2?service_id=42");
        assert_eq!(service_id, 42);
        assert_eq!(ping_interval, Duration::from_secs(45));
    }

    #[tokio::test]
    async fn feishu_ws_session_reassembles_fragments_acks_events_and_cards_and_exchanges_ping_pong()
    {
        let (handler, mut rx) = payload_channel(None);
        let (mut server_ws, client_ws) = loopback_ws_pair().await;
        let cancel = CancellationToken::new();
        let session_cancel = cancel.clone();

        let client_task = tokio::spawn(async move {
            run_ws_session(
                client_ws,
                77,
                Duration::from_millis(80),
                &handler,
                &session_cancel,
            )
            .await
        });

        // 1. Expect client app-level ping control frame and reply with pong containing PingInterval.
        let ping_bytes = match server_ws.next().await.unwrap().unwrap() {
            WsMessage::Binary(bytes) => bytes,
            other => panic!("expected binary pbbp2 ping frame, got {other:?}"),
        };
        let ping = pbbp2::decode_frame(&ping_bytes).unwrap();
        assert_eq!(ping.method, FRAME_METHOD_CONTROL);
        assert_eq!(ping.service, 77);
        assert_eq!(ping.header("type"), Some("ping"));

        let pong = pbbp2::Frame {
            seq_id: 0,
            log_id: 0,
            service: 77,
            method: FRAME_METHOD_CONTROL,
            headers: vec![pbbp2::Header {
                key: "type".into(),
                value: "pong".into(),
            }],
            payload_encoding: None,
            payload_type: None,
            payload: Some(br#"{"PingInterval":60}"#.to_vec()),
            log_id_new: None,
        };
        server_ws
            .send(WsMessage::Binary(pbbp2::encode_frame(&pong).into()))
            .await
            .unwrap();

        // 2. Send a 2-part fragmented event frame and verify reassembly + binary 200 ACK writeback.
        let full_event = br#"{"header":{"event_type":"im.message.receive_v1"},"event":{}}"#;
        let split_at = 24;
        for (seq, part) in [&full_event[..split_at], &full_event[split_at..]]
            .into_iter()
            .enumerate()
        {
            let frag = pbbp2::Frame {
                seq_id: 500 + seq as u64,
                log_id: 9001,
                service: 77,
                method: FRAME_METHOD_DATA,
                headers: vec![
                    pbbp2::Header {
                        key: "type".into(),
                        value: "event".into(),
                    },
                    pbbp2::Header {
                        key: "message_id".into(),
                        value: "frag-msg-1".into(),
                    },
                    pbbp2::Header {
                        key: "sum".into(),
                        value: "2".into(),
                    },
                    pbbp2::Header {
                        key: "seq".into(),
                        value: seq.to_string(),
                    },
                ],
                payload_encoding: None,
                payload_type: None,
                payload: Some(part.to_vec()),
                log_id_new: None,
            };
            server_ws
                .send(WsMessage::Binary(pbbp2::encode_frame(&frag).into()))
                .await
                .unwrap();
        }

        let delivered = tokio::time::timeout(Duration::from_secs(2), rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(delivered.data, full_event);

        // Read client ACK frame (skip any extra ping that may have raced before pong).
        let ack = loop {
            let bytes = match server_ws.next().await.unwrap().unwrap() {
                WsMessage::Binary(b) => b,
                other => panic!("expected binary ACK, got {other:?}"),
            };
            let decoded = pbbp2::decode_frame(&bytes).unwrap();
            if decoded.method == FRAME_METHOD_DATA {
                break decoded;
            }
        };
        assert_eq!(ack.log_id, 9001);
        assert_eq!(ack.service, 77);
        assert!(ack.header("biz_rt").is_some());
        let ack_json: Value = serde_json::from_slice(ack.payload.as_deref().unwrap()).unwrap();
        assert_eq!(ack_json["code"], 200);

        // 3. Send a card callback frame and verify delivery + 200 ACK.
        let card_payload = br#"{"header":{"event_type":"card.action.trigger"},"event":{}}"#;
        let card_frame = pbbp2::Frame {
            seq_id: 600,
            log_id: 9002,
            service: 77,
            method: FRAME_METHOD_DATA,
            headers: vec![
                pbbp2::Header {
                    key: "type".into(),
                    value: "card".into(),
                },
                pbbp2::Header {
                    key: "message_id".into(),
                    value: "card-msg-1".into(),
                },
            ],
            payload_encoding: None,
            payload_type: None,
            payload: Some(card_payload.to_vec()),
            log_id_new: None,
        };
        server_ws
            .send(WsMessage::Binary(pbbp2::encode_frame(&card_frame).into()))
            .await
            .unwrap();

        let delivered_card = tokio::time::timeout(Duration::from_secs(2), rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(delivered_card.data, card_payload);

        let card_ack_bytes = match server_ws.next().await.unwrap().unwrap() {
            WsMessage::Binary(b) => b,
            other => panic!("expected binary card ACK, got {other:?}"),
        };
        let card_ack = pbbp2::decode_frame(&card_ack_bytes).unwrap();
        assert_eq!(card_ack.seq_id, 600);
        let card_ack_json: Value =
            serde_json::from_slice(card_ack.payload.as_deref().unwrap()).unwrap();
        assert_eq!(card_ack_json["code"], 200);

        cancel.cancel();
        client_task.await.unwrap().unwrap();
    }

    #[tokio::test]
    async fn feishu_client_refreshes_token_and_retries_once_on_401_or_expired_code() {
        let token_calls = Arc::new(AtomicUsize::new(0));
        let token_calls_ref = token_calls.clone();

        let server = MockServer::start(move |req| match (req.method.as_str(), req.path.as_str()) {
            ("POST", "/open-apis/auth/v3/tenant_access_token/internal") => {
                let n = token_calls_ref.fetch_add(1, Ordering::SeqCst) + 1;
                MockResponse::json(
                    200,
                    json!({
                        "code": 0,
                        "tenant_access_token": format!("t-tok-{n}"),
                        "expire": 7200
                    }),
                )
            }
            ("POST", "/open-apis/im/v1/messages") => {
                if req.header("authorization") == Some("Bearer t-tok-1") {
                    MockResponse::json(
                        400,
                        json!({ "code": 99991663, "msg": "Invalid access token" }),
                    )
                } else {
                    assert_eq!(req.header("authorization"), Some("Bearer t-tok-2"));
                    MockResponse::json(200, json!({ "code": 0, "data": { "message_id": "om_ok" } }))
                }
            }
            ("GET", "/open-apis/im/v1/messages/om_1/resources/fk_1") => {
                if req.header("authorization") == Some("Bearer t-tok-2") {
                    MockResponse::empty(401)
                } else {
                    assert_eq!(req.header("authorization"), Some("Bearer t-tok-3"));
                    MockResponse::bytes(200, b"hello".to_vec())
                }
            }
            other => panic!("unexpected Feishu retry mock request: {other:?}"),
        })
        .await;

        let client = FeishuClient::with_base_url("cli_a".into(), "sec_b".into(), &server.base_url);
        let msg_id = client
            .create_message("ou_1", "text", r#"{"text":"hi"}"#.into())
            .await
            .unwrap();
        assert_eq!(msg_id, "om_ok");
        assert_eq!(token_calls.load(Ordering::SeqCst), 2);

        let bytes = client
            .get_message_resource("om_1", "fk_1", "file")
            .await
            .unwrap();
        assert_eq!(bytes, b"hello");
        assert_eq!(token_calls.load(Ordering::SeqCst), 3);
    }
}
