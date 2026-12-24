use std::path::Path;
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use aes_gcm::aead::{Aead, KeyInit, generic_array::GenericArray};
use anyhow::{Context as _, Result, bail, ensure};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use reqwest::header::{AUTHORIZATION, CONTENT_TYPE, HeaderMap, HeaderValue};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::sync::Mutex;

use crate::shared::attachments::media_mime_type;
use crate::shared::transport;

pub(super) const QQ_API_BASE: &str = "https://api.sgroup.qq.com";
const QQ_TOKEN_URL: &str = "https://bots.qq.com/app/getAppAccessToken";
const QQ_BIND_BASE: &str = "https://q.qq.com";
pub(super) const QQ_MAX_FILE_BYTES: usize = 20 * 1024 * 1024;

/// QQ Gateway intents: PUBLIC_MESSAGES (1 << 25) | INTERACTION (1 << 26).
pub(super) const QQ_INTENTS: u32 = (1 << 25) | (1 << 26);

pub(super) const OP_DISPATCH: u64 = 0;
pub(super) const OP_HEARTBEAT: u64 = 1;
pub(super) const OP_IDENTIFY: u64 = 2;
pub(super) const OP_RESUME: u64 = 6;
pub(super) const OP_RECONNECT: u64 = 7;
pub(super) const OP_INVALID_SESSION: u64 = 9;
pub(super) const OP_HELLO: u64 = 10;
pub(super) const OP_HEARTBEAT_ACK: u64 = 11;

pub(super) fn qq_http_client() -> &'static reqwest::Client {
    static CLIENT: OnceLock<reqwest::Client> = OnceLock::new();
    CLIENT.get_or_init(|| {
        transport::ensure_tls_provider();
        reqwest::Client::new()
    })
}

#[derive(Debug, Default)]
struct QqTokenState {
    access_token: Option<String>,
    expires_at: Option<Instant>,
}

#[derive(Clone)]
pub(super) struct QqToken {
    app_id: String,
    secret: String,
    token_url: String,
    http: reqwest::Client,
    state: Arc<Mutex<QqTokenState>>,
}

impl QqToken {
    pub(super) fn new(app_id: impl Into<String>, secret: impl Into<String>) -> Self {
        Self {
            app_id: app_id.into(),
            secret: secret.into(),
            token_url: QQ_TOKEN_URL.to_string(),
            http: qq_http_client().clone(),
            state: Arc::new(Mutex::new(QqTokenState::default())),
        }
    }

    #[cfg(test)]
    pub(super) fn with_token_url(
        app_id: impl Into<String>,
        secret: impl Into<String>,
        token_url: impl Into<String>,
    ) -> Self {
        transport::ensure_tls_provider();
        let http = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(10))
            .build()
            .expect("build test QQ HTTP client");
        Self {
            app_id: app_id.into(),
            secret: secret.into(),
            token_url: token_url.into(),
            http,
            state: Arc::new(Mutex::new(QqTokenState::default())),
        }
    }

    pub(super) fn app_id(&self) -> &str {
        &self.app_id
    }

    pub(super) fn validate(&self) -> Result<()> {
        ensure!(!self.app_id.trim().is_empty(), "QQ App ID cannot be empty");
        ensure!(
            !self.secret.trim().is_empty(),
            "QQ App Secret cannot be empty"
        );
        Ok(())
    }

    pub(super) async fn raw_access_token(&self) -> Result<String> {
        let now = Instant::now();
        {
            let state = self.state.lock().await;
            if let (Some(token), Some(expires_at)) = (&state.access_token, state.expires_at)
                && now + Duration::from_secs(60) < expires_at
            {
                return Ok(token.clone());
            }
        }
        self.refresh_access_token().await
    }

    async fn refresh_access_token(&self) -> Result<String> {
        let mut state = self.state.lock().await;
        let now = Instant::now();
        if let (Some(token), Some(expires_at)) = (&state.access_token, state.expires_at)
            && now + Duration::from_secs(60) < expires_at
        {
            return Ok(token.clone());
        }
        let response = self
            .http
            .post(&self.token_url)
            .timeout(Duration::from_secs(20))
            .json(&json!({
                "appId": self.app_id,
                "clientSecret": self.secret,
            }))
            .send()
            .await
            .context("request QQ access token")?;
        let status = response.status();
        let body: Value = response
            .json()
            .await
            .with_context(|| format!("decode QQ access token response ({status})"))?;
        ensure!(status.is_success(), "QQ access token rejected ({status})");
        let access_token = body["access_token"]
            .as_str()
            .filter(|token| !token.is_empty())
            .context("QQ access token response omitted access_token")?
            .to_string();
        let expires_in = parse_u64_or_str(&body["expires_in"])
            .context("QQ access token response omitted expires_in")?;
        state.access_token = Some(access_token.clone());
        state.expires_at = Some(Instant::now() + Duration::from_secs(expires_in));
        Ok(access_token)
    }

    pub(super) async fn authorization_header(&self) -> Result<String> {
        Ok(format!("QQBot {}", self.raw_access_token().await?))
    }

    pub(super) async fn invalidate(&self, failed_token: &str) {
        let mut state = self.state.lock().await;
        if state.access_token.as_deref() == Some(failed_token) {
            state.access_token = None;
            state.expires_at = None;
        }
    }
}

