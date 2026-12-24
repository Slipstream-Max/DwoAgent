use std::{path::Path, time::Duration};

use anyhow::{Context, Result, bail, ensure};
use async_trait::async_trait;
use serde_json::{Value, json};
use tokio::{
    sync::mpsc,
    task::JoinHandle,
    time::{Instant, sleep, sleep_until, timeout},
};
use url::Url;

use super::socket::{self, PairTask, PrivateMessage};
use crate::core::bridge::LiveStream;
use crate::core::manager::SocketSecret;
use crate::shared::render::{CHANNEL_TEXT_CHUNK_CHARS, split_message_utf16};
use crate::shared::transport::{self, Ws};
use crate::{ChannelKind, ChannelManager};

const REST: &str = "https://discord.com/api/v10";
const GATEWAY: &str = "wss://gateway.discord.gg/?v=10&encoding=json";

#[derive(Clone)]
pub(crate) struct DiscordRest {
    http: reqwest::Client,
    token: String,
}

impl DiscordRest {
    fn request(&self, method: reqwest::Method, path: &str) -> reqwest::RequestBuilder {
        self.http
            .request(method, format!("{REST}{path}"))
            .header("Authorization", format!("Bot {}", self.token))
    }

    async fn request_json(&self, request: reqwest::RequestBuilder) -> Result<Value> {
        for attempt in 0..=2 {
            let response = request
                .try_clone()
                .context("cannot retry Discord request")?
                .send()
                .await
                .map_err(reqwest::Error::without_url)?;
            if response.status() == reqwest::StatusCode::TOO_MANY_REQUESTS && attempt < 2 {
                let limit: Value = response.json().await.map_err(reqwest::Error::without_url)?;
                let delay = limit["retry_after"]
                    .as_f64()
                    .context("Discord rate limited request")?;
                ensure!(
                    (0.0..=10.0).contains(&delay),
                    "Discord rate limited request"
                );
                sleep(Duration::from_secs_f64(delay.max(0.05))).await;
                continue;
            }
            return decode(response).await;
        }
        unreachable!()
    }

    pub(crate) async fn text(&self, chat: &str, text: &str) -> Result<()> {
        for chunk in split_message_utf16(text, CHANNEL_TEXT_CHUNK_CHARS) {
            self.put(chat, None, chunk).await?;
        }
        Ok(())
    }

    async fn put(&self, chat: &str, id: Option<&str>, text: &str) -> Result<Value> {
        ensure!(snowflake(chat), "invalid Discord chat id");
        let path = format!("/channels/{chat}/messages");
        let request = if let Some(id) = id {
            ensure!(snowflake(id), "invalid Discord message id");
            self.request(reqwest::Method::PATCH, &format!("{path}/{id}"))
        } else {
            self.request(reqwest::Method::POST, &path)
        };
        self.request_json(
            request.json(&json!({"content": text, "allowed_mentions": {"parse": []}})),
        )
        .await
    }

    pub(crate) async fn file(&self, chat: &str, path: &Path) -> Result<()> {
        ensure!(snowflake(chat), "invalid Discord chat id");
        let size = tokio::fs::metadata(path).await?.len();
        ensure!(
            size <= 10 * 1024 * 1024,
            "Discord attachment exceeds 10 MiB"
        );
        let name = path
            .file_name()
            .context("invalid filename")?
            .to_string_lossy()
            .into_owned();
        let form = reqwest::multipart::Form::new().part(
            "files[0]",
            reqwest::multipart::Part::bytes(tokio::fs::read(path).await?).file_name(name),
        );
        decode(
            self.request(reqwest::Method::POST, &format!("/channels/{chat}/messages"))
                .multipart(form)
                .send()
                .await
                .map_err(reqwest::Error::without_url)?,
        )
        .await?;
        Ok(())
    }
}

pub(crate) struct DiscordLiveStream {
    rest: DiscordRest,
    chat: String,
    message_id: Option<String>,
}

impl DiscordLiveStream {
    pub(crate) fn new(rest: DiscordRest, chat: String) -> Self {
        Self {
            rest,
            chat,
            message_id: None,
        }
    }

