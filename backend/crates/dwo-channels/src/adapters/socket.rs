use std::{collections::HashMap, path::Path, sync::Arc, time::Duration};

use anyhow::{Context, Result};
use async_trait::async_trait;
use dwo_agent_service::{MessageContent, TurnId};
use dwo_context::routes_to_channel_command;
use serde_json::Value;
use tokio::{
    sync::{Mutex, mpsc},
    time::Instant,
};
use uuid::Uuid;

use crate::core::bridge::{
    ChannelIngress, ConversationId, ConversationTransport, LiveStream, SelectedSessionState,
};
use crate::core::command::parse_command;
use crate::core::gateway::{
    ChannelAdapter, ChannelBinder, ChannelRuntime, ChannelStarter, PreparedChannel,
};
use crate::core::manager::{ChannelState, PendingBindStore, PendingLookup, SocketSecret};
use crate::core::outbox::DeferredTransport;
use crate::{ChannelBindingProgress, ChannelHost, ChannelKind, ChannelManager, ChannelPollParams};

pub(crate) const PAIR_TTL: Duration = Duration::from_secs(300);

pub(crate) struct PrivateMessage {
    pub user: String,
    pub chat: String,
    pub id: String,
    pub text: String,
    pub request: Option<String>,
}

pub(crate) struct PendingPair {
    task: tokio::task::JoinHandle<Result<SocketSecret>>,
}

impl Drop for PendingPair {
    fn drop(&mut self) {
        self.task.abort();
    }
}

pub(crate) struct SocketAdapter {
    kind: ChannelKind,
    pending: Arc<PendingBindStore<PendingPair>>,
}

impl SocketAdapter {
    pub(crate) fn new(kind: ChannelKind) -> Self {
        Self {
            kind,
            pending: Arc::new(PendingBindStore::new()),
        }
    }
}

#[async_trait]
impl ChannelBinder for SocketAdapter {
    async fn begin_bind(
        &self,
        _: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
    ) -> Result<Value> {
        let binding_id = Uuid::new_v4().to_string();
        let code = Uuid::new_v4().simple().to_string()[..12].to_string();
        let expires = Instant::now() + PAIR_TTL;
        let (task, response) = match self.kind {
            ChannelKind::Discord => {
                super::discord::begin(&channels, &binding_id, code, expires).await?
            }
            ChannelKind::Wecom => {
                super::wecom::begin(Arc::downgrade(&channels), &binding_id, code, expires).await?
            }
            _ => unreachable!(),
        };
        self.pending
            .insert_with_timeout(binding_id, PendingPair { task }, expires, false)
            .await;
        Ok(response)
    }

    async fn poll_bind(
        &self,
        _: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress> {
        let finished = match self
            .pending
            .with_entry_mut(&params.binding_id, |pair| pair.task.is_finished())
            .await
        {
            PendingLookup::Found(finished) => finished,
            PendingLookup::Expired | PendingLookup::Missing => {
                return Ok(ChannelBindingProgress::Expired);
            }
        };
        if !finished {
            return Ok(ChannelBindingProgress::Waiting);
        }
        let Some(mut pair) = self.pending.take(&params.binding_id).await else {
            return Ok(ChannelBindingProgress::Expired);
        };
        match (&mut pair.task).await.context("pairing task stopped")? {
            Err(error) => Ok(ChannelBindingProgress::Failed {
                message: error.to_string(),
            }),
            Ok(secret) => {
                channels.save_socket(self.kind, &secret).await?;
                if self.kind == ChannelKind::Discord {
                    channels
                        .clear_draft_if_secret(ChannelKind::Discord, &secret.credential)
                        .await?;
                }
                Ok(ChannelBindingProgress::Confirmed {
                    channel: channels.summary(self.kind).await?,
                })
            }
        }
    }

    async fn cancel_bind(&self, binding_id: &str) {
        self.pending.remove(binding_id).await;
    }

    async fn clear_pending_binds(&self) {
        self.pending.clear().await;
    }
}

pub(crate) fn is_bind(text: &str, code: &str) -> bool {
    let mut words = text.split_whitespace();
    words.next() == Some("/bind") && words.next() == Some(code) && words.next().is_none()
}

pub(crate) type PairTask = tokio::task::JoinHandle<Result<SocketSecret>>;

pub(crate) struct SocketConversation {
    session_state: SelectedSessionState,
    streaming: bool,
    secret: SocketSecret,
    client: Client,
    requests: Mutex<ReplyRequests>,
}

#[derive(Default)]
struct ReplyRequests(HashMap<TurnId, (String, Instant)>);

impl ReplyRequests {
    fn insert(&mut self, turn: TurnId, request: String, now: Instant) {
        self.0.retain(|_, (_, expires)| *expires > now);
        // A steering prompt does not move an existing stream to a new request.
        self.0.entry(turn).or_insert((request, now + PAIR_TTL));
        if self.0.len() > 32
            && let Some(oldest) = self
                .0
                .iter()
                .min_by_key(|(_, (_, expires))| *expires)
                .map(|(turn, _)| turn.clone())
        {
            self.0.remove(&oldest);
        }
    }

