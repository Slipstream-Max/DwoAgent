use dwo_tools::QuestionnaireQuestion;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::{
    Arc,
    atomic::{AtomicU64, Ordering},
};
use tokio::sync::{broadcast, mpsc, watch};

use dwo_context::ContentBlock;

use crate::{EndpointId, MessageContent, MessageId, SessionId, SessionRecord, TurnId};

/// Why a user message exists without a human typing it into this session.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UserMessageSource {
    /// The answer to a pending questionnaire.
    Questionnaire,
    /// Text relayed by another session; the sender and direction live in the
    /// event's `relay` field.
    Session,
}

/// The sending session behind a relayed user message.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionRelay {
    pub session_id: SessionId,
    /// Session title at the time of the relay. Clients show it in the tag
    /// instead of the opaque id; absent means fall back to the id.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default)]
    pub kind: SessionRelayKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub status: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub about_session_id: Option<SessionId>,
    /// LLM settings of the session that received the relay, captured when the
    /// message was delivered. Clients show it under the message row.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning: Option<String>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SessionRelayKind {
    /// Another session submitted this text as a prompt here.
    #[default]
    Prompt,
    /// Explicit contact reply (also used by legacy auto-final history).
    Result,
    /// System-generated communication status; `session_id` is the subject, not speaker.
    SystemStatus,
}