fn parse_u64_or_str(value: &Value) -> Option<u64> {
    value
        .as_u64()
        .or_else(|| value.as_str().and_then(|s| s.trim().parse::<u64>().ok()))
}

#[derive(Clone)]
pub(super) struct QqApi {
    pub(super) token: QqToken,
    api_base: String,
    http: reqwest::Client,
}

impl QqApi {
    pub(super) fn new(token: QqToken) -> Self {
        let http = token.http.clone();
        Self {
            token,
            api_base: QQ_API_BASE.to_string(),
            http,
        }
    }

    #[cfg(test)]
    pub(super) fn with_base_url(token: QqToken, api_base: &str) -> Self {
        let http = token.http.clone();
        Self {
            token,
            api_base: api_base.trim_end_matches('/').to_string(),
            http,
        }
    }

    pub(super) fn api_base(&self) -> &str {
        &self.api_base
    }

    pub(super) fn http(&self) -> &reqwest::Client {
        &self.http
    }

    fn build_auth_headers(
        &self,
        raw_token: &str,
        extra_header: Option<(&'static str, &str)>,
    ) -> Result<HeaderMap> {
        let authorization = format!("QQBot {raw_token}");
        let mut headers = HeaderMap::new();
        headers.insert(
            AUTHORIZATION,
            HeaderValue::from_str(&authorization).context("QQ authorization header")?,
        );
        headers.insert(CONTENT_TYPE, HeaderValue::from_static("application/json"));
        headers.insert(
            "X-Union-Appid",
            HeaderValue::from_str(self.token.app_id()).context("QQ X-Union-Appid header")?,
        );
        if let Some((name, value)) = extra_header {
            headers.insert(
                reqwest::header::HeaderName::from_static(name),
                HeaderValue::from_str(value).context("QQ extra header")?,
            );
        }
        Ok(headers)
    }

    async fn request_json(
        &self,
        method: reqwest::Method,
        path: &str,
        body: Option<&Value>,
        extra_header: Option<(&'static str, &str)>,
    ) -> Result<Value> {
        let url = format!("{}{path}", self.api_base);
        for attempt in 0..2 {
            let raw_token = self.token.raw_access_token().await?;
            let headers = self.build_auth_headers(&raw_token, extra_header)?;
            let mut req = self
                .http
                .request(method.clone(), &url)
                .timeout(Duration::from_secs(30))
                .headers(headers);
            if let Some(body) = body {
                req = req.json(body);
            }
            let response = req.send().await.context("QQ API request failed")?;
            let status = response.status();
            let text = response.text().await.context("read QQ API response body")?;
            if status == reqwest::StatusCode::UNAUTHORIZED && attempt == 0 {
                self.token.invalidate(&raw_token).await;
                continue;
            }
            if !status.is_success() {
                bail!("QQ API {path} failed ({status}): {text}");
            }
            if text.trim().is_empty() {
                return Ok(json!({}));
            }
            return serde_json::from_str(&text)
                .with_context(|| format!("decode QQ API {path} response ({status})"));
        }
        unreachable!("loop returns on second attempt")
    }

    pub(super) async fn get_bot_info(&self) -> Result<Value> {
        self.request_json(reqwest::Method::GET, "/users/@me", None, None)
            .await
    }

    pub(super) async fn get_gateway_url(&self) -> Result<String> {
        let body = self
            .request_json(reqwest::Method::GET, "/gateway/bot", None, None)
            .await?;
        body["url"]
            .as_str()
            .filter(|url| !url.is_empty())
            .map(str::to_string)
            .context("QQ /gateway/bot response omitted url")
    }

    pub(super) async fn send_c2c_message(
        &self,
        openid: &str,
        params: &C2CMessageRequest,
    ) -> Result<Value> {
        let body = serde_json::to_value(params)?;
        self.request_json(
            reqwest::Method::POST,
            &format!("/v2/users/{openid}/messages"),
            Some(&body),
            None,
        )
        .await
    }

    pub(super) async fn put_interaction(&self, interaction_id: &str, body: &Value) -> Result<()> {
        let _ = self
            .request_json(
                reqwest::Method::PUT,
                &format!("/interactions/{interaction_id}"),
                Some(body),
                Some(("x-callback-appid", self.token.app_id())),
            )
            .await?;
        Ok(())
    }

    pub(super) async fn upload_c2c_file(&self, openid: &str, body: &Value) -> Result<MediaInfo> {
        let value = self
            .request_json(
                reqwest::Method::POST,
                &format!("/v2/users/{openid}/files"),
                Some(body),
                None,
            )
            .await?;
        let media: MediaUploadResponse =
            serde_json::from_value(value).context("decode QQ file upload response")?;
        Ok(MediaInfo {
            file_info: media.file_info,
        })
    }
}

#[derive(Debug, Clone, Deserialize, Default)]
pub(super) struct C2CMessageUser {
    #[serde(default)]
    pub(super) id: String,
    #[serde(default)]
    pub(super) user_openid: String,
}

#[derive(Debug, Clone, Deserialize, Default)]
pub(super) struct QqAttachment {
    #[serde(default)]
    pub(super) filename: String,
    #[serde(default)]
    pub(super) content_type: String,
    #[serde(default)]
    pub(super) size: u64,
    #[serde(default)]
    pub(super) url: String,
}

#[derive(Debug, Clone, Deserialize, Default)]
pub(super) struct C2CMessage {
    #[serde(default)]
    pub(super) id: String,
    #[serde(default)]
    pub(super) content: String,
    #[serde(default)]
    pub(super) attachments: Vec<QqAttachment>,
    #[serde(default)]
    pub(super) author: C2CMessageUser,
}

impl C2CMessage {
    pub(super) fn openid(&self) -> &str {
        if self.author.user_openid.is_empty() {
            &self.author.id
        } else {
            &self.author.user_openid
        }
    }
}

#[derive(Debug, Clone, Deserialize, Default)]
pub(super) struct QqInteractionResolved {
    #[serde(default)]
    pub(super) button_data: String,
}

#[derive(Debug, Clone, Deserialize, Default)]
pub(super) struct QqInteractionData {
    #[serde(default)]
    pub(super) resolved: QqInteractionResolved,
}

#[derive(Debug, Clone, Deserialize, Default)]
pub(super) struct QqInteraction {
    #[serde(default)]
    pub(super) id: Option<String>,
    #[serde(default)]
    pub(super) user_openid: Option<String>,
    #[serde(default)]
    pub(super) data: QqInteractionData,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct MarkdownPayload {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) content: Option<String>,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct Keyboard {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) content: Option<KeyboardContent>,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct KeyboardContent {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) rows: Option<Vec<KeyboardRow>>,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct KeyboardRow {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) buttons: Option<Vec<KeyboardButton>>,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct KeyboardButton {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) render_data: Option<KeyboardButtonRenderData>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) action: Option<KeyboardButtonAction>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) group_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct KeyboardButtonRenderData {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) label: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) visited_label: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) style: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct KeyboardButtonAction {
    #[serde(rename = "type", skip_serializing_if = "Option::is_none")]
    pub(super) action_type: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) permission: Option<KeyboardButtonPermission>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) click_limit: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) data: Option<String>,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct KeyboardButtonPermission {
    #[serde(rename = "type", skip_serializing_if = "Option::is_none")]
    pub(super) permission_type: Option<u32>,
}

