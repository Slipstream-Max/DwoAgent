use std::collections::HashMap;
use std::sync::Arc;

use anyhow::{Context, Result};
use async_trait::async_trait;
use dwo_agent_service::{
    ActiveToolCall, EndpointId, MessageContent, PendingPermission, SessionConfigUpdate,
    SessionEventPayload, SessionId, SessionRelay, TurnId,
};
use dwo_tools::{ConfirmationDecision, SessionMode};
use tokio::sync::Mutex;

use crate::core::command::{ChannelCommand, render_command_help_for};
use crate::shared::openui;
use crate::shared::render::{
    SessionStreamState, display_path, policy_name, prompt_sender_label, render_completed_response,
    render_permission_request, render_questionnaire, render_session_replay, render_status,
    render_user_prompt_segments, render_watch, short_session_id, short_session_id_str,
};
use crate::{
    ChannelHost, ChannelKind, ChannelLanguage, ChannelManager, ChannelSessionItem, OutputMode,
    SessionCreateRequest,
};
const DEFAULT_WATCH_COUNT: usize = 3;

#[cfg(test)]
#[path = "bridge_questionnaire_tests.rs"]
mod questionnaire_tests;

#[async_trait]
pub trait ChannelIngress: Send + Sync {
    async fn execute(&self, command: ChannelCommand) -> Result<Vec<String>>;
    async fn ensure_prompt_session(&self) -> Result<SessionId>;
    async fn submit_prompt_with_turn(&self, content: MessageContent) -> Result<TurnId>;
    async fn submit_prompt(&self, content: MessageContent) -> Result<()> {
        self.submit_prompt_with_turn(content).await.map(|_| ())
    }
    async fn resolve_permission(
        &self,
        session_id: &SessionId,
        request_id: &str,
        allowed: bool,
    ) -> Result<()>;
}

#[async_trait]
pub trait LiveStream: Send {
    async fn update(&mut self, accumulated: &str) -> Result<()>;
    async fn finish(self: Box<Self>, final_text: &str) -> Result<()>;
    async fn abort(self: Box<Self>, partial_text: &str) -> Result<()>;
}

#[async_trait]
pub trait ConversationTransport: Send + Sync {
    fn stream_interval(&self) -> std::time::Duration {
        std::time::Duration::from_millis(500)
    }
    /// Quiet period after a completed turn before its final answer is posted.
    /// Channels that share a strict outbound quota use this to collapse
    /// continuation turns into one message.
    fn completion_settle(&self) -> std::time::Duration {
        std::time::Duration::ZERO
    }
    async fn begin_stream(&self, _turn_id: &TurnId) -> Option<Box<dyn LiveStream>> {
        None
    }
    async fn send_text(&self, text: &str) -> Result<()>;
    async fn send_permission_request(
        &self,
        _session_id: &SessionId,
        call: &ActiveToolCall,
        permission: &PendingPermission,
        language: ChannelLanguage,
    ) -> Result<()> {
        self.send_text(&render_permission_request(call, permission, language))
            .await
    }
    async fn save_selected_session(&self, session_id: Option<&str>) -> Result<()>;
}

/// Shared selected-session persistence state used by channel conversations.
pub(crate) struct SelectedSessionState<T = super::manager::EmptyChannelState> {
    channels: Arc<ChannelManager>,
    kind: ChannelKind,
    account_id: String,
    state: Arc<Mutex<super::manager::ChannelState<T>>>,
}

impl<T> Clone for SelectedSessionState<T> {
    fn clone(&self) -> Self {
        Self {
            channels: self.channels.clone(),
            kind: self.kind,
            account_id: self.account_id.clone(),
            state: self.state.clone(),
        }
    }
}

impl<T: serde::Serialize + Send> SelectedSessionState<T> {
    pub(crate) fn new(
        channels: Arc<ChannelManager>,
        kind: ChannelKind,
        account_id: impl Into<String>,
        state: super::manager::ChannelState<T>,
    ) -> (Self, Option<String>) {
        let selected = state.selected_session_id.clone();
        (
            Self {
                channels,
                kind,
                account_id: account_id.into(),
                state: Arc::new(Mutex::new(state)),
            },
            selected,
        )
    }

    pub(crate) fn state(&self) -> &Arc<Mutex<super::manager::ChannelState<T>>> {
        &self.state
    }

    pub(crate) async fn save_selected_session(&self, session_id: Option<&str>) -> Result<()> {
        let mut state = self.state.lock().await;
        state.selected_session_id = session_id.map(str::to_string);
        self.channels
            .save_state(self.kind, &self.account_id, &*state)
            .await
    }

    pub(crate) async fn update_and_save<F>(&self, update: F) -> Result<()>
    where
        F: FnOnce(&mut super::manager::ChannelState<T>),
    {
        let mut state = self.state.lock().await;
        update(&mut state);
        self.channels
            .save_state(self.kind, &self.account_id, &*state)
            .await
    }

    /// Remembers text the platform refused to deliver.
    pub(crate) async fn defer_text(&self, text: &str) {
        if text.trim().is_empty() {
            return;
        }
        let text = text.to_string();
        if let Err(error) = self
            .update_and_save(|state| super::manager::enqueue_deferred(&mut state.deferred, &text))
            .await
        {
            tracing::warn!(
                event = "channel.defer_save_failed",
                channel = self.kind.as_str(),
                error = %format!("{error:#}"),
                "save deferred channel message failed"
            );
        }
    }

    pub(crate) async fn deferred_len(&self) -> usize {
        self.state.lock().await.deferred.len()
    }

    /// Takes the outbox so it can be replayed outside the state lock.
    pub(crate) async fn take_deferred(&self) -> Vec<String> {
        let mut state = self.state.lock().await;
        if state.deferred.is_empty() {
            return Vec::new();
        }
        let taken = std::mem::take(&mut state.deferred);
        if let Err(error) = self
            .channels
            .save_state(self.kind, &self.account_id, &*state)
            .await
        {
            tracing::warn!(
                event = "channel.defer_save_failed",
                channel = self.kind.as_str(),
                error = %format!("{error:#}"),
                "clear deferred channel messages failed"
            );
        }
        taken
    }

    /// Puts messages back at the front after a replay failed part way.
    pub(crate) async fn restore_deferred(&self, texts: Vec<String>) {
        if texts.is_empty() {
            return;
        }
        if let Err(error) = self
            .update_and_save(|state| {
                let mut restored = texts;
                restored.append(&mut state.deferred);
                state.deferred = restored;
                super::manager::trim_deferred(&mut state.deferred);
            })
            .await
        {
            tracing::warn!(
                event = "channel.defer_save_failed",
                channel = self.kind.as_str(),
                error = %format!("{error:#}"),
                "restore deferred channel messages failed"
            );
        }
    }
}

pub(crate) enum InboundOutcome {
    CommandReplies(Vec<String>),
    PromptSubmitted,
}