    fn get(&self, turn: &TurnId, now: Instant) -> Option<String> {
        self.0
            .get(turn)
            .filter(|(_, expires)| *expires > now)
            .map(|(request, _)| request.clone())
    }
}

enum Client {
    Discord(super::discord::Client),
    Wecom(super::wecom::Client),
}

struct Starter {
    conversation: Arc<SocketConversation>,
    incoming: mpsc::Receiver<PrivateMessage>,
}

#[async_trait]
impl ChannelAdapter for SocketAdapter {
    async fn prepare(
        &self,
        _: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        account: &str,
    ) -> Result<PreparedChannel> {
        let (config, state, secret) = channels
            .load_account::<SocketSecret, ChannelState>(self.kind, account)
            .await
            .map_err(|_| anyhow::anyhow!("cannot load channel credentials"))?;
        secret.validate()?;
        let (session_state, selected_session_id) =
            SelectedSessionState::new(channels, self.kind, account, state);
        let deferred = session_state.clone();
        let (tx, incoming) = mpsc::channel(64);
        let mut client = match self.kind {
            ChannelKind::Discord => Client::Discord(super::discord::Client::new(
                &secret.credential,
                config.proxy.as_deref(),
            )?),
            ChannelKind::Wecom => Client::Wecom(super::wecom::Client::new(secret.clone())),
            _ => unreachable!(),
        };
        match &mut client {
            Client::Discord(client) => client.start(&secret.bot_id, tx).await?,
            Client::Wecom(client) => client.start(tx).await?,
        }
        let conversation = Arc::new(SocketConversation {
            session_state,
            streaming: config.streaming,
            secret,
            client,
            requests: Mutex::default(),
        });
        let transport = Arc::new(DeferredTransport::new(conversation.clone(), deferred));
        transport.spawn_initial_flush();
        Ok(PreparedChannel {
            conversation: ConversationId::new(self.kind.as_str(), account),
            replay_turns: config.replay_turns,
            output_mode: config.output_mode,
            selected_session_id,
            transport,
            starter: Box::new(Starter {
                conversation,
                incoming,
            }),
        })
    }
}

struct Running {
    conversation: Arc<SocketConversation>,
    worker: tokio::task::JoinHandle<()>,
}

#[async_trait]
impl ChannelStarter for Starter {
    async fn start(
        self: Box<Self>,
        ingress: Arc<dyn ChannelIngress>,
    ) -> Result<Box<dyn ChannelRuntime>> {
        let Self {
            conversation,
            mut incoming,
        } = *self;
        let adapter = conversation.clone();
        let worker = tokio::spawn(async move {
            let mut seen = std::collections::VecDeque::new();
            while let Some(msg) = incoming.recv().await {
                if msg.user != adapter.secret.user_id
                    || msg.chat != adapter.secret.chat_id
                    || seen.contains(&msg.id)
                {
                    continue;
                }
                if seen.len() >= 256 {
                    seen.pop_front();
                }
                seen.push_back(msg.id);
                let text = msg.text.trim();
                if text.is_empty() || text.split_whitespace().next() == Some("/bind") {
                    continue;
                }
                let result = if routes_to_channel_command(text) {
                    match parse_command(text) {
                        Ok(cmd) => ingress.execute(cmd).await,
                        Err(error) => Err(error),
                    }
                } else {
                    adapter
                        .submit(ingress.as_ref(), text, msg.request)
                        .await
                        .map(|_| Vec::new())
                };
                let messages = result
                    .unwrap_or_else(|_| vec!["Message could not be processed. Try /help.".into()]);
                for message in messages {
                    let _ = adapter.send_text(&message).await;
                }
            }
        });
        Ok(Box::new(Running {
            conversation,
            worker,
        }))
    }
}

impl SocketConversation {
    async fn submit(
        &self,
        ingress: &dyn ChannelIngress,
        text: &str,
        request: Option<String>,
    ) -> Result<()> {
        let Some(request) = request.filter(|_| self.streaming) else {
            return ingress.submit_prompt(MessageContent::text(text)).await;
        };
        // Creating a session saves selection and clears the reply map. Do that
        // before taking its lock; once locked, the first preview waits for the
        // prompt receipt instead of picking up another turn's callback.
        ingress.ensure_prompt_session().await?;
        let mut requests = self.requests.lock().await;
        let turn = ingress
            .submit_prompt_with_turn(MessageContent::text(text))
            .await?;
        requests.insert(turn, request, Instant::now());
        Ok(())
    }
}

#[async_trait]
impl ChannelRuntime for Running {
    async fn stop(self: Box<Self>) {
        self.worker.abort();
    }
    async fn send_message(&self, text: &str) -> Result<()> {
        self.conversation.send_text(text).await
    }
    async fn send_file(&self, path: &Path) -> Result<()> {
        match &self.conversation.client {
            Client::Discord(client) => client.file(&self.conversation.secret.chat_id, path).await,
            Client::Wecom(client) => client.file(&self.conversation.secret.chat_id, path).await,
        }
    }
}

#[async_trait]
impl ConversationTransport for SocketConversation {
    fn stream_interval(&self) -> Duration {
        match &self.client {
            Client::Discord(_) => Duration::from_millis(900),
            Client::Wecom(_) => Duration::from_millis(350),
        }
    }