    async fn write(&mut self, text: &str, send_continuations: bool) -> Result<()> {
        let chunks = split_message_utf16(text, CHANNEL_TEXT_CHUNK_CHARS);
        let mut iter = chunks.into_iter();
        let Some(first) = iter.next() else {
            return Ok(());
        };
        let response = self
            .rest
            .put(&self.chat, self.message_id.as_deref(), first)
            .await?;
        if self.message_id.is_none() {
            self.message_id = response["id"]
                .as_str()
                .filter(|id| snowflake(id))
                .map(ToOwned::to_owned);
            ensure!(
                self.message_id.is_some(),
                "Discord response omitted message id"
            );
        }
        if send_continuations {
            for chunk in iter {
                // The first chunk has already been committed. Retrying the whole
                // answer would duplicate it if a continuation fails.
                if self.rest.put(&self.chat, None, chunk).await.is_err() {
                    tracing::warn!("could not send Discord reply continuation");
                    break;
                }
            }
        }
        Ok(())
    }
}

#[async_trait]
impl LiveStream for DiscordLiveStream {
    async fn update(&mut self, accumulated: &str) -> Result<()> {
        self.write(accumulated, false).await
    }

    async fn finish(mut self: Box<Self>, final_text: &str) -> Result<()> {
        if self.message_id.is_none() {
            return self.rest.text(&self.chat, final_text).await;
        }
        self.write(final_text, true).await
    }

    async fn abort(mut self: Box<Self>, partial_text: &str) -> Result<()> {
        if partial_text.trim().is_empty() {
            return Ok(());
        }
        if self.message_id.is_none() {
            return self.rest.text(&self.chat, partial_text).await;
        }
        self.write(partial_text, true).await
    }
}

pub(crate) struct Client {
    rest: DiscordRest,
    proxy: Option<Url>,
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
    pub(crate) fn new(token: &str, proxy: Option<&str>) -> Result<Self> {
        let proxy = proxy.map(transport::proxy_url).transpose()?;
        transport::ensure_tls_provider();
        let mut builder = reqwest::Client::builder()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .timeout(Duration::from_secs(12));
        if let Some(proxy) = &proxy {
            builder = builder.proxy(
                reqwest::Proxy::all(proxy.as_str())
                    .map_err(|_| anyhow::anyhow!("invalid Discord proxy"))?,
            );
        }
        Ok(Self {
            rest: DiscordRest {
                http: builder.build()?,
                token: token.into(),
            },
            proxy,
            task: None,
        })
    }

    pub(crate) fn rest(&self) -> DiscordRest {
        self.rest.clone()
    }

    pub(crate) async fn start(
        &mut self,
        bot: &str,
        incoming: mpsc::Sender<PrivateMessage>,
    ) -> Result<()> {
        let mut resume = Resume::default();
        let mut gateway = open(
            &self.rest.token,
            self.proxy.as_ref(),
            &mut resume,
            bot,
            &incoming,
        )
        .await?;
        let token = self.rest.token.clone();
        let proxy = self.proxy.clone();
        let bot = bot.to_string();
        self.task = Some(tokio::spawn(async move {
            loop {
                if gateway.messages(&mut resume, &incoming).await.is_ok() {
                    break;
                }
                let mut delay = 1u64;
                loop {
                    tokio::select! { _ = incoming.closed() => return, _ = sleep(Duration::from_secs(delay)) => {} }
                    match open(&token, proxy.as_ref(), &mut resume, &bot, &incoming).await {
                        Ok(next) => {
                            gateway = next;
                            break;
                        }
                        Err(_) => {
                            resume = Resume::default();
                            delay = (delay * 2).min(60);
                        }
                    }
                }
            }
        }));
        Ok(())
    }

    pub(crate) async fn text(&self, chat: &str, text: &str) -> Result<()> {
        self.rest.text(chat, text).await
    }

    pub(crate) async fn file(&self, chat: &str, path: &Path) -> Result<()> {
        self.rest.file(chat, path).await
    }
}

async fn decode(response: reqwest::Response) -> Result<Value> {
    let status = response.status();
    ensure!(
        status.is_success(),
        "Discord request failed (HTTP {status})"
    );
    response
        .json()
        .await
        .map_err(reqwest::Error::without_url)
        .context("invalid Discord REST response")
}

