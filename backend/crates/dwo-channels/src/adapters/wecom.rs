use std::{path::Path, sync::Weak, time::Duration};

use anyhow::{Context, Result, bail, ensure};
use async_trait::async_trait;
use base64::{Engine, engine::general_purpose::STANDARD};
use md5::{Digest, Md5};
use serde_json::{Value, json};
use tokio::{
    sync::{mpsc, oneshot},
    task::JoinHandle,
    time::{Instant, sleep, sleep_until, timeout},
};
use uuid::Uuid;

use super::socket::{self, PairTask, PrivateMessage};
use crate::core::bridge::LiveStream;
use crate::core::manager::SocketSecret;
use crate::shared::render::{CHANNEL_TEXT_CHUNK_CHARS, split_message};
use crate::shared::transport::{self, Ws};
use crate::{ChannelKind, ChannelManager};

const WS: &str = "wss://openws.work.weixin.qq.com";
const QR: &str = "https://work.weixin.qq.com/ai/qc";
const LIMIT: usize = 20_480;
const CHUNK: usize = 512 * 1024;
const ACK: Duration = Duration::from_secs(8);

struct Request {
    cmd: &'static str,
    id: String,
    body: Value,
    result: oneshot::Sender<Result<Value>>,
}

#[derive(Clone)]
pub(crate) struct WecomSender {
    requests: mpsc::Sender<Request>,
}

impl WecomSender {
    async fn command(&self, cmd: &'static str, id: Option<&str>, body: Value) -> Result<Value> {
        timeout(ACK + ACK, async {
            let (result, rx) = oneshot::channel();
            self.requests
                .send(Request {
                    cmd,
                    id: id.map(str::to_owned).unwrap_or_else(|| req_id(cmd)),
                    body,
                    result,
                })
                .await
                .map_err(|_| anyhow::anyhow!("WeCom connection stopped"))?;
            rx.await
                .context("WeCom connection lost before acknowledgment")?
        })
        .await
        .context("WeCom command timed out")?
    }

    pub(crate) async fn text(&self, chat: &str, text: &str) -> Result<()> {
        for chunk in split_message(text, CHANNEL_TEXT_CHUNK_CHARS) {
            self.command(
                "aibot_send_msg",
                None,
                json!({"chatid":chat,"msgtype":"markdown","markdown":{"content":chunk}}),
            )
            .await?;
        }
        Ok(())
    }
}

pub(crate) struct WecomLiveStream {
    sender: WecomSender,
    chat: String,
    req_id: String,
    stream_id: Option<String>,
    last_sent: String,
}

impl WecomLiveStream {
    pub(crate) fn new(sender: WecomSender, chat: String, req_id: String) -> Self {
        Self {
            sender,
            chat,
            req_id,
            stream_id: None,
            last_sent: String::new(),
        }
    }

    async fn send_frame(&mut self, text: &str, done: bool) -> Result<()> {
        let (head, tail) = text.split_at(text.floor_char_boundary(LIMIT));
        let id = self
            .stream_id
            .get_or_insert_with(|| Uuid::new_v4().simple().to_string())
            .clone();
        self.sender
            .command(
                "aibot_respond_msg",
                Some(&self.req_id),
                json!({"msgtype":"stream","stream":{"id":id,"finish":done,"content":head}}),
            )
            .await?;
        self.last_sent.clear();
        self.last_sent.push_str(head);
        if done && !tail.is_empty() && self.sender.text(&self.chat, tail).await.is_err() {
            tracing::warn!("could not send WeCom reply continuation");
        }
        Ok(())
    }
}

#[async_trait]
impl LiveStream for WecomLiveStream {
    async fn update(&mut self, accumulated: &str) -> Result<()> {
        self.send_frame(accumulated, false).await
    }

    async fn finish(mut self: Box<Self>, final_text: &str) -> Result<()> {
        if self.stream_id.is_none() {
            return self.sender.text(&self.chat, final_text).await;
        }
        self.send_frame(final_text, true).await
    }

    async fn abort(mut self: Box<Self>, partial_text: &str) -> Result<()> {
        if self.stream_id.is_some() {
            let content = if !partial_text.trim().is_empty() {
                partial_text.to_string()
            } else {
                self.last_sent.clone()
            };
            self.send_frame(&content, true).await?;
        } else if !partial_text.trim().is_empty() {
            self.sender.text(&self.chat, partial_text).await?;
        }
        Ok(())
    }
}