#[derive(Debug, Clone, Deserialize, Default)]
pub(super) struct MediaUploadResponse {
    #[serde(default)]
    pub(super) file_info: Option<String>,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct MediaInfo {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) file_info: Option<String>,
}

#[derive(Debug, Clone, Serialize, Default)]
pub(super) struct C2CMessageRequest {
    pub(super) msg_type: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) markdown: Option<MarkdownPayload>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) keyboard: Option<Keyboard>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) media: Option<MediaInfo>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) msg_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) msg_seq: Option<u32>,
}

#[derive(Debug, Clone)]
pub struct QqBindTask {
    pub task_id: String,
    pub key: String,
}

#[derive(Debug)]
pub enum QqQrPoll {
    Waiting,
    Expired,
    Completed {
        app_id: String,
        app_secret: String,
        user_openid: Option<String>,
    },
}

#[derive(Debug, Deserialize)]
struct BindResponse<T> {
    retcode: i32,
    #[serde(default)]
    msg: Option<String>,
    #[serde(default)]
    data: Option<T>,
}

#[derive(Debug, Default, Deserialize)]
struct CreateBindData {
    task_id: String,
}

#[derive(Debug, Default, Deserialize)]
struct PollBindData {
    #[serde(default)]
    status: u8,
    #[serde(default, deserialize_with = "deserialize_optional_string_or_number")]
    bot_appid: Option<String>,
    #[serde(default)]
    bot_encrypt_secret: Option<String>,
    #[serde(default)]
    user_openid: Option<String>,
}