pub(crate) async fn dispatch_inbound<F, Fut>(
    ingress: &dyn ChannelIngress,
    text: &str,
    has_media: bool,
    build_prompt: F,
) -> Result<InboundOutcome>
where
    F: FnOnce(SessionId) -> Fut,
    Fut: std::future::Future<Output = Result<MessageContent>>,
{
    if !has_media && dwo_context::routes_to_channel_command(text) {
        let replies = ingress
            .execute(crate::command::parse_command(text)?)
            .await?;
        return Ok(InboundOutcome::CommandReplies(replies));
    }
    let session_id = ingress.ensure_prompt_session().await?;
    let content = build_prompt(session_id).await?;
    let _ = ingress.submit_prompt_with_turn(content).await?;
    Ok(InboundOutcome::PromptSubmitted)
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ConversationId {
    channel: String,
    peer_id: String,
}

struct ActiveStream {
    turn_id: TurnId,
    step_id: u64,
    text: String,
    stream: Option<Box<dyn LiveStream>>,
    stream_initialized: bool,
    dirty: bool,
    updates_paused: bool,
    next_flush: Option<tokio::time::Instant>,
}

/// A completed answer waiting for the activity around it to settle.
struct PendingCompletion {
    text: String,
    deadline: tokio::time::Instant,
}

impl ActiveStream {
    fn new(turn_id: TurnId, step_id: u64) -> Self {
        Self {
            turn_id,
            step_id,
            text: String::new(),
            stream: None,
            stream_initialized: false,
            dirty: false,
            updates_paused: false,
            next_flush: None,
        }
    }

    async fn push_delta(&mut self, delta: &str, transport: &Arc<dyn ConversationTransport>) {
        self.text.push_str(delta);
        if self.text.trim().is_empty() {
            return;
        }
        if !self.stream_initialized {
            self.stream_initialized = true;
            self.stream = transport.begin_stream(&self.turn_id).await;
            if self.stream.is_none() {
                self.updates_paused = true;
                return;
            }
        }
        self.dirty = true;
        if !self.updates_paused
            && self
                .next_flush
                .is_none_or(|deadline| tokio::time::Instant::now() >= deadline)
        {
            self.flush_update(transport.stream_interval()).await;
        }
    }

    fn flush_deadline(&self) -> Option<tokio::time::Instant> {
        (self.dirty && !self.updates_paused && self.stream.is_some())
            .then_some(self.next_flush)
            .flatten()
    }

    async fn flush_update(&mut self, interval: std::time::Duration) {
        if !self.dirty || self.updates_paused {
            return;
        }
        let Some(stream) = self.stream.as_mut() else {
            return;
        };
        self.dirty = false;
        let prefix = openui::stream_prefix(&self.text);
        if prefix.len() != self.text.len() {
            self.updates_paused = true;
            self.next_flush = None;
        }
        if prefix.trim().is_empty() {
            return;
        }
        match stream.update(prefix).await {
            Ok(()) => {
                self.next_flush = Some(tokio::time::Instant::now() + interval);
            }
            Err(error) => {
                tracing::warn!(
                    event = "channel.stream_update_failed",
                    error = %format!("{error:#}"),
                    "channel live stream update failed"
                );
                self.updates_paused = true;
                self.next_flush = None;
            }
        }
    }

    fn pause_updates(&mut self) {
        self.dirty = false;
        self.next_flush = None;
    }

    async fn finish(self, transport: &Arc<dyn ConversationTransport>, final_text: &str) {
        if let Some(stream) = self.stream {
            finish_live_stream(transport, stream, final_text).await;
        } else if !self.stream_initialized
            && let Some(stream) = transport.begin_stream(&self.turn_id).await
        {
            finish_live_stream(transport, stream, final_text).await;
        } else {
            send(transport, final_text.trim()).await;
        }
    }

    async fn abort(self, transport: &Arc<dyn ConversationTransport>, partial_text: &str) {
        if let Some(stream) = self.stream {
            abort_live_stream(transport, stream, partial_text).await;
        } else if !partial_text.trim().is_empty() {
            send(transport, partial_text.trim()).await;
        }
    }
}

/// Hosted tools can run between two text segments in one model response.
/// Use their recorded UTF-16 offsets as boundaries between channel messages.
async fn finish_immediate_step(
    transport: &Arc<dyn ConversationTransport>,
    turn_id: &TurnId,
    content: &str,
    tool_calls: &[ActiveToolCall],
    mut active: Option<ActiveStream>,
) {
    // Offsets describe the original DSL, so keep an interactive reply in
    // one piece when projecting it to plain channel text.
    if let std::borrow::Cow::Owned(plain) = openui::render(content) {
        if let Some(active) = active {
            active.finish(transport, &plain).await;
        } else {
            deliver_segment(transport, turn_id, &plain).await;
        }
        return;
    }
    let mut offsets = tool_calls
        .iter()
        .filter_map(hosted_text_offset)
        .filter(|&offset| offset > 0)
        .collect::<Vec<_>>();
    offsets.sort_unstable();
    offsets.dedup();

    let mut segments = Vec::new();
    let mut start = 0;
    let mut utf16_position = 0;
    let mut chars = content.char_indices().peekable();
    for offset in offsets {
        while let Some(&(_, ch)) = chars.peek() {
            let next = utf16_position + ch.len_utf16() as u64;
            if next > offset {
                break;
            }
            utf16_position = next;
            chars.next();
        }
        let Some(&(end, _)) = chars.peek() else {
            break;
        };
        if !content[start..end].trim().is_empty() {
            segments.push(&content[start..end]);
        }
        start = end;
    }
    if !content[start..].trim().is_empty() {
        segments.push(&content[start..]);
    }

    if segments.is_empty() {
        if let Some(active) = active {
            active.abort(transport, "").await;
        }
        return;
    }

    for segment in segments {
        if let Some(active) = active.take() {
            active.finish(transport, segment).await;
        } else {
            deliver_segment(transport, turn_id, segment).await;
        }
    }
}

fn hosted_text_offset(call: &ActiveToolCall) -> Option<u64> {
    let hosted = call.raw_input["type"]
        .as_str()
        .is_some_and(|kind| kind != "function_call" && kind.ends_with("_call"))
        || matches!(
            call.tool_name.as_str(),
            "web_search" | "web_extractor" | "deepseek_web_search" | "deepseek_read_url"
        );
    if hosted {
        call.raw_input["_dwo_text_offset"].as_u64()
    } else {
        None
    }
}

async fn deliver_segment(
    transport: &Arc<dyn ConversationTransport>,
    turn_id: &TurnId,
    content: &str,
) {
    if content.trim().is_empty() {
        return;
    }
    if let Some(stream) = transport.begin_stream(turn_id).await {
        finish_live_stream(transport, stream, content).await;
    } else {
        send(transport, content.trim()).await;
    }
}

async fn finish_live_stream(
    transport: &Arc<dyn ConversationTransport>,
    stream: Box<dyn LiveStream>,
    final_text: &str,
) {
    if let Err(error) = stream.finish(final_text).await {
        tracing::warn!(
            event = "channel.stream_finish_failed",
            error = %format!("{error:#}"),
            "channel live stream finish failed; falling back to plain message"
        );
        send(transport, final_text.trim()).await;
    }
}

async fn abort_live_stream(
    transport: &Arc<dyn ConversationTransport>,
    stream: Box<dyn LiveStream>,
    partial_text: &str,
) {
    if let Err(error) = stream.abort(partial_text).await {
        tracing::warn!(
            event = "channel.stream_abort_failed",
            error = %format!("{error:#}"),
            "channel live stream abort failed"
        );
        if !partial_text.trim().is_empty() {
            send(transport, partial_text.trim()).await;
        }
    }
}

impl ConversationId {
    pub fn new(channel: impl Into<String>, peer_id: impl Into<String>) -> Self {
        Self {
            channel: channel.into(),
            peer_id: peer_id.into(),
        }
    }

    fn endpoint(&self) -> EndpointId {
        let safe = format!("{}-{}", self.channel, self.peer_id)
            .chars()
            .map(|character| {
                if character.is_ascii_alphanumeric() || matches!(character, '-' | '_') {
                    character
                } else {
                    '-'
                }
            })
            .collect::<String>();
        EndpointId::parse(safe).expect("sanitized channel endpoint")
    }

    fn denial_source(&self) -> &str {
        match self.channel.as_str() {
            "weixin" => "Weixin",
            other => other,
        }
    }
}

struct SessionObserver {
    session_id: String,
    task: tokio::task::JoinHandle<()>,
}

pub struct SessionBridge {
    host: Arc<dyn ChannelHost>,
    conversation: ConversationId,
    endpoint: EndpointId,
    replay_turns: usize,
    output_mode: OutputMode,
    selected_session_id: Mutex<Option<String>>,
    session_choices: Mutex<HashMap<Option<String>, Vec<ChannelSessionItem>>>,
    transport: Arc<dyn ConversationTransport>,
    observer: Mutex<Option<SessionObserver>>,
}

impl SessionBridge {
    pub fn new(
        host: Arc<dyn ChannelHost>,
        conversation: ConversationId,
        replay_turns: usize,
        output_mode: OutputMode,
        selected_session_id: Option<String>,
        transport: Arc<dyn ConversationTransport>,
    ) -> Self {
        let endpoint = conversation.endpoint();
        Self {
            host,
            conversation,
            endpoint,
            replay_turns,
            output_mode,
            selected_session_id: Mutex::new(selected_session_id),
            session_choices: Mutex::new(HashMap::new()),
            transport,
            observer: Mutex::new(None),
        }
    }

    pub async fn execute(&self, command: ChannelCommand) -> Result<Vec<String>> {
        let messages = match command {
            ChannelCommand::Help => {
                vec![render_command_help_for(self.host.channel_language().await)]
            }
            ChannelCommand::Name { text } => {
                let channel =
                    ChannelKind::parse(&self.conversation.channel).context("unknown channel")?;
                self.host
                    .rename_channel_account(channel, &self.conversation.peer_id, &text)
                    .await?;
                vec![format!("账号备注已更新为：{}", text.trim())]
            }
            ChannelCommand::List { scope, page } => {
                let (project, page) = list_scope(scope, page)?;
                self.list_session_messages(project, page).await?
            }
            ChannelCommand::New { project, section } => {
                let snapshot = self
                    .host
                    .create_session(SessionCreateRequest {
                        project,
                        section,
                        ..SessionCreateRequest::default()
                    })
                    .await?;
                let session_id = snapshot.info.id.clone();
                let _ = self
                    .host
                    .record_session_origin(&session_id, &self.conversation.peer_id)
                    .await;
                self.select_session(session_id.as_str()).await?;
                vec![format!(
                    "Selected new session {}\nCwd: {}",
                    session_id,
                    display_path(&snapshot.info.cwd)
                )]
            }
            ChannelCommand::Fork { turn } => {
                let source_id = self.selected_session_id().await?;
                let snapshot = self
                    .host
                    .create_session(SessionCreateRequest {
                        from: Some(source_id),
                        fork_turn: turn,
                        fork_latest: turn.is_none(),
                        ..SessionCreateRequest::default()
                    })
                    .await?;
                self.select_session(snapshot.info.id.as_str()).await?;
                vec![format!(
                    "Forked session {}\nTitle: {}",
                    snapshot.info.id, snapshot.info.title
                )]
            }
            ChannelCommand::Use { session: None, .. } => {
                let mut messages = self.list_session_messages(None, 1).await?;
                if let Some(first) = messages.first_mut() {
                    *first = format!("选择会话：发送 /use <编号> 或 /use <短 ID>\n\n{first}");
                }
                messages
            }
            ChannelCommand::Use {
                session: Some(reference),
                number,
            } => {
                let id = if let Some(number) = number {
                    self.resolve_list_number(Some(&reference), number).await?
                } else {
                    self.resolve_session_reference(&reference).await?
                };
                let session_id = SessionId::parse(id.clone()).map_err(anyhow::Error::msg)?;
                self.observe_session(&session_id, Some(self.replay_turns))
                    .await?;
                Vec::new()
            }
            ChannelCommand::Status => {
                let view = self
                    .host
                    .watch_session(&self.selected_session_id().await?)
                    .await?
                    .view;
                vec![render_status(&view)]
            }
            ChannelCommand::Watch { count } => {
                let count = count.unwrap_or(DEFAULT_WATCH_COUNT);
                anyhow::ensure!(count > 0, "Watch count must be at least 1");
                let view = self
                    .host
                    .watch_session(&self.selected_session_id().await?)
                    .await?
                    .view;
                vec![render_watch(&view, count)]
            }
            ChannelCommand::Cancel => {
                self.host
                    .cancel_session(&self.selected_session_id().await?, None)
                    .await?;
                vec!["Cancellation requested".to_string()]
            }
            ChannelCommand::Compact => {
                let id = self.selected_session_id().await?;
                self.ensure_observer(&id).await?;
                self.host
                    .compact_session(&id, self.endpoint.clone())
                    .await?;
                Vec::new()
            }
            ChannelCommand::Resume => {
                let id = self.selected_session_id().await?;
                self.ensure_observer(&id).await?;
                let _ = self
                    .host
                    .prompt_internal(&id, MessageContent::text(""))
                    .await?;
                Vec::new()
            }
            ChannelCommand::Model { name } => {
                let id = self.selected_session_id().await?;
                let options = self.host.session_options(&id).await?;
                if let Some(name) = name {
                    let model = resolve_model(&options.models, &name)?;
                    self.host
                        .set_session_config(&id, SessionConfigUpdate::Model(model.id.clone()))
                        .await?;
                    vec![format!("Model: {}", model.id)]
                } else {
                    vec![render_models(&options)]
                }
            }
            ChannelCommand::Think { level } => {
                let id = self.selected_session_id().await?;
                let options = self.host.session_options(&id).await?;
                let model = options
                    .models
                    .iter()
                    .find(|m| m.id == options.config.model)
                    .context("Current model is unavailable")?;
                if let Some(level) = level {
                    anyhow::ensure!(
                        model.reasoning.iter().any(|r| r.id == level),
                        "Unsupported reasoning '{level}' for {}",
                        model.id
                    );
                    self.host
                        .set_session_config(&id, SessionConfigUpdate::Reasoning(Some(level)))
                        .await?;
                    let current = self.host.session_options(&id).await?;
                    vec![format!(
                        "Reasoning: {}",
                        current
                            .config
                            .reasoning
                            .as_deref()
                            .unwrap_or(&model.default_reasoning)
                    )]
                } else {
                    vec![format!(
                        "Model: {}\nReasoning: {}\nSupported: {}",
                        model.id,
                        options
                            .config
                            .reasoning
                            .as_deref()
                            .unwrap_or(&model.default_reasoning),
                        if model.reasoning.is_empty() {
                            "(none)".to_string()
                        } else {
                            model
                                .reasoning
                                .iter()
                                .map(|r| r.id.as_str())
                                .collect::<Vec<_>>()
                                .join(", ")
                        }
                    )]
                }
            }
            ChannelCommand::Skill => {
                let selected = self.selected_session_id.lock().await.clone();
                let session_id = selected
                    .map(|id| SessionId::parse(id).map_err(anyhow::Error::msg))
                    .transpose()?;
                let skills = self.host.list_skills(session_id.as_ref()).await?;
                if skills.is_empty() {
                    vec!["No skills available".to_string()]
                } else {
                    let mut lines = Vec::with_capacity(skills.len() + 2);
                    lines.push(format!("Skills ({})", skills.len()));
                    for (index, (name, description)) in skills.iter().enumerate() {
                        lines.push(format!(
                            "{}. {}: {}",
                            index + 1,
                            name,
                            short_skill_description(description)
                        ));
                    }
                    lines.push("Use: /skill <name> [prompt]".to_string());
                    vec![lines.join("\n")]
                }
            }
            ChannelCommand::Policy { mode } => {
                let id = self.selected_session_id().await?;
                if let Some(value) = mode {
                    let mode = SessionMode::parse(&value).map_err(anyhow::Error::msg)?;
                    self.host
                        .set_session_config(&id, SessionConfigUpdate::Mode(mode))
                        .await?;
                    vec![format!("Policy updated: {}", policy_name(mode))]
                } else {
                    let view = self.host.watch_session(&id).await?.view;
                    vec![format!(
                        "Policy: {}\nOptions: full_access | confirm | watch",
                        policy_name(view.record.info.mode)
                    )]
                }
            }
            ChannelCommand::Allow { id } => {
                let allowed = true;
                let (session_id, request_id) = self.permission_target(id).await?;
                self.host
                    .resolve_session_permission(
                        &session_id,
                        self.endpoint.clone(),
                        request_id,
                        ConfirmationDecision {
                            allowed,
                            reason: (!allowed).then(|| {
                                format!("denied from {}", self.conversation.denial_source())
                            }),
                        },
                    )
                    .await?;
                Vec::new()
            }
            ChannelCommand::Deny { id } => {
                let allowed = false;
                let (session_id, request_id) = self.permission_target(id).await?;
                self.host
                    .resolve_session_permission(
                        &session_id,
                        self.endpoint.clone(),
                        request_id,
                        ConfirmationDecision {
                            allowed,
                            reason: Some(format!(
                                "denied from {}",
                                self.conversation.denial_source()
                            )),
                        },
                    )
                    .await?;
                Vec::new()
            }
        };
        Ok(messages)
    }

    async fn submit_prompt_with_turn(&self, content: MessageContent) -> Result<TurnId> {
        let session_id = self.ensure_prompt_session().await?;
        let _ = self
            .host
            .record_session_origin(&session_id, &self.conversation.peer_id)
            .await;
        self.ensure_observer(&session_id).await?;
        Ok(self
            .host
            .prompt_session(&session_id, self.endpoint.clone(), content)
            .await?
            .turn_id)
    }

    pub async fn resolve_permission(
        &self,
        session_id: &SessionId,
        request_id: &str,
        allowed: bool,
    ) -> Result<()> {
        self.host
            .resolve_session_permission(
                session_id,
                self.endpoint.clone(),
                request_id.to_string(),
                ConfirmationDecision {
                    allowed,
                    reason: (!allowed)
                        .then(|| format!("denied from {}", self.conversation.denial_source())),
                },
            )
            .await
    }

    pub async fn ensure_prompt_session(&self) -> Result<SessionId> {
        if let Some(id) = self.selected_session_id.lock().await.clone() {
            return SessionId::parse(id).map_err(anyhow::Error::msg);
        }
        let session_id = {
            let snapshot = self
                .host
                .create_session(SessionCreateRequest::default())
                .await?;
            let session_id = snapshot.info.id;
            let _ = self
                .host
                .record_session_origin(&session_id, &self.conversation.peer_id)
                .await;
            self.select_session(session_id.as_str()).await?;
            session_id
        };
        Ok(session_id)
    }

    pub async fn resume_observer(&self) -> Result<()> {
        let Some(id) = self.selected_session_id.lock().await.clone() else {
            return Ok(());
        };
        let session_id = SessionId::parse(id).map_err(anyhow::Error::msg)?;
        self.ensure_observer(&session_id).await
    }

    pub async fn stop(&self) {
        if let Some(observer) = self.observer.lock().await.take() {
            observer.task.abort();
            let _ = observer.task.await;
        }
    }

    async fn list_session_messages(
        &self,
        project: Option<String>,
        page: usize,
    ) -> Result<Vec<String>> {
        let cached = self.session_choices.lock().await.get(&project).cloned();
        let records = match cached {
            Some(cached) if page != 1 => cached,
            _ => self.host.list_channel_sessions(project.as_deref()).await?,
        };
        let selected = self.selected_session_id.lock().await.clone();
        let rendered =
            render_session_list(&records, project.as_deref(), page, selected.as_deref())?;
        self.session_choices.lock().await.insert(project, records);
        Ok(vec![rendered])
    }

    async fn selected_session_id(&self) -> Result<SessionId> {
        let id = self
            .selected_session_id
            .lock()
            .await
            .clone()
            .context("No session selected. Use /new or /use")?;
        SessionId::parse(id).map_err(anyhow::Error::msg)
    }

    async fn resolve_session_reference(&self, reference: &str) -> Result<String> {
        let reference = reference.trim();
        if reference.is_empty() {
            anyhow::bail!("Session reference must not be empty");
        }
        if let Ok(index) = reference.parse::<usize>() {
            return self.resolve_list_number(None, index).await;
        }
        // `SessionId::parse` only validates the alphabet, so a short ID like
        // `76ffc970` also parses. Only accept it as a full ID when it actually
        // resolves; otherwise fall through to the prefix match below.
        if let Some(id) = full_session_id_candidate(reference)
            && self.host.watch_session(&id).await.is_ok()
        {
            return Ok(id.to_string());
        }

        let records = self.host.list_sessions(true, None).await?;
        let matches = records
            .into_iter()
            .filter(|record| session_id_matches(&record.session_id, reference))
            .map(|record| record.session_id.to_string())
            .collect::<Vec<_>>();
        match matches.as_slice() {
            [id] => Ok(id.clone()),
            [] => anyhow::bail!(
                "No session matches '{reference}'. Send /list, then use its number or short ID"
            ),
            _ => anyhow::bail!(
                "Session reference '{reference}' is ambiguous: {}",
                matches
                    .iter()
                    .map(|id| short_session_id_str(id))
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
        }
    }

    /// Resolve a session reference without treating a bare number as an
    /// inbox row: `/allow 2` must keep meaning "request 2", not "session #2".
    async fn match_session_reference(&self, reference: &str) -> Option<SessionId> {
        let reference = reference.trim();
        if reference.is_empty() || reference.parse::<usize>().is_ok() {
            return None;
        }
        // Only ID-shaped strings can refer to a session here.
        let id_shaped = reference.starts_with("session-")
            || reference
                .chars()
                .all(|character| character.is_ascii_alphanumeric() || character == '_');
        if !id_shaped || (reference.len() < 6 && !reference.starts_with("session-")) {
            return None;
        }
        if let Ok(id) = SessionId::parse(reference.to_string()) {
            // Parsing only checks the alphabet; make sure the session exists
            // before treating a permission id as a session reference.
            if self.host.watch_session(&id).await.is_ok() {
                return Some(id);
            }
        }
        // Push notifications use the same 8-character short IDs as `/use`;
        // fall back to the session inventory for prefixes that are not full
        // IDs.
        let records = self.host.list_sessions(true, None).await.ok()?;
        let matches = records
            .into_iter()
            .filter(|record| session_id_matches(&record.session_id, reference))
            .map(|record| record.session_id)
            .collect::<Vec<_>>();
        match matches.as_slice() {
            [id] => Some(id.clone()),
            _ => None,
        }
    }

    /// `/allow` / `/deny` target the selected session by default. A session
    /// reference resolves that session's pending permission, so a channel push
    /// can offer `/allow <session>` without switching conversations first.
    async fn permission_target(&self, requested: Option<String>) -> Result<(SessionId, String)> {
        let Some(reference) = requested else {
            let session_id = self.selected_session_id().await?;
            let request_id = self.permission_request(None).await?;
            return Ok((session_id, request_id));
        };
        if let Some(session_id) = self.match_session_reference(&reference).await {
            let request_id = self
                .host
                .watch_session(&session_id)
                .await?
                .view
                .pending_permission
                .map(|permission| permission.request_id)
                .with_context(|| {
                    format!("{} 当前没有待批准的请求", short_session_id(&session_id))
                })?;
            return Ok((session_id, request_id));
        }
        let session_id = self.selected_session_id().await?;
        let request_id = self.permission_request(Some(reference)).await?;
        Ok((session_id, request_id))
    }

    async fn resolve_list_number(&self, project: Option<&str>, number: usize) -> Result<String> {
        let key = project.map(str::to_string);
        let cached = self.session_choices.lock().await.get(&key).cloned();
        let rows = match cached {
            Some(rows) => rows,
            // 没有快照时按当前列表实时解析：Inbox 是唯一默认列表，不必先 /list。
            None => {
                let rows = self.host.list_channel_sessions(project).await?;
                self.session_choices.lock().await.insert(key, rows.clone());
                rows
            }
        };
        number
            .checked_sub(1)
            .and_then(|index| rows.get(index))
            .map(|item| item.session.session_id.to_string())
            .with_context(|| format!("No session #{number} in the list; send /list to see it"))
    }

    async fn permission_request(&self, requested: Option<String>) -> Result<String> {
        let id = if requested.is_some() {
            resolve_permission_request_id(requested, None)?
        } else {
            let watch = self
                .host
                .watch_session(&self.selected_session_id().await?)
                .await?;
            resolve_permission_request_id(None, watch.view.pending_permission.as_ref())?
        };
        Ok(id)
    }

    async fn select_session(&self, id: &str) -> Result<()> {
        self.set_selected_session(Some(id)).await?;
        let mut observer = self.observer.lock().await;
        if let Some(current) = observer.take() {
            if current.session_id == id {
                *observer = Some(current);
            } else {
                current.task.abort();
            }
        }
        Ok(())
    }

    async fn set_selected_session(&self, id: Option<&str>) -> Result<()> {
        let mut selected = self.selected_session_id.lock().await;
        self.transport.save_selected_session(id).await?;
        *selected = id.map(str::to_string);
        drop(selected);
        if let Some(channel) = ChannelKind::parse(&self.conversation.channel) {
            self.host.channel_state_changed(channel).await;
        }
        Ok(())
    }

    async fn ensure_observer(&self, id: &SessionId) -> Result<()> {
        self.observe_session(id, None).await
    }

    async fn observe_session(&self, id: &SessionId, replay_turns: Option<usize>) -> Result<()> {
        let session_id = id.to_string();
        let mut observer = self.observer.lock().await;
        if replay_turns.is_none()
            && observer.as_ref().is_some_and(|current| {
                current.session_id == session_id && !current.task.is_finished()
            })
        {
            return Ok(());
        }
        let watch = self.host.watch_session(id).await?;
        if replay_turns.is_some() {
            self.set_selected_session(Some(id.as_str())).await?;
        }
        if let Some(current) = observer.take() {
            current.task.abort();
        }
        let transport = self.transport.clone();
        let language = self.host.channel_language().await;
        let task = tokio::spawn(stream_watch(
            transport,
            self.endpoint.clone(),
            id.clone(),
            watch,
            replay_turns,
            self.output_mode,
            language,
        ));
        *observer = Some(SessionObserver { session_id, task });
        Ok(())
    }
}

fn list_scope(scope: Option<String>, page: Option<usize>) -> Result<(Option<String>, usize)> {
    let (project, page) = match (scope, page) {
        (None, None) => (None, 1),
        (Some(scope), None) => match scope.parse::<usize>() {
            Ok(page) => (None, page),
            Err(_) => (Some(scope), 1),
        },
        (Some(project), Some(page)) => (Some(project), page),
        (None, Some(_)) => anyhow::bail!("Page requires a scope"),
    };
    anyhow::ensure!(page > 0, "Page numbers start at 1");
    Ok((project, page))
}

fn render_session_list(
    records: &[ChannelSessionItem],
    project: Option<&str>,
    page: usize,
    selected: Option<&str>,
) -> Result<String> {
    const PAGE_SIZE: usize = 20;
    let pages = records.len().div_ceil(PAGE_SIZE).max(1);
    anyhow::ensure!(page <= pages, "Page {page} does not exist (1..={pages})");
    let mut lines = vec![format!("{} — {page}/{pages}", project.unwrap_or("Inbox"))];
    let mut section = None;
    let mut group = None;
    for (index, item) in records
        .iter()
        .enumerate()
        .skip((page - 1) * PAGE_SIZE)
        .take(PAGE_SIZE)
    {
        if project.is_some() {
            if item.section != section {
                section = item.section.clone();
                if let Some(name) = &section {
                    lines.push(format!("[{name}]"));
                }
            }
        } else if group != Some(item.working) {
            group = Some(item.working);
            lines.push(
                if item.working {
                    "进行中"
                } else {
                    "已完成"
                }
                .to_string(),
            );
        }
        let record = &item.session;
        // 子会话缩一格挂个箭头：Inbox 现在是平铺按时间排的，不标一下分不清
        // 「agent 跑出来的子会话」和根会话。
        lines.push(format!(
            "{} {}. {}{} [{}]",
            if selected == Some(record.session_id.as_str()) {
                "*"
            } else {
                " "
            },
            index + 1,
            if record.parent_session_id.is_some() {
                "↳ "
            } else {
                ""
            },
            short_session_title(&record.title),
            short_session_id(&record.session_id)
        ));
    }
    if records.is_empty() {
        lines.push("No sessions".into());
    }
    if page < pages {
        lines.push(match project {
            Some(name) => format!("Next: /list \"{name}\" {}", page + 1),
            None => format!("Next: /list {}", page + 1),
        });
    }
    Ok(lines.join("\n"))
}

fn resolve_model<'a>(
    models: &'a [dwo_protocol::SessionModelOption],
    name: &str,
) -> Result<&'a dwo_protocol::SessionModelOption> {
    // A canonical provider/model ID is always an exact selection.
    if let Some(model) = models.iter().find(|model| model.id == name) {
        return Ok(model);
    }
    let matches: Vec<_> = models
        .iter()
        .filter(|m| {
            format!("{}/{}", m.provider, m.name) == name
                || m.name == name
                || m.id.strip_prefix(&format!("{}/", m.provider)) == Some(name)
        })
        .collect();
    match matches.as_slice() {
        [model] => Ok(model),
        [] => anyhow::bail!("Unknown model '{name}'; use /model to list models"),
        _ => anyhow::bail!(
            "Ambiguous model '{name}'; specify provider/model: {}",
            matches
                .iter()
                .map(|m| m.id.as_str())
                .collect::<Vec<_>>()
                .join(", ")
        ),
    }
}