pub(crate) struct Client {
    secret: SocketSecret,
    sender: Option<WecomSender>,
    task: Option<JoinHandle<()>>,
}

impl Drop for Client {
    fn drop(&mut self) {
        if let Some(task) = &self.task {
            task.abort();
        }
    }
}

impl Client {
    pub(crate) fn new(secret: SocketSecret) -> Self {
        Self {
            secret,
            sender: None,
            task: None,
        }
    }

    pub(crate) fn sender(&self) -> Option<WecomSender> {
        self.sender.clone()
    }

    pub(crate) async fn start(&mut self, incoming: mpsc::Sender<PrivateMessage>) -> Result<()> {
        let mut ws = open(&self.secret).await?;
        let (tx, mut rx) = mpsc::channel::<Request>(32);
        let secret = self.secret.clone();
        self.sender = Some(WecomSender { requests: tx });
        self.task = Some(tokio::spawn(async move {
            loop {
                match run(&mut ws, &secret.bot_id, &incoming, &mut rx).await {
                    Ok(()) => return,
                    Err(error) if error.is::<Replaced>() => return,
                    Err(_) => {}
                }
                let mut delay = 1u64;
                loop {
                    tokio::select! {
                        _ = incoming.closed() => return,
                        req = rx.recv() => match req {
                            None => return,
                            Some(req) => { let _ = req.result.send(Err(anyhow::anyhow!("WeCom connection is reconnecting"))); }
                        },
                        _ = sleep(Duration::from_secs(delay)) => {
                            match open(&secret).await {
                                Ok(next) => { ws = next; break; }
                                Err(_) => delay = (2 * delay).min(60),
                            }
                        }
                    }
                }
            }
        }));
        Ok(())
    }

    async fn command(&self, cmd: &'static str, id: Option<&str>, body: Value) -> Result<Value> {
        self.sender
            .as_ref()
            .context("WeCom connection is not running")?
            .command(cmd, id, body)
            .await
    }

    pub(crate) async fn text(&self, chat: &str, text: &str) -> Result<()> {
        self.sender
            .as_ref()
            .context("WeCom connection is not running")?
            .text(chat, text)
            .await
    }

    pub(crate) async fn file(&self, chat: &str, path: &Path) -> Result<()> {
        let size = tokio::fs::metadata(path).await?.len();
        ensure!(
            size > 0 && size <= 100 * CHUNK as u64,
            "WeCom attachment must be between 1 byte and 50 MiB"
        );
        let bytes = tokio::fs::read(path).await?;
        let count = bytes.len().div_ceil(CHUNK);
        ensure!((1..=100).contains(&count), "WeCom attachment size changed");
        let name = path
            .file_name()
            .context("invalid filename")?
            .to_string_lossy();
        let upload = self.command("aibot_upload_media_init", None, json!({"type":"file","filename":name,"total_size":bytes.len(),"total_chunks":count,"md5":format!("{:x}",Md5::digest(&bytes))})).await?;
        let upload = upload["upload_id"]
            .as_str()
            .context("WeCom did not return an upload ID")?;
        for (i, chunk) in bytes.chunks(CHUNK).enumerate() {
            self.command(
                "aibot_upload_media_chunk",
                None,
                json!({"upload_id":upload,"chunk_index":i,"base64_data":STANDARD.encode(chunk)}),
            )
            .await?;
        }
        let media = self
            .command(
                "aibot_upload_media_finish",
                None,
                json!({"upload_id":upload}),
            )
            .await?;
        let media = media["media_id"]
            .as_str()
            .context("WeCom did not return a media ID")?;
        self.command(
            "aibot_send_msg",
            None,
            json!({"chatid":chat,"msgtype":"file","file":{"media_id":media}}),
        )
        .await?;
        Ok(())
    }
}

#[derive(Debug)]
struct Replaced;
impl std::fmt::Display for Replaced {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("WeCom connection replaced by another client")
    }
}
impl std::error::Error for Replaced {}

fn req_id(cmd: &str) -> String {
    format!("{cmd}_{}", Uuid::new_v4().simple())
}

fn envelope(cmd: &str, id: &str, body: Value) -> Value {
    let mut frame = json!({"cmd":cmd,"headers":{"req_id":id}});
    if !body.is_null() {
        frame["body"] = body;
    }
    frame
}