pub async fn create_bind_task() -> Result<QqBindTask> {
    let mut key_bytes = [0_u8; 32];
    getrandom::fill(&mut key_bytes).context("generate QQ QR binding key")?;
    let key = STANDARD.encode(key_bytes);
    let response = qq_http_client()
        .post(format!("{QQ_BIND_BASE}/lite/create_bind_task"))
        .json(&json!({"key": key}))
        .timeout(Duration::from_secs(20))
        .send()
        .await
        .context("create QQ QR binding task")?;
    let response = response
        .error_for_status()
        .context("QQ QR binding task returned an HTTP error")?
        .json::<BindResponse<CreateBindData>>()
        .await
        .context("decode QQ QR binding task response")?;
    ensure!(
        response.retcode == 0,
        "QQ QR binding task failed: {}",
        response.msg.unwrap_or_default()
    );
    let task_id = response
        .data
        .context("QQ QR binding task omitted data")?
        .task_id;
    ensure!(
        !task_id.trim().is_empty(),
        "QQ QR binding task omitted task_id"
    );
    Ok(QqBindTask { task_id, key })
}

pub fn bind_qr_url(task_id: &str) -> String {
    let task_id = url::form_urlencoded::byte_serialize(task_id.as_bytes()).collect::<String>();
    format!("{QQ_BIND_BASE}/qqbot/openclaw/connect.html?task_id={task_id}&source=dwoagent&_wv=2",)
}

fn deserialize_optional_string_or_number<'de, D>(
    deserializer: D,
) -> std::result::Result<Option<String>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<Value>::deserialize(deserializer)?;
    value
        .map(|value| match value {
            Value::String(value) => Ok(value),
            Value::Number(value) => Ok(value.to_string()),
            other => Err(serde::de::Error::custom(format!(
                "expected string or number, got {other}"
            ))),
        })
        .transpose()
}

pub async fn poll_bind_task(task_id: &str, key: &str) -> Result<QqQrPoll> {
    let response = qq_http_client()
        .post(format!("{QQ_BIND_BASE}/lite/poll_bind_result"))
        .json(&json!({"task_id": task_id}))
        .timeout(Duration::from_secs(20))
        .send()
        .await
        .context("poll QQ QR binding task")?;
    let response = response
        .error_for_status()
        .context("QQ QR binding poll returned an HTTP error")?
        .json::<BindResponse<PollBindData>>()
        .await
        .context("decode QQ QR binding response")?;
    ensure!(
        response.retcode == 0,
        "QQ QR binding poll failed: {}",
        response.msg.unwrap_or_default()
    );
    let data = response.data.unwrap_or(PollBindData {
        status: 0,
        bot_appid: None,
        bot_encrypt_secret: None,
        user_openid: None,
    });
    match data.status {
        2 => {
            let app_id = data.bot_appid.context("QQ QR binding omitted bot_appid")?;
            let encrypted = data
                .bot_encrypt_secret
                .context("QQ QR binding omitted bot_encrypt_secret")?;
            let app_secret = decrypt_bind_secret(&encrypted, key)?;
            Ok(QqQrPoll::Completed {
                app_id,
                app_secret,
                user_openid: data.user_openid,
            })
        }
        3 => Ok(QqQrPoll::Expired),
        _ => Ok(QqQrPoll::Waiting),
    }
}