fn render_models(options: &dwo_protocol::SessionOptions) -> String {
    let mut models: Vec<_> = options.models.iter().collect();
    models.sort_by(|a, b| (&a.provider, &a.id).cmp(&(&b.provider, &b.id)));
    let mut lines = vec![format!("Current model: {}", options.config.model)];
    let mut provider = None;
    for model in models {
        if provider != Some(&model.provider) {
            provider = Some(&model.provider);
            lines.push(format!("[{}]", model.provider));
        }
        lines.push(format!(
            "{} {} ({})",
            if model.id == options.config.model {
                "*"
            } else {
                " "
            },
            model.id,
            model.name
        ));
    }
    lines.join("\n")
}

fn short_session_title(title: &str) -> String {
    let title = title.trim();
    if title.is_empty() {
        return "Untitled".to_string();
    }
    let mut shortened = title.chars().take(32).collect::<String>();
    if title.chars().count() > 32 {
        shortened.push_str("...");
    }
    shortened
}

fn short_skill_description(description: &str) -> String {
    let description = description.lines().next().unwrap_or("").trim();
    if description.is_empty() {
        return "(no description)".to_string();
    }
    let mut shortened = description.chars().take(72).collect::<String>();
    if description.chars().count() > 72 {
        shortened.push_str("...");
    }
    shortened
}

