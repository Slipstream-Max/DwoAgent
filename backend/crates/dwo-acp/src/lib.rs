use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::Arc;
use std::sync::Mutex as StdMutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::task::{Context as TaskContext, Poll};
use std::time::Duration;

use agent_client_protocol::schema::MaybeUndefined;
use agent_client_protocol::v1::schema as v1;
use agent_client_protocol::v2::schema::{
    AgentCapabilities, AgentMessage, AgentThought, AvailableCommand, AvailableCommandInput,
    AvailableCommandsUpdate, CancelSessionNotification, CloseSessionRequest, CloseSessionResponse,
    Command, CompactionStatus, CompactionUpdate, CompleteElicitationNotification,
    ConfigOptionUpdate, Content as ToolContent, ContentBlock, ContentChunk,
    CreateElicitationRequest, DeleteSessionRequest, DeleteSessionResponse, Diff, DiffChange,
    ElicitationAction, ElicitationContentValue, ElicitationSessionScope, EmbeddedResourceResource,
    ErrorStopReason, ForkSessionRequest, ForkSessionResponse, IdleStateUpdate, Implementation,
    InitializeRequest, InitializeResponse, ListSessionsRequest, ListSessionsResponse,
    NewSessionRequest, NewSessionResponse, Notice, NoticeSeverity, OtherElicitationMode,
    PermissionOption, PermissionOptionKind, PlanEntry as AcpPlanEntry,
    PlanEntryPriority as AcpPlanEntryPriority, PlanEntryStatus as AcpPlanEntryStatus, PlanRemoved,
    PlanUpdate, PlanUpdateContent, PromptCapabilities, PromptEmbeddedContextCapabilities,
    PromptImageCapabilities, PromptRequest, PromptResponse, ReplayComplete, ReplayFrom,
    RequestPermissionOutcome, RequestPermissionRequest, RequiresActionStateUpdate, ResourceLink,
    ResumeSessionRequest, ResumeSessionResponse, RunningStateUpdate, SessionCapabilities,
    SessionConfigOption, SessionConfigOptionCategory, SessionConfigSelectGroup,
    SessionConfigSelectOption, SessionConfigSelectOptions, SessionDeleteCapabilities,
    SessionForkCapabilities, SessionId, SessionInfo, SessionInfoUpdate, SessionMessage,
    SessionReference, SessionUpdate, SetSessionConfigOptionRequest, SetSessionConfigOptionResponse,
    StateUpdate, StopReason, SubagentUpdate, Terminal, TerminalExitStatus, TerminalOutput,
    TerminalOutputChunk, TerminalUpdate, TextCommandInput, TextContent, ToolCallContent,
    ToolCallContentChunk, ToolCallId, ToolCallStatus, ToolCallUpdate, ToolKind,
    UpdateSessionNotification, UsageUpdate, UserMessage,
};
use agent_client_protocol::v2::{ConnectionTo, Responder};
use agent_client_protocol::{
    Agent, ByteStreams, Client, ConnectionTo as RawConnectionTo, Error as AcpError,
    on_receive_notification, on_receive_request,
};
use anyhow::{Context, Result};
use base64::Engine;
use chrono::{DateTime, SecondsFormat, Utc};
use dwo_client::{DwoClient, DwoTarget};
use dwo_context::{ContentBlock as DwoContentBlock, MessageContent};
use indexmap::IndexMap;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::sync::{Mutex, oneshot, watch};
use tokio_util::compat::{TokioAsyncReadCompatExt, TokioAsyncWriteCompatExt};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use dwo_protocol::{self as ipc_schema, SessionOptions};
use session_command::{
    SessionCommand as SlashCommand, parse_session_command as parse_slash_command,
};

mod bridge;
mod events;
#[path = "acp_v1.rs"]
mod frontend_v1;
mod replay;
mod session_command;
mod translate;