pub(super) fn decrypt_bind_secret(encrypted_base64: &str, key_base64: &str) -> Result<String> {
    let key = STANDARD
        .decode(key_base64)
        .context("decode QQ QR binding AES key")?;
    ensure!(key.len() == 32, "QQ QR binding AES key must be 32 bytes");
    let encrypted = STANDARD
        .decode(encrypted_base64)
        .context("decode QQ encrypted secret")?;
    ensure!(
        encrypted.len() >= 12 + 16,
        "QQ encrypted secret is too short"
    );
    let cipher = aes_gcm::Aes256Gcm::new(GenericArray::from_slice(&key));
    let plaintext = cipher
        .decrypt(GenericArray::from_slice(&encrypted[..12]), &encrypted[12..])
        .map_err(|_| anyhow::anyhow!("decrypt QQ bot secret"))?;
    String::from_utf8(plaintext).context("QQ bot secret is not UTF-8")
}

pub async fn validate_credentials(app_id: &str, app_secret: &str) -> Result<()> {
    let token = QqToken::new(app_id, app_secret);
    token.validate()?;
    let api = QqApi::new(token);
    api.get_bot_info()
        .await
        .context("validate QQ bot credentials")?;
    Ok(())
}

pub(super) fn identify_payload(auth_header: &str) -> Value {
    json!({
        "op": OP_IDENTIFY,
        "d": {
            "token": auth_header,
            "intents": QQ_INTENTS,
            "shard": [0, 1],
            "properties": {
                "$os": std::env::consts::OS,
                "$browser": "dwo",
                "$device": "dwo",
            }
        }
    })
}

pub(super) fn resume_payload(raw_access_token: &str, session_id: &str, seq: u64) -> Value {
    json!({
        "op": OP_RESUME,
        "d": {
            "token": raw_access_token,
            "session_id": session_id,
            "seq": seq,
        }
    })
}

pub(super) fn file_upload_body(file_type: u32, bytes: &[u8], file_name: &str) -> Value {
    let mut body = json!({
        "file_type": file_type,
        "file_data": STANDARD.encode(bytes),
        "srv_send_msg": false,
    });
    if file_type == 4 {
        body["file_name"] = json!(file_name);
    }
    body
}

pub(super) fn qq_file_type(file_name: &str) -> u32 {
    match media_mime_type(Path::new(file_name), "application/octet-stream").as_str() {
        mime if mime.starts_with("image/") => 1,
        mime if mime.starts_with("video/") => 2,
        mime if mime.starts_with("audio/") => 3,
        _ => 4,
    }
}