fn session_id_matches(id: &SessionId, reference: &str) -> bool {
    let id = id.as_str();
    id.starts_with(reference)
        || id
            .strip_prefix("session-")
            .is_some_and(|short_id| short_id.starts_with(reference))
}

/// A full session ID always carries the `session-` prefix. `SessionId::parse`
/// accepts any alphanumeric string, so short IDs and partial prefixes must not
/// be mistaken for complete IDs.
fn full_session_id_candidate(reference: &str) -> Option<SessionId> {
    if !reference.starts_with("session-") {
        return None;
    }
    SessionId::parse(reference.to_string()).ok()
}

#[cfg(test)]
mod session_reference_tests {
    use super::*;

    #[test]
    fn list_pages_require_positive_numbers_and_keep_project_scope() {
        assert_eq!(list_scope(None, None).unwrap(), (None, 1));
        assert_eq!(list_scope(Some("2".into()), None).unwrap(), (None, 2));
        assert_eq!(
            list_scope(Some("Project".into()), Some(2)).unwrap(),
            (Some("Project".into()), 2)
        );
        assert!(list_scope(Some("0".into()), None).is_err());
    }

    #[test]
    fn duplicate_model_names_require_provider_qualification() {
        let models: Vec<dwo_protocol::SessionModelOption> = serde_json::from_value(serde_json::json!([
            {"id":"a/model", "name":"Shared", "provider":"a", "reasoning":[], "defaultReasoning":"auto"},
            {"id":"b/model", "name":"Shared", "provider":"b", "reasoning":[], "defaultReasoning":"auto"}
        ])).unwrap();
        assert!(resolve_model(&models, "Shared").is_err());
        assert!(resolve_model(&models, "model").is_err());
        assert_eq!(resolve_model(&models, "a/model").unwrap().id, "a/model");
        assert_eq!(resolve_model(&models, "b/Shared").unwrap().id, "b/model");
        assert!(resolve_model(&models, "missing").is_err());
    }

    #[test]
    fn short_ids_are_copyable_without_the_session_prefix() {
        let id = SessionId::parse("session-1234567890abcdef").unwrap();
        assert_eq!(short_session_id(&id), "12345678");
        assert!(session_id_matches(&id, "12345678"));
        assert!(session_id_matches(&id, "session-123456"));
        assert!(!session_id_matches(&id, "abcdef"));
        assert!(full_session_id_candidate("12345678").is_none());
        assert!(full_session_id_candidate("session-123456").is_some());
    }
}

#[cfg(test)]
mod channel_list_tests {
    use super::*;
    use crate::ChannelSessionItem;
    use dwo_agent_service::{RuntimePhase, SessionListItem};
    use dwo_tools::SessionMode;
    use std::path::PathBuf;

    fn item(index: usize, title: &str, working: bool) -> ChannelSessionItem {
        ChannelSessionItem {
            session: SessionListItem {
                persistent: false,
                session_id: SessionId::parse(format!("session-{index:08}")).unwrap(),
                cwd: PathBuf::from("C:/workspace"),
                title: title.to_string(),
                created_at: 1_000 + index as u64,
                updated_at: 1_000 + index as u64,
                status: if working {
                    RuntimePhase::Running
                } else {
                    RuntimePhase::Idle
                },
                model: "provider/model".to_string(),
                reasoning: None,
                policy: SessionMode::Confirm,
                parent_session_id: None,
                forked_from: None,
                last_turn_finished_at_ms: Some(900 + index as u64),
                last_turn_status: None,
                has_conversation: true,
                last_user_preview: None,
                last_answer_preview: None,
                loaded: false,
                active_turn_id: None,
                pending_approval: None,
                pending_questionnaire_id: None,
            },
            section: None,
            working,
        }
    }

    #[test]
    fn inbox_lists_working_sessions_first_with_group_headers() {
        let records = vec![
            item(1, "Work A", true),
            item(2, "Work B", true),
            item(3, "Done C", false),
        ];
        let text = render_session_list(&records, None, 1, Some("session-00000002")).unwrap();
        let lines: Vec<_> = text.lines().collect();
        assert_eq!(lines[0], "Inbox — 1/1");
        assert_eq!(lines[1], "进行中");
        assert_eq!(lines[2], "  1. Work A [00000001]");
        assert_eq!(lines[3], "* 2. Work B [00000002]");
        assert_eq!(lines[4], "已完成");
        assert_eq!(lines[5], "  3. Done C [00000003]");
    }

    #[test]
    fn inbox_pages_report_their_next_page() {
        let records: Vec<_> = (0..25)
            .map(|i| item(i + 1, &format!("S{}", i + 1), false))
            .collect();
        let page_one = render_session_list(&records, None, 1, None).unwrap();
        assert!(page_one.contains("Inbox — 1/2"));
        assert!(page_one.contains("20. S20 [00000020]"));
        assert!(!page_one.contains("21. S21"));
        assert!(page_one.ends_with("Next: /list 2"));
        let page_two = render_session_list(&records, None, 2, None).unwrap();
        assert!(page_two.contains("Inbox — 2/2"));
        assert!(page_two.contains("21. S21 [00000021]"));
        assert!(!page_two.contains("Next: /list"));
        assert!(render_session_list(&records, None, 3, None).is_err());
    }

    #[test]
    fn inbox_marks_sub_sessions_with_an_arrow() {
        let mut records = vec![item(1, "Parent", true), item(2, "Child", false)];
        records[1].session.parent_session_id = Some(SessionId::parse("session-00000001").unwrap());
        let text = render_session_list(&records, None, 1, None).unwrap();
        let lines: Vec<_> = text.lines().collect();
        assert_eq!(lines[2], "  1. Parent [00000001]");
        assert_eq!(lines[4], "  2. ↳ Child [00000002]");
    }

    #[test]
    fn project_scope_keeps_section_headers() {
        let mut records = vec![item(1, "A", false), item(2, "B", false)];
        records[0].section = Some("Development".to_string());
        let text = render_session_list(&records, Some("My project"), 1, None).unwrap();
        assert!(text.starts_with("My project — 1/1\n"));
        assert!(text.contains("[Development]"));
        assert!(!text.contains("进行中"));
    }

