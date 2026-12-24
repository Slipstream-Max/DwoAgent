use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex as StdMutex, RwLock as StdRwLock};
use std::time::{Duration, Instant};

use dwo_context::{ActiveSibling, MessageContent};
use dwo_tools::{
    A2aHandler, A2aRequest, A2aToolResponse, ManageSubagentRequest, RunSubagentRequest,
    SubagentAction, SubagentHandler, SubagentToolResponse, TerminalId, TerminalManager,
    TerminalSnapshot, WaitHandler, WaitMode, WaitRequest, WaitToolResponse,
};
use futures::stream::{FuturesUnordered, StreamExt};
use serde_json::json;
use tokio::sync::{Notify, watch};
use tokio_util::sync::CancellationToken;

use crate::TurnId;
use crate::events::SessionRelayKind;
use crate::service::{ServiceRef, SessionService};
use crate::session::EndpointId;
use crate::session_record::SessionId;
use crate::turn::TurnOutcome;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum SteerWakeKind {
    UserSteer,
    AgentInbox { round_id: Option<String> },
    BackgroundTaskExited { task_id: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct SteerWake {
    pub seq: u64,
    pub kind: SteerWakeKind,
}

#[derive(Debug, Clone)]
struct ActiveRootEntry {
    cwd: PathBuf,
    title: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SubagentRunStatus {
    Running,
    Completed,
    Failed,
    Cancelled,
}

impl SubagentRunStatus {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::Running => "running",
            Self::Completed => "completed",
            Self::Failed => "failed",
            Self::Cancelled => "cancelled",
        }
    }

    pub(crate) fn is_settled(self) -> bool {
        !matches!(self, Self::Running)
    }

    pub(crate) fn is_failure(self) -> bool {
        matches!(self, Self::Failed | Self::Cancelled)
    }
}

#[derive(Debug, Clone)]
pub(crate) struct SubagentSnapshot {
    pub agent_id: SessionId,
    pub title: String,
    pub readonly: bool,
    pub status: SubagentRunStatus,
    pub answer: String,
    pub error: Option<String>,
    pub model: Option<String>,
    pub reasoning: Option<String>,
}

#[derive(Debug, Clone)]
struct SubagentState {
    parent_id: SessionId,
    title: String,
    readonly: bool,
    status: SubagentRunStatus,
    last_turn_id: Option<TurnId>,
    answer: String,
    error: Option<String>,
    model: Option<String>,
    reasoning: Option<String>,
    delivered_to_parent: bool,
    closed_by_parent: bool,
    active_waiters: usize,
}

pub(crate) struct SubagentWaitGuard {
    hub: Arc<CollabHub>,
    agent_ids: Vec<SessionId>,
}

impl Drop for SubagentWaitGuard {
    fn drop(&mut self) {
        let mut subagents = self
            .hub
            .subagents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        for id in &self.agent_ids {
            if let Some(state) = subagents.get_mut(id) {
                state.active_waiters = state.active_waiters.saturating_sub(1);
            }
        }
    }
}

#[derive(Default)]
pub(crate) struct CollabHub {
    active_roots: StdRwLock<HashMap<SessionId, ActiveRootEntry>>,
    subagents: StdMutex<HashMap<SessionId, SubagentState>>,
    notify: Notify,
}

impl CollabHub {
    pub(crate) fn set_root_active(&self, id: &SessionId, cwd: &Path, title: &str) {
        let canonical = normalize_cwd(cwd);
        let mut roots = self
            .active_roots
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        roots.insert(
            id.clone(),
            ActiveRootEntry {
                cwd: canonical,
                title: title.to_string(),
            },
        );
    }

    pub(crate) fn update_root_title(&self, id: &SessionId, title: &str) {
        let mut roots = self
            .active_roots
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(entry) = roots.get_mut(id) {
            entry.title = title.to_string();
        }
    }

    pub(crate) fn set_root_idle(&self, id: &SessionId) {
        let mut roots = self
            .active_roots
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        roots.remove(id);
    }

    pub(crate) fn active_siblings(&self, self_id: &SessionId, cwd: &Path) -> Vec<ActiveSibling> {
        let canonical = normalize_cwd(cwd);
        let roots = self
            .active_roots
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut siblings: Vec<ActiveSibling> = roots
            .iter()
            .filter(|(id, entry)| *id != self_id && entry.cwd == canonical)
            .map(|(id, entry)| ActiveSibling {
                session_id: id.to_string(),
                title: entry.title.clone(),
            })
            .collect();
        siblings.sort();
        siblings
    }

    pub(crate) fn notify_all(&self) {
        self.notify.notify_waiters();
    }

    pub(crate) fn notified(&self) -> tokio::sync::futures::Notified<'_> {
        self.notify.notified()
    }

    pub(crate) fn register_subagent(
        &self,
        agent_id: SessionId,
        parent_id: SessionId,
        title: String,
        readonly: bool,
        turn_id: TurnId,
        model: Option<String>,
        reasoning: Option<String>,
    ) {
        let mut subagents = self
            .subagents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        subagents.insert(
            agent_id,
            SubagentState {
                parent_id,
                title,
                readonly,
                status: SubagentRunStatus::Running,
                last_turn_id: Some(turn_id),
                answer: String::new(),
                error: None,
                model,
                reasoning,
                delivered_to_parent: false,
                closed_by_parent: false,
                active_waiters: 0,
            },
        );
        self.notify.notify_waiters();
    }

    pub(crate) fn mark_subagent_running(
        &self,
        agent_id: &SessionId,
        parent_id: &SessionId,
        title: String,
        readonly: bool,
        turn_id: TurnId,
    ) {
        let mut subagents = self
            .subagents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let state = subagents
            .entry(agent_id.clone())
            .or_insert_with(|| SubagentState {
                parent_id: parent_id.clone(),
                title: title.clone(),
                readonly,
                status: SubagentRunStatus::Running,
                last_turn_id: None,
                answer: String::new(),
                error: None,
                model: None,
                reasoning: None,
                delivered_to_parent: false,
                closed_by_parent: false,
                active_waiters: 0,
            });
        state.title = title;
        state.status = SubagentRunStatus::Running;
        state.last_turn_id = Some(turn_id);
        state.answer.clear();
        state.error = None;
        state.delivered_to_parent = false;
        state.closed_by_parent = false;
        self.notify.notify_waiters();
    }

    pub(crate) fn mark_subagent_closed(&self, agent_id: &SessionId) {
        let mut subagents = self
            .subagents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(state) = subagents.get_mut(agent_id) {
            state.closed_by_parent = true;
            state.delivered_to_parent = true;
            state.status = SubagentRunStatus::Cancelled;
        }
        self.notify.notify_waiters();
    }

    pub(crate) fn begin_wait(self: &Arc<Self>, agent_ids: Vec<SessionId>) -> SubagentWaitGuard {
        let mut subagents = self
            .subagents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        for id in &agent_ids {
            if let Some(state) = subagents.get_mut(id) {
                state.active_waiters = state.active_waiters.saturating_add(1);
            }
        }
        SubagentWaitGuard {
            hub: self.clone(),
            agent_ids,
        }
    }

    /// Record a managed subagent's turn completion. Returns `Some((parent_id, message))`
    /// when a background `<subagent_completed>` notification should be delivered.
    /// Sessions not registered via `run_subagent`/`manage_subagent` are ignored so
    /// legacy CLI A2A flows never cascade local finals to the parent.
    pub(crate) fn record_subagent_finished(
        &self,
        agent_id: &SessionId,
        title: &str,
        turn_id: &TurnId,
        outcome: &TurnOutcome,
        answer: String,
    ) -> Option<(SessionId, String)> {
        let (status, error) = match outcome {
            TurnOutcome::Completed => (SubagentRunStatus::Completed, None),
            TurnOutcome::Cancelled => (SubagentRunStatus::Cancelled, None),
            TurnOutcome::Failed(err) => (SubagentRunStatus::Failed, Some(err.clone())),
        };
        let mut subagents = self
            .subagents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some(state) = subagents.get_mut(agent_id) else {
            drop(subagents);
            self.notify.notify_waiters();
            return None;
        };
        state.title = title.to_string();
        state.last_turn_id = Some(turn_id.clone());
        state.status = status;
        state.answer = answer;
        state.error = error;

        let should_push_bg = state.active_waiters == 0
            && !state.closed_by_parent
            && !state.delivered_to_parent
            && !matches!(status, SubagentRunStatus::Cancelled);

        let bg_delivery = if should_push_bg {
            state.delivered_to_parent = true;
            let mut body = format!(
                "<subagent_completed>\nagent_id: {}\ntitle: {}\nstatus: {}\n",
                agent_id,
                state.title,
                state.status.as_str()
            );
            if let Some(err) = &state.error {
                body.push_str(&format!("error: {err}\n"));
            }
            body.push_str("answer:\n");
            if state.answer.trim().is_empty() {
                body.push_str("(no final answer)\n");
            } else {
                body.push_str(&state.answer);
                if !state.answer.ends_with('\n') {
                    body.push('\n');
                }
            }
            body.push_str("</subagent_completed>");
            Some((state.parent_id.clone(), body))
        } else {
            None
        };
        drop(subagents);
        self.notify.notify_waiters();
        bg_delivery
    }

    pub(crate) fn snapshot(
        &self,
        agent_id: &SessionId,
        mark_delivered: bool,
    ) -> Option<SubagentSnapshot> {
        let mut subagents = self
            .subagents
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let state = subagents.get_mut(agent_id)?;
        if mark_delivered && state.status.is_settled() {
            state.delivered_to_parent = true;
        }
        Some(SubagentSnapshot {
            agent_id: agent_id.clone(),
            title: state.title.clone(),
            readonly: state.readonly,
            status: state.status,
            answer: state.answer.clone(),
            error: state.error.clone(),
            model: state.model.clone(),
            reasoning: state.reasoning.clone(),
        })
    }
}