#[cfg(test)]
mod contract_tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;
    use crate::adapters::mock_http::{MockResponse, MockServer};

    #[tokio::test]
    async fn qq_token_caches_and_refreshes_and_rest_api_sets_exact_headers() {
        let token_calls = Arc::new(AtomicUsize::new(0));
        let token_calls_ref = token_calls.clone();

        let server = MockServer::start(move |req| match (req.method.as_str(), req.path.as_str()) {
            ("POST", "/app/getAppAccessToken") => {
                let n = token_calls_ref.fetch_add(1, Ordering::SeqCst) + 1;
                let body = req.json_body();
                assert_eq!(body["appId"], "app-100");
                assert_eq!(body["clientSecret"], "sec-200");
                // First call returns short TTL (30s < 60s early-refresh threshold) so second call refreshes;
                // second call returns 7200s so subsequent calls hit cache.
                let expires_in = if n == 1 { "30" } else { "7200" };
                MockResponse::json(
                    200,
                    json!({
                        "access_token": format!("tok-{n}"),
                        "expires_in": expires_in
                    }),
                )
            }
            ("GET", "/users/@me") => {
                assert_eq!(req.header("authorization"), Some("QQBot tok-2"));
                assert_eq!(req.header("x-union-appid"), Some("app-100"));
                MockResponse::json(200, json!({ "id": "bot-1", "username": "dwo" }))
            }
            ("GET", "/gateway/bot") => {
                assert_eq!(req.header("authorization"), Some("QQBot tok-2"));
                MockResponse::json(200, json!({ "url": "wss://qq.example/ws" }))
            }
            ("POST", "/v2/users/openid-1/messages") => {
                let body = req.json_body();
                assert_eq!(body["msg_type"], 2);
                assert_eq!(body["markdown"]["content"], "hi qq");
                assert_eq!(body["msg_id"], "m-1");
                MockResponse::json(200, json!({ "id": "sent-1" }))
            }
            ("PUT", "/interactions/int-9") => {
                assert_eq!(req.header("authorization"), Some("QQBot tok-2"));
                assert_eq!(req.header("x-callback-appid"), Some("app-100"));
                assert_eq!(req.json_body()["code"], 0);
                MockResponse::empty(204)
            }
            ("POST", "/v2/users/openid-1/files") => {
                let body = req.json_body();
                assert_eq!(body["file_type"], 4);
                assert_eq!(body["file_name"], "notes.txt");
                assert_eq!(body["srv_send_msg"], false);
                MockResponse::json(200, json!({ "file_info": "encoded-file-info" }))
            }
            other => panic!("unexpected QQ mock request: {other:?}"),
        })
        .await;

        let token = QqToken::with_token_url(
            "app-100",
            "sec-200",
            format!("{}/app/getAppAccessToken", server.base_url),
        );
        assert_eq!(token.raw_access_token().await.unwrap(), "tok-1");
        // Short TTL forces early refresh on second fetch.
        assert_eq!(token.raw_access_token().await.unwrap(), "tok-2");
        // Long TTL (7200s) is cached for subsequent calls.
        assert_eq!(token.authorization_header().await.unwrap(), "QQBot tok-2");
        assert_eq!(token_calls.load(Ordering::SeqCst), 2);

        let api = QqApi::with_base_url(token, &server.base_url);
        let me = api.get_bot_info().await.unwrap();
        assert_eq!(me["id"], "bot-1");
        assert_eq!(api.get_gateway_url().await.unwrap(), "wss://qq.example/ws");

        let sent = api
            .send_c2c_message(
                "openid-1",
                &C2CMessageRequest {
                    msg_type: 2,
                    markdown: Some(MarkdownPayload {
                        content: Some("hi qq".into()),
                    }),
                    keyboard: None,
                    media: None,
                    msg_id: Some("m-1".into()),
                    msg_seq: Some(1),
                },
            )
            .await
            .unwrap();
        assert_eq!(sent["id"], "sent-1");

        api.put_interaction("int-9", &json!({ "code": 0 }))
            .await
            .unwrap();

        let uploaded = api
            .upload_c2c_file("openid-1", &file_upload_body(4, b"abc", "notes.txt"))
            .await
            .unwrap();
        assert_eq!(uploaded.file_info.as_deref(), Some("encoded-file-info"));
        // Token remained cached across all 5 REST calls.
        assert_eq!(token_calls.load(Ordering::SeqCst), 2);
    }

    #[tokio::test]
    async fn qq_api_refreshes_token_and_retries_once_on_401() {
        let token_calls = Arc::new(AtomicUsize::new(0));
        let token_calls_ref = token_calls.clone();

        let server = MockServer::start(move |req| match (req.method.as_str(), req.path.as_str()) {
            ("POST", "/app/getAppAccessToken") => {
                let n = token_calls_ref.fetch_add(1, Ordering::SeqCst) + 1;
                MockResponse::json(
                    200,
                    json!({
                        "access_token": format!("qq-tok-{n}"),
                        "expires_in": "7200"
                    }),
                )
            }
            ("GET", "/users/@me") => {
                if req.header("authorization") == Some("QQBot qq-tok-1") {
                    MockResponse::json(401, json!({ "message": "token revoked" }))
                } else {
                    assert_eq!(req.header("authorization"), Some("QQBot qq-tok-2"));
                    MockResponse::json(200, json!({ "id": "bot-refreshed" }))
                }
            }
            other => panic!("unexpected QQ 401 mock request: {other:?}"),
        })
        .await;

        let token = QqToken::with_token_url(
            "app-100",
            "sec-200",
            format!("{}/app/getAppAccessToken", server.base_url),
        );
        let api = QqApi::with_base_url(token, &server.base_url);
        let me = api.get_bot_info().await.unwrap();
        assert_eq!(me["id"], "bot-refreshed");
        assert_eq!(token_calls.load(Ordering::SeqCst), 2);
    }
}