fn snowflake(id: &str) -> bool {
    id.parse::<u64>().is_ok_and(|id| id > 0) && id.bytes().all(|b| b.is_ascii_digit())
}

fn message(frame: &Value) -> Option<PrivateMessage> {
    let d = &frame["d"];
    let author = &d["author"];
    if frame["t"] != "MESSAGE_CREATE"
        || !d["guild_id"].is_null()
        || !d["webhook_id"].is_null()
        || author["bot"] == true
        || author["system"] == true
        || d["type"] != 0
    {
        return None;
    }
    Some(PrivateMessage {
        user: author["id"].as_str().filter(|id| snowflake(id))?.into(),
        chat: d["channel_id"].as_str().filter(|id| snowflake(id))?.into(),
        id: d["id"].as_str().filter(|id| snowflake(id))?.into(),
        text: d["content"].as_str()?.into(),
        request: None,
    })
}

#[derive(Default)]
struct Resume {
    session: String,
    url: String,
    seq: Option<u64>,
}

struct Gateway {
    ws: Ws,
    every: Duration,
    next: Instant,
    awaiting: bool,
}

async fn open(
    token: &str,
    proxy: Option<&Url>,
    resume: &mut Resume,
    bot: &str,
    incoming: &mpsc::Sender<PrivateMessage>,
) -> Result<Gateway> {
    timeout(Duration::from_secs(14), async {
        let reconnecting = !resume.session.is_empty();
        let url = if reconnecting { resume.url.as_str() } else { GATEWAY };
        let mut ws = transport::dial(url, proxy).await?;
        let hello = transport::read(&mut ws).await?;
        ensure!(hello["op"] == 10, "Discord gateway did not send HELLO");
        let ms = hello["d"]["heartbeat_interval"].as_u64().filter(|value| (1000..=120000).contains(value)).context("invalid Discord heartbeat interval")?;
        if reconnecting {
            transport::write(&mut ws, json!({"op": 6, "d": {"token": token, "session_id": resume.session, "seq": resume.seq}})).await?;
        } else {
            transport::write(&mut ws, json!({"op": 2, "d": {"token": token, "intents": 4096, "properties": {"os": std::env::consts::OS, "browser": "DwoAgent", "device": "DwoAgent"}}})).await?;
        }
        let every = Duration::from_millis(ms);
        let mut gateway = Gateway { ws, every, next: Instant::now() + Duration::from_millis((uuid::Uuid::new_v4().as_u128() % u128::from(ms)) as u64), awaiting: false };
        loop {
            let frame = gateway.next(resume).await?;
            match frame["t"].as_str() {
                Some("READY") => {
                    ensure!(frame["d"]["user"]["id"] == bot, "Discord token belongs to a different bot");
                    resume.session = frame["d"]["session_id"].as_str().context("Discord omitted gateway session")?.into();
                    let mut url = Url::parse(frame["d"]["resume_gateway_url"].as_str().unwrap_or(GATEWAY))?;
                    ensure!(url.scheme() == "wss" && url.host_str().is_some_and(|h| h == "gateway.discord.gg" || h.ends_with(".discord.gg")) && url.username().is_empty() && url.password().is_none(), "invalid Discord resume host");
                    url.set_query(Some("v=10&encoding=json"));
                    resume.url = url.to_string();
                    return Ok(gateway);
                }
                Some("RESUMED") if reconnecting => return Ok(gateway),
                // Discord replays missed dispatches *before* the RESUMED event.
                _ if reconnecting => forward_private(&frame, incoming).await?,
                _ => {}
            }
        }
    }).await.context("Discord gateway authentication timed out")?
}

impl Gateway {
    async fn next(&mut self, resume: &mut Resume) -> Result<Value> {
        loop {
            let frame = tokio::select! {
                _ = sleep_until(self.next) => {
                    ensure!(!self.awaiting, "Discord missed heartbeat acknowledgment");
                    transport::write(&mut self.ws, json!({"op": 1, "d": resume.seq})).await?;
                    self.awaiting = true;
                    self.next = Instant::now() + self.every;
                    continue;
                }
                frame = transport::read(&mut self.ws) => frame?,
            };
            match frame["op"].as_u64() {
                Some(0) => {
                    if let Some(seq) = frame["s"].as_u64() {
                        resume.seq = Some(seq);
                    }
                    return Ok(frame);
                }
                Some(1) => {
                    transport::write(&mut self.ws, json!({"op": 1, "d": resume.seq})).await?;
                    self.awaiting = true;
                }
                Some(7) => bail!("Discord requested reconnect"),
                Some(9) => {
                    if frame["d"] != true {
                        *resume = Resume::default();
                    }
                    bail!("Discord invalidated gateway session");
                }
                Some(11) => self.awaiting = false,
                _ => {}
            }
        }
    }