    #[test]
    fn empty_inbox_reports_no_sessions() {
        let text = render_session_list(&[], None, 1, None).unwrap();
        assert!(text.contains("No sessions"));
    }
}

#[async_trait]
impl ChannelIngress for SessionBridge {
    async fn execute(&self, command: ChannelCommand) -> Result<Vec<String>> {
        SessionBridge::execute(self, command).await
    }

    async fn ensure_prompt_session(&self) -> Result<SessionId> {
        SessionBridge::ensure_prompt_session(self).await
    }

    async fn submit_prompt_with_turn(&self, content: MessageContent) -> Result<TurnId> {
        SessionBridge::submit_prompt_with_turn(self, content).await
    }

    async fn resolve_permission(
        &self,
        session_id: &SessionId,
        request_id: &str,
        allowed: bool,
    ) -> Result<()> {
        SessionBridge::resolve_permission(self, session_id, request_id, allowed).await
    }
}

fn resolve_permission_request_id(
    requested: Option<String>,
    pending: Option<&PendingPermission>,
) -> Result<String> {
    requested
        .or_else(|| pending.map(|permission| permission.request_id.clone()))
        .context("No pending permission request")
}

async fn stream_watch(
    transport: Arc<dyn ConversationTransport>,
    endpoint: EndpointId,
    session_id: SessionId,
    watch: dwo_agent_service::SessionWatch,
    replay_turns: Option<usize>,
    output_mode: OutputMode,
    language: ChannelLanguage,
) {
    let mut stream = SessionStreamState::default();
    // Use the same snapshot boundary for replay and future events. Keep sending
    // them in one task so new output cannot overtake the replay or questionnaire.
    if let Some(turns) = replay_turns {
        let mut replay = render_session_replay(&watch.view, turns);
        if replay.is_empty() {
            replay.push(render_status(&watch.view));
        }
        for message in replay {
            send(&transport, &message).await;
        }
    }
    if let Some(pending) = &watch.view.record.pending_questionnaire {
        stream.mark_questionnaire_sent(pending.id.as_str());
        send(&transport, &render_questionnaire(&pending.questions)).await;
    }
    // A switch may happen after the last answer event but before TurnCompleted.
    // Retain that answer so the new observer can still deliver the final result.
    if let Some(active) = &watch.view.active_turn_id {
        for event in &watch.view.transcript {
            if let SessionEventPayload::AssistantCompleted {
                turn_id,
                content,
                tool_calls,
                ..
            } = &event.payload
                && turn_id == active
            {
                // `last` keeps the answer for the turn-completed flush. In
                // `immediate` mode those answers already went out before the
                // observer switched, so only their tools are worth restoring.
                if output_mode == OutputMode::Last {
                    stream.remember_response(content.clone());
                }
                for call in tool_calls {
                    stream.remember_tool(call.clone());
                }
            }
        }
    }
    // The replay may include large tool bodies. Retain only the compact stream
    // state after startup, not the entire snapshot for the observer's lifetime.
    drop(watch.view);
    stream_session_with_state(
        transport,
        endpoint,
        session_id,
        watch.events,
        stream,
        output_mode,
        language,
    )
    .await;
}

#[cfg(test)]
async fn stream_session(
    transport: Arc<dyn ConversationTransport>,
    endpoint: EndpointId,
    session_id: SessionId,
    events: tokio::sync::mpsc::Receiver<std::sync::Arc<dwo_agent_service::SessionEvent>>,
) {
    stream_session_with_output_mode(transport, endpoint, session_id, events, OutputMode::Last)
        .await;
}

#[cfg(test)]
async fn stream_session_with_output_mode(
    transport: Arc<dyn ConversationTransport>,
    endpoint: EndpointId,
    session_id: SessionId,
    events: tokio::sync::mpsc::Receiver<std::sync::Arc<dwo_agent_service::SessionEvent>>,
    output_mode: OutputMode,
) {
    stream_session_with_state(
        transport,
        endpoint,
        session_id,
        events,
        SessionStreamState::default(),
        output_mode,
        ChannelLanguage::Zh,
    )
    .await;
}

async fn stream_session_with_state(
    transport: Arc<dyn ConversationTransport>,
    endpoint: EndpointId,
    session_id: SessionId,
    mut events: tokio::sync::mpsc::Receiver<std::sync::Arc<dwo_agent_service::SessionEvent>>,
    mut stream: SessionStreamState,
    output_mode: OutputMode,
    language: ChannelLanguage,
) {
    let mut active: Option<ActiveStream> = None;
    let settle = transport.completion_settle();
    let mut pending: Option<PendingCompletion> = None;
    loop {
        let flush_deadline = active.as_ref().and_then(ActiveStream::flush_deadline);
        let completion_deadline = pending.as_ref().map(|pending| pending.deadline);
        let event = tokio::select! {
            _ = async { tokio::time::sleep_until(flush_deadline.expect("active flush deadline")).await }, if flush_deadline.is_some() => {
                if let Some(current) = active.as_mut() {
                    current.flush_update(transport.stream_interval()).await;
                }
                continue;
            }
            _ = async { tokio::time::sleep_until(completion_deadline.expect("completion settle deadline")).await }, if completion_deadline.is_some() => {
                if let Some(done) = pending.take() {
                    send(&transport, &done.text).await;
                }
                continue;
            }
            event = events.recv() => event,
        };
        let Some(event) = event else {
            if let Some(done) = pending.take() {
                send(&transport, &done.text).await;
            }
            if let Some(current) = active.take() {
                current.abort(&transport, "").await;
            }
            break;
        };
        let payload = std::sync::Arc::unwrap_or_clone(event).payload;
        // Any new work means the previous completion was only a checkpoint,
        // not the end of what the user is waiting for.
        if matches!(
            &payload,
            SessionEventPayload::TurnStarted { .. }
                | SessionEventPayload::AssistantDelta { .. }
                | SessionEventPayload::AssistantCompleted { .. }
                | SessionEventPayload::ToolStarted { .. }
                | SessionEventPayload::ToolUpdated { .. }
                | SessionEventPayload::ToolCompleted { .. }
                | SessionEventPayload::UserPromptSubmitted { .. }
                | SessionEventPayload::PermissionRequested { .. }
                | SessionEventPayload::QuestionnaireRequested { .. }
        ) {
            pending = None;
        }
        match payload {
            SessionEventPayload::AssistantDelta {
                turn_id,
                step_id,
                delta,
                ..
            } => {
                if delta.is_empty() {
                    continue;
                }
                if active
                    .as_ref()
                    .is_some_and(|current| current.turn_id != turn_id || current.step_id != step_id)
                    && let Some(old) = active.take()
                {
                    old.abort(&transport, "").await;
                }
                let current = active.get_or_insert_with(|| ActiveStream::new(turn_id, step_id));
                current.push_delta(&delta, &transport).await;
            }
            SessionEventPayload::AssistantInterrupted {
                turn_id, content, ..
            } => match output_mode {
                OutputMode::Immediate => {
                    let plain = openui::render(&content);
                    let partial = plain.trim();
                    if let Some(current) = active.take() {
                        current.abort(&transport, partial).await;
                    } else if !partial.is_empty() {
                        if let Some(live) = transport.begin_stream(&turn_id).await {
                            abort_live_stream(&transport, live, partial).await;
                        } else {
                            send(&transport, partial).await;
                        }
                    }
                }
                OutputMode::Last => {
                    stream.remember_response(content);
                    if let Some(current) = active.as_mut() {
                        current.pause_updates();
                    }
                }
            },
            SessionEventPayload::UserPromptSubmitted {
                origin,
                content,
                relay,
                ..
            } => {
                if origin == endpoint {
                    continue;
                }
                send_user_prompt(&transport, &content, relay.as_ref()).await;
            }
            SessionEventPayload::AssistantCompleted {
                turn_id,
                content,
                tool_calls,
                step_id,
                ..
            } => {
                match output_mode {
                    OutputMode::Last => {
                        stream.remember_response(content);
                        if !tool_calls.is_empty() {
                            if let Some(old) = active.take() {
                                old.abort(&transport, "").await;
                            }
                        } else if let Some(current) = active.as_mut() {
                            if current.turn_id != turn_id
                                || step_id.is_some_and(|id| id != current.step_id)
                            {
                                if let Some(old) = active.take() {
                                    old.abort(&transport, "").await;
                                }
                            } else {
                                current.pause_updates();
                            }
                        }
                    }
                    OutputMode::Immediate => {
                        // Completion carries the authoritative text and hosted
                        // tool offsets. Seal the active live stream in place.
                        let current = active.take();
                        finish_immediate_step(&transport, &turn_id, &content, &tool_calls, current)
                            .await;
                    }
                }
                for call in tool_calls {
                    stream.remember_tool(call);
                }
            }
            SessionEventPayload::ToolStarted { call, .. } => {
                // Retain tool details for permission requests.
                stream.remember_tool(call);
            }
            SessionEventPayload::ToolUpdated { call, .. } => {
                stream.remember_tool(call);
            }
            SessionEventPayload::PermissionRequested { permission, .. } => {
                if !stream.mark_permission_sent(&permission.tool_call_id) {
                    continue;
                }
                let call = stream
                    .tool(&permission.tool_call_id)
                    .cloned()
                    .unwrap_or_else(|| ActiveToolCall {
                        tool_call_id: permission.tool_call_id.clone(),
                        tool_name: permission.tool_name.clone(),
                        raw_input: serde_json::Value::Null,
                        status: "pending".to_string(),
                    });
                if let Err(error) = transport
                    .send_permission_request(&session_id, &call, &permission, language)
                    .await
                {
                    tracing::warn!(
                        event = "channel.permission_send_failed",
                        error = %format!("{error:#}"),
                        "send permission request failed"
                    );
                }
            }
            SessionEventPayload::QuestionnaireRequested {
                questionnaire_id,
                questions,
                ..
            } if stream.mark_questionnaire_sent(&questionnaire_id) => {
                // Older hosts may still have an outstanding native form.
                send(&transport, &render_questionnaire(&questions)).await;
            }
            SessionEventPayload::ToolCompleted { result, .. } => {
                stream.observe_tool_result(&result);
                stream.forget_tool(&result.tool_call_id);
            }
            SessionEventPayload::TerminalExited { terminal_id, .. } => {
                stream.background_exited(&terminal_id);
            }
            SessionEventPayload::Notification { category, data, .. }
                if category == "background_task_exited"
                    || category == "background_terminal_exited" =>
            {
                if let Some(terminal_id) = data
                    .get("terminalId")
                    .or_else(|| data.get("taskId"))
                    .and_then(serde_json::Value::as_str)
                {
                    stream.background_exited(terminal_id);
                }
            }
            SessionEventPayload::TurnCompleted { turn_id } => {
                let current = active.take();
                if output_mode == OutputMode::Last
                    && let Some(response) = stream.take_response()
                {
                    if stream.has_background_work() {
                        // The turn only paused for a background task. Keep its
                        // answer out of the chat so the wake turn can post the
                        // real final answer once.
                        stream.defer_response(response);
                        if let Some(current) = current {
                            current.abort(&transport, "").await;
                        }
                        stream.finish_turn();
                        continue;
                    }
                    let text = render_completed_response(&response);
                    if let Some(current) = current {
                        current.finish(&transport, &text).await;
                    } else if settle.is_zero() {
                        deliver_segment(&transport, &turn_id, &text).await;
                    } else {
                        pending = Some(PendingCompletion {
                            text,
                            deadline: tokio::time::Instant::now() + settle,
                        });
                    }
                } else if let Some(current) = current {
                    current.abort(&transport, "").await;
                }
                stream.finish_turn();
            }
            SessionEventPayload::TurnCancelled { .. } => {
                if let Some(done) = pending.take() {
                    send(&transport, &done.text).await;
                }
                let current = active.take();
                match output_mode {
                    OutputMode::Immediate => {
                        if let Some(current) = current {
                            let partial = openui::render(current.text.trim()).into_owned();
                            current.abort(&transport, &partial).await;
                        }
                        send(&transport, "⏹ 任务已取消").await;
                    }
                    OutputMode::Last => {
                        let response = stream.take_response().or_else(|| {
                            stream.take_deferred_response().or_else(|| {
                                current
                                    .as_ref()
                                    .map(|current| openui::render(current.text.trim()).into_owned())
                                    .filter(|text| !text.is_empty())
                            })
                        });
                        let message = match response {
                            Some(response) => format!("⏹ 任务已取消\n{}", response.trim()),
                            None => "⏹ 任务已取消".to_string(),
                        };
                        if let Some(current) = current {
                            current.abort(&transport, &message).await;
                        } else {
                            send(&transport, &message).await;
                        }
                    }
                }
                stream.finish_turn();
            }
            SessionEventPayload::TurnFailed { error, .. } => {
                if let Some(done) = pending.take() {
                    send(&transport, &done.text).await;
                }
                let current = active.take();
                let marker = format!("Turn failed: {error}");
                match output_mode {
                    OutputMode::Immediate => {
                        if let Some(current) = current {
                            let partial = openui::render(current.text.trim()).into_owned();
                            current.abort(&transport, &partial).await;
                        }
                        send(&transport, &marker).await;
                    }
                    OutputMode::Last => {
                        let response = stream.take_response().or_else(|| {
                            stream.take_deferred_response().or_else(|| {
                                current
                                    .as_ref()
                                    .map(|current| openui::render(current.text.trim()).into_owned())
                                    .filter(|text| !text.is_empty())
                            })
                        });
                        let message = match response {
                            Some(response) => format!("❌ 任务失败：{error}\n{}", response.trim()),
                            None => format!("❌ {marker}"),
                        };
                        if let Some(current) = current {
                            current.abort(&transport, &message).await;
                        } else {
                            send(&transport, &message).await;
                        }
                    }
                }
                stream.finish_turn();
            }
            SessionEventPayload::Closing => {
                if let Some(done) = pending.take() {
                    send(&transport, &done.text).await;
                }
                if let Some(current) = active.take() {
                    current.abort(&transport, "").await;
                }
            }
            _ => {}
        }
    }
}