impl SessionRelay {
    /// Prefix the model sees in front of a relayed message.
    ///
    /// The durable event keeps the bare content so clients can render a tag
    /// with the session title instead of repeating it in the bubble.
    pub fn model_content(&self, content: &MessageContent) -> MessageContent {
        let prefix = if self.kind == SessionRelayKind::SystemStatus {
            format!(
                "System status about session {} (no reply required):\n",
                self.session_id
            )
        } else {
            format!("{}：\n", self.session_id)
        };
        match content.as_text() {
            Some(text) => MessageContent::text(format!("{prefix}{text}")),
            None => {
                let mut blocks = vec![ContentBlock::text(prefix)];
                blocks.extend(content.as_blocks().iter().cloned());
                MessageContent::blocks(blocks)
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RuntimePhase {
    Idle,
    Running,
    Compacting,
    WaitingPermission,
    Cancelling,
    Closing,
}

/// Compact summary of a pending permission request, attached to session lists and notices.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PendingApprovalSummary {
    pub id: String,
    pub tool_call_id: String,
    pub tool_name: String,
    pub title: String,
}

/// Current execution state without a record, context, transcript, or tool snapshot.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionRuntimeSummary {
    pub phase: RuntimePhase,
    pub active_turn_id: Option<TurnId>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_approval: Option<PendingApprovalSummary>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionTurnSummary {
    pub turn_id: TurnId,
    pub started_at_ms: u64,
    pub user_preview: Option<String>,
    pub answer_preview: Option<String>,
    #[serde(default)]
    pub terminal_status: Option<TerminalTurnStatus>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ActiveToolCall {
    pub tool_call_id: String,
    pub tool_name: String,
    pub raw_input: serde_json::Value,
    #[serde(default)]
    pub status: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PendingPermission {
    pub request_id: String,
    pub tool_call_id: String,
    pub tool_name: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionUsageSnapshot {
    pub used: u64,
    pub size: u64,
    #[serde(
        default,
        rename = "compactSoftTokens",
        alias = "compact_soft_tokens",
        skip_serializing_if = "Option::is_none"
    )]
    pub compact_soft_tokens: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_request: Option<dwo_context::LastRequestUsage>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FileChange {
    pub path: PathBuf,
    pub kind: String,
    #[serde(default, rename = "movedTo", alias = "moved_to")]
    pub moved_to: Option<PathBuf>,
    #[serde(
        default,
        rename = "addedLines",
        alias = "added_lines",
        skip_serializing_if = "Option::is_none"
    )]
    pub added_lines: Option<u32>,
    #[serde(
        default,
        rename = "removedLines",
        alias = "removed_lines",
        skip_serializing_if = "Option::is_none"
    )]
    pub removed_lines: Option<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CompactionTrigger {
    Manual,
    Automatic,
    Recovery,
    /// Started ahead of the hard trigger while the turn kept streaming.
    Background,
}

impl CompactionTrigger {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Manual => "manual",
            Self::Automatic => "automatic",
            Self::Recovery => "recovery",
            Self::Background => "background",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NotificationLevel {
    Info,
    Success,
    Warning,
    Error,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveStepSnapshot {
    pub turn_id: TurnId,
    pub step_id: u64,
    pub revision: u64,
    pub message_id: MessageId,
    pub thought_message_id: MessageId,
    pub reasoning: String,
    pub response: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionEvent {
    pub seq: u64,
    pub session_id: SessionId,
    pub payload: SessionEventPayload,
}

/// One session event forwarded to daemon-wide observers (desktop
/// notifications, channel cross-session push).
///
/// Only events that can wake a human are forwarded: turn end, permission
/// requests, and questionnaires. Assistant deltas stay on the per-session hub.
#[derive(Debug, Clone)]
pub struct SessionEventNotice {
    pub session_id: SessionId,
    pub payload: SessionEventPayload,
}

mod base64_bytes {
    use base64::{Engine as _, engine::general_purpose::STANDARD};
    use serde::{Deserializer, Serializer, de};

    pub fn serialize<S: Serializer>(bytes: &[u8], serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&STANDARD.encode(bytes))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Vec<u8>, D::Error> {
        struct BytesOrBase64;
        impl<'de> de::Visitor<'de> for BytesOrBase64 {
            type Value = Vec<u8>;
            fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("a base64 string or byte sequence")
            }
            fn visit_str<E: de::Error>(self, v: &str) -> Result<Self::Value, E> {
                STANDARD.decode(v).map_err(de::Error::custom)
            }
            fn visit_seq<A: de::SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
                let mut out = Vec::new();
                while let Some(byte) = seq.next_element::<u8>()? {
                    out.push(byte);
                }
                Ok(out)
            }
        }
        deserializer.deserialize_any(BytesOrBase64)
    }
}

fn is_false(value: &bool) -> bool {
    !*value
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ClientTranscriptEvent {
    pub recorded_at_ms: u64,
    #[serde(default, skip_serializing_if = "is_false")]
    pub spine_truncated: bool,
    pub payload: SessionEventPayload,
}

/// One durable compaction version. `through_seq` is the last transcript event
/// covered by `summary`; `applied_at_seq` is the transcript watermark when the
/// compaction took effect. Keeping both lets a fork at any event choose the
/// newest summary that was already valid at that point.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionCompaction {
    pub id: String,
    pub covered_from_seq: u64,
    pub through_seq: u64,
    pub applied_at_seq: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    pub created_at_ms: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub trigger: Option<String>,
}

impl ClientTranscriptEvent {
    pub(crate) fn is_history(&self) -> bool {
        !matches!(
            self.payload,
            SessionEventPayload::AssistantDelta { .. }
                | SessionEventPayload::AssistantReasoningDelta { .. }
                | SessionEventPayload::TerminalOutput { .. }
                | SessionEventPayload::UsageChanged { .. }
                | SessionEventPayload::ConfigChanged { .. }
                | SessionEventPayload::TitleChanged { .. }
                | SessionEventPayload::WorkspaceChanged { .. }
                | SessionEventPayload::Closing
        )
    }

    pub fn new(payload: SessionEventPayload) -> Self {
        let recorded_at_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis()
            .try_into()
            .unwrap_or(u64::MAX);
        Self {
            recorded_at_ms,
            spine_truncated: false,
            payload,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum SessionEventPayload {
    UserPromptSubmitted {
        message_id: MessageId,
        turn_id: TurnId,
        origin: EndpointId,
        content: MessageContent,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        source: Option<UserMessageSource>,
        /// Sender and direction for `source: "session"`. Kept beside the
        /// source tag so older clients still see a plain string and can ignore
        /// the relay.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        relay: Option<SessionRelay>,
        /// Step this prompt steers into: it renders immediately before that
        /// step's first block. A prompt arriving while a step already produced
        /// output steers into the following step, so the number is bumped once.
        /// Absent on transcripts recorded before step tracking existed; replay
        /// derives it from event order.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        before_step: Option<u64>,
    },
    TurnStarted {
        turn_id: TurnId,
    },
    AssistantDelta {
        message_id: MessageId,
        turn_id: TurnId,
        step_id: u64,
        revision: u64,
        delta: String,
    },
    AssistantReasoningDelta {
        message_id: MessageId,
        turn_id: TurnId,
        step_id: u64,
        revision: u64,
        delta: String,
    },
    AssistantCompleted {
        message_id: MessageId,
        thought_message_id: MessageId,
        turn_id: TurnId,
        content: String,
        reasoning: Option<String>,
        tool_calls: Vec<ActiveToolCall>,
        /// Model call this answer belongs to inside the turn (0, 1, 2, ...).
        /// Reasoning, answer and tool calls of one step share this number.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        step_id: Option<u64>,
    },
    AssistantInterrupted {
        message_id: MessageId,
        thought_message_id: MessageId,
        turn_id: TurnId,
        content: String,
        reasoning: String,
        error_kind: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        step_id: Option<u64>,
    },
    QuestionnaireRequested {
        questionnaire_id: String,
        turn_id: TurnId,
        questions: Vec<QuestionnaireQuestion>,
    },
    QuestionnaireResolved {
        questionnaire_id: String,
    },
    Notification {
        message_id: MessageId,
        turn_id: Option<TurnId>,
        origin: Option<EndpointId>,
        category: String,
        level: NotificationLevel,
        text: String,
        #[serde(default)]
        data: serde_json::Value,
    },
    ToolStarted {
        turn_id: TurnId,
        call: ActiveToolCall,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        step_id: Option<u64>,
    },
    ToolUpdated {
        turn_id: TurnId,
        call: ActiveToolCall,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        step_id: Option<u64>,
    },
    ToolCompleted {
        turn_id: TurnId,
        result: dwo_tools::ToolResult,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        step_id: Option<u64>,
    },
    TerminalOpened {
        turn_id: TurnId,
        tool_call_id: String,
        terminal_id: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        summary: Option<String>,
        command: String,
        cwd: PathBuf,
    },
    TerminalOutput {
        turn_id: TurnId,
        terminal_id: String,
        #[serde(with = "base64_bytes")]
        data: Vec<u8>,
    },
    TerminalExited {
        turn_id: TurnId,
        terminal_id: String,
        exit_code: Option<i32>,
        status: String,
        #[serde(default, with = "base64_bytes")]
        output: Vec<u8>,
        #[serde(default)]
        dropped_bytes: u64,
    },
    FileRead {
        turn_id: TurnId,
        tool_call_id: String,
        path: PathBuf,
    },
    FileChanged {
        turn_id: TurnId,
        tool_call_id: String,
        changes: Vec<FileChange>,
        patch: String,
    },
    PermissionRequested {
        turn_id: TurnId,
        permission: PendingPermission,
    },
    PermissionResolved {
        turn_id: TurnId,
        request_id: String,
        responder: EndpointId,
        allowed: bool,
        reason: Option<String>,
    },
    PlanUpdated {
        turn_id: TurnId,
        plan: crate::ExecutionPlan,
        cleared: bool,
    },
    TurnCompleted {
        turn_id: TurnId,
    },
    TurnCancelled {
        turn_id: TurnId,
    },
    TurnFailed {
        turn_id: TurnId,
        error: String,
        #[serde(
            default,
            rename = "errorCode",
            alias = "error_code",
            skip_serializing_if = "Option::is_none"
        )]
        error_code: Option<String>,
    },
    ConfigChanged {
        config: crate::SessionConfig,
    },
    UsageChanged {
        used: u64,
        size: u64,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        last_request: Option<dwo_context::LastRequestUsage>,
    },
    TitleChanged {
        title: String,
        updated_at_ms: u64,
    },
    WorkspaceChanged {
        old_cwd: PathBuf,
        cwd: PathBuf,
    },
    #[serde(alias = "session_activity")]
    Closing,
}

/// Runtime-only terminal state at the enclosing snapshot's sequence watermark.
/// Output is a retained byte suffix, never decoded or consumed by model polling.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TerminalView {
    pub terminal_id: String,
    pub tool_call_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    pub command: String,
    pub cwd: PathBuf,
    /// Base64-encoded retained raw bytes; compact enough for snapshot transport.
    pub output: String,
    pub dropped_bytes: u64,
    pub status: String,
    pub exit_code: Option<i32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionSnapshot {
    pub record: SessionRecord,
    pub transcript: Vec<ClientTranscriptEvent>,
    pub usage: SessionUsageSnapshot,
    pub phase: RuntimePhase,
    pub active_turn_id: Option<TurnId>,
    pub active_step: Option<ActiveStepSnapshot>,
    pub pending_permission: Option<PendingPermission>,
    /// Empty after actor reload; not persisted to disk.
    pub terminal_views: Vec<TerminalView>,
    /// Terminals the running daemon can still reach. A restart starts empty, so
    /// replay never presents a terminal lost with a previous process as running.
    #[serde(default)]
    pub live_terminal_ids: Vec<String>,
    pub seq: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionStatusSnapshot {
    pub record: crate::SessionHeader,
    pub usage: SessionUsageSnapshot,
    pub phase: RuntimePhase,
    pub active_turn_id: Option<TurnId>,
    pub last_answer: Option<String>,
    pub last_turn_status: Option<TerminalTurnStatus>,
    pub last_turn_finished_at_ms: Option<u64>,
}

pub const DEFAULT_SPINE_PAGE_TURNS: usize = 100;
pub const SPINE_PROSE_MAX_CHARS: usize = 16 * 1024;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionSpinePage {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub spine: Vec<ClientTranscriptEvent>,
    #[serde(default)]
    pub has_more: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionView {
    pub record: crate::SessionHeader,
    pub turns: Vec<SessionTurnSummary>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub spine: Vec<ClientTranscriptEvent>,
    #[serde(default, skip_serializing_if = "is_false")]
    pub has_more_spine: bool,
    #[serde(default, skip_serializing_if = "is_false")]
    pub spine_reset: bool,
    pub transcript: Vec<ClientTranscriptEvent>,
    pub usage: SessionUsageSnapshot,
    pub phase: RuntimePhase,
    pub active_turn_id: Option<TurnId>,
    pub loaded: bool,
    pub active_step: Option<ActiveStepSnapshot>,
    pub pending_permission: Option<PendingPermission>,
    #[serde(default)]
    pub terminal_views: Vec<TerminalView>,
    #[serde(default)]
    pub live_terminal_ids: Vec<String>,
    pub seq: u64,
}

pub struct SessionWatch {
    pub view: SessionView,
    pub events: mpsc::Receiver<Arc<SessionEvent>>,
}

pub struct SessionNotification {
    pub origin: Option<EndpointId>,
    pub category: String,
    pub level: NotificationLevel,
    pub text: String,
    pub data: serde_json::Value,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TerminalTurnStatus {
    Completed,
    Failed,
    Cancelled,
}

/// The hub owns no transcript history. Durable watermarks wake readers; a bounded
/// weak cache shares deliveries without keeping history alive after consumers.
pub(crate) struct SessionEventHub {
    pub(crate) progress: crate::progress::ProgressChannel,
    events: broadcast::Sender<HubEvent>,
    plan: watch::Sender<LivePlan>,
    notices: Option<broadcast::Sender<SessionEventNotice>>,
    seq: AtomicU64,
    rewind_seq: AtomicU64,
    rewind_generation: AtomicU64,
    changes: broadcast::Sender<SessionId>,
    repository: Arc<crate::SqliteSessionRepository>,
    cache: tokio::sync::Mutex<std::collections::VecDeque<(u64, std::sync::Weak<SessionEvent>)>>,
}

// A plan is current state. Keep only the latest update for slow subscribers,
// even when subsequent tool results have advanced the transcript cursor.
type LivePlan = Option<(u64, Arc<SessionEventPayload>)>;

pub(crate) struct HubSubscription {
    events: broadcast::Receiver<HubEvent>,
    plan: watch::Receiver<LivePlan>,
}

#[derive(Clone)]
enum HubEvent {
    Durable,
    Live(Arc<SessionEvent>, u64),
}

impl SessionEventHub {
    pub(crate) fn new(
        changes: broadcast::Sender<SessionId>,
        notices: Option<broadcast::Sender<SessionEventNotice>>,
        repository: Arc<crate::SqliteSessionRepository>,
        seq: u64,
    ) -> Self {
        Self {
            progress: crate::progress::ProgressChannel::default(),
            events: broadcast::channel(128).0,
            plan: watch::channel(None).0,
            notices,
            seq: AtomicU64::new(seq),
            rewind_seq: AtomicU64::new(seq),
            rewind_generation: AtomicU64::new(0),
            changes,
            repository,
            cache: tokio::sync::Mutex::new(std::collections::VecDeque::new()),
        }
    }
    pub(crate) fn sequence(&self) -> u64 {
        self.seq.load(Ordering::Acquire)
    }
    pub(crate) fn subscribe(&self) -> HubSubscription {
        HubSubscription {
            events: self.events.subscribe(),
            plan: self.plan.subscribe(),
        }
    }
    pub(crate) fn notify_changed(&self, session_id: &SessionId) {
        let _ = self.changes.send(session_id.clone());
    }
    pub(crate) fn committed(&self, session_id: &SessionId, seq: u64, changed: bool) {
        self.seq.fetch_max(seq, Ordering::AcqRel);
        if changed {
            self.notify_changed(session_id);
        }
        let _ = self.events.send(HubEvent::Durable);
    }
    pub(crate) async fn rewound(&self, seq: u64) {
        self.progress.reset();
        self.plan.send_replace(None);
        self.cache.lock().await.clear();
        self.seq.store(seq, Ordering::Release);
        self.rewind_seq.store(seq, Ordering::Release);
        self.rewind_generation.fetch_add(1, Ordering::AcqRel);
        let _ = self.events.send(HubEvent::Durable);
    }
    pub(crate) fn publish_live(&self, session_id: SessionId, payload: SessionEventPayload) {
        self.progress.observe(&payload);
        self.forward_notice(&session_id, &payload);
        let generation = self.rewind_generation.load(Ordering::Acquire);
        if matches!(payload, SessionEventPayload::PlanUpdated { .. }) {
            let _ = self.plan.send(Some((generation, Arc::new(payload))));
            return;
        }
        let _ = self.events.send(HubEvent::Live(
            Arc::new(SessionEvent {
                seq: self.sequence(),
                session_id,
                payload,
            }),
            generation,
        ));
    }
    pub(crate) async fn append(
        &self,
        session_id: &SessionId,
        events: &[ClientTranscriptEvent],
    ) -> anyhow::Result<()> {
        let seq = self.repository.append_events(session_id, events).await?;
        for event in events {
            self.progress.observe(&event.payload);
            self.forward_notice(session_id, &event.payload);
        }
        self.committed(
            session_id,
            seq,
            events.iter().any(|event| event.payload.changes_header()),
        );
        Ok(())
    }

    /// Fan out human-facing events and successful page writes. Token streams
    /// and the source returned by Genui reads stay local to the session.
    fn forward_notice(&self, session_id: &SessionId, payload: &SessionEventPayload) {
        let Some(notices) = &self.notices else {
            return;
        };
        if !matches!(
            payload,
            SessionEventPayload::TurnCompleted { .. }
                | SessionEventPayload::TurnFailed { .. }
                | SessionEventPayload::PermissionRequested { .. }
                | SessionEventPayload::QuestionnaireRequested { .. }
        ) && !matches!(payload, SessionEventPayload::ToolCompleted { result,.. }
            if result.tool_name=="genui_page" && result.output["changed"]==true)
        {
            return;
        }
        let _ = notices.send(SessionEventNotice {
            session_id: session_id.clone(),
            payload: payload.clone(),
        });
    }

    /// Forward a notice for an event that was committed without going through
    /// [`Self::append`] (turn end commits the header and events together).
    pub(crate) fn announce(&self, session_id: &SessionId, payload: &SessionEventPayload) {
        self.forward_notice(session_id, payload);
    }
    async fn read(&self, session_id: &SessionId, seq: u64) -> anyhow::Result<Arc<SessionEvent>> {
        let mut cache = self.cache.lock().await;
        if let Some(event) = cache
            .iter()
            .find_map(|(id, event)| (*id == seq).then(|| event.upgrade()).flatten())
        {
            return Ok(event);
        }
        let event = Arc::new(
            self.repository
                .read_event(session_id, seq)
                .await?
                .ok_or_else(|| anyhow::anyhow!("committed event {seq} is missing"))?,
        );
        cache.retain(|(_, event)| event.strong_count() > 0);
        if cache.len() == 32 {
            cache.pop_front();
        }
        cache.push_back((event.seq, Arc::downgrade(&event)));
        Ok(event)
    }
}

impl SessionEventPayload {
    pub fn is_durable(&self) -> bool {
        !matches!(
            self,
            Self::AssistantDelta { .. }
                | Self::AssistantReasoningDelta { .. }
                | Self::Notification { .. }
                | Self::ToolStarted { .. }
                | Self::ToolUpdated { .. }
                | Self::TerminalOutput { .. }
                | Self::PermissionResolved { .. }
                | Self::PlanUpdated { .. }
                | Self::UsageChanged { .. }
                | Self::ConfigChanged { .. }
                | Self::TitleChanged { .. }
                | Self::WorkspaceChanged { .. }
                | Self::Closing
        )
    }

    pub(crate) fn changes_header(&self) -> bool {
        matches!(
            self,
            Self::UserPromptSubmitted { .. }
                | Self::TurnStarted { .. }
                | Self::AssistantCompleted { .. }
                | Self::AssistantInterrupted { .. }
                | Self::QuestionnaireRequested { .. }
                | Self::QuestionnaireResolved { .. }
                | Self::TurnCompleted { .. }
                | Self::TurnCancelled { .. }
                | Self::TurnFailed { .. }
                | Self::TitleChanged { .. }
                | Self::ConfigChanged { .. }
                | Self::WorkspaceChanged { .. }
                | Self::Closing
        )
    }
}

pub(crate) fn watch_events(
    view: SessionView,
    mut source: HubSubscription,
    session_id: SessionId,
    hub: Arc<SessionEventHub>,
) -> SessionWatch {
    let mut cursor = view.seq;
    let mut generation = hub.rewind_generation.load(Ordering::Acquire);
    // Reserve the delivery slot before loading a body. Each subscriber retains
    // at most one queued event; slow consumers replay from the repository.
    let (events, receiver) = mpsc::channel(1);
    tokio::spawn(async move {
        let mut failed_at = None;
        'watch: loop {
            let current_generation = hub.rewind_generation.load(Ordering::Acquire);
            if generation != current_generation {
                cursor = hub.rewind_seq.load(Ordering::Acquire);
                generation = current_generation;
            }
            let watermark = hub.sequence();
            while cursor < watermark {
                let slot = match events.reserve().await {
                    Ok(slot) => slot,
                    Err(_) => return,
                };
                match hub.read(&session_id, cursor + 1).await {
                    Ok(event) if event.seq <= watermark => {
                        if hub.rewind_generation.load(Ordering::Acquire) != generation {
                            continue 'watch;
                        }
                        failed_at = None;
                        cursor = event.seq;
                        slot.send(event);
                    }
                    Ok(_) => break,
                    Err(error) => {
                        if failed_at != Some(cursor + 1) {
                            tracing::warn!(event="session.replay_retry", %session_id, %error);
                            failed_at = Some(cursor + 1);
                        }
                        tokio::select! {
                            _ = events.closed() => return,
                            _ = tokio::time::sleep(std::time::Duration::from_millis(250)) => {},
                        }
                        continue 'watch;
                    }
                }
            }
            tokio::select! {
                _ = events.closed() => return,
                changed = source.plan.changed() => {
                    if changed.is_err() {
                        return;
                    }
                    let latest = source.plan.borrow_and_update().clone();
                    if let Some((plan_generation, payload)) = latest
                        && plan_generation == hub.rewind_generation.load(Ordering::Acquire)
                        && plan_generation == generation
                    {
                        let event = SessionEvent {
                            seq: cursor,
                            session_id: session_id.clone(),
                            payload: (*payload).clone(),
                        };
                        if events.send(Arc::new(event)).await.is_err() {
                            return;
                        }
                    }
                }
                notice = source.events.recv() => match notice {
                    Ok(HubEvent::Durable) => {},
                    Ok(HubEvent::Live(event, event_generation)) => {
                        if event_generation != generation
                            || hub.rewind_generation.load(Ordering::Acquire) != generation
                        {
                            continue;
                        }
                        if event.seq < cursor || event.seq < hub.sequence() {
                            continue;
                        }
                        if events.send(event).await.is_err() {
                            return;
                        }
                    }
                    Err(broadcast::error::RecvError::Lagged(skipped)) => {
                        tracing::warn!(event="session.live_events_lagged", %session_id, skipped,
                            "session event updates were dropped for a slow subscriber");
                    }
                    Err(broadcast::error::RecvError::Closed) => return,
                }
            }
        }
    });
    SessionWatch {
        view,
        events: receiver,
    }
}

pub fn classify_turn_error(error: &str) -> &'static str {
    let lower = error.to_ascii_lowercase();
    if lower.contains("context length")
        || lower.contains("context_length")
        || lower.contains("maximum context")
        || lower.contains("too many tokens")
        || lower.contains("token limit")
        || lower.contains("prompt is too long")
    {
        "context_limit"
    } else if lower.contains("rate limit")
        || lower.contains("rate_limit")
        || lower.contains("too many requests")
        || lower.contains("429")
    {
        "rate_limit"
    } else if lower.contains("401")
        || lower.contains("403")
        || lower.contains("unauthorized")
        || lower.contains("invalid api key")
        || lower.contains("authentication")
        || lower.contains("api key")
        || lower.contains("forbidden")
    {
        "auth_failed"
    } else if lower.contains("model not found")
        || lower.contains("unknown model")
        || lower.contains("does not exist")
        || lower.contains("404")
    {
        "model_not_found"
    } else if lower.contains("timed out")
        || lower.contains("timeout")
        || lower.contains("connection refused")
        || lower.contains("connection reset")
        || lower.contains("dns")
        || lower.contains("network")
        || lower.contains("502")
        || lower.contains("503")
        || lower.contains("504")
    {
        "network"
    } else if lower.contains("cancel") {
        "cancelled"
    } else {
        "unknown"
    }
}

pub(crate) fn project_tool_call(
    active: &mut Vec<(u64, ActiveToolCall)>,
    turn_id: &TurnId,
    step_id: u64,
    mut call: ActiveToolCall,
) -> Option<SessionEventPayload> {
    match active
        .iter_mut()
        .find(|(_, current)| current.tool_call_id == call.tool_call_id)
    {
        Some((step, current)) => {
            if terminal_tool_status(&current.status) && !terminal_tool_status(&call.status) {
                call.status.clone_from(&current.status);
            }
            if *current == call && *step == step_id {
                return None;
            }
            *step = step_id;
            current.clone_from(&call);
            Some(SessionEventPayload::ToolUpdated {
                turn_id: turn_id.clone(),
                call,
                step_id: Some(step_id),
            })
        }
        None => {
            active.push((step_id, call.clone()));
            Some(SessionEventPayload::ToolStarted {
                turn_id: turn_id.clone(),
                call,
                step_id: Some(step_id),
            })
        }
    }
}

fn terminal_tool_status(status: &str) -> bool {
    matches!(status, "completed" | "failed" | "cancelled" | "canceled")
}

impl SessionEventPayload {
    pub(crate) fn turn_id(&self) -> Option<&TurnId> {
        match self {
            Self::UserPromptSubmitted { turn_id, .. }
            | Self::TurnStarted { turn_id }
            | Self::AssistantDelta { turn_id, .. }
            | Self::AssistantReasoningDelta { turn_id, .. }
            | Self::AssistantCompleted { turn_id, .. }
            | Self::AssistantInterrupted { turn_id, .. }
            | Self::QuestionnaireRequested { turn_id, .. }
            | Self::ToolStarted { turn_id, .. }
            | Self::ToolUpdated { turn_id, .. }
            | Self::ToolCompleted { turn_id, .. }
            | Self::TerminalOpened { turn_id, .. }
            | Self::TerminalOutput { turn_id, .. }
            | Self::TerminalExited { turn_id, .. }
            | Self::FileRead { turn_id, .. }
            | Self::FileChanged { turn_id, .. }
            | Self::PermissionRequested { turn_id, .. }
            | Self::PermissionResolved { turn_id, .. }
            | Self::PlanUpdated { turn_id, .. }
            | Self::TurnCompleted { turn_id }
            | Self::TurnCancelled { turn_id }
            | Self::TurnFailed { turn_id, .. } => Some(turn_id),
            Self::Notification { turn_id, .. } => turn_id.as_ref(),
            Self::QuestionnaireResolved { .. }
            | Self::ConfigChanged { .. }
            | Self::UsageChanged { .. }
            | Self::TitleChanged { .. }
            | Self::WorkspaceChanged { .. }
            | Self::Closing => None,
        }
    }
}

const SPINE_INLINE_MEDIA_MAX_BYTES: usize = 8 * 1024;
const SPINE_STRING_FIELD_MAX_CHARS: usize = 512;

/// Slims a durable transcript event down to its conversation-spine form so the
/// client can render all turns immediately without loading megabytes of
/// terminal output, unified diffs, or raw reasoning text.
pub(crate) fn slim_event_for_spine(event: &ClientTranscriptEvent) -> Option<ClientTranscriptEvent> {
    if !event.is_history() || event.payload.turn_id().is_none() {
        return None;
    }
    let mut spine_truncated = event.spine_truncated;
    let payload = match &event.payload {
        SessionEventPayload::UserPromptSubmitted {
            message_id,
            turn_id,
            origin,
            content,
            source,
            relay,
            before_step,
        } => {
            let (slim_content, truncated) = slim_message_content_for_spine(content);
            spine_truncated |= truncated;
            SessionEventPayload::UserPromptSubmitted {
                message_id: message_id.clone(),
                turn_id: turn_id.clone(),
                origin: origin.clone(),
                content: slim_content,
                source: *source,
                relay: relay.clone(),
                before_step: *before_step,
            }
        }
        SessionEventPayload::AssistantCompleted {
            message_id,
            thought_message_id,
            turn_id,
            content,
            reasoning,
            tool_calls,
            step_id,
        } => {
            let (slim_content, truncated) = truncate_chars_flagged(content, SPINE_PROSE_MAX_CHARS);
            spine_truncated |= truncated;
            SessionEventPayload::AssistantCompleted {
                message_id: message_id.clone(),
                thought_message_id: thought_message_id.clone(),
                turn_id: turn_id.clone(),
                content: slim_content,
                reasoning: reasoning
                    .as_ref()
                    .filter(|text| !text.is_empty())
                    .map(|_| "…".to_string()),
                tool_calls: tool_calls.iter().map(slim_tool_call_for_spine).collect(),
                step_id: *step_id,
            }
        }
        SessionEventPayload::AssistantInterrupted {
            message_id,
            thought_message_id,
            turn_id,
            content,
            reasoning,
            error_kind,
            step_id,
        } => {
            let (slim_content, truncated) = truncate_chars_flagged(content, SPINE_PROSE_MAX_CHARS);
            spine_truncated |= truncated;
            SessionEventPayload::AssistantInterrupted {
                message_id: message_id.clone(),
                thought_message_id: thought_message_id.clone(),
                turn_id: turn_id.clone(),
                content: slim_content,
                reasoning: if reasoning.is_empty() {
                    String::new()
                } else {
                    "…".to_string()
                },
                error_kind: error_kind.clone(),
                step_id: *step_id,
            }
        }
        SessionEventPayload::ToolStarted {
            turn_id,
            call,
            step_id,
        } => SessionEventPayload::ToolStarted {
            turn_id: turn_id.clone(),
            call: slim_tool_call_for_spine(call),
            step_id: *step_id,
        },
        SessionEventPayload::ToolUpdated {
            turn_id,
            call,
            step_id,
        } => SessionEventPayload::ToolUpdated {
            turn_id: turn_id.clone(),
            call: slim_tool_call_for_spine(call),
            step_id: *step_id,
        },
        SessionEventPayload::ToolCompleted {
            turn_id,
            result,
            step_id,
        } => SessionEventPayload::ToolCompleted {
            turn_id: turn_id.clone(),
            result: dwo_tools::ToolResult {
                tool_call_id: result.tool_call_id.clone(),
                tool_name: result.tool_name.clone(),
                output: slim_tool_output_for_spine(&result.output),
                model: String::new(),
                model_context: Vec::new(),
            },
            step_id: *step_id,
        },
        SessionEventPayload::TerminalOpened {
            turn_id,
            tool_call_id,
            terminal_id,
            summary,
            command,
            cwd,
        } => SessionEventPayload::TerminalOpened {
            turn_id: turn_id.clone(),
            tool_call_id: tool_call_id.clone(),
            terminal_id: terminal_id.clone(),
            summary: summary.clone(),
            command: truncate_chars(command, SPINE_STRING_FIELD_MAX_CHARS),
            cwd: cwd.clone(),
        },
        SessionEventPayload::TerminalExited {
            turn_id,
            terminal_id,
            exit_code,
            status,
            dropped_bytes,
            ..
        } => SessionEventPayload::TerminalExited {
            turn_id: turn_id.clone(),
            terminal_id: terminal_id.clone(),
            exit_code: *exit_code,
            status: status.clone(),
            output: Vec::new(),
            dropped_bytes: *dropped_bytes,
        },
        SessionEventPayload::FileChanged {
            turn_id,
            tool_call_id,
            changes,
            patch,
        } => {
            let single_file = changes.len() <= 1;
            let changes = changes
                .iter()
                .map(|change| {
                    let target = change.moved_to.as_ref().unwrap_or(&change.path);
                    let (added, removed) = if change.added_lines.is_some()
                        || change.removed_lines.is_some()
                        || patch.is_empty()
                    {
                        (change.added_lines, change.removed_lines)
                    } else {
                        let (a, r) = dwo_tools::count_patch_lines(patch, target, single_file);
                        (Some(a), Some(r))
                    };
                    FileChange {
                        path: change.path.clone(),
                        kind: change.kind.clone(),
                        moved_to: change.moved_to.clone(),
                        added_lines: added,
                        removed_lines: removed,
                    }
                })
                .collect();
            SessionEventPayload::FileChanged {
                turn_id: turn_id.clone(),
                tool_call_id: tool_call_id.clone(),
                changes,
                patch: String::new(),
            }
        }
        SessionEventPayload::Notification {
            message_id,
            turn_id,
            origin,
            category,
            level,
            text,
            data,
        } => SessionEventPayload::Notification {
            message_id: message_id.clone(),
            turn_id: turn_id.clone(),
            origin: origin.clone(),
            category: category.clone(),
            level: *level,
            text: truncate_chars(text, SPINE_STRING_FIELD_MAX_CHARS),
            data: slim_notification_data_for_spine(data),
        },
        other => other.clone(),
    };
    Some(ClientTranscriptEvent {
        recorded_at_ms: event.recorded_at_ms,
        spine_truncated,
        payload,
    })
}

fn truncate_chars_flagged(value: &str, max_chars: usize) -> (String, bool) {
    match value.char_indices().nth(max_chars) {
        Some((byte_index, _)) => (format!("{}…", &value[..byte_index]), true),
        None => (value.to_string(), false),
    }
}

fn truncate_chars(value: &str, max_chars: usize) -> String {
    truncate_chars_flagged(value, max_chars).0
}

fn slim_message_content_for_spine(content: &MessageContent) -> (MessageContent, bool) {
    let blocks = content.as_blocks();
    let needs_slimming = blocks.iter().any(|block| match block {
        ContentBlock::Text { text, .. } => text.len() > SPINE_PROSE_MAX_CHARS,
        ContentBlock::Image { data, .. } | ContentBlock::Audio { data, .. } => {
            data.len() > SPINE_INLINE_MEDIA_MAX_BYTES
        }
        ContentBlock::Resource { resource, .. } => match resource {
            dwo_context::EmbeddedResourceContents::Text { text, .. } => {
                text.len() > SPINE_INLINE_MEDIA_MAX_BYTES
            }
            dwo_context::EmbeddedResourceContents::Blob { blob, .. } => {
                blob.len() > SPINE_INLINE_MEDIA_MAX_BYTES
            }
        },
        ContentBlock::ResourceLink { .. } => false,
    });
    if !needs_slimming {
        return (content.clone(), false);
    }
    let mut prose_truncated = false;
    let slimmed = MessageContent::blocks(
        blocks
            .iter()
            .map(|block| match block {
                ContentBlock::Text {
                    text,
                    annotations,
                    meta,
                } => {
                    let (slim_text, truncated) =
                        truncate_chars_flagged(text, SPINE_PROSE_MAX_CHARS);
                    if !truncated {
                        return block.clone();
                    }
                    prose_truncated = true;
                    ContentBlock::Text {
                        text: std::sync::Arc::new(slim_text),
                        annotations: annotations.clone(),
                        meta: meta.clone(),
                    }
                }
                ContentBlock::Image {
                    mime_type,
                    data,
                    uri,
                    annotations,
                    meta,
                } if data.len() > SPINE_INLINE_MEDIA_MAX_BYTES => ContentBlock::Image {
                    mime_type: mime_type.clone(),
                    data: String::new(),
                    uri: uri.clone(),
                    annotations: annotations.clone(),
                    meta: meta.clone(),
                },
                ContentBlock::Audio {
                    mime_type,
                    data,
                    annotations,
                    meta,
                } if data.len() > SPINE_INLINE_MEDIA_MAX_BYTES => ContentBlock::Audio {
                    mime_type: mime_type.clone(),
                    data: String::new(),
                    annotations: annotations.clone(),
                    meta: meta.clone(),
                },
                ContentBlock::Resource {
                    resource,
                    annotations,
                    meta,
                } => {
                    let slim_resource = match resource {
                        dwo_context::EmbeddedResourceContents::Text {
                            uri,
                            mime_type,
                            text,
                            meta,
                        } if text.len() > SPINE_INLINE_MEDIA_MAX_BYTES => {
                            dwo_context::EmbeddedResourceContents::Text {
                                uri: uri.clone(),
                                mime_type: mime_type.clone(),
                                text: truncate_chars(text, SPINE_STRING_FIELD_MAX_CHARS),
                                meta: meta.clone(),
                            }
                        }
                        dwo_context::EmbeddedResourceContents::Blob {
                            uri,
                            mime_type,
                            blob,
                            meta,
                        } if blob.len() > SPINE_INLINE_MEDIA_MAX_BYTES => {
                            dwo_context::EmbeddedResourceContents::Blob {
                                uri: uri.clone(),
                                mime_type: mime_type.clone(),
                                blob: String::new(),
                                meta: meta.clone(),
                            }
                        }
                        other => other.clone(),
                    };
                    ContentBlock::Resource {
                        resource: slim_resource,
                        annotations: annotations.clone(),
                        meta: meta.clone(),
                    }
                }
                other => other.clone(),
            })
            .collect(),
    );
    (slimmed, prose_truncated)
}

fn slim_tool_call_for_spine(call: &ActiveToolCall) -> ActiveToolCall {
    ActiveToolCall {
        tool_call_id: call.tool_call_id.clone(),
        tool_name: call.tool_name.clone(),
        raw_input: slim_tool_input_for_spine(&call.raw_input),
        status: call.status.clone(),
    }
}

fn slim_tool_input_for_spine(input: &serde_json::Value) -> serde_json::Value {
    let serde_json::Value::Object(map) = input else {
        return serde_json::Value::Null;
    };
    let mut slim = serde_json::Map::new();
    for (key, value) in map {
        match key.as_str() {
            "patch" | "content" | "new_string" | "old_string" | "edits" | "questions" => continue,
            "entries" => {
                // Keep key presence so `todo` still distinguishes update vs get.
                slim.insert(key.clone(), serde_json::Value::Array(Vec::new()));
            }
            "files" => {
                // Preserve lightweight read_file descriptors for multi-file spine replay.
                if let serde_json::Value::Array(items) = value {
                    let slim_items = items
                        .iter()
                        .take(32)
                        .map(|item| match item {
                            serde_json::Value::String(text) => {
                                serde_json::Value::String(truncate_chars(text, 512))
                            }
                            serde_json::Value::Object(obj) => {
                                let mut slim_obj = serde_json::Map::new();
                                for field in ["path", "cursor", "line_count", "offset"] {
                                    if let Some(v) = obj.get(field) {
                                        slim_obj.insert(
                                            field.to_string(),
                                            slim_json_scalar_or_list(v, 512),
                                        );
                                    }
                                }
                                serde_json::Value::Object(slim_obj)
                            }
                            _ => serde_json::Value::Null,
                        })
                        .collect();
                    slim.insert(key.clone(), serde_json::Value::Array(slim_items));
                }
            }
            "agents" => {
                // Keep both `rest` string ID arrays and `run_subagent` lightweight agent specs.
                if let serde_json::Value::Array(items) = value {
                    let slim_items = items
                        .iter()
                        .take(32)
                        .map(|item| match item {
                            serde_json::Value::String(text) => {
                                serde_json::Value::String(truncate_chars(text, 256))
                            }
                            serde_json::Value::Object(obj) => {
                                let mut slim_obj = serde_json::Map::new();
                                for field in
                                    ["title", "prompt", "readonly", "fork", "model", "reasoning"]
                                {
                                    if let Some(v) = obj.get(field) {
                                        slim_obj.insert(
                                            field.to_string(),
                                            slim_json_scalar_or_list(v, 256),
                                        );
                                    }
                                }
                                serde_json::Value::Object(slim_obj)
                            }
                            _ => serde_json::Value::Null,
                        })
                        .collect();
                    slim.insert(key.clone(), serde_json::Value::Array(slim_items));
                }
            }
            _ => {
                slim.insert(key.clone(), slim_json_scalar_or_list(value, 256));
            }
        }
    }
    serde_json::Value::Object(slim)
}

fn slim_tool_output_for_spine(output: &serde_json::Value) -> serde_json::Value {
    let serde_json::Value::Object(map) = output else {
        return serde_json::Value::Null;
    };
    let mut slim = serde_json::Map::new();
    for (key, value) in map {
        match key.as_str() {
            "output" | "content" | "patch" | "diff" | "stdout" | "stderr" | "body" | "data"
            | "entries" | "items" | "matches" | "results" | "modelContext" => continue,
            "image" => {
                if let serde_json::Value::Object(img) = value {
                    slim.insert(key.clone(), slim_image_meta_for_spine(img));
                }
            }
            "files" => {
                if let serde_json::Value::Array(items) = value {
                    let slim_items = items
                        .iter()
                        .take(32)
                        .map(|item| {
                            let serde_json::Value::Object(obj) = item else {
                                return serde_json::Value::Null;
                            };
                            let mut slim_obj = serde_json::Map::new();
                            for field in ["path", "status", "error"] {
                                if let Some(v) = obj.get(field) {
                                    slim_obj.insert(
                                        field.to_string(),
                                        slim_json_scalar_or_list(v, 512),
                                    );
                                }
                            }
                            if let Some(serde_json::Value::Object(img)) = obj.get("image") {
                                slim_obj
                                    .insert("image".to_string(), slim_image_meta_for_spine(img));
                            }
                            serde_json::Value::Object(slim_obj)
                        })
                        .collect();
                    slim.insert(key.clone(), serde_json::Value::Array(slim_items));
                }
            }
            "agents" => {
                if let serde_json::Value::Array(items) = value {
                    let slim_items = items
                        .iter()
                        .take(32)
                        .map(|item| {
                            let serde_json::Value::Object(obj) = item else {
                                return serde_json::Value::Null;
                            };
                            let mut slim_obj = serde_json::Map::new();
                            for field in ["agent_id", "title", "readonly", "status", "error"] {
                                if let Some(v) = obj.get(field) {
                                    slim_obj.insert(
                                        field.to_string(),
                                        slim_json_scalar_or_list(v, 512),
                                    );
                                }
                            }
                            serde_json::Value::Object(slim_obj)
                        })
                        .collect();
                    slim.insert(key.clone(), serde_json::Value::Array(slim_items));
                }
            }
            "failed" => {
                if let serde_json::Value::Object(failed) = value {
                    let mut slim_failed = serde_json::Map::new();
                    if let Some(op) = failed.get("operation") {
                        slim_failed
                            .insert("operation".to_string(), slim_json_scalar_or_list(op, 512));
                    }
                    slim.insert(key.clone(), serde_json::Value::Object(slim_failed));
                }
            }
            _ => {
                slim.insert(key.clone(), slim_json_scalar_or_list(value, 256));
            }
        }
    }
    serde_json::Value::Object(slim)
}

fn slim_image_meta_for_spine(
    img: &serde_json::Map<String, serde_json::Value>,
) -> serde_json::Value {
    let mut slim_img = serde_json::Map::new();
    for img_key in ["path", "mime_type", "mimeType"] {
        if let Some(v) = img.get(img_key) {
            slim_img.insert(img_key.to_string(), slim_json_scalar_or_list(v, 512));
        }
    }
    serde_json::Value::Object(slim_img)
}

fn slim_notification_data_for_spine(data: &serde_json::Value) -> serde_json::Value {
    let serde_json::Value::Object(map) = data else {
        return data.clone();
    };
    let mut slim = serde_json::Map::new();
    for (key, value) in map {
        if key == "modelContext" {
            continue;
        }
        slim.insert(
            key.clone(),
            slim_json_scalar_or_list(value, SPINE_STRING_FIELD_MAX_CHARS),
        );
    }
    serde_json::Value::Object(slim)
}

fn slim_json_scalar_or_list(value: &serde_json::Value, max_chars: usize) -> serde_json::Value {
    match value {
        serde_json::Value::String(text) => {
            serde_json::Value::String(truncate_chars(text, max_chars))
        }
        serde_json::Value::Array(items) => serde_json::Value::Array(
            items
                .iter()
                .take(32)
                .map(|item| match item {
                    serde_json::Value::String(text) => {
                        serde_json::Value::String(truncate_chars(text, max_chars))
                    }
                    serde_json::Value::Number(_) | serde_json::Value::Bool(_) => item.clone(),
                    _ => serde_json::Value::Null,
                })
                .collect(),
        ),
        serde_json::Value::Bool(_) | serde_json::Value::Number(_) | serde_json::Value::Null => {
            value.clone()
        }
        serde_json::Value::Object(_) => serde_json::Value::Null,
    }
}

#[cfg(test)]
mod notice_tests {
    use super::*;
    use crate::{SessionLlmSettings, SessionRecord, SessionWorkspace, SqliteSessionRepository};

    async fn hub(
        notices: broadcast::Sender<SessionEventNotice>,
    ) -> (tempfile::TempDir, SessionId, SessionEventHub) {
        let dir = tempfile::tempdir().unwrap();
        let cwd = dir.path().to_path_buf();
        let record = SessionRecord::new(
            SessionId::new(),
            "notice test".into(),
            SessionWorkspace::External { pwd: cwd.clone() },
            cwd,
            dwo_tools::SessionMode::FullAccess,
            SessionLlmSettings::default(),
        );
        let id = record.info.id.clone();
        let repository = Arc::new(
            SqliteSessionRepository::new(dir.path().join("sessions"))
                .await
                .unwrap(),
        );
        repository.save(&record).await.unwrap();
        (
            dir,
            id,
            SessionEventHub::new(broadcast::channel(8).0, Some(notices), repository, 0),
        )
    }

    #[tokio::test]
    async fn only_human_facing_events_reach_the_daemon_wide_bus() {
        let (notices, mut received) = broadcast::channel(8);
        let (_dir, id, hub) = hub(notices).await;

        hub.append(
            &id,
            &[ClientTranscriptEvent::new(
                SessionEventPayload::TurnCompleted {
                    turn_id: TurnId::new(),
                },
            )],
        )
        .await
        .unwrap();
        let notice = received.recv().await.unwrap();
        assert_eq!(notice.session_id, id);
        assert!(matches!(
            notice.payload,
            SessionEventPayload::TurnCompleted { .. }
        ));

        hub.append(
            &id,
            &[ClientTranscriptEvent::new(
                SessionEventPayload::AssistantDelta {
                    message_id: MessageId::new(),
                    turn_id: TurnId::new(),
                    step_id: 0,
                    revision: 0,
                    delta: "token".into(),
                },
            )],
        )
        .await
        .unwrap();
        assert!(
            received.try_recv().is_err(),
            "assistant deltas must not wake daemon-wide listeners"
        );
    }

    #[test]
    fn file_change_serializes_moved_to_camel_case_and_accepts_snake_case_alias() {
        let change = FileChange {
            path: PathBuf::from("a.rs"),
            kind: "move".to_string(),
            moved_to: Some(PathBuf::from("b.rs")),
            added_lines: Some(3),
            removed_lines: Some(1),
        };
        let encoded = serde_json::to_value(&change).unwrap();
        assert_eq!(encoded["movedTo"], "b.rs");
        assert!(encoded.get("moved_to").is_none());

        let legacy: FileChange = serde_json::from_value(serde_json::json!({
            "path": "old.rs",
            "kind": "move",
            "moved_to": "new.rs"
        }))
        .unwrap();
        assert_eq!(legacy.moved_to, Some(PathBuf::from("new.rs")));
    }

    #[test]
    fn legacy_session_activity_event_deserializes_as_closing() {
        let event: ClientTranscriptEvent = serde_json::from_str(
            r#"{"recorded_at_ms":42,"payload":{"kind":"session_activity","active":true,"extra":{"nested":1}}}"#,
        )
        .unwrap();
        assert_eq!(event.recorded_at_ms, 42);
        assert!(matches!(event.payload, SessionEventPayload::Closing));
    }

    #[test]
    fn spine_preserves_multi_file_read_metadata_while_stripping_content() {
        let input = serde_json::json!({
            "files": [
                {"path": "src/a.rs", "cursor": 10, "line_count": 50},
                {"path": "assets/shot.png"}
            ]
        });
        let slim_in = slim_tool_input_for_spine(&input);
        assert_eq!(slim_in["files"][0]["path"], "src/a.rs");
        assert_eq!(slim_in["files"][0]["cursor"], 10);
        assert_eq!(slim_in["files"][1]["path"], "assets/shot.png");

        let output = serde_json::json!({
            "status": "completed",
            "files": [
                {
                    "path": "src/a.rs",
                    "status": "completed",
                    "content": "very large file content",
                    "start_line": 10,
                    "end_line": 50
                },
                {
                    "path": "assets/shot.png",
                    "status": "completed",
                    "image": {
                        "path": "/abs/assets/shot.png",
                        "mime_type": "image/webp",
                        "width": 1300,
                        "bytes": 12345
                    }
                }
            ]
        });
        let slim_out = slim_tool_output_for_spine(&output);
        assert_eq!(slim_out["status"], "completed");
        assert_eq!(slim_out["files"][0]["path"], "src/a.rs");
        assert!(slim_out["files"][0].get("content").is_none());
        assert_eq!(
            slim_out["files"][1]["image"]["path"],
            "/abs/assets/shot.png"
        );
        assert_eq!(slim_out["files"][1]["image"]["mime_type"], "image/webp");
        assert!(slim_out["files"][1]["image"].get("bytes").is_none());
    }

    #[test]
    fn spine_preserves_batch_run_subagent_metadata_while_stripping_answers() {
        let input = serde_json::json!({
            "agents": [
                {"title": "Backend", "prompt": "check rust", "readonly": true},
                {"title": "Frontend", "prompt": "check dart", "fork": true}
            ],
            "wait_sec": 60,
            "wait_mode": "all"
        });
        let slim_in = slim_tool_input_for_spine(&input);
        assert_eq!(slim_in["agents"][0]["title"], "Backend");
        assert_eq!(slim_in["agents"][0]["readonly"], true);
        assert_eq!(slim_in["agents"][1]["fork"], true);

        let output = serde_json::json!({
            "tool": "run_subagent",
            "status": "completed",
            "agents": [
                {
                    "agent_id": "sess-1",
                    "title": "Backend",
                    "readonly": true,
                    "status": "completed",
                    "answer": "very long subagent final answer"
                },
                {
                    "agent_id": "sess-2",
                    "title": "Frontend",
                    "status": "error",
                    "error": "model not found"
                }
            ]
        });
        let slim_out = slim_tool_output_for_spine(&output);
        assert_eq!(slim_out["agents"][0]["agent_id"], "sess-1");
        assert_eq!(slim_out["agents"][0]["title"], "Backend");
        assert!(slim_out["agents"][0].get("answer").is_none());
        assert_eq!(slim_out["agents"][1]["error"], "model not found");
    }
}