    async fn messages(
        &mut self,
        resume: &mut Resume,
        tx: &mpsc::Sender<PrivateMessage>,
    ) -> Result<()> {
        loop {
            let frame = tokio::select! { _ = tx.closed() => return Ok(()), frame = self.next(resume) => frame? };
            forward_private(&frame, tx).await?;
        }
    }
}

async fn forward_private(frame: &Value, tx: &mpsc::Sender<PrivateMessage>) -> Result<()> {
    if let Some(msg) = message(frame) {
        tx.send(msg)
            .await
            .map_err(|_| anyhow::anyhow!("Discord inbox closed"))?;
    }
    Ok(())
}

pub(crate) async fn begin(
    channels: &ChannelManager,
    binding_id: &str,
    code: String,
    expires: Instant,
) -> Result<(PairTask, Value)> {
    let token = channels.load_discord_token().await?;
    let config = channels.config(ChannelKind::Discord);
    let mut client = Client::new(&token, config.proxy.as_deref())?;
    let user = client
        .rest
        .request_json(client.rest.request(reqwest::Method::GET, "/users/@me"))
        .await?;
    ensure!(user["bot"] == true, "Discord requires a Bot Token");
    let bot_id = user["id"]
        .as_str()
        .filter(|id| snowflake(id))
        .context("Discord omitted bot id")?
        .to_owned();
    channels
        .ensure_new_account(ChannelKind::Discord, &bot_id, "")
        .await?;
    let bot_username = user["username"]
        .as_str()
        .context("Discord omitted bot username")?;
    let response = json!({"binding_id": binding_id, "code": code, "bot_username": bot_username});
    let (tx, mut rx) = mpsc::channel(32);
    client.start(&bot_id, tx).await?;
    let worker = tokio::spawn(async move {
        let _client = client;
        loop {
            let msg = tokio::select! { _ = sleep_until(expires) => bail!("Discord pairing code expired"), msg = rx.recv() => msg.context("Discord gateway stopped")? };
            if socket::is_bind(&msg.text, &code) {
                return Ok(SocketSecret {
                    bot_id,
                    credential: token,
                    user_id: msg.user,
                    chat_id: msg.chat,
                });
            }
        }
    });
    Ok((worker, response))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_human_private_messages_are_parsed() {
        let mut event = json!({"t":"MESSAGE_CREATE","d":{"id":"13","channel_id":"12","type":0,"content":"hi","author":{"id":"11"}}});
        assert_eq!(message(&event).unwrap().chat, "12");
        event["d"]["guild_id"] = json!("14");
        assert!(message(&event).is_none());
        event["d"]["guild_id"] = Value::Null;
        event["d"]["author"]["bot"] = json!(true);
        assert!(message(&event).is_none());
    }

    #[test]
    fn chunks_do_not_split_surrogate_pairs_or_lose_content() {
        let text = format!("{}🧪!", "a".repeat(1999));
        let parts = split_message_utf16(&text, 2000);
        assert_eq!(parts[1], "🧪!");
        assert_eq!(parts.concat(), text);
    }

    #[tokio::test]
    async fn replayed_private_messages_keep_order_with_a_busy_inbox() {
        let (tx, mut rx) = mpsc::channel(1);
        let event = |id: &str| json!({"op":0,"t":"MESSAGE_CREATE","d":{"id":id,"channel_id":"12","type":0,"content":"hi","author":{"id":"11"}}});
        forward_private(&event("13"), &tx).await.unwrap();
        let next = tokio::spawn(async move { forward_private(&event("14"), &tx).await });
        assert_eq!(rx.recv().await.unwrap().id, "13");
        next.await.unwrap().unwrap();
        assert_eq!(rx.recv().await.unwrap().id, "14");
    }
}