use bridge::*;
use events::*;
use replay::*;
use translate::*;

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SessionListPage {
    #[serde(default)]
    sessions: Vec<SessionListItem>,
    #[serde(default)]
    next_cursor: Option<usize>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SessionListItem {
    session_id: String,
    cwd: PathBuf,
    title: String,
    updated_at: u64,
    #[serde(default)]
    parent_session_id: Option<String>,
    #[serde(default)]
    forked_from: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct ExecutionPlan {
    id: String,
    #[serde(default)]
    entries: Vec<TodoEntry>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct TodoEntry {
    content: String,
    #[serde(default)]
    priority: TodoEntryPriority,
    #[serde(default)]
    status: TodoEntryStatus,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum TodoEntryPriority {
    High,
    #[default]
    Medium,
    Low,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum TodoEntryStatus {
    #[default]
    Pending,
    InProgress,
    Completed,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct StatusSnapshot {
    record: Value,
    #[serde(default)]
    phase: String,
    #[serde(default)]
    active_turn_id: Option<String>,
}

fn render_status_summary(snapshot: &StatusSnapshot) -> String {
    let title = snapshot
        .record
        .pointer("/info/title")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let id = snapshot
        .record
        .pointer("/info/id")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let raw_cwd = snapshot
        .record
        .pointer("/info/cwd")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let cwd = if let Some(rest) = raw_cwd.strip_prefix(r"\\?\UNC\") {
        format!(r"\\{rest}")
    } else if let Some(rest) = raw_cwd.strip_prefix(r"\\?\") {
        rest.to_string()
    } else {
        raw_cwd.to_string()
    };
    let policy = snapshot
        .record
        .pointer("/info/mode")
        .and_then(Value::as_str)
        .unwrap_or("confirm");
    let model = snapshot
        .record
        .pointer("/llm/model")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let reasoning = snapshot
        .record
        .pointer("/llm/reasoning")
        .and_then(Value::as_str)
        .unwrap_or("default");
    let phase = match snapshot.phase.as_str() {
        "idle" => "Idle",
        "running" => "Running",
        "waiting_permission" => "WaitingPermission",
        "cancelling" => "Cancelling",
        other => other,
    };
    format!(
        "Session: {title}\nID: {id}\nCwd: {cwd}\nPolicy: {policy}\nModel: {model}\nReasoning: {reasoning}\nState: {phase}"
    )
}

fn decode_bytes(value: &Value) -> Option<Vec<u8>> {
    if let Some(encoded) = value.as_str() {
        return base64::engine::general_purpose::STANDARD
            .decode(encoded)
            .ok();
    }
    value.as_array().map(|data| {
        data.iter()
            .filter_map(Value::as_u64)
            .filter_map(|b| u8::try_from(b).ok())
            .collect()
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AcpProtocol {
    V1,
    V2,
}

#[derive(Clone)]
struct AcpRuntime {
    client: DwoClient,
    observers: Arc<Mutex<HashMap<String, Arc<SessionObserver>>>>,
    observer_locks: Arc<StdMutex<HashMap<String, std::sync::Weak<Mutex<()>>>>>,
    prompt_waiters: Arc<Mutex<HashMap<String, oneshot::Sender<PromptCompletion>>>>,
    pending_cancels: PendingCancels,
    idempotency_keys: Arc<StdMutex<HashMap<(String, String), RecordedPrompt>>>,
    connection_state: AcpConnectionState,
}

#[derive(Clone)]
enum RecordedPrompt {
    Pending(watch::Sender<Option<std::result::Result<String, String>>>),
    Completed(String),
}

enum PromptIdempotencyAdmission {
    Fresh,
    RetryCompleted(String),
    RetryPending(watch::Receiver<Option<std::result::Result<String, String>>>),
}

type PromptCompletion = Result<StopReason, String>;

impl AcpRuntime {
    fn new(client: DwoClient) -> Self {
        Self {
            client,
            observers: Arc::new(Mutex::new(HashMap::new())),
            observer_locks: Default::default(),
            prompt_waiters: Arc::new(Mutex::new(HashMap::new())),
            pending_cancels: PendingCancels::default(),
            idempotency_keys: Default::default(),
            connection_state: AcpConnectionState::default(),
        }
    }

    async fn request(&self, method: &str, params: Value) -> Result<Value> {
        self.client.request(method, params).await
    }

    async fn session_options(&self, session_id: &str) -> Result<SessionOptions> {
        let status = self
            .client
            .request("session.get", json!({"sessionId": session_id}))
            .await?;
        let available = self
            .client
            .request("model.list.available", json!({}))
            .await?;
        let mode: ipc_schema::SessionMode = serde_json::from_value(
            status
                .pointer("/record/info/mode")
                .cloned()
                .context("session.get omitted mode")?,
        )?;
        let model = status
            .pointer("/record/llm/model")
            .and_then(Value::as_str)
            .context("session.get omitted model")?
            .to_string();
        let reasoning = status
            .pointer("/record/llm/reasoning")
            .and_then(Value::as_str)
            .map(str::to_string);
        let models: Vec<ipc_schema::SessionModelOption> = serde_json::from_value(
            available
                .get("models")
                .cloned()
                .unwrap_or_else(|| Value::Array(Vec::new())),
        )?;
        Ok(SessionOptions {
            config: ipc_schema::SessionConfig {
                mode,
                persistent: status
                    .pointer("/record/info/persistent")
                    .and_then(Value::as_bool)
                    .unwrap_or(false),
                model,
                reasoning,
            },
            models,
        })
    }

    async fn prompt_directives(
        &self,
        session_id: &str,
    ) -> Result<ipc_schema::PromptDirectiveOptions> {
        let value = self
            .client
            .request("skill.list", json!({ "sessionId": session_id }))
            .await?;
        let disabled: HashSet<String> = value
            .get("disabled")
            .and_then(Value::as_array)
            .map(|list| {
                list.iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect()
            })
            .unwrap_or_default();
        let skills = value
            .get("skills")
            .and_then(Value::as_array)
            .map(|list| {
                list.iter()
                    .filter_map(|item| {
                        let name = item.get("name")?.as_str()?;
                        if disabled.contains(name) || name.chars().any(char::is_whitespace) {
                            return None;
                        }
                        if item.get("enabled").and_then(Value::as_bool) == Some(false) {
                            return None;
                        }
                        Some(ipc_schema::PromptDirectiveOption {
                            name: name.to_string(),
                            description: item
                                .get("description")
                                .and_then(Value::as_str)
                                .map(str::to_string),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();
        Ok(ipc_schema::PromptDirectiveOptions { skills })
    }

    async fn events_since(
        &self,
        session_id: &str,
        after_seq: u64,
        through_seq: u64,
        anchor_turn_id: Option<&str>,
        max_events: usize,
    ) -> Option<Vec<Value>> {
        let mut params = json!({
            "sessionId": session_id,
            "mode": "since",
            "sinceSeq": after_seq,
            "throughSeq": through_seq,
            "maxEvents": max_events,
        });
        if let Some(anchor) = anchor_turn_id.filter(|v| !v.trim().is_empty()) {
            params["anchorTurnId"] = json!(anchor);
        }
        let value = self
            .client
            .request("session.turn.list", params)
            .await
            .ok()?;
        let events = value.get("events")?;
        if events.is_null() {
            return None;
        }
        events.as_array().cloned()
    }

    async fn subscribe(
        &self,
        session_id: &str,
        endpoint_id: &str,
    ) -> Result<(Value, tokio::sync::mpsc::Receiver<Value>)> {
        let (view, rx) = self
            .client
            .watch_session(session_id, json!({ "endpointId": endpoint_id }))
            .await?;
        Ok((json!({ "snapshot": view }), rx))
    }
}

// Zed's ACP v1 Send now sends the replacement prompt only after it receives
// the cancelled response. On Windows ARM64 the observed cancel-to-prompt
// round trip is about 256ms, so leave enough margin for normal IPC jitter.
const SEND_NOW_GRACE_PERIOD: Duration = Duration::from_millis(500);

#[derive(Clone, Default)]
struct PendingCancels {
    sessions: Arc<StdMutex<HashMap<String, Arc<CancellationToken>>>>,
}

impl PendingCancels {
    fn schedule(&self, session_id: String) -> Option<Arc<CancellationToken>> {
        let mut sessions = self.sessions.lock().expect("pending cancels lock poisoned");
        if sessions.contains_key(&session_id) {
            return None;
        }
        let cancellation = Arc::new(CancellationToken::new());
        sessions.insert(session_id, cancellation.clone());
        Some(cancellation)
    }

    fn consume(&self, session_id: &str) -> bool {
        let Some(cancellation) = self
            .sessions
            .lock()
            .expect("pending cancels lock poisoned")
            .remove(session_id)
        else {
            return false;
        };
        cancellation.cancel();
        true
    }

    fn finish(&self, session_id: &str, cancellation: &Arc<CancellationToken>) -> bool {
        let mut sessions = self.sessions.lock().expect("pending cancels lock poisoned");
        if sessions
            .get(session_id)
            .is_some_and(|pending| Arc::ptr_eq(pending, cancellation))
        {
            sessions.remove(session_id);
            true
        } else {
            false
        }
    }
}

impl AcpRuntime {
    fn observer_lock(&self, session_id: &str) -> Arc<Mutex<()>> {
        let mut locks = self.observer_locks.lock().expect("observer locks poisoned");
        locks.retain(|_, lock| lock.strong_count() > 0);
        if let Some(lock) = locks.get(session_id).and_then(std::sync::Weak::upgrade) {
            return lock;
        }
        let lock = Arc::new(Mutex::new(()));
        locks.insert(session_id.to_string(), Arc::downgrade(&lock));
        lock
    }

    async fn notify_status(
        &self,
        session_id: &str,
        _endpoint_id: &str,
        text: String,
        _data: Value,
        cx: &AcpConnection,
    ) -> Result<()> {
        send_update(
            cx,
            session_id,
            SessionUpdate::Notice(Notice::new(NoticeSeverity::Info, text)),
        );
        Ok(())
    }

    fn begin_idempotent_prompt(&self, session_id: &str, key: &str) -> PromptIdempotencyAdmission {
        let mut keys = self
            .idempotency_keys
            .lock()
            .expect("idempotency keys lock poisoned");
        let map_key = (session_id.to_string(), key.to_string());
        match keys.get(&map_key) {
            Some(RecordedPrompt::Completed(message_id)) => {
                PromptIdempotencyAdmission::RetryCompleted(message_id.clone())
            }
            Some(RecordedPrompt::Pending(sender)) => {
                PromptIdempotencyAdmission::RetryPending(sender.subscribe())
            }
            None => {
                keys.insert(map_key, RecordedPrompt::Pending(watch::Sender::new(None)));
                PromptIdempotencyAdmission::Fresh
            }
        }
    }

    fn complete_idempotent_prompt(&self, session_id: &str, key: &str, message_id: &str) {
        let mut keys = self
            .idempotency_keys
            .lock()
            .expect("idempotency keys lock poisoned");
        let map_key = (session_id.to_string(), key.to_string());
        if let Some(RecordedPrompt::Pending(sender)) =
            keys.insert(map_key, RecordedPrompt::Completed(message_id.to_string()))
        {
            let _ = sender.send_replace(Some(Ok(message_id.to_string())));
        }
    }

    fn fail_idempotent_prompt(&self, session_id: &str, key: &str, error: &str) {
        let mut keys = self
            .idempotency_keys
            .lock()
            .expect("idempotency keys lock poisoned");
        let map_key = (session_id.to_string(), key.to_string());
        if let Some(RecordedPrompt::Pending(sender)) = keys.remove(&map_key) {
            let _ = sender.send_replace(Some(Err(error.to_string())));
        }
    }

    fn clear_session_idempotency(&self, session_id: &str) {
        self.idempotency_keys
            .lock()
            .expect("idempotency keys lock poisoned")
            .retain(|(recorded_session, _), _| recorded_session != session_id);
        self.connection_state
            .announced_subagents
            .lock()
            .expect("announced subagents lock poisoned")
            .remove(session_id);
    }
}

struct SessionObserver {
    endpoint_id: String,
    /// Cancelled when the client detaches its view of the session. It only
    /// stops event forwarding on this connection; the daemon session itself
    /// is never cancelled or unloaded by a client-side close.
    shutdown: CancellationToken,
    closed: Arc<AtomicBool>,
}

struct PreparedObserver {
    observer: Arc<SessionObserver>,
    snapshot: Option<Value>,
    replay: bool,
    since_cursor: Option<(u64, Option<String>)>,
    events: Option<tokio::sync::mpsc::Receiver<Value>>,
}

pub async fn run(protocol: AcpProtocol, target: DwoTarget) -> Result<()> {
    let client = DwoClient::connect(&target).await?;
    run_with_client_io(protocol, client, tokio::io::stdin(), tokio::io::stdout()).await
}

pub async fn run_with_client_io<R, W>(
    protocol: AcpProtocol,
    client: DwoClient,
    stdin: R,
    stdout: W,
) -> Result<()>
where
    R: AsyncRead + Send + Unpin + 'static,
    W: AsyncWrite + Send + Unpin + 'static,
{
    match protocol {
        AcpProtocol::V1 => frontend_v1::run_with_client_io(client, stdin, stdout).await,
        AcpProtocol::V2 => run_v2_with_client_io(client, stdin, stdout).await,
    }
}

#[derive(Clone, Default)]
struct AcpConnectionState {
    delivered: Arc<StdMutex<DeliveredMessages>>,
    /// Next step ordinal per (session, turn).
    ///
    /// Transcripts recorded before step tracking omit `step_id`. Replay is
    /// ordered, so counting completions reconstructs the exact numbering the
    /// live path uses; a session that mixes old and new rows keeps one
    /// monotonic sequence per turn and renders identically either way.
    steps: Arc<StdMutex<HashMap<(String, String), u64>>>,
    announced_subagents: Arc<StdMutex<HashMap<String, HashSet<String>>>>,
}

#[derive(Clone)]
struct AcpConnection {
    protocol: AcpProtocol,
    inner: RawConnectionTo<Client>,
    state: AcpConnectionState,
}

#[derive(Debug, Clone, Serialize, Deserialize, agent_client_protocol::JsonRpcNotification)]
#[notification(method = "session/update")]
#[serde(rename_all = "camelCase")]
struct RawSessionNotification {
    session_id: String,
    update: Value,
}

#[derive(Default)]
struct DeliveredMessages {
    agent: HashSet<String>,
    thought: HashSet<String>,
}

impl AcpConnection {
    #[cfg(test)]
    fn new(protocol: AcpProtocol, inner: ConnectionTo<Client>) -> Self {
        Self {
            protocol,
            inner: inner.into_raw(),
            state: AcpConnectionState::default(),
        }
    }

    fn from_runtime(
        runtime: &AcpRuntime,
        protocol: AcpProtocol,
        inner: RawConnectionTo<Client>,
    ) -> Self {
        Self {
            protocol,
            inner,
            state: runtime.connection_state.clone(),
        }
    }

    fn mark_streamed(&self, message_id: &str, thought: bool) {
        if self.protocol != AcpProtocol::V1 {
            return;
        }
        let mut delivered = self
            .state
            .delivered
            .lock()
            .expect("delivered messages lock poisoned");
        delivered.select_mut(thought).insert(message_id.to_string());
    }

    fn should_send_completed(&self, message_id: &str, thought: bool) -> bool {
        if self.protocol != AcpProtocol::V1 {
            return true;
        }
        let mut delivered = self
            .state
            .delivered
            .lock()
            .expect("delivered messages lock poisoned");
        delivered.select_mut(thought).insert(message_id.to_string())
    }

    fn reset_session_replay_counters(&self, session_id: &str) {
        self.state
            .steps
            .lock()
            .expect("step counter lock poisoned")
            .retain(|(recorded_session, _), _| recorded_session != session_id);
    }

    /// Step an assistant frame belongs to, advancing the turn's counter.
    ///
    /// Only completions and interruptions call this: one step owns exactly one
    /// thought, one answer and the tool calls that answer requested.
    fn step(&self, session_id: &str, payload: &Value) -> u64 {
        let turn = payload
            .get("turn_id")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let mut steps = self.state.steps.lock().expect("step counter lock poisoned");
        let next = steps
            .entry((session_id.to_string(), turn.to_string()))
            .or_insert(0);
        let step = payload
            .get("step_id")
            .and_then(Value::as_u64)
            .unwrap_or(*next);
        *next = step.saturating_add(1);
        step
    }

    /// Step a tool event belongs to. Tools run after their step's answer, so
    /// when the recording predates `step_id` the last completed step owns them.
    fn tool_step(&self, session_id: &str, payload: &Value) -> u64 {
        if let Some(step) = payload.get("step_id").and_then(Value::as_u64) {
            return step;
        }
        let turn = payload
            .get("turn_id")
            .and_then(Value::as_str)
            .unwrap_or_default();
        self.state
            .steps
            .lock()
            .expect("step counter lock poisoned")
            .get(&(session_id.to_string(), turn.to_string()))
            .copied()
            .unwrap_or_default()
            .saturating_sub(1)
    }

    fn record_subagent(&self, parent_session_id: &str, child_session_id: &str) -> bool {
        self.state
            .announced_subagents
            .lock()
            .expect("announced subagents lock poisoned")
            .entry(parent_session_id.to_string())
            .or_default()
            .insert(child_session_id.to_string())
    }
}

impl DeliveredMessages {
    fn select_mut(&mut self, thought: bool) -> &mut HashSet<String> {
        if thought {
            &mut self.thought
        } else {
            &mut self.agent
        }
    }
}

struct EofReader<R> {
    inner: R,
    eof: CancellationToken,
}

impl<R> EofReader<R> {
    fn new(inner: R, eof: CancellationToken) -> Self {
        Self { inner, eof }
    }
}

impl<R: AsyncRead + Unpin> AsyncRead for EofReader<R> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut TaskContext<'_>,
        buffer: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let filled = buffer.filled().len();
        let had_capacity = buffer.remaining() > 0;
        let result = Pin::new(&mut self.inner).poll_read(cx, buffer);
        if had_capacity && matches!(result, Poll::Ready(Ok(()))) && buffer.filled().len() == filled
        {
            self.eof.cancel();
        }
        result
    }
}

#[cfg(test)]
mod tests;