fn normalize_cwd(path: &Path) -> PathBuf {
    std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

pub(crate) fn build_subagent_handler(
    service: ServiceRef,
    caller_id: SessionId,
    wait_interrupt: watch::Receiver<bool>,
    cancellation: CancellationToken,
) -> SubagentHandler {
    Arc::new(move |action| {
        let service = service.clone();
        let caller_id = caller_id.clone();
        let wait_interrupt = wait_interrupt.clone();
        let cancellation = cancellation.clone();
        Box::pin(async move {
            let Some(service) = service.upgrade() else {
                return Err("session service is shutting down".to_string());
            };
            match action {
                SubagentAction::Run(req) => {
                    execute_run_subagent(&service, &caller_id, req, wait_interrupt, cancellation)
                        .await
                }
                SubagentAction::Manage(req) => {
                    execute_manage_subagent(&service, &caller_id, req, wait_interrupt, cancellation)
                        .await
                }
            }
        })
    })
}

async fn execute_run_subagent(
    service: &SessionService,
    caller_id: &SessionId,
    request: RunSubagentRequest,
    wait_interrupt: watch::Receiver<bool>,
    cancellation: CancellationToken,
) -> Result<SubagentToolResponse, String> {
    if request.agents.len() == 1 {
        let spec = &request.agents[0];
        let (agent_id, title, llm, turn_id) = service
            .spawn_subagent(caller_id, spec)
            .await
            .map_err(|error| error.to_string())?;
        let hub = service.collab_hub();
        hub.register_subagent(
            agent_id.clone(),
            caller_id.clone(),
            title.clone(),
            spec.readonly,
            turn_id,
            Some(llm.model.clone()),
            llm.reasoning.clone(),
        );

        if request.wait_ms == 0 {
            let output = json!({
                "tool": "run_subagent",
                "kind": "other",
                "agent_id": agent_id.as_str(),
                "title": title,
                "readonly": spec.readonly,
                "status": "running",
                "model": llm.model,
                "reasoning": llm.reasoning,
            });
            let model = format!(
                "subagent {} ({}) status=running (started in background)",
                agent_id, title
            );
            return Ok(SubagentToolResponse { output, model });
        }

        let (snapshot, wait_reason) = wait_for_single_subagent(
            service,
            &agent_id,
            request.wait_ms,
            wait_interrupt,
            cancellation,
        )
        .await;
        return Ok(format_subagent_result(
            "run_subagent",
            None,
            snapshot,
            wait_reason,
        ));
    }

    enum SpawnSlot {
        Spawned {
            agent_id: SessionId,
            title: String,
            readonly: bool,
            model: Option<String>,
            reasoning: Option<String>,
            _guard: Option<SubagentWaitGuard>,
        },
        Failed {
            title: Option<String>,
            readonly: bool,
            error: String,
        },
    }

    let hub = service.collab_hub();
    let should_wait = request.wait_ms > 0;
    let slots: Vec<SpawnSlot> = futures::future::join_all(request.agents.iter().map(|spec| {
        let hub = hub.clone();
        async move {
            match service.spawn_subagent(caller_id, spec).await {
                Ok((agent_id, title, llm, turn_id)) => {
                    hub.register_subagent(
                        agent_id.clone(),
                        caller_id.clone(),
                        title.clone(),
                        spec.readonly,
                        turn_id,
                        Some(llm.model.clone()),
                        llm.reasoning.clone(),
                    );
                    let guard = should_wait.then(|| hub.begin_wait(vec![agent_id.clone()]));
                    SpawnSlot::Spawned {
                        agent_id,
                        title,
                        readonly: spec.readonly,
                        model: Some(llm.model),
                        reasoning: llm.reasoning,
                        _guard: guard,
                    }
                }
                Err(error) => SpawnSlot::Failed {
                    title: spec.title.clone(),
                    readonly: spec.readonly,
                    error: error.to_string(),
                },
            }
        }
    }))
    .await;

    let spawned_ids: Vec<SessionId> = slots
        .iter()
        .filter_map(|slot| match slot {
            SpawnSlot::Spawned { agent_id, .. } => Some(agent_id.clone()),
            SpawnSlot::Failed { .. } => None,
        })
        .collect();

    let wait_reason = if should_wait && !spawned_ids.is_empty() {
        wait_for_multiple_subagents(
            service,
            &spawned_ids,
            request.wait_ms,
            request.wait_mode,
            wait_interrupt,
            cancellation,
        )
        .await
    } else {
        None
    };

    let mut agent_outputs = Vec::with_capacity(slots.len());
    let mut sections = Vec::with_capacity(slots.len());
    let mut completed = 0usize;
    let mut running = 0usize;
    let mut failed = 0usize;

    for slot in &slots {
        match slot {
            SpawnSlot::Spawned {
                agent_id,
                title,
                readonly,
                model,
                reasoning,
                ..
            } => {
                if !should_wait {
                    running += 1;
                    agent_outputs.push(json!({
                        "agent_id": agent_id.as_str(),
                        "title": title,
                        "readonly": readonly,
                        "status": "running",
                        "model": model,
                        "reasoning": reasoning,
                    }));
                    sections.push(format!(
                        "- subagent {agent_id} ({title}) status=running (started in background)"
                    ));
                    continue;
                }
                let snap = hub.snapshot(agent_id, true).unwrap_or(SubagentSnapshot {
                    agent_id: agent_id.clone(),
                    title: title.clone(),
                    readonly: *readonly,
                    status: SubagentRunStatus::Running,
                    answer: String::new(),
                    error: None,
                    model: model.clone(),
                    reasoning: reasoning.clone(),
                });
                match snap.status {
                    SubagentRunStatus::Completed => completed += 1,
                    SubagentRunStatus::Running => running += 1,
                    SubagentRunStatus::Failed | SubagentRunStatus::Cancelled => failed += 1,
                }
                let mut item = json!({
                    "agent_id": snap.agent_id.as_str(),
                    "title": snap.title,
                    "readonly": snap.readonly,
                    "status": snap.status.as_str(),
                });
                if let Some(model) = &snap.model {
                    item["model"] = json!(model);
                }
                if let Some(reasoning) = &snap.reasoning {
                    item["reasoning"] = json!(reasoning);
                }
                if let Some(error) = &snap.error {
                    item["error"] = json!(error);
                }
                if !snap.answer.is_empty() || snap.status == SubagentRunStatus::Completed {
                    item["answer"] = json!(snap.answer);
                }
                agent_outputs.push(item);

                let mut section = format!(
                    "- subagent {} ({}) status={}",
                    snap.agent_id,
                    snap.title,
                    snap.status.as_str()
                );
                if let Some(error) = &snap.error {
                    section.push_str(&format!("\nerror: {error}"));
                }
                if !snap.answer.is_empty() {
                    section.push_str("\nanswer:\n");
                    section.push_str(&snap.answer);
                }
                sections.push(section);
            }
            SpawnSlot::Failed {
                title,
                readonly,
                error,
            } => {
                failed += 1;
                let mut item = json!({
                    "readonly": readonly,
                    "status": "error",
                    "error": error,
                });
                if let Some(title) = title {
                    item["title"] = json!(title);
                }
                agent_outputs.push(item);
                let label = title.as_deref().unwrap_or("(unnamed)");
                sections.push(format!("- subagent ({label}) status=error\nerror: {error}"));
            }
        }
    }

    drop(slots);

    let total = agent_outputs.len();
    let overall_status = if completed == total {
        "completed"
    } else if running == total {
        "running"
    } else if failed == total {
        "error"
    } else {
        "partial"
    };
    let mut output = json!({
        "tool": "run_subagent",
        "kind": "other",
        "status": overall_status,
        "agents": agent_outputs,
    });
    if let Some(reason) = wait_reason {
        output["wait_reason"] = json!(reason);
    }
    if overall_status == "error" {
        output["error"] = json!(format!("All {total} subagents failed."));
    }

    let mut header = format!(
        "Spawned {total} subagents ({completed} completed, {running} running, {failed} failed):"
    );
    if let Some(reason) = wait_reason {
        header.push_str(&format!(
            "\nwait_reason={reason}: any running subagents continue in the background."
        ));
    }
    let model = format!("{header}\n{}", sections.join("\n\n"));
    Ok(SubagentToolResponse { output, model })
}

async fn execute_manage_subagent(
    service: &SessionService,
    caller_id: &SessionId,
    request: ManageSubagentRequest,
    wait_interrupt: watch::Receiver<bool>,
    cancellation: CancellationToken,
) -> Result<SubagentToolResponse, String> {
    match request {
        ManageSubagentRequest::List => {
            let children = service
                .list_direct_subagents(caller_id)
                .await
                .map_err(|error| error.to_string())?;
            let mut lines = Vec::new();
            let mut items = Vec::with_capacity(children.len());
            if children.is_empty() {
                lines.push("No active subagents.".to_string());
            } else {
                lines.push(format!("Subagents ({}):", children.len()));
            }
            for child in children {
                let status = if let Some(snap) = service.collab_hub().snapshot(&child.id, false) {
                    snap.status.as_str()
                } else {
                    match child.last_turn_status {
                        Some(crate::TerminalTurnStatus::Completed) => "completed",
                        Some(crate::TerminalTurnStatus::Cancelled) => "cancelled",
                        Some(crate::TerminalTurnStatus::Failed) => "failed",
                        None => "idle",
                    }
                };
                lines.push(format!(
                    "- {} [{}]{}: {}",
                    child.id,
                    status,
                    if child.readonly { " readonly" } else { "" },
                    child.title
                ));
                items.push(json!({
                    "agent_id": child.id.as_str(),
                    "title": child.title,
                    "status": status,
                    "readonly": child.readonly,
                }));
            }
            Ok(SubagentToolResponse {
                output: json!({
                    "tool": "manage_subagent",
                    "action": "list",
                    "kind": "other",
                    "status": "completed",
                    "agents": items,
                }),
                model: lines.join("\n"),
            })
        }
        ManageSubagentRequest::Check { agent_id } => {
            let target_id = SessionId::parse(agent_id).map_err(|error| error.to_string())?;
            let snapshot = service
                .inspect_subagent(caller_id, &target_id, true)
                .await
                .map_err(|error| error.to_string())?;
            Ok(format_subagent_result(
                "manage_subagent",
                Some("check"),
                snapshot,
                None,
            ))
        }
        ManageSubagentRequest::Input {
            agent_id,
            message,
            wait_ms,
        } => {
            let target_id = SessionId::parse(agent_id).map_err(|error| error.to_string())?;
            let (title, readonly, llm, turn_id) = service
                .prompt_subagent(caller_id, &target_id, MessageContent::text(message))
                .await
                .map_err(|error| error.to_string())?;
            service.collab_hub().mark_subagent_running(
                &target_id,
                caller_id,
                title.clone(),
                readonly,
                turn_id,
            );
            if wait_ms == 0 {
                let output = json!({
                    "tool": "manage_subagent",
                    "action": "input",
                    "kind": "other",
                    "agent_id": target_id.as_str(),
                    "title": title,
                    "readonly": readonly,
                    "status": "running",
                    "model": llm.model,
                    "reasoning": llm.reasoning,
                });
                let model = format!(
                    "subagent {} ({}) status=running (continuing in background)",
                    target_id, title
                );
                return Ok(SubagentToolResponse { output, model });
            }
            let (snapshot, wait_reason) = wait_for_single_subagent(
                service,
                &target_id,
                wait_ms,
                wait_interrupt,
                cancellation,
            )
            .await;
            Ok(format_subagent_result(
                "manage_subagent",
                Some("input"),
                snapshot,
                wait_reason,
            ))
        }
        ManageSubagentRequest::Close { agent_id } => {
            let target_id = SessionId::parse(agent_id).map_err(|error| error.to_string())?;
            let title = service
                .close_subagent(caller_id, &target_id)
                .await
                .map_err(|error| error.to_string())?;
            Ok(SubagentToolResponse {
                output: json!({
                    "tool": "manage_subagent",
                    "action": "close",
                    "kind": "other",
                    "agent_id": target_id.as_str(),
                    "title": title,
                    "status": "closed",
                }),
                model: format!("subagent {} ({}) closed.", target_id, title),
            })
        }
    }
}

async fn wait_for_single_subagent(
    service: &SessionService,
    agent_id: &SessionId,
    wait_ms: u64,
    mut wait_interrupt: watch::Receiver<bool>,
    cancellation: CancellationToken,
) -> (SubagentSnapshot, Option<&'static str>) {
    let hub = service.collab_hub();
    let _guard = hub.begin_wait(vec![agent_id.clone()]);
    let deadline = tokio::time::Instant::now() + Duration::from_millis(wait_ms.max(1));

    let wait_reason = loop {
        if let Some(snap) = hub.snapshot(agent_id, true)
            && snap.status.is_settled()
        {
            return (snap, None);
        }
        if *wait_interrupt.borrow() {
            break Some("user_steer");
        }
        if cancellation.is_cancelled() {
            break Some("cancelled");
        }
        let notified = hub.notified();
        tokio::pin!(notified);
        notified.as_mut().enable();
        if let Some(snap) = hub.snapshot(agent_id, true)
            && snap.status.is_settled()
        {
            return (snap, None);
        }
        tokio::select! {
            biased;
            _ = cancellation.cancelled() => break Some("cancelled"),
            changed = wait_interrupt.wait_for(|v| *v) => {
                if changed.is_ok() {
                    break Some("user_steer");
                }
            }
            _ = &mut notified => {}
            _ = tokio::time::sleep_until(deadline) => break Some("timeout"),
        }
    };

    let snap = hub.snapshot(agent_id, true).unwrap_or(SubagentSnapshot {
        agent_id: agent_id.clone(),
        title: agent_id.to_string(),
        readonly: false,
        status: SubagentRunStatus::Running,
        answer: String::new(),
        error: None,
        model: None,
        reasoning: None,
    });
    (snap, wait_reason)
}

async fn wait_for_multiple_subagents(
    service: &SessionService,
    agent_ids: &[SessionId],
    wait_ms: u64,
    wait_mode: WaitMode,
    mut wait_interrupt: watch::Receiver<bool>,
    cancellation: CancellationToken,
) -> Option<&'static str> {
    let hub = service.collab_hub();
    let deadline = tokio::time::Instant::now() + Duration::from_millis(wait_ms.max(1));
    let is_ready = || {
        let settled = agent_ids
            .iter()
            .filter(|id| {
                hub.snapshot(id, false)
                    .is_some_and(|s| s.status.is_settled())
            })
            .count();
        match wait_mode {
            WaitMode::Any => settled > 0,
            WaitMode::All => settled == agent_ids.len(),
        }
    };

    loop {
        if is_ready() {
            return None;
        }
        if *wait_interrupt.borrow() {
            return Some("user_steer");
        }
        if cancellation.is_cancelled() {
            return Some("cancelled");
        }
        let notified = hub.notified();
        tokio::pin!(notified);
        notified.as_mut().enable();
        if is_ready() {
            return None;
        }
        tokio::select! {
            biased;
            _ = cancellation.cancelled() => return Some("cancelled"),
            changed = wait_interrupt.wait_for(|v| *v) => {
                if changed.is_ok() {
                    return Some("user_steer");
                }
            }
            _ = &mut notified => {}
            _ = tokio::time::sleep_until(deadline) => return Some("timeout"),
        }
    }
}