fn response(frame: &Value) -> Result<Value> {
    let code = frame["errcode"]
        .as_i64()
        .context("WeCom did not acknowledge the command")?;
    ensure!(code == 0, "WeCom rejected the command ({code})");
    Ok(frame["body"].clone())
}

async fn open(secret: &SocketSecret) -> Result<Ws> {
    let mut ws = transport::dial(WS, None).await?;
    let id = req_id("aibot_subscribe");
    transport::write(
        &mut ws,
        envelope(
            "aibot_subscribe",
            &id,
            json!({"bot_id":secret.bot_id,"secret":secret.credential}),
        ),
    )
    .await?;
    timeout(ACK, async {
        loop {
            let frame = transport::read(&mut ws).await?;
            if frame["headers"]["req_id"] == id {
                return response(&frame).map(|_| ());
            }
        }
    })
    .await
    .context("WeCom authentication timed out")??;
    Ok(ws)
}

fn private_message(frame: &Value, bot: &str) -> Option<PrivateMessage> {
    let body = &frame["body"];
    if frame["cmd"] != "aibot_msg_callback"
        || body["chattype"] != "single"
        || body["msgtype"] != "text"
        || body["aibotid"] != bot
    {
        return None;
    }
    let required = |value: &Value| {
        value
            .as_str()
            .filter(|text| !text.is_empty())
            .map(str::to_owned)
    };
    let user = required(&body["from"]["userid"])?;
    Some(PrivateMessage {
        chat: user.clone(),
        user,
        id: required(&body["msgid"])?,
        text: body["text"]["content"].as_str()?.into(),
        request: Some(required(&frame["headers"]["req_id"])?),
    })
}

async fn run(
    ws: &mut Ws,
    bot: &str,
    incoming: &mpsc::Sender<PrivateMessage>,
    rx: &mut mpsc::Receiver<Request>,
) -> Result<()> {
    let mut pending: Option<Request> = None;
    let mut ping: Option<String> = None;
    let mut next_ping = Instant::now() + Duration::from_secs(30);
    let mut deadline: Option<Instant> = None;
    loop {
        tokio::select! {
            _ = incoming.closed() => return Ok(()),
            _ = async { sleep_until(deadline.expect("pending command")).await }, if deadline.is_some() => bail!("WeCom command acknowledgment timed out"),
            _ = sleep_until(next_ping) => {
                ensure!(ping.is_none(), "WeCom missed heartbeat acknowledgement");
                let id = req_id("ping");
                transport::write(ws, envelope("ping", &id, Value::Null)).await?;
                ping = Some(id);
                next_ping = Instant::now() + Duration::from_secs(30);
            }
            request = rx.recv(), if pending.is_none() => {
                let Some(req) = request else { return Ok(()); };
                if req.result.is_closed() { continue; }
                transport::write(ws, envelope(req.cmd, &req.id, req.body.clone())).await?;
                deadline = Some(Instant::now() + ACK);
                pending = Some(req);
            }
            frame = transport::read(ws) => {
                let frame = frame?;
                if let Some(msg) = private_message(&frame, bot) {
                    let _ = incoming.try_send(msg);
                } else if frame["cmd"] == "aibot_event_callback" && frame["body"]["event"]["eventtype"] == "disconnected_event" {
                    return Err(Replaced.into());
                } else if frame.get("errcode").is_some() && let Some(id) = frame["headers"]["req_id"].as_str() {
                    if ping.as_deref() == Some(id) { response(&frame)?; ping = None; }
                    if pending.as_ref().is_some_and(|req| req.id == id) && let Some(req) = pending.take() {
                        deadline = None;
                        let _ = req.result.send(response(&frame));
                    }
                }
            }
        }
    }
}

async fn qr_data(client: &reqwest::Client, path: &str, query: &[(&str, &str)]) -> Result<Value> {
    let response = client
        .get(format!("{QR}/{path}"))
        .query(query)
        .send()
        .await
        .map_err(reqwest::Error::without_url)?;
    ensure!(
        response.status().is_success(),
        "WeCom QR service returned HTTP {}",
        response.status()
    );
    let payload: Value = response.json().await.map_err(reqwest::Error::without_url)?;
    parse_qr_data(payload)
}