async fn send(transport: &Arc<dyn ConversationTransport>, text: &str) {
    if text.trim().is_empty() {
        return;
    }
    if let Err(error) = transport.send_text(text).await {
        tracing::warn!(
            event = "channel.message_send_failed",
            error = %format!("{error:#}"),
            "send channel message failed"
        );
    }
}

async fn send_user_prompt(
    transport: &Arc<dyn ConversationTransport>,
    content: &MessageContent,
    relay: Option<&SessionRelay>,
) {
    let sender = prompt_sender_label(relay);
    let mut first = true;
    for segment in render_user_prompt_segments(content) {
        let message = if first {
            first = false;
            format!("{sender}: {segment}")
        } else {
            segment
        };
        send(transport, &message).await;
    }
}

#[cfg(test)]
#[path = "qq_stream_bridge_tests.rs"]
mod qq_stream_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use dwo_agent_service::{MessageId, TurnId};
    use dwo_context::ContentBlock;
    use serde_json::json;

    struct FakeTransport {
        messages: Arc<Mutex<Vec<String>>>,
        selected: Mutex<Option<String>>,
        live: bool,
        interval: std::time::Duration,
        settle: std::time::Duration,
    }

    impl Default for FakeTransport {
        fn default() -> Self {
            Self {
                messages: Arc::new(Mutex::new(Vec::new())),
                selected: Mutex::new(None),
                live: false,
                interval: std::time::Duration::from_millis(500),
                settle: std::time::Duration::ZERO,
            }
        }
    }

    struct FakeLiveStream {
        messages: Arc<Mutex<Vec<String>>>,
    }

    #[async_trait]
    impl LiveStream for FakeLiveStream {
        async fn update(&mut self, accumulated: &str) -> Result<()> {
            self.messages
                .lock()
                .await
                .push(format!("update:{accumulated}"));
            Ok(())
        }

        async fn finish(self: Box<Self>, final_text: &str) -> Result<()> {
            self.messages
                .lock()
                .await
                .push(format!("finish:{final_text}"));
            Ok(())
        }

        async fn abort(self: Box<Self>, partial_text: &str) -> Result<()> {
            self.messages
                .lock()
                .await
                .push(format!("abort:{partial_text}"));
            Ok(())
        }
    }

    #[async_trait]
    impl ConversationTransport for FakeTransport {
        fn stream_interval(&self) -> std::time::Duration {
            self.interval
        }

        fn completion_settle(&self) -> std::time::Duration {
            self.settle
        }

        async fn begin_stream(&self, _turn_id: &TurnId) -> Option<Box<dyn LiveStream>> {
            self.live.then(|| {
                Box::new(FakeLiveStream {
                    messages: self.messages.clone(),
                }) as Box<dyn LiveStream>
            })
        }

        async fn send_text(&self, text: &str) -> Result<()> {
            self.messages.lock().await.push(text.to_string());
            Ok(())
        }

        async fn send_permission_request(
            &self,
            _session_id: &SessionId,
            call: &ActiveToolCall,
            _permission: &PendingPermission,
            _language: ChannelLanguage,
        ) -> Result<()> {
            self.messages
                .lock()
                .await
                .push(format!("CARD:{}", call.tool_call_id));
            Ok(())
        }

        async fn save_selected_session(&self, session_id: Option<&str>) -> Result<()> {
            *self.selected.lock().await = session_id.map(str::to_string);
            Ok(())
        }
    }

    #[test]
    fn conversation_endpoint_is_stable_and_sanitized() {
        let conversation = ConversationId::new("telegram", "user +123");
        assert_eq!(conversation.endpoint().to_string(), "telegram-user--123");
    }

    #[tokio::test]
    async fn immediate_stream_flushes_live_deltas_with_throttling_and_seals_on_completion() {
        let transport = Arc::new(FakeTransport {
            live: true,
            interval: std::time::Duration::from_millis(40),
            ..Default::default()
        });
        let (tx, rx) = tokio::sync::mpsc::channel(8);
        let session = SessionId::new();
        let event = |seq, payload| {
            Arc::new(dwo_agent_service::SessionEvent {
                seq,
                session_id: session.clone(),
                payload,
            })
        };
        let worker = tokio::spawn(stream_session_with_output_mode(
            transport.clone(),
            EndpointId::new(),
            session.clone(),
            rx,
            OutputMode::Immediate,
        ));
        let turn_id = TurnId::new();
        let message_id = MessageId::new();
        // First delta flushes immediately; second is coalesced until the interval expires.
        tx.send(event(
            1,
            SessionEventPayload::AssistantDelta {
                message_id: message_id.clone(),
                turn_id: turn_id.clone(),
                step_id: 0,
                revision: 1,
                delta: "片".into(),
            },
        ))
        .await
        .unwrap();
        tx.send(event(
            2,
            SessionEventPayload::AssistantDelta {
                message_id: message_id.clone(),
                turn_id: turn_id.clone(),
                step_id: 0,
                revision: 2,
                delta: "段".into(),
            },
        ))
        .await
        .unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            while transport.messages.lock().await.len() < 2 {
                tokio::time::sleep(std::time::Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("live deltas should stream before completion");
        assert_eq!(
            *transport.messages.lock().await,
            ["update:片", "update:片段"]
        );
        for (seq, payload) in [
            SessionEventPayload::AssistantCompleted {
                turn_id: turn_id.clone(),
                message_id,
                thought_message_id: MessageId::new(),
                content: "片段完成".into(),
                reasoning: Some("not for delivery".into()),
                tool_calls: vec![],
                step_id: Some(0),
            },
            SessionEventPayload::TurnCompleted { turn_id },
        ]
        .into_iter()
        .enumerate()
        {
            tx.send(event(3 + seq as u64, payload)).await.unwrap();
        }
        drop(tx);
        worker.await.unwrap();
        assert_eq!(
            *transport.messages.lock().await,
            ["update:片", "update:片段", "finish:片段完成"]
        );
    }

    #[tokio::test]
    async fn immediate_stream_sends_only_text_segments_across_tool_calls() {
        let transport = Arc::new(FakeTransport {
            live: true,
            ..Default::default()
        });
        let session = SessionId::new();
        let turn_id = TurnId::new();
        let (tx, rx) = tokio::sync::mpsc::channel(16);
        let event = |seq, payload| {
            Arc::new(dwo_agent_service::SessionEvent {
                seq,
                session_id: session.clone(),
                payload,
            })
        };
        let worker = tokio::spawn(stream_session_with_output_mode(
            transport.clone(),
            EndpointId::new(),
            session.clone(),
            rx,
            OutputMode::Immediate,
        ));
        let search = ActiveToolCall {
            tool_call_id: "search-0".into(),
            tool_name: "web_search".into(),
            raw_input: json!({"type": "web_search_call", "_dwo_text_offset": 4}),
            status: "completed".into(),
        };
        let local = ActiveToolCall {
            tool_call_id: "local-0".into(),
            tool_name: "read_file".into(),
            raw_input: json!({"path": "notes.md"}),
            status: "pending".into(),
        };
        let first_message = MessageId::new();
        for (seq, payload) in [
            SessionEventPayload::AssistantDelta {
                message_id: first_message.clone(),
                turn_id: turn_id.clone(),
                step_id: 0,
                revision: 1,
                delta: "先查🔎".into(),
            },
            SessionEventPayload::ToolStarted {
                turn_id: turn_id.clone(),
                call: search.clone(),
                step_id: Some(0),
            },
            SessionEventPayload::AssistantDelta {
                message_id: first_message.clone(),
                turn_id: turn_id.clone(),
                step_id: 0,
                revision: 2,
                delta: "已找到，再核对笔记。".into(),
            },
            SessionEventPayload::AssistantCompleted {
                message_id: first_message,
                thought_message_id: MessageId::new(),
                turn_id: turn_id.clone(),
                content: "先查🔎已找到，再核对笔记。".into(),
                reasoning: None,
                tool_calls: vec![local.clone(), search.clone()],
                step_id: Some(0),
            },
            SessionEventPayload::ToolStarted {
                turn_id: turn_id.clone(),
                call: local.clone(),
                step_id: Some(0),
            },
            SessionEventPayload::ToolCompleted {
                turn_id: turn_id.clone(),
                result: dwo_tools::ToolResult {
                    tool_call_id: search.tool_call_id.clone(),
                    tool_name: search.tool_name.clone(),
                    output: json!({"result": "direct connection when NAT traversal succeeds"}),
                    model: String::new(),
                    model_context: Vec::new(),
                },
                step_id: Some(0),
            },
            SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(),
                thought_message_id: MessageId::new(),
                turn_id: turn_id.clone(),
                content: String::new(),
                reasoning: Some("not for delivery".into()),
                tool_calls: vec![local],
                step_id: Some(1),
            },
            SessionEventPayload::AssistantDelta {
                message_id: MessageId::new(),
                turn_id: turn_id.clone(),
                step_id: 2,
                revision: 1,
                delta: "Tailscale 会先尝试直连。".into(),
            },
            SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(),
                thought_message_id: MessageId::new(),
                turn_id: turn_id.clone(),
                content: "Tailscale 会先尝试直连。".into(),
                reasoning: None,
                tool_calls: Vec::new(),
                step_id: Some(2),
            },
            SessionEventPayload::TurnCompleted { turn_id },
        ]
        .into_iter()
        .enumerate()
        {
            tx.send(event(seq as u64 + 1, payload)).await.unwrap();
        }
        drop(tx);
        worker.await.unwrap();

        assert_eq!(
            *transport.messages.lock().await,
            [
                "update:先查🔎",
                "finish:先查🔎",
                "finish:已找到，再核对笔记。",
                "update:Tailscale 会先尝试直连。",
                "finish:Tailscale 会先尝试直连。",
            ],
        );
    }

    #[tokio::test]
    async fn final_only_stream_streams_live_deltas_and_seals_without_post_completion_animation() {
        let transport = Arc::new(FakeTransport {
            live: true,
            interval: std::time::Duration::from_millis(40),
            ..Default::default()
        });
        let session = SessionId::new();
        let turn_id = TurnId::new();
        let (tx, rx) = tokio::sync::mpsc::channel(16);
        let worker = tokio::spawn(stream_session(
            transport.clone(),
            EndpointId::new(),
            session.clone(),
            rx,
        ));
        let tool = ActiveToolCall {
            tool_call_id: "call-1".into(),
            tool_name: "read_file".into(),
            raw_input: json!({"path": "a.txt"}),
            status: "pending".into(),
        };
        send_events(
            &tx,
            &session,
            [
                SessionEventPayload::AssistantDelta {
                    message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    step_id: 0,
                    revision: 1,
                    delta: "先查一下".into(),
                },
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: "先查一下".into(),
                    reasoning: Some("never send reasoning".into()),
                    tool_calls: vec![tool],
                    step_id: Some(0),
                },
                SessionEventPayload::AssistantDelta {
                    message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    step_id: 1,
                    revision: 1,
                    delta: "最终".into(),
                },
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: "最终回答".into(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(1),
                },
                SessionEventPayload::TurnCompleted { turn_id },
            ],
        )
        .await;
        drop(tx);
        worker.await.unwrap();
        assert_eq!(
            *transport.messages.lock().await,
            [
                "update:先查一下",
                "abort:",
                "update:最终",
                "finish:最终回答",
            ],
        );
    }

    #[test]
    fn permission_command_uses_the_current_pending_request_when_id_is_omitted() {
        let pending = PendingPermission {
            request_id: "permission-7".to_string(),
            tool_call_id: "tool-7".to_string(),
            tool_name: "terminal".to_string(),
        };

        assert_eq!(
            resolve_permission_request_id(None, Some(&pending)).unwrap(),
            "permission-7"
        );
        assert_eq!(
            resolve_permission_request_id(Some("permission-8".to_string()), Some(&pending))
                .unwrap(),
            "permission-8"
        );
        assert_eq!(
            resolve_permission_request_id(None, None)
                .unwrap_err()
                .to_string(),
            "No pending permission request"
        );
    }

    #[tokio::test]
    async fn session_stream_forwards_prompt_and_completed_answer_through_transport() {
        let transport = Arc::new(FakeTransport::default());
        let session_id = SessionId::parse("session-test").unwrap();
        let turn_id = TurnId::parse("turn-test").unwrap();
        let (events_tx, events) = tokio::sync::mpsc::channel(8);
        let task = tokio::spawn(stream_session(
            transport.clone(),
            EndpointId::new(),
            session_id.clone(),
            events,
        ));
        for (seq, payload) in [
            SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: turn_id.clone(),
                origin: EndpointId::new(),
                content: MessageContent::text("question"),
                source: None,
                relay: None,
                before_step: Some(0),
            },
            SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(),
                thought_message_id: MessageId::new(),
                turn_id: turn_id.clone(),
                content: "answer".to_string(),
                reasoning: None,
                tool_calls: Vec::new(),
                step_id: Some(0),
            },
            SessionEventPayload::TurnCompleted { turn_id },
        ]
        .into_iter()
        .enumerate()
        {
            events_tx
                .send(
                    dwo_agent_service::SessionEvent {
                        seq: seq as u64 + 1,
                        session_id: session_id.clone(),
                        payload,
                    }
                    .into(),
                )
                .await
                .unwrap();
        }
        drop(events_tx);
        task.await.unwrap();

        assert_eq!(
            *transport.messages.lock().await,
            ["User: question", "answer"]
        );
    }

    #[tokio::test]
    async fn session_stream_preserves_relay_identity_in_live_broadcast() {
        let transport = Arc::new(FakeTransport::default());
        let session_id = SessionId::parse("session-parent").unwrap();
        let turn_id = TurnId::parse("turn-agent").unwrap();
        let relay = SessionRelay {
            session_id: SessionId::parse("session-child").unwrap(),
            title: Some("代码审查子 Agent".to_string()),
            kind: dwo_agent_service::SessionRelayKind::Result,
            status: None,
            about_session_id: None,
            model: None,
            reasoning: None,
        };
        let (events_tx, events) = tokio::sync::mpsc::channel(4);
        let task = tokio::spawn(stream_session(
            transport.clone(),
            EndpointId::new(),
            session_id.clone(),
            events,
        ));
        for (seq, payload) in [
            SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: turn_id.clone(),
                origin: EndpointId::new(),
                content: MessageContent::text("子 Agent 已完成检查"),
                source: Some(dwo_agent_service::UserMessageSource::Session),
                relay: Some(relay),
                before_step: Some(0),
            },
            SessionEventPayload::TurnCompleted { turn_id },
        ]
        .into_iter()
        .enumerate()
        {
            events_tx
                .send(
                    dwo_agent_service::SessionEvent {
                        seq: seq as u64 + 1,
                        session_id: session_id.clone(),
                        payload,
                    }
                    .into(),
                )
                .await
                .unwrap();
        }
        drop(events_tx);
        task.await.unwrap();

        assert_eq!(
            *transport.messages.lock().await,
            ["Agent [代码审查子 Agent]: 子 Agent 已完成检查"]
        );
    }

    #[tokio::test]
    async fn session_stream_forwards_questionnaire_as_a_message() {
        let transport = Arc::new(FakeTransport::default());
        let session_id = SessionId::parse("session-test").unwrap();
        let turn_id = TurnId::parse("turn-test").unwrap();
        let (events_tx, events) = tokio::sync::mpsc::channel(8);
        let task = tokio::spawn(stream_session(
            transport.clone(),
            EndpointId::new(),
            session_id.clone(),
            events,
        ));
        let questions = vec![dwo_tools::QuestionnaireQuestion {
            question: "继续吗？".to_string(),
            options: vec!["继续".to_string(), "停".to_string()],
            multiple: false,
        }];
        events_tx
            .send(
                dwo_agent_service::SessionEvent {
                    seq: 1,
                    session_id: session_id.clone(),
                    payload: SessionEventPayload::QuestionnaireRequested {
                        questionnaire_id: "questionnaire-1".to_string(),
                        turn_id,
                        questions: questions.clone(),
                    },
                }
                .into(),
            )
            .await
            .unwrap();
        drop(events_tx);
        task.await.unwrap();

        assert_eq!(
            *transport.messages.lock().await,
            [render_questionnaire(&questions)]
        );
    }

    #[tokio::test]
    async fn accounts_in_the_same_session_see_each_others_prompts_and_all_answers() {
        let first = Arc::new(FakeTransport::default());
        let second = Arc::new(FakeTransport::default());
        let session = SessionId::parse("session-shared").unwrap();
        let first_endpoint =
            ConversationId::new("telegram", uuid::Uuid::new_v4().to_string()).endpoint();
        let second_endpoint =
            ConversationId::new("telegram", uuid::Uuid::new_v4().to_string()).endpoint();
        let (first_tx, first_rx) = tokio::sync::mpsc::channel(8);
        let (second_tx, second_rx) = tokio::sync::mpsc::channel(8);
        let first_task = tokio::spawn(stream_session(
            first.clone(),
            first_endpoint.clone(),
            session.clone(),
            first_rx,
        ));
        let second_task = tokio::spawn(stream_session(
            second.clone(),
            second_endpoint.clone(),
            session.clone(),
            second_rx,
        ));
        for (origin, text, answer) in [
            (first_endpoint, "first question", "first answer"),
            (second_endpoint, "second question", "second answer"),
        ] {
            let turn_id = TurnId::new();
            let events = [
                SessionEventPayload::UserPromptSubmitted {
                    message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    origin,
                    content: MessageContent::text(text),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                },
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: answer.into(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                },
                SessionEventPayload::TurnCompleted { turn_id },
            ];
            send_events(&first_tx, &session, events.clone()).await;
            send_events(&second_tx, &session, events).await;
        }
        drop(first_tx);
        drop(second_tx);
        first_task.await.unwrap();
        second_task.await.unwrap();
        assert_eq!(
            *first.messages.lock().await,
            ["first answer", "User: second question", "second answer"]
        );
        assert_eq!(
            *second.messages.lock().await,
            ["User: first question", "first answer", "second answer"]
        );
    }

    #[tokio::test]
    async fn multimodal_prompt_broadcast_keeps_block_order_with_placeholders() {
        let transport = Arc::new(FakeTransport::default());
        let content = MessageContent::blocks(vec![
            ContentBlock::text("look at this"),
            ContentBlock::image("image/png", "SECRETBYTES"),
            ContentBlock::text("done"),
        ]);

        let prompt_transport: Arc<dyn ConversationTransport> = transport.clone();
        send_user_prompt(&prompt_transport, &content, None).await;

        let messages = transport.messages.lock().await.clone();
        assert_eq!(messages, ["User: look at this", "[图片]", "done"]);
        assert!(
            messages
                .iter()
                .all(|message| !message.contains("SECRETBYTES"))
        );
    }

    #[tokio::test]
    async fn image_only_prompt_broadcast_renders_a_placeholder() {
        let transport = Arc::new(FakeTransport::default());
        let content = MessageContent::blocks(vec![ContentBlock::image("image/png", "SECRETBYTES")]);

        let prompt_transport: Arc<dyn ConversationTransport> = transport.clone();
        send_user_prompt(&prompt_transport, &content, None).await;

        assert_eq!(*transport.messages.lock().await, ["User: [图片]"]);
    }

    #[tokio::test]
    async fn final_stream_projects_openui_for_plain_text_channels() {
        let transport = Arc::new(FakeTransport::default());
        let session = SessionId::new();
        let turn_id = TurnId::new();
        let (tx, events) = tokio::sync::mpsc::channel(4);
        let task = tokio::spawn(stream_session(
            transport.clone(),
            EndpointId::new(),
            session.clone(),
            events,
        ));
        send_events(&tx, &session, [
            SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(), thought_message_id: MessageId::new(), turn_id: turn_id.clone(),
                content: "选行程\n~~~openui\nroot = Stack([Input(\"出行日期\", \"date\", $date)])\n~~~".into(),
                reasoning: None, tool_calls: vec![], step_id: Some(0),
            },
            SessionEventPayload::TurnCompleted { turn_id },
        ]).await;
        drop(tx);
        task.await.unwrap();
        let sent = transport.messages.lock().await.join("");
        assert!(
            sent.contains("1. 出行日期") && sent.contains("直接回复"),
            "{sent}"
        );
        assert!(!sent.contains("Stack(") && !sent.contains("/answer"));
    }

    #[tokio::test]
    async fn final_stream_sends_only_the_last_assistant_message() {
        let transport = Arc::new(FakeTransport::default());
        let session_id = SessionId::parse("session-final-last").unwrap();
        let turn_id = TurnId::parse("turn-final-last").unwrap();
        let call = ActiveToolCall {
            tool_call_id: "call-1".to_string(),
            tool_name: "run_task".to_string(),
            raw_input: json!({"cmd":"echo hi", "summary":"Echo"}),
            status: "in_progress".to_string(),
        };
        let (events_tx, events) = tokio::sync::mpsc::channel(16);
        let task = tokio::spawn(stream_session(
            transport.clone(),
            EndpointId::new(),
            session_id.clone(),
            events,
        ));
        send_events(
            &events_tx,
            &session_id,
            [
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: "first answer".to_string(),
                    reasoning: Some("first thought".to_string()),
                    tool_calls: vec![call.clone()],
                    step_id: Some(0),
                },
                SessionEventPayload::ToolStarted {
                    turn_id: turn_id.clone(),
                    call,
                    step_id: Some(0),
                },
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: "final answer".to_string(),
                    reasoning: Some("final thought".to_string()),
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                },
                SessionEventPayload::TurnCompleted { turn_id },
            ],
        )
        .await;
        drop(events_tx);
        task.await.unwrap();

        assert_eq!(*transport.messages.lock().await, ["final answer"]);
    }

    #[tokio::test]
    async fn permission_request_is_forwarded_in_final_mode() {
        let transport = Arc::new(FakeTransport::default());
        let session_id = SessionId::parse("session-permission").unwrap();
        let turn_id = TurnId::parse("turn-permission").unwrap();
        let call = ActiveToolCall {
            tool_call_id: "call-1".to_string(),
            tool_name: "run_task".to_string(),
            raw_input: json!({"cmd":"echo hi", "summary":"Echo"}),
            status: "in_progress".to_string(),
        };
        let (events_tx, events) = tokio::sync::mpsc::channel(16);
        let task = tokio::spawn(stream_session(
            transport.clone(),
            EndpointId::new(),
            session_id.clone(),
            events,
        ));
        send_events(
            &events_tx,
            &session_id,
            [
                SessionEventPayload::ToolStarted {
                    turn_id: turn_id.clone(),
                    call,
                    step_id: Some(0),
                },
                SessionEventPayload::PermissionRequested {
                    turn_id: turn_id.clone(),
                    permission: PendingPermission {
                        request_id: "permission-1".to_string(),
                        tool_call_id: "call-1".to_string(),
                        tool_name: "run_task".to_string(),
                    },
                },
                SessionEventPayload::TurnCompleted { turn_id },
            ],
        )
        .await;
        drop(events_tx);
        task.await.unwrap();

        assert_eq!(*transport.messages.lock().await, ["CARD:call-1"]);
    }

    #[tokio::test]
    async fn cancelled_turn_flushes_the_last_message_with_a_marker() {
        let transport = Arc::new(FakeTransport::default());
        let session_id = SessionId::parse("session-cancel").unwrap();
        let turn_id = TurnId::parse("turn-cancel").unwrap();
        let (events_tx, events) = tokio::sync::mpsc::channel(16);
        let task = tokio::spawn(stream_session(
            transport.clone(),
            EndpointId::new(),
            session_id.clone(),
            events,
        ));
        send_events(
            &events_tx,
            &session_id,
            [
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: "partial answer".to_string(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                },
                SessionEventPayload::TurnCancelled { turn_id },
            ],
        )
        .await;
        drop(events_tx);
        task.await.unwrap();

        assert_eq!(
            *transport.messages.lock().await,
            ["⏹ 任务已取消\npartial answer"]
        );
    }

    #[tokio::test]
    async fn immediate_mode_posts_every_completed_answer_once() {
        let transport = Arc::new(FakeTransport::default());
        let session_id = SessionId::parse("session-immediate").unwrap();
        let turn_id = TurnId::parse("turn-immediate").unwrap();
        let (events_tx, events) = tokio::sync::mpsc::channel(16);
        let task = tokio::spawn(stream_session_with_output_mode(
            transport.clone(),
            EndpointId::new(),
            session_id.clone(),
            events,
            OutputMode::Immediate,
        ));
        send_events(
            &events_tx,
            &session_id,
            [
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: "first answer".to_string(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                },
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: "final answer".to_string(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(1),
                },
                SessionEventPayload::TurnCompleted {
                    turn_id: turn_id.clone(),
                },
            ],
        )
        .await;
        drop(events_tx);
        task.await.unwrap();

        // No repeat at turn end: the second answer already went out.
        assert_eq!(
            *transport.messages.lock().await,
            ["first answer", "final answer"]
        );
    }

    #[tokio::test]
    async fn immediate_mode_cancel_adds_a_separate_marker() {
        let transport = Arc::new(FakeTransport::default());
        let session_id = SessionId::parse("session-immediate-cancel").unwrap();
        let turn_id = TurnId::parse("turn-immediate-cancel").unwrap();
        let (events_tx, events) = tokio::sync::mpsc::channel(16);
        let task = tokio::spawn(stream_session_with_output_mode(
            transport.clone(),
            EndpointId::new(),
            session_id.clone(),
            events,
            OutputMode::Immediate,
        ));
        send_events(
            &events_tx,
            &session_id,
            [
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: "partial answer".to_string(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                },
                SessionEventPayload::TurnCancelled { turn_id },
            ],
        )
        .await;
        drop(events_tx);
        task.await.unwrap();

        assert_eq!(
            *transport.messages.lock().await,
            ["partial answer", "⏹ 任务已取消"]
        );
    }

    #[tokio::test]
    async fn continuation_completions_collapse_into_one_final_message() {
        let transport = Arc::new(FakeTransport {
            settle: std::time::Duration::from_millis(50),
            ..Default::default()
        });
        let session = SessionId::new();
        let turn_id = TurnId::new();
        let (events_tx, events_rx) = tokio::sync::mpsc::channel(16);
        let task = tokio::spawn(stream_session_with_output_mode(
            transport.clone(),
            EndpointId::new(),
            session.clone(),
            events_rx,
            OutputMode::Last,
        ));
        let answer = |content: &str| SessionEventPayload::AssistantCompleted {
            message_id: MessageId::new(),
            thought_message_id: MessageId::new(),
            turn_id: turn_id.clone(),
            content: content.into(),
            reasoning: None,
            tool_calls: Vec::new(),
            step_id: Some(0),
        };
        send_events(
            &events_tx,
            &session,
            [
                answer("checkpoint"),
                SessionEventPayload::TurnCompleted {
                    turn_id: turn_id.clone(),
                },
                answer("final answer"),
                SessionEventPayload::TurnCompleted {
                    turn_id: turn_id.clone(),
                },
            ],
        )
        .await;
        drop(events_tx);
        task.await.unwrap();

        assert_eq!(*transport.messages.lock().await, ["final answer"]);
    }

    #[tokio::test]
    async fn background_work_defers_the_completion_until_the_wake_finishes() {
        let transport = Arc::new(FakeTransport::default());
        let session = SessionId::new();
        let turn_id = TurnId::new();
        let (events_tx, events_rx) = tokio::sync::mpsc::channel(16);
        let task = tokio::spawn(stream_session_with_output_mode(
            transport.clone(),
            EndpointId::new(),
            session.clone(),
            events_rx,
            OutputMode::Last,
        ));
        let answer = |content: &str| SessionEventPayload::AssistantCompleted {
            message_id: MessageId::new(),
            thought_message_id: MessageId::new(),
            turn_id: turn_id.clone(),
            content: content.into(),
            reasoning: None,
            tool_calls: Vec::new(),
            step_id: Some(0),
        };
        send_events(
            &events_tx,
            &session,
            [
                SessionEventPayload::ToolCompleted {
                    turn_id: turn_id.clone(),
                    result: dwo_tools::ToolResult {
                        tool_call_id: "run-1".into(),
                        tool_name: "run_task".into(),
                        output: json!({
                            "status": "running",
                            "terminal_id": "task-1",
                        }),
                        model: String::new(),
                        model_context: Vec::new(),
                    },
                    step_id: Some(0),
                },
                answer("checkpoint"),
                SessionEventPayload::TurnCompleted {
                    turn_id: turn_id.clone(),
                },
                SessionEventPayload::Notification {
                    message_id: MessageId::new(),
                    turn_id: Some(turn_id.clone()),
                    origin: None,
                    category: "background_task_exited".into(),
                    level: dwo_agent_service::NotificationLevel::Info,
                    text: "done".into(),
                    data: json!({"terminalId": "task-1", "status": "completed"}),
                },
                answer("final answer"),
                SessionEventPayload::TurnCompleted {
                    turn_id: turn_id.clone(),
                },
            ],
        )
        .await;
        drop(events_tx);
        task.await.unwrap();

        assert_eq!(*transport.messages.lock().await, ["final answer"]);
    }

    async fn send_events<const N: usize>(
        events: &tokio::sync::mpsc::Sender<std::sync::Arc<dwo_agent_service::SessionEvent>>,
        session_id: &SessionId,
        payloads: [SessionEventPayload; N],
    ) {
        for (seq, payload) in payloads.into_iter().enumerate() {
            events
                .send(
                    dwo_agent_service::SessionEvent {
                        seq: seq as u64 + 1,
                        session_id: session_id.clone(),
                        payload,
                    }
                    .into(),
                )
                .await
                .unwrap();
        }
    }
}