fn format_subagent_result(
    tool: &str,
    action: Option<&str>,
    snapshot: SubagentSnapshot,
    wait_reason: Option<&'static str>,
) -> SubagentToolResponse {
    let mut output = json!({
        "tool": tool,
        "kind": "other",
        "agent_id": snapshot.agent_id.as_str(),
        "title": snapshot.title,
        "readonly": snapshot.readonly,
        "status": snapshot.status.as_str(),
    });
    if let Some(action) = action {
        output["action"] = json!(action);
    }
    if let Some(reason) = wait_reason {
        output["wait_reason"] = json!(reason);
    }
    if let Some(error) = &snapshot.error {
        output["error"] = json!(error);
    }
    if let Some(model) = &snapshot.model {
        output["model"] = json!(model);
    }
    if let Some(reasoning) = &snapshot.reasoning {
        output["reasoning"] = json!(reasoning);
    }
    if !snapshot.answer.is_empty() || snapshot.status == SubagentRunStatus::Completed {
        output["answer"] = json!(snapshot.answer);
    }

    let mut model = format!(
        "subagent {} ({}) status={}",
        snapshot.agent_id,
        snapshot.title,
        snapshot.status.as_str()
    );
    if let Some(reason) = wait_reason {
        model.push_str(&format!(
            "\nwait_reason={reason}: the subagent continues running in the background."
        ));
    }
    if let Some(error) = &snapshot.error {
        model.push_str(&format!("\nerror: {error}"));
    }
    if !snapshot.answer.is_empty() {
        model.push_str("\nanswer:\n");
        model.push_str(&snapshot.answer);
    }
    SubagentToolResponse { output, model }
}