fn parse_qr_data(mut payload: Value) -> Result<Value> {
    ensure!(
        payload["errcode"].is_null() || payload["errcode"] == 0,
        "WeCom QR service rejected the request"
    );
    let data = payload["data"].take();
    ensure!(data.is_object(), "WeCom QR service omitted data");
    Ok(data)
}

pub(crate) async fn begin(
    channels: Weak<ChannelManager>,
    binding: &str,
    code: String,
    expires: Instant,
) -> Result<(PairTask, Value)> {
    transport::ensure_tls_provider();
    let client = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(10))
        .build()?;
    let platform = match std::env::consts::OS {
        "macos" => "1",
        "windows" => "2",
        _ => "3",
    };
    let data = qr_data(
        &client,
        "generate",
        &[("source", "wecom_cli_external"), ("plat", platform)],
    )
    .await?;
    let scode = data["scode"]
        .as_str()
        .filter(|s| !s.is_empty())
        .context("WeCom omitted QR session")?
        .to_owned();
    let url = data["auth_url"].as_str().context("WeCom omitted QR URL")?;
    let url = url::Url::parse(url).map_err(|_| anyhow::anyhow!("invalid WeCom QR URL"))?;
    ensure!(
        url.scheme() == "https"
            && url.host_str().is_some_and(|host| matches!(
                host,
                "work.weixin.qq.com" | "open.work.weixin.qq.com" | "weixin.qq.com"
            )),
        "unexpected WeCom QR URL"
    );
    let payload = json!({"binding_id":binding,"qrcode":url.as_str(),"code":code});
    let worker = tokio::spawn(async move {
        timeout(expires.saturating_duration_since(Instant::now()), async {
            let mut secret = loop {
                sleep(Duration::from_secs(3)).await;
                match qr_data(&client, "query_result", &[("scode", &scode)]).await {
                    Ok(data) if data["status"] == "success" => {
                        let info = &data["bot_info"];
                        break SocketSecret { bot_id: info["botid"].as_str().filter(|s| !s.is_empty()).context("WeCom omitted bot ID")?.into(), credential: info["secret"].as_str().filter(|s| !s.is_empty()).context("WeCom omitted bot credentials")?.into(), user_id: String::new(), chat_id: String::new() };
                    }
                    Ok(data) if matches!(data["status"].as_str(), Some("expired" | "cancelled" | "failed")) => bail!("WeCom QR authorization did not complete"),
                    Ok(_) => {}
                    Err(error) => { tracing::debug!("WeCom QR poll unavailable: {error}"); }
                }
            };
            // The QR response grants a bot credential, not the scanning user's
            // identity. Do not grant access to the first person who messages it.
            channels.upgrade().context("channel manager stopped")?
                .ensure_new_account(ChannelKind::Wecom, &secret.bot_id, "").await?;
            let (tx, incoming) = mpsc::channel(32);
            let mut ws = open(&secret).await?;
            let (_keep_open, mut requests) = mpsc::channel(1);
            tokio::pin!(incoming);
            tokio::select! {
                result = run(&mut ws, &secret.bot_id, &tx, &mut requests) => { result?; bail!("WeCom pairing connection stopped"); }
                user = async { loop {
                    let msg = incoming.recv().await.context("WeCom pairing connection stopped")?;
                    if socket::is_bind(&msg.text, &code) { return Ok::<String, anyhow::Error>(msg.user); }
                } } => { secret.user_id = user?; secret.chat_id = secret.user_id.clone(); }
            }
            Ok(secret)
        }).await.context("WeCom pairing expired")?
    });
    Ok((worker, payload))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn qr_endpoint_may_not_include_errcode() {
        assert_eq!(
            parse_qr_data(json!({"data":{"status":"init"}})).unwrap()["status"],
            "init"
        );
        assert!(parse_qr_data(json!({"errcode":40001})).is_err());
    }
    #[test]
    fn callback_is_bound_to_this_robot_and_a_private_sender() {
        let mut frame = json!({"cmd":"aibot_msg_callback","headers":{"req_id":"r1"},"body":{"aibotid":"a","msgid":"m","chattype":"single","msgtype":"text","from":{"userid":"alice"},"text":{"content":"hi"}}});
        assert_eq!(private_message(&frame, "a").unwrap().chat, "alice");
        assert!(private_message(&frame, "b").is_none());
        frame["body"]["chattype"] = json!("group");
        assert!(private_message(&frame, "a").is_none());
    }
}
