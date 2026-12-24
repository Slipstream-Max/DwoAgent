use std::path::Path;
use std::time::Duration;

use anyhow::{Context, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::io::AsyncWriteExt;

use crate::shared::transport;

const TELEGRAM_API_BASE: &str = "https://api.telegram.org";
pub(super) const TELEGRAM_MAX_UPLOAD_BYTES: u64 = 50 * 1024 * 1024;
pub(super) const TELEGRAM_POLL_TIMEOUT_SECS: u64 = 30;

#[derive(Debug, Clone, Deserialize)]
struct TgResponse<T> {
    ok: bool,
    result: Option<T>,
    #[serde(default)]
    description: Option<String>,
    #[serde(default)]
    error_code: Option<i32>,
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct TgUser {
    pub id: u64,
    #[serde(default)]
    pub is_bot: bool,
    #[serde(default)]
    pub username: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct TgChat {
    pub id: i64,
    #[serde(rename = "type")]
    pub kind: String,
}

impl TgChat {
    pub(super) fn is_private(&self) -> bool {
        self.kind == "private"
    }
}

#[derive(Debug, Clone, Deserialize)]
pub(super) struct TgPhotoSize {
    pub(super) file_id: String,
    pub(super) width: u32,
    pub(super) height: u32,
    #[serde(default)]
    pub(super) file_size: u64,
}

#[derive(Debug, Clone, Deserialize)]
pub(super) struct TgDocument {
    pub(super) file_id: String,
    #[serde(default)]
    pub(super) file_name: Option<String>,
    #[serde(default)]
    pub(super) mime_type: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub(super) struct TgVideo {
    pub(super) file_id: String,
    #[serde(default)]
    pub(super) file_name: Option<String>,
    #[serde(default)]
    pub(super) mime_type: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct TgMessage {
    pub message_id: i64,
    pub chat: TgChat,
    #[serde(default)]
    pub from: Option<TgUser>,
    #[serde(default)]
    pub text: Option<String>,
    #[serde(default)]
    pub(super) caption: Option<String>,
    #[serde(default)]
    pub(super) photo: Option<Vec<TgPhotoSize>>,
    #[serde(default)]
    pub(super) document: Option<TgDocument>,
    #[serde(default)]
    pub(super) video: Option<TgVideo>,
}

#[derive(Debug, Clone, Deserialize)]
pub(super) struct TgCallbackQuery {
    pub(super) id: String,
    pub(super) from: TgUser,
    #[serde(default)]
    pub(super) message: Option<TgMessage>,
    #[serde(default)]
    pub(super) data: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct TgUpdate {
    pub update_id: i64,
    #[serde(default)]
    pub message: Option<TgMessage>,
    #[serde(default)]
    pub(super) callback_query: Option<TgCallbackQuery>,
}

#[derive(Debug, Clone, Deserialize)]
pub(super) struct TgFile {
    #[serde(default)]
    pub(super) file_path: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub(super) struct InlineKeyboardButton {
    pub(super) text: String,
    pub(super) callback_data: String,
}

#[derive(Debug, Clone, Serialize)]
pub(super) struct InlineKeyboardMarkup {
    pub(super) inline_keyboard: Vec<Vec<InlineKeyboardButton>>,
}

#[derive(Clone)]
pub(super) struct TelegramApi {
    api_client: reqwest::Client,
    poll_client: reqwest::Client,
    token: String,
    api_base: String,
}

impl TelegramApi {
    pub(super) fn new(token: &str, proxy: Option<&str>, probe: bool) -> Result<Self> {
        let api_client = if probe {
            telegram_client(proxy, Duration::from_secs(8), Duration::from_secs(12))?
        } else {
            telegram_client(proxy, Duration::from_secs(10), Duration::from_secs(30))?
        };
        let poll_client = telegram_client(
            proxy,
            Duration::from_secs(10),
            Duration::from_secs(TELEGRAM_POLL_TIMEOUT_SECS + 25),
        )?;
        Ok(Self {
            api_client,
            poll_client,
            token: token.to_string(),
            api_base: TELEGRAM_API_BASE.to_string(),
        })
    }

    #[cfg(test)]
    pub(super) fn with_base_url(token: &str, api_base: &str) -> Result<Self> {
        transport::ensure_tls_provider();
        let api_client = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(10))
            .build()?;
        let poll_client = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(10))
            .build()?;
        Ok(Self {
            api_client,
            poll_client,
            token: token.to_string(),
            api_base: api_base.trim_end_matches('/').to_string(),
        })
    }

    fn method_url(&self, method: &str) -> String {
        format!("{}/bot{}/{method}", self.api_base, self.token)
    }

    async fn call_json<T: serde::de::DeserializeOwned>(
        &self,
        client: &reqwest::Client,
        method: &str,
        body: &Value,
    ) -> Result<T> {
        let response = client
            .post(self.method_url(method))
            .json(body)
            .send()
            .await
            .map_err(reqwest::Error::without_url)?;
        decode_telegram_response(method, response).await
    }

    pub(super) async fn get_me(&self) -> Result<TgUser> {
        self.call_json(&self.api_client, "getMe", &json!({})).await
    }

    pub(super) async fn get_updates(
        &self,
        offset: i64,
        limit: u8,
        timeout_secs: u64,
    ) -> Result<Vec<TgUpdate>> {
        let client = if timeout_secs > 0 {
            &self.poll_client
        } else {
            &self.api_client
        };
        self.call_json(
            client,
            "getUpdates",
            &json!({
                "offset": offset,
                "limit": limit,
                "timeout": timeout_secs,
                "allowed_updates": ["message", "callback_query"],
            }),
        )
        .await
    }

    pub(super) async fn set_my_commands(&self, commands: &[(String, String)]) -> Result<()> {
        let items: Vec<Value> = commands
            .iter()
            .map(|(command, description)| {
                json!({
                    "command": command,
                    "description": description,
                })
            })
            .collect();
        let _: Value = self
            .call_json(
                &self.api_client,
                "setMyCommands",
                &json!({ "commands": items }),
            )
            .await?;
        Ok(())
    }

    pub(super) async fn send_markdown(
        &self,
        chat_id: i64,
        markdown: &str,
        markup: Option<&InlineKeyboardMarkup>,
    ) -> Result<()> {
        let body = rich_message_body(chat_id, markdown, markup)?;
        let _: Value = self
            .call_json(&self.api_client, "sendRichMessage", &body)
            .await?;
        Ok(())
    }

    pub(super) async fn send_message_draft(
        &self,
        chat_id: i64,
        draft_id: i32,
        text: &str,
    ) -> Result<()> {
        let response = self
            .api_client
            .post(self.method_url("sendMessageDraft"))
            .json(&json!({
                "chat_id": chat_id,
                "draft_id": draft_id,
                "text": text,
            }))
            .send()
            .await
            .map_err(reqwest::Error::without_url)?;
        ensure!(
            response.status().is_success(),
            "Telegram draft rejected ({})",
            response.status()
        );
        Ok(())
    }

    pub(super) async fn answer_callback_query(&self, callback_query_id: &str) -> Result<()> {
        let _: Value = self
            .call_json(
                &self.api_client,
                "answerCallbackQuery",
                &json!({ "callback_query_id": callback_query_id }),
            )
            .await?;
        Ok(())
    }

    pub(super) async fn send_document(&self, chat_id: i64, path: &Path) -> Result<()> {
        if !path.is_file() {
            bail!("file does not exist: {}", path.display());
        }
        let metadata = tokio::fs::metadata(path)
            .await
            .with_context(|| format!("stat {}", path.display()))?;
        ensure!(
            metadata.len() <= TELEGRAM_MAX_UPLOAD_BYTES,
            "Telegram attachment exceeds 50 MiB"
        );
        let bytes = tokio::fs::read(path)
            .await
            .with_context(|| format!("read {}", path.display()))?;
        let file_name = path
            .file_name()
            .and_then(|name| name.to_str())
            .filter(|name| !name.is_empty())
            .unwrap_or("attachment.bin")
            .to_string();
        let part = reqwest::multipart::Part::bytes(bytes).file_name(file_name);
        let form = reqwest::multipart::Form::new()
            .text("chat_id", chat_id.to_string())
            .part("document", part);
        let response = self
            .api_client
            .post(self.method_url("sendDocument"))
            .timeout(Duration::from_secs(120))
            .multipart(form)
            .send()
            .await
            .map_err(reqwest::Error::without_url)?;
        let _: Value = decode_telegram_response("sendDocument", response).await?;
        Ok(())
    }

    pub(super) async fn get_file_path(&self, file_id: &str) -> Result<String> {
        let file: TgFile = self
            .call_json(&self.api_client, "getFile", &json!({ "file_id": file_id }))
            .await?;
        file.file_path
            .filter(|path| !path.is_empty())
            .context("Telegram getFile omitted file_path")
    }

    pub(super) async fn download_file(
        &self,
        file_path: &str,
        output: &mut tokio::fs::File,
    ) -> Result<()> {
        let url = format!("{}/file/bot{}/{file_path}", self.api_base, self.token);
        let mut response = self
            .api_client
            .get(url)
            .timeout(Duration::from_secs(120))
            .send()
            .await
            .map_err(reqwest::Error::without_url)?;
        ensure!(
            response.status().is_success(),
            "Telegram file download failed ({})",
            response.status()
        );
        while let Some(chunk) = response
            .chunk()
            .await
            .map_err(reqwest::Error::without_url)?
        {
            output.write_all(&chunk).await?;
        }
        output.flush().await?;
        Ok(())
    }
}

async fn decode_telegram_response<T: serde::de::DeserializeOwned>(
    method: &str,
    response: reqwest::Response,
) -> Result<T> {
    let status = response.status();
    let payload: TgResponse<T> = response
        .json()
        .await
        .map_err(reqwest::Error::without_url)
        .with_context(|| format!("decode Telegram {method} response ({status})"))?;
    if !status.is_success() || !payload.ok {
        let code = payload
            .error_code
            .map(|c| c.to_string())
            .unwrap_or_else(|| status.as_u16().to_string());
        let description = payload
            .description
            .unwrap_or_else(|| "unknown error".to_string());
        bail!("Telegram {method} rejected ({code}): {description}");
    }
    payload
        .result
        .with_context(|| format!("Telegram {method} response omitted result"))
}

fn telegram_client(
    proxy: Option<&str>,
    connect_timeout: Duration,
    timeout: Duration,
) -> Result<reqwest::Client> {
    transport::ensure_tls_provider();
    let mut client = reqwest::Client::builder()
        .connect_timeout(connect_timeout)
        .timeout(timeout);
    if let Some(proxy) = proxy.filter(|proxy| !proxy.trim().is_empty()) {
        client = client.proxy(
            reqwest::Proxy::all(proxy)
                .with_context(|| format!("configure Telegram HTTP proxy {proxy}"))?,
        );
    }
    Ok(client.build()?)
}

pub(super) fn rich_message_body(
    chat_id: i64,
    markdown: &str,
    markup: Option<&InlineKeyboardMarkup>,
) -> Result<Value> {
    let mut body = json!({
        "chat_id": chat_id,
        "rich_message": {"markdown": markdown},
    });
    if let Some(markup) = markup {
        body["reply_markup"] = serde_json::to_value(markup)?;
    }
    Ok(body)
}

#[cfg(test)]
mod contract_tests {
    use super::*;
    use crate::adapters::mock_http::{MockResponse, MockServer};

    #[tokio::test]
    async fn telegram_api_end_to_end_http_multipart_and_file_download_contract() {
        const TOKEN: &str = "999:SECRET_TG_TOKEN";
        let server = MockServer::start(|req| match (req.method.as_str(), req.path.as_str()) {
            ("POST", "/bot999:SECRET_TG_TOKEN/getMe") => MockResponse::json(
                200,
                json!({ "ok": true, "result": { "id": 42, "is_bot": true, "username": "dwo_bot" } }),
            ),
            ("POST", "/bot999:SECRET_TG_TOKEN/getUpdates") => {
                let body = req.json_body();
                assert_eq!(body["offset"], 100);
                assert_eq!(body["limit"], 10);
                assert_eq!(body["timeout"], 0);
                MockResponse::json(
                    200,
                    json!({
                        "ok": true,
                        "result": [{
                            "update_id": 101,
                            "message": {
                                "message_id": 1,
                                "chat": { "id": 777, "type": "private" },
                                "from": { "id": 777, "is_bot": false, "username": "alice" },
                                "text": "hello bot"
                            }
                        }]
                    }),
                )
            }
            ("POST", "/bot999:SECRET_TG_TOKEN/setMyCommands") => {
                let body = req.json_body();
                assert_eq!(body["commands"][0]["command"], "help");
                MockResponse::json(200, json!({ "ok": true, "result": true }))
            }
            ("POST", "/bot999:SECRET_TG_TOKEN/sendRichMessage") => {
                let body = req.json_body();
                assert_eq!(body["chat_id"], 777);
                assert_eq!(body["rich_message"]["markdown"], "**ok**");
                assert_eq!(
                    body["reply_markup"]["inline_keyboard"][0][0]["callback_data"],
                    "act-allow"
                );
                MockResponse::json(200, json!({ "ok": true, "result": { "message_id": 1 } }))
            }
            ("POST", "/bot999:SECRET_TG_TOKEN/sendMessageDraft") => {
                let body = req.json_body();
                assert_eq!(body["chat_id"], 777);
                assert_eq!(body["draft_id"], 9);
                assert_eq!(body["text"], "streaming...");
                MockResponse::json(200, json!({ "ok": true, "result": true }))
            }
            ("POST", "/bot999:SECRET_TG_TOKEN/answerCallbackQuery") => {
                assert_eq!(req.json_body()["callback_query_id"], "cb-1");
                MockResponse::json(200, json!({ "ok": true, "result": true }))
            }
            ("POST", "/bot999:SECRET_TG_TOKEN/sendDocument") => {
                let ct = req.header("content-type").unwrap_or_default();
                assert!(ct.starts_with("multipart/form-data;"), "ct={ct}");
                let text = req.text_body();
                assert!(text.contains("name=\"chat_id\""), "missing chat_id part");
                assert!(text.contains("777"), "missing chat_id value");
                assert!(
                    text.contains("name=\"document\"; filename=\"report.txt\""),
                    "missing document filename: {text}"
                );
                assert!(text.contains("hello-attachment-bytes"), "missing file body");
                MockResponse::json(200, json!({ "ok": true, "result": { "message_id": 2 } }))
            }
            ("POST", "/bot999:SECRET_TG_TOKEN/getFile") => {
                assert_eq!(req.json_body()["file_id"], "file-xyz");
                MockResponse::json(
                    200,
                    json!({ "ok": true, "result": { "file_path": "docs/sample.bin" } }),
                )
            }
            ("GET", "/file/bot999:SECRET_TG_TOKEN/docs/sample.bin") => {
                MockResponse::bytes(200, b"\x00\x01binary-payload\xff".to_vec())
            }
            other => panic!("unexpected Telegram mock request: {other:?}"),
        })
        .await;

        let api = TelegramApi::with_base_url(TOKEN, &server.base_url).unwrap();
        let me = api.get_me().await.unwrap();
        assert_eq!(me.id, 42);
        assert_eq!(me.username.as_deref(), Some("dwo_bot"));

        let updates = api.get_updates(100, 10, 0).await.unwrap();
        assert_eq!(updates.len(), 1);
        assert_eq!(updates[0].update_id, 101);

        api.set_my_commands(&[("help".into(), "Show help".into())])
            .await
            .unwrap();

        let markup = InlineKeyboardMarkup {
            inline_keyboard: vec![vec![InlineKeyboardButton {
                text: "允许".into(),
                callback_data: "act-allow".into(),
            }]],
        };
        api.send_markdown(777, "**ok**", Some(&markup))
            .await
            .unwrap();
        api.send_message_draft(777, 9, "streaming...")
            .await
            .unwrap();
        api.answer_callback_query("cb-1").await.unwrap();

        let dir = tempfile::tempdir().unwrap();
        let upload_path = dir.path().join("report.txt");
        tokio::fs::write(&upload_path, b"hello-attachment-bytes")
            .await
            .unwrap();
        api.send_document(777, &upload_path).await.unwrap();

        let remote_path = api.get_file_path("file-xyz").await.unwrap();
        assert_eq!(remote_path, "docs/sample.bin");
        let download_path = dir.path().join("downloaded.bin");
        let mut out = tokio::fs::File::create(&download_path).await.unwrap();
        api.download_file(&remote_path, &mut out).await.unwrap();
        assert_eq!(
            tokio::fs::read(&download_path).await.unwrap(),
            b"\x00\x01binary-payload\xff"
        );
        assert_eq!(server.requests().len(), 9);
    }

    #[tokio::test]
    async fn telegram_api_errors_surface_code_without_leaking_token() {
        const TOKEN: &str = "123:SUPER_SECRET_TOKEN";
        let server = MockServer::start(|_| {
            MockResponse::json(
                401,
                json!({
                    "ok": false,
                    "error_code": 401,
                    "description": "Unauthorized"
                }),
            )
        })
        .await;

        let api = TelegramApi::with_base_url(TOKEN, &server.base_url).unwrap();
        let err = api.get_me().await.unwrap_err().to_string();
        assert!(err.contains("401"), "err={err}");
        assert!(err.contains("Unauthorized"), "err={err}");
        assert!(!err.contains(TOKEN), "token leaked in error: {err}");
    }
}