pub(crate) fn build_a2a_handler(service: ServiceRef, caller_id: SessionId) -> A2aHandler {
    Arc::new(move |request| {
        let service = service.clone();
        let caller_id = caller_id.clone();
        Box::pin(async move {
            let Some(service) = service.upgrade() else {
                return Err("session service is shutting down".to_string());
            };
            match request {
                A2aRequest::List => execute_a2a_list(&service, &caller_id).await,
                A2aRequest::Send { to, message } => {
                    execute_a2a_send(&service, &caller_id, to, message).await
                }
            }
        })
    })
}

async fn execute_a2a_list(
    service: &SessionService,
    caller_id: &SessionId,
) -> Result<A2aToolResponse, String> {
    let state = service
        .session_contacts(caller_id)
        .await
        .map_err(|error| error.to_string())?;
    let todo_replies = state.todo_replies(caller_id);
    let mut waiting_on_others = Vec::new();
    for round in state
        .rounds
        .iter()
        .filter(|r| r.requester == *caller_id && r.outcome.is_none())
    {
        let (title, status) = match service.status(&round.responder).await {
            Ok(snapshot) => {
                let status = if snapshot.record.pending_questionnaire.is_some() {
                    "waiting_questionnaire".to_string()
                } else if state.stopped.contains(&round.responder) {
                    "stopped".to_string()
                } else {
                    format!("{:?}", snapshot.phase).to_ascii_lowercase()
                };
                (Some(snapshot.record.info.title), status)
            }
            Err(_) => (None, "unavailable".to_string()),
        };
        waiting_on_others.push(json!({
            "round_id": round.id,
            "to": round.responder.as_str(),
            "title": title,
            "status": status,
            "deadline_ms": round.deadline_ms,
        }));
    }

    let mut lines = Vec::new();
    if todo_replies.is_empty() {
        lines.push("todo_replies: (none)".to_string());
    } else {
        lines.push(format!("todo_replies ({}):", todo_replies.len()));
        for entry in &todo_replies {
            let title = entry
                .title
                .as_deref()
                .map(|t| format!(" ({t})"))
                .unwrap_or_default();
            lines.push(format!(
                "- round_id={} from={}{} [{}]: {}",
                entry.round_id, entry.from, title, entry.state, entry.message
            ));
        }
    }
    if waiting_on_others.is_empty() {
        lines.push("waiting_on_others: (none)".to_string());
    } else {
        lines.push(format!("waiting_on_others ({}):", waiting_on_others.len()));
        for entry in &waiting_on_others {
            lines.push(format!(
                "- round_id={} to={} [{}]",
                entry["round_id"].as_str().unwrap_or(""),
                entry["to"].as_str().unwrap_or(""),
                entry["status"].as_str().unwrap_or(""),
            ));
        }
    }

    Ok(A2aToolResponse {
        output: json!({
            "tool": "a2a",
            "action": "list",
            "kind": "other",
            "status": "completed",
            "todo_replies": todo_replies,
            "waiting_on_others": waiting_on_others,
        }),
        model: lines.join("\n"),
    })
}