    async fn begin_stream(&self, turn_id: &TurnId) -> Option<Box<dyn LiveStream>> {
        if !self.streaming {
            return None;
        }
        match &self.client {
            Client::Discord(client) => Some(Box::new(super::discord::DiscordLiveStream::new(
                client.rest(),
                self.secret.chat_id.clone(),
            ))),
            Client::Wecom(client) => {
                let req_id = self.requests.lock().await.get(turn_id, Instant::now())?;
                let sender = client.sender()?;
                Some(Box::new(super::wecom::WecomLiveStream::new(
                    sender,
                    self.secret.chat_id.clone(),
                    req_id,
                )))
            }
        }
    }

    async fn send_text(&self, text: &str) -> Result<()> {
        match &self.client {
            Client::Discord(client) => client.text(&self.secret.chat_id, text).await,
            Client::Wecom(client) => client.text(&self.secret.chat_id, text).await,
        }
    }

    async fn save_selected_session(&self, id: Option<&str>) -> Result<()> {
        self.session_state.save_selected_session(id).await?;
        self.requests.lock().await.0.clear();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reply_requests_are_isolated_by_turn_and_expire() {
        let mut requests = ReplyRequests::default();
        let now = Instant::now();
        let first = TurnId::new();
        let second = TurnId::new();
        requests.insert(first.clone(), "request-1".into(), now);
        requests.insert(second.clone(), "request-2".into(), now);
        requests.insert(first.clone(), "steer".into(), now);
        assert_eq!(requests.get(&first, now).as_deref(), Some("request-1"));
        assert_eq!(requests.get(&second, now).as_deref(), Some("request-2"));
        assert!(requests.get(&TurnId::new(), now).is_none());
        assert!(requests.get(&first, now + PAIR_TTL).is_none());
    }

    #[test]
    fn binding_requires_the_exact_command() {
        assert!(is_bind("/bind abc", "abc"));
        for text in [
            "abc",
            "/bind",
            "/bind abcd",
            "/bind abc extra",
            "/bind@bot abc",
        ] {
            assert!(!is_bind(text, "abc"));
        }
    }
}