async fn execute_a2a_send(
    service: &SessionService,
    caller_id: &SessionId,
    to: String,
    message: String,
) -> Result<A2aToolResponse, String> {
    let target_id = SessionId::parse(to).map_err(|error| error.to_string())?;
    let (_receipt, round_id, relay_kind, target_title, target_model, target_reasoning) = service
        .contact_with_round(
            &target_id,
            caller_id.clone(),
            EndpointId::parse("a2a-tool").expect("valid endpoint"),
            MessageContent::text(message),
        )
        .await
        .map_err(|error| error.to_string())?;
    let _ = service.pump_contacts().await;
    if relay_kind == SessionRelayKind::Result {
        let remaining = service
            .session_contacts(caller_id)
            .await
            .map_err(|error| error.to_string())?
            .todo_replies(caller_id);
        let mut model = format!(
            "Sent A2A message to {} (settled inbound round_id={}).",
            target_id, round_id
        );
        if !remaining.is_empty() {
            model.push_str(&format!(
                "\nRemaining unsettled todo_replies ({}):",
                remaining.len()
            ));
            for entry in &remaining {
                model.push_str(&format!(
                    "\n- round_id={} from={} [{}]: {}",
                    entry.round_id, entry.from, entry.state, entry.message
                ));
            }
        }
        Ok(A2aToolResponse {
            output: json!({
                "tool": "a2a",
                "action": "send",
                "kind": "other",
                "status": "completed",
                "round_id": round_id,
                "settled": true,
                "to": target_id.as_str(),
                "title": target_title,
                "model": target_model.clone(),
                "reasoning": target_reasoning.clone(),
                "remaining_todo_replies": remaining,
            }),
            model,
        })
    } else {
        Ok(A2aToolResponse {
            output: json!({
                "tool": "a2a",
                "action": "send",
                "kind": "other",
                "status": "completed",
                "round_id": round_id,
                "settled": false,
                "to": target_id.as_str(),
                "title": target_title,
                "model": target_model,
                "reasoning": target_reasoning,
            }),
            model: format!(
                "Sent A2A request to {} (round_id={}). Use `rest` with rounds=[\"{}\"] to wait for the reply.",
                target_id, round_id, round_id
            ),
        })
    }
}

pub(crate) fn build_wait_handler(
    service: ServiceRef,
    caller_id: SessionId,
    terminals: Arc<TerminalManager>,
    wait_interrupt: watch::Receiver<bool>,
    steer_wake: watch::Receiver<Option<SteerWake>>,
    cancellation: CancellationToken,
) -> WaitHandler {
    Arc::new(move |request| {
        let service = service.clone();
        let caller_id = caller_id.clone();
        let terminals = terminals.clone();
        let wait_interrupt = wait_interrupt.clone();
        let steer_wake = steer_wake.clone();
        let cancellation = cancellation.clone();
        Box::pin(async move {
            let Some(service) = service.upgrade() else {
                return Err("session service is shutting down".to_string());
            };
            execute_wait(
                &service,
                &caller_id,
                &terminals,
                request,
                wait_interrupt,
                steer_wake,
                cancellation,
            )
            .await
        })
    })
}

async fn execute_wait(
    service: &SessionService,
    caller_id: &SessionId,
    terminals: &Arc<TerminalManager>,
    request: WaitRequest,
    mut wait_interrupt: watch::Receiver<bool>,
    mut steer_wake: watch::Receiver<Option<SteerWake>>,
    cancellation: CancellationToken,
) -> Result<WaitToolResponse, String> {
    let started = Instant::now();
    let deadline = tokio::time::Instant::now() + Duration::from_millis(request.timeout_ms.max(1));

    // Validate all requested targets upfront.
    let mut task_ids = Vec::with_capacity(request.tasks.len());
    for raw in &request.tasks {
        let id = TerminalId::parse(raw)?;
        terminals
            .check(&id)
            .await
            .map_err(|error| error.to_string())?;
        task_ids.push(id);
    }
    let mut agent_ids = Vec::with_capacity(request.agents.len());
    for raw in &request.agents {
        let id = SessionId::parse(raw.clone()).map_err(|error| error.to_string())?;
        service
            .inspect_subagent(caller_id, &id, false)
            .await
            .map_err(|error| error.to_string())?;
        agent_ids.push(id);
    }
    if !request.rounds.is_empty() {
        let initial_contacts = service
            .round_contacts(&request.rounds, false)
            .await
            .map_err(|error| error.to_string())?;
        for round_id in &request.rounds {
            if !initial_contacts
                .rounds
                .iter()
                .any(|r| r.id == *round_id && r.requester == *caller_id)
            {
                return Err(format!("A2A round not found for this session: {round_id}"));
            }
        }
    }

    let hub = service.collab_hub();
    let _agent_guard = hub.begin_wait(agent_ids.clone());
    let has_targets = !task_ids.is_empty() || !agent_ids.is_empty() || !request.rounds.is_empty();
    let mut last_steer_seq = steer_wake.borrow().as_ref().map(|w| w.seq).unwrap_or(0);

    // Track task exits via concurrent `wait_until_exit` futures so we never poll.
    let mut settled_tasks: HashMap<String, TerminalSnapshot> = HashMap::new();
    let mut pending_tasks = FuturesUnordered::new();
    for id in &task_ids {
        let snap = terminals
            .check(id)
            .await
            .map_err(|error| error.to_string())?;
        if snap.status != "running" {
            settled_tasks.insert(id.as_str().to_string(), snap);
        } else {
            let tm = terminals.clone();
            let id_clone = id.clone();
            pending_tasks.push(async move {
                let res = tm.wait_until_exit(&id_clone).await;
                (id_clone, res)
            });
        }
    }

    let wake_reason = loop {
        if has_targets
            && targets_ready(
                service,
                caller_id,
                &task_ids,
                &settled_tasks,
                &agent_ids,
                &request.rounds,
                request.mode,
            )
            .await?
        {
            break "settled";
        }
        if *wait_interrupt.borrow() {
            break "user_steer";
        }
        if cancellation.is_cancelled() {
            break "cancelled";
        }
        if let Some(wake) = steer_wake.borrow().clone()
            && wake.seq > last_steer_seq
        {
            last_steer_seq = wake.seq;
            if let Some(reason) = unexpected_steer_reason(&wake.kind, &request) {
                break reason;
            }
        }

        let hub_notified = hub.notified();
        tokio::pin!(hub_notified);
        hub_notified.as_mut().enable();
        if has_targets
            && targets_ready(
                service,
                caller_id,
                &task_ids,
                &settled_tasks,
                &agent_ids,
                &request.rounds,
                request.mode,
            )
            .await?
        {
            break "settled";
        }

        tokio::select! {
            biased;
            _ = cancellation.cancelled() => break "cancelled",
            changed = wait_interrupt.wait_for(|v| *v) => {
                if changed.is_ok() {
                    break "user_steer";
                }
            }
            changed = steer_wake.changed() => {
                if changed.is_ok()
                    && let Some(wake) = steer_wake.borrow().clone()
                    && wake.seq > last_steer_seq
                {
                    last_steer_seq = wake.seq;
                    if let Some(reason) = unexpected_steer_reason(&wake.kind, &request) {
                        break reason;
                    }
                }
            }
            Some((id, res)) = pending_tasks.next(), if !pending_tasks.is_empty() => {
                if let Ok(snap) = res {
                    settled_tasks.insert(id.as_str().to_string(), snap);
                }
            }
            _ = &mut hub_notified => {}
            _ = tokio::time::sleep_until(deadline) => break "timeout",
        }
    };

    // Collect final snapshots for all requested targets.
    let mut task_values = Vec::with_capacity(task_ids.len());
    for id in &task_ids {
        let snap = if let Some(done) = settled_tasks.remove(id.as_str()) {
            done
        } else {
            terminals
                .check(id)
                .await
                .map_err(|error| error.to_string())?
        };
        task_values.push(json!({
            "task_id": snap.terminal_id.as_str(),
            "summary": snap.summary,
            "status": snap.status,
            "exit_code": snap.exit_code,
            "output": snap.output,
        }));
    }

    let mut agent_values = Vec::with_capacity(agent_ids.len());
    for id in &agent_ids {
        let snap = service
            .inspect_subagent(caller_id, id, true)
            .await
            .map_err(|error| error.to_string())?;
        agent_values.push(json!({
            "agent_id": snap.agent_id.as_str(),
            "title": snap.title,
            "status": snap.status.as_str(),
            "answer": snap.answer,
            "error": snap.error,
        }));
    }

    if !request.rounds.is_empty() {
        let _ = service.pump_contacts().await;
    }
    let final_contacts = service
        .round_contacts(&request.rounds, true)
        .await
        .map_err(|error| error.to_string())?;
    let mut round_values = Vec::with_capacity(request.rounds.len());
    for round_id in &request.rounds {
        if let Some(round) = final_contacts.rounds.iter().find(|r| r.id == *round_id) {
            let reply_text = final_contacts
                .inbox
                .iter()
                .rev()
                .find(|m| {
                    m.round_id == *round_id
                        && m.target == *caller_id
                        && matches!(
                            m.relay.kind,
                            SessionRelayKind::Result | SessionRelayKind::SystemStatus
                        )
                })
                .map(|m| crate::a2a::content_plain_text(&m.content));
            round_values.push(json!({
                "round_id": round.id,
                "to": round.responder.as_str(),
                "status": round.outcome.as_deref().unwrap_or("waiting"),
                "reply": reply_text,
            }));
        }
    }

    let elapsed_ms = started.elapsed().as_millis() as u64;
    let current_time = crate::persistent::timestamp(chrono::Utc::now());
    let mut lines = vec![format!(
        "rest finished wake_reason={wake_reason} elapsed_ms={elapsed_ms} current_time={current_time}"
    )];
    for t in &task_values {
        lines.push(format!(
            "- task {} status={} exit_code={}",
            t["task_id"].as_str().unwrap_or(""),
            t["status"].as_str().unwrap_or(""),
            t["exit_code"]
        ));
        if let Some(out) = t["output"].as_str().filter(|s| !s.is_empty()) {
            lines.push(out.to_string());
        }
    }
    for a in &agent_values {
        lines.push(format!(
            "- agent {} ({}) status={}",
            a["agent_id"].as_str().unwrap_or(""),
            a["title"].as_str().unwrap_or(""),
            a["status"].as_str().unwrap_or("")
        ));
        if let Some(ans) = a["answer"].as_str().filter(|s| !s.is_empty()) {
            lines.push(ans.to_string());
        }
        if let Some(err) = a["error"].as_str().filter(|s| !s.is_empty()) {
            lines.push(format!("error: {err}"));
        }
    }
    for r in &round_values {
        lines.push(format!(
            "- round {} to={} status={}",
            r["round_id"].as_str().unwrap_or(""),
            r["to"].as_str().unwrap_or(""),
            r["status"].as_str().unwrap_or("")
        ));
        if let Some(rep) = r["reply"].as_str().filter(|s| !s.is_empty()) {
            lines.push(rep.to_string());
        }
    }

    Ok(WaitToolResponse {
        output: json!({
            "tool": "rest",
            "current_time": current_time,
            "kind": "other",
            "status": "completed",
            "wake_reason": wake_reason,
            "elapsed_ms": elapsed_ms,
            "tasks": task_values,
            "agents": agent_values,
            "rounds": round_values,
        }),
        model: lines.join("\n"),
    })
}

fn unexpected_steer_reason(kind: &SteerWakeKind, request: &WaitRequest) -> Option<&'static str> {
    match kind {
        SteerWakeKind::UserSteer => Some("user_steer"),
        SteerWakeKind::BackgroundTaskExited { task_id } => {
            if request.tasks.iter().any(|t| t == task_id) {
                None
            } else {
                Some("background_task_exited")
            }
        }
        SteerWakeKind::AgentInbox { round_id } => {
            if let Some(rid) = round_id
                && request.rounds.iter().any(|r| r == rid)
            {
                None
            } else {
                Some("agent_inbox")
            }
        }
    }
}

async fn targets_ready(
    service: &SessionService,
    caller_id: &SessionId,
    task_ids: &[TerminalId],
    settled_tasks: &HashMap<String, TerminalSnapshot>,
    agent_ids: &[SessionId],
    round_ids: &[String],
    mode: WaitMode,
) -> Result<bool, String> {
    let mut total = 0usize;
    let mut settled = 0usize;
    let mut any_failed = false;

    for id in task_ids {
        total += 1;
        if let Some(snap) = settled_tasks.get(id.as_str()) {
            settled += 1;
            if snap.status != "completed" {
                any_failed = true;
            }
        }
    }

    for id in agent_ids {
        total += 1;
        let snap = service
            .inspect_subagent(caller_id, id, false)
            .await
            .map_err(|error| error.to_string())?;
        if snap.status.is_settled() {
            settled += 1;
            if snap.status.is_failure() {
                any_failed = true;
            }
        }
    }

    if !round_ids.is_empty() {
        let contacts = service
            .round_contacts(round_ids, false)
            .await
            .map_err(|error| error.to_string())?;
        for rid in round_ids {
            total += 1;
            if let Some(round) = contacts.rounds.iter().find(|r| r.id == *rid)
                && let Some(outcome) = &round.outcome
            {
                settled += 1;
                if outcome != "replied" {
                    any_failed = true;
                }
            }
        }
    }

    if total == 0 {
        return Ok(false);
    }
    if any_failed {
        return Ok(true);
    }
    match mode {
        WaitMode::Any => Ok(settled > 0),
        WaitMode::All => Ok(settled == total),
    }
}
