//! Session service lifecycle, persistence, and loaded-session orchestration.

mod a2a_subagent;
mod btw;
pub use btw::BtwQuestion;
mod fork_edit;
mod model_runtime;
mod suggestions;

use std::collections::{HashMap, HashSet};
use std::future::Future;
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::{Arc, RwLock, Weak};

use dwo_context::{ContextManager, MessageContent, SystemPromptBuilder};
use dwo_model_client::{ConfiguredModelClient, ModelClient};
use dwo_tools::{
    ConfirmationDecision, FileEditManager, ToolManager, ToolPolicyEngine, ToolProfile,
};
use tokio::sync::Mutex;

use crate::TurnId;
use crate::error::SessionServiceError;
use crate::events::{
    ClientTranscriptEvent, RuntimePhase, SessionEventPayload, SessionNotification, SessionRelay,
    SessionRuntimeSummary, SessionStatusSnapshot, SessionUsageSnapshot, SessionView,
};
use crate::profile::LoadedAgentProfile;
use crate::session::{EndpointId, PromptAccepted, SessionActorDependencies, SessionHandle};
use crate::session_record::{
    SessionConfigUpdate, SessionId, SessionRecord, SessionUpdate, SessionWorkspace,
    title_from_user_content,
};
use crate::storage::SqliteSessionRepository;

pub use fork_edit::{EditPrompt, NewSession};
pub use model_runtime::PreparedProfile;

use fork_edit::normalize_prompt_images;
use model_runtime::ModelRuntime;

#[cfg(test)]
use {
    crate::events::SessionTurnSummary,
    crate::session_record::SessionLlmSettings,
    async_trait::async_trait,
    dwo_context::ContentBlock,
    dwo_model_client::{
        ModelClientError, ModelLimits, ModelReply, ModelSelection, ModelStreamEvent,
    },
    dwo_tools::SessionMode,
    suggestions::{is_latest_completed_turn, next_input_context},
    tokio::sync::mpsc,
    tokio_util::sync::CancellationToken,
};

pub type WorkspaceResolver =
    Arc<dyn Fn(&SessionId, &SessionWorkspace) -> anyhow::Result<PathBuf> + Send + Sync>;
pub type SessionDeletionHook = Arc<dyn Fn(&SessionId, &SessionWorkspace) + Send + Sync>;

pub type WorkspaceRepairer = Arc<
    dyn Fn(
            SessionId,
        ) -> Pin<
            Box<dyn Future<Output = anyhow::Result<Option<(SessionWorkspace, PathBuf)>>> + Send>,
        > + Send
        + Sync,
>;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SessionListQuery {
    pub cursor: Option<usize>,
    pub limit: Option<usize>,
    pub parent_session_id: Option<SessionId>,
    pub roots_only: bool,
    /// 只要 fork 出来的会话（`forked_from` 有值）。
    pub forked_only: bool,
    /// 活跃 + 归档一起列（`--all`）。服务端的 `archived` 是「只看归档」，两回事。
    pub include_archived: bool,
    pub cwd: Option<PathBuf>,
    /// Return archived sessions instead of active sessions.
    pub archived: bool,
}

impl SessionListQuery {
    pub fn new(cursor: Option<usize>, limit: Option<usize>) -> Self {
        Self {
            cursor,
            limit,
            parent_session_id: None,
            roots_only: false,
            forked_only: false,
            include_archived: false,
            cwd: None,
            archived: false,
        }
    }

    fn page_size(&self) -> usize {
        self.limit.unwrap_or(100).clamp(1, 500)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionListItem {
    pub session_id: SessionId,
    pub cwd: PathBuf,
    pub title: String,
    #[serde(default)]
    pub created_at: u64,
    pub updated_at: u64,
    pub status: RuntimePhase,
    pub model: String,
    pub reasoning: Option<String>,
    pub policy: dwo_tools::SessionMode,
    #[serde(default)]
    pub persistent: bool,
    /// 父会话（agent 跑出来的子会话）；`session list --sub` 靠它缩进。
    pub parent_session_id: Option<SessionId>,
    /// fork 来源（`session prompt --from X`）；`session list --forked` 靠它筛。
    pub forked_from: Option<SessionId>,
    /// 最后一个终态回合结束的毫秒时间戳；没跑完过回合（或老会话记录）是
    /// `None`，客户端可以退回 `updated_at`。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_turn_finished_at_ms: Option<u64>,
    /// 最后一条终态回合的结果；客户端据此决定行尾状态点的颜色
    /// （completed → 蓝，failed → 红）。下一轮开始时由 `status` 变 running 覆盖。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_turn_status: Option<crate::TerminalTurnStatus>,
    #[serde(default)]
    pub has_conversation: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_user_preview: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_answer_preview: Option<String>,
    #[serde(default)]
    pub loaded: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub active_turn_id: Option<crate::TurnId>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_approval: Option<crate::PendingApprovalSummary>,
    /// Compact inventory only. The questions stay in the session snapshot.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_questionnaire_id: Option<crate::QuestionnaireId>,
}

#[derive(Debug, Clone)]
pub struct SessionViewOptions {
    pub turns: usize,
    pub spine_limit: usize,
    pub after_turn_id: Option<TurnId>,
    pub since_seq: Option<u64>,
}

impl Default for SessionViewOptions {
    fn default() -> Self {
        Self {
            turns: 3,
            spine_limit: crate::DEFAULT_SPINE_PAGE_TURNS,
            after_turn_id: None,
            since_seq: None,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionListPage {
    pub sessions: Vec<SessionListItem>,
    pub next_cursor: Option<usize>,
}

#[derive(Clone)]
pub struct SessionService(Arc<SessionServiceInner>);

impl std::ops::Deref for SessionService {
    type Target = SessionServiceInner;

    fn deref(&self) -> &Self::Target {
        &self.0
    }
}

pub struct SessionServiceInner {
    repository: Arc<SqliteSessionRepository>,
    model: Arc<ModelRuntime>,
    auxiliary: Arc<RwLock<crate::session::AuxiliaryModels>>,
    policy: Arc<ToolPolicyEngine>,
    file_edit: Arc<FileEditManager>,
    profile_root: PathBuf,
    external_skill_dirs: Arc<RwLock<Vec<PathBuf>>>,
    disabled_skills: Arc<RwLock<HashSet<String>>>,
    changes: tokio::sync::broadcast::Sender<SessionId>,
    /// Daemon-wide, human-facing events (`TurnCompleted`, permission,
    /// questionnaire). Used by desktop notifications and channel push.
    notices: tokio::sync::broadcast::Sender<crate::events::SessionEventNotice>,
    loaded: Mutex<LoadedSessionRegistry>,
    event_hubs: Mutex<HashMap<SessionId, Weak<crate::events::SessionEventHub>>>,
    session_locks: Mutex<HashMap<SessionId, Arc<Mutex<()>>>>,
    mutation_locks: Mutex<HashMap<SessionId, Arc<Mutex<()>>>>,
    btw_requests:
        std::sync::Mutex<HashMap<(SessionId, String), tokio_util::sync::CancellationToken>>,
    workspace_resolver: WorkspaceResolver,
    deletion_hook: RwLock<Option<SessionDeletionHook>>,
    workspace_repairer: RwLock<Option<WorkspaceRepairer>>,
    collab: Arc<crate::collab::CollabHub>,
}

/// Non-owning handle back to [`SessionService`] held by session actors and tool
/// closures so running actors never form a reference cycle with `loaded`.
#[derive(Clone)]
pub(crate) struct ServiceRef(Weak<SessionServiceInner>);

impl ServiceRef {
    pub(crate) fn upgrade(&self) -> Option<SessionService> {
        self.0.upgrade().map(SessionService)
    }
}

#[derive(Default)]
struct LoadedSessionRegistry {
    handles: HashMap<SessionId, Arc<SessionHandle>>,
    deleting: HashSet<SessionId>,
}

impl SessionService {
    pub async fn count(&self) -> Result<usize, SessionServiceError> {
        Ok(self.repository.count().await?)
    }

    pub fn subscribe_changes(&self) -> tokio::sync::broadcast::Receiver<SessionId> {
        self.changes.subscribe()
    }

    pub fn subscribe_notices(
        &self,
    ) -> tokio::sync::broadcast::Receiver<crate::events::SessionEventNotice> {
        self.notices.subscribe()
    }

    pub fn notify_changed(&self, id: &SessionId) {
        let _ = self.changes.send(id.clone());
    }

    /// Look up the registered root without loading a session actor or following
    /// newly inserted links. File readers must verify the path when opening it.
    pub async fn active_workspace_root(
        &self,
        id: &SessionId,
    ) -> Result<PathBuf, SessionServiceError> {
        let header = self
            .repository
            .active_headers_by_id(vec![id.clone()])
            .await?
            .pop()
            .filter(|header| header.info.id == *id)
            .ok_or_else(|| SessionServiceError::SessionNotFound(id.clone()))?;
        if self.loaded.lock().await.deleting.contains(id) {
            return Err(SessionServiceError::SessionNotFound(id.clone()));
        }
        Ok((self.workspace_resolver)(id, &header.info.workspace)?)
    }

    /// Session-wide deliverables, newest first. This does not grant access to
    /// the files. The download operation still checks each path and its scope.
    pub async fn session_artifacts(
        &self,
        id: &SessionId,
    ) -> Result<(PathBuf, Vec<String>), SessionServiceError> {
        let root = self.active_workspace_root(id).await?;
        let paths = self.repository.session_artifacts(id, root.clone()).await?;
        Ok((root, paths))
    }

    pub async fn genui_list(
        &self,
        id: &SessionId,
        before: Option<i64>,
        page_id: Option<String>,
    ) -> anyhow::Result<crate::GenUiList> {
        self.ensure_active(id).await?;
        self.repository.genui_list(id, before, page_id).await
    }

    pub async fn genui_manage(
        &self,
        id: &SessionId,
        command: crate::GenUiCommand,
    ) -> anyhow::Result<crate::GenUiResult> {
        self.ensure_active(id).await?;
        self.repository.genui_manage(id, command).await
    }

    pub async fn openui_views(
        &self,
        id: &SessionId,
        before: Option<(i64, i64)>,
        message: Option<String>,
    ) -> anyhow::Result<crate::OpenUiPage> {
        self.ensure_active(id).await?;
        self.repository.openui_views(id, before, message).await
    }

    pub async fn update_openui(
        &self,
        id: &SessionId,
        patch: crate::OpenUiPatch,
    ) -> anyhow::Result<crate::OpenUiUpdate> {
        self.ensure_active(id).await?;
        self.repository.update_openui(id, patch).await
    }

    pub async fn has_prompt_resource_link(
        &self,
        id: &SessionId,
        uri: String,
    ) -> Result<bool, SessionServiceError> {
        Ok(self.repository.has_prompt_resource_link(id, uri).await?)
    }

    /// Read only the header. No actor, model context or transcript is loaded.
    pub async fn watch_progress(
        &self,
        id: &SessionId,
    ) -> Result<crate::SessionProgressWatch, SessionServiceError> {
        let hub = self.event_hub(id).await?;
        let generation = hub.progress.generation();
        let header = self
            .repository
            .active_headers_by_id(vec![id.clone()])
            .await?
            .pop()
            .ok_or_else(|| SessionServiceError::SessionNotFound(id.clone()))?;
        let size = self
            .model
            .model_limits(&header.llm.model)
            .map(|limits| limits.context_window_tokens)
            .unwrap_or_default();
        Ok(crate::SessionProgressWatch::new(
            hub, generation, &header, size,
        ))
    }

    async fn end_progress(&self, id: &SessionId) {
        if let Some(hub) = self.event_hubs.lock().await.get(id).and_then(Weak::upgrade) {
            hub.progress.removed();
        }
    }

    async fn event_hub(
        &self,
        id: &SessionId,
    ) -> Result<Arc<crate::events::SessionEventHub>, SessionServiceError> {
        if let Some(hub) = self.event_hubs.lock().await.get(id).and_then(Weak::upgrade) {
            return Ok(hub);
        }
        // Repository I/O for one session must not hold the registry for all
        // sessions. Recheck after the await in case another caller won the race.
        let seq = self.repository.event_sequence(id).await?;
        let mut hubs = self.event_hubs.lock().await;
        hubs.retain(|_, hub| hub.strong_count() > 0);
        if let Some(hub) = hubs.get(id).and_then(Weak::upgrade) {
            return Ok(hub);
        }
        let hub = Arc::new(crate::events::SessionEventHub::new(
            self.changes.clone(),
            Some(self.notices.clone()),
            self.repository.clone(),
            seq,
        ));
        hubs.insert(id.clone(), Arc::downgrade(&hub));
        Ok(hub)
    }

    async fn loaded_handle(&self, id: &SessionId) -> Option<Arc<SessionHandle>> {
        self.loaded
            .lock()
            .await
            .handles
            .get(id)
            .filter(|handle| !handle.is_terminated())
            .cloned()
    }

    async fn load_header_for_update(
        &self,
        id: &SessionId,
    ) -> Result<crate::SessionHeader, SessionServiceError> {
        self.repository
            .load_header(id)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(id.clone()))
    }

    pub fn from_profile(
        repository: Arc<SqliteSessionRepository>,
        profile: LoadedAgentProfile,
        workspace_resolver: WorkspaceResolver,
    ) -> Result<Self, SessionServiceError> {
        let model = ConfiguredModelClient::from_resolved(profile.models.clone())
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
        Ok(Self(Arc::new(SessionServiceInner {
            repository,
            model: Arc::new(ModelRuntime::from_configured(model)),
            auxiliary: Arc::new(RwLock::new(crate::session::AuxiliaryModels::from_config(
                &profile.config.model,
            ))),
            policy: Arc::new(ToolPolicyEngine::new()),
            file_edit: Arc::new(FileEditManager::new()),
            profile_root: profile.root,
            external_skill_dirs: Arc::new(RwLock::new(profile.external_skill_dirs)),
            disabled_skills: Arc::new(RwLock::new(profile.disabled_skills)),
            changes: tokio::sync::broadcast::channel(64).0,
            notices: tokio::sync::broadcast::channel(64).0,
            loaded: Mutex::new(LoadedSessionRegistry::default()),
            event_hubs: Mutex::new(HashMap::new()),
            session_locks: Mutex::new(HashMap::new()),
            mutation_locks: Mutex::new(HashMap::new()),
            btw_requests: Default::default(),
            workspace_resolver,
            deletion_hook: RwLock::new(None),
            workspace_repairer: RwLock::new(None),
            collab: Arc::new(crate::collab::CollabHub::default()),
        })))
    }

    pub(crate) fn weak_ref(&self) -> ServiceRef {
        ServiceRef(Arc::downgrade(&self.0))
    }

    pub(crate) fn collab_hub(&self) -> &Arc<crate::collab::CollabHub> {
        &self.collab
    }

    pub fn set_deletion_hook(&self, hook: SessionDeletionHook) {
        *self
            .deletion_hook
            .write()
            .expect("session deletion hook lock poisoned") = Some(hook);
    }

    pub fn set_workspace_repairer(&self, repairer: WorkspaceRepairer) {
        *self
            .workspace_repairer
            .write()
            .expect("session workspace repairer lock poisoned") = Some(repairer);
    }

    pub async fn load(&self, id: &SessionId) -> Result<Arc<SessionHandle>, SessionServiceError> {
        let session_lock = {
            self.session_locks
                .lock()
                .await
                .entry(id.clone())
                .or_insert_with(|| Arc::new(Mutex::new(())))
                .clone()
        };
        let _session = session_lock.lock().await;
        {
            let loaded = self.loaded.lock().await;
            if loaded.deleting.contains(id) {
                return Err(SessionServiceError::SessionDeleting(id.clone()));
            }
            if let Some(handle) = loaded.handles.get(id).cloned()
                && !handle.is_terminated()
            {
                handle.touch();
                return Ok(handle);
            }
        }
        let mut record = self
            .repository
            .load(id)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(id.clone()))?;
        let mut workspace_repaired = false;
        let cwd = match self.resolve_workspace(&record.info.id, &record.info.workspace) {
            Ok(cwd) => cwd,
            Err(error) => {
                tracing::warn!(
                    session_id = %record.info.id,
                    workspace = ?record.info.workspace,
                    error = %error,
                    "session workspace missing; repairing"
                );
                let repairer = self
                    .workspace_repairer
                    .read()
                    .expect("session workspace repairer lock poisoned")
                    .clone();
                // A failed repair must not block this load: serve it from a managed
                // directory while keeping the record pointing at the project so the
                // next load retries the repair.
                enum Repair {
                    Rebound(SessionWorkspace, PathBuf),
                    Unavailable,
                    Failed,
                }
                let repair = match repairer {
                    Some(repairer) => match repairer(record.info.id.clone()).await {
                        Ok(Some((workspace, path))) => Repair::Rebound(workspace, path),
                        Ok(None) => Repair::Unavailable,
                        Err(error) => {
                            tracing::warn!(
                                session_id = %record.info.id,
                                error = %error,
                                "workspace repair failed; serving a managed workspace and \
                                 retrying on the next load"
                            );
                            Repair::Failed
                        }
                    },
                    None => Repair::Unavailable,
                };
                match repair {
                    Repair::Rebound(workspace, path) => {
                        workspace_repaired = record.info.workspace != workspace;
                        record.info.workspace = workspace;
                        std::fs::canonicalize(&path).map_err(anyhow::Error::from)?
                    }
                    Repair::Unavailable => {
                        workspace_repaired =
                            !matches!(&record.info.workspace, SessionWorkspace::Managed);
                        record.info.workspace = SessionWorkspace::Managed;
                        self.repair_workspace(&record.info.id).await?
                    }
                    Repair::Failed => self.repair_workspace(&record.info.id).await?,
                }
            }
        };
        record.info.cwd = cwd;
        let transcript = self.repository.load_transcript_tail(id, 3).await?;
        let is_root = record.info.parent_session_id.is_none();
        let prompt_builder = self.prompt_builder(
            &record.info.id,
            record.info.cwd.clone(),
            is_root,
            record.info.readonly,
        );
        let mut record_changed = repair_empty_title(&mut record, &transcript) || workspace_repaired;
        let rebuilt_prompt = crate::persistent::reload_builder(
            &prompt_builder,
            &record.context,
            record.info.persistent,
        )
        .rebuild()
        .map_err(anyhow::Error::from)?;
        if *record.context.system_prompt != rebuilt_prompt {
            let mut context = ContextManager::new(std::mem::take(&mut record.context));
            context.replace_system_prompt(rebuilt_prompt);
            record.context = context.into_context();
            record_changed = true;
        }
        let tool_profile = if is_root {
            ToolProfile::Root
        } else {
            ToolProfile::Subagent {
                readonly: record.info.readonly,
            }
        };
        let tools = Arc::new(ToolManager::new_with_profile(
            record.info.cwd.clone(),
            self.policy.clone(),
            self.file_edit.clone(),
            [("DWO_SESSION_ID".to_string(), record.info.id.to_string())],
            tool_profile,
        )?);
        let previous_model = record
            .context
            .usage
            .last_model
            .clone()
            .unwrap_or_else(|| record.llm.model.clone());
        record_changed |= crate::session::normalize_context_for_model(
            self.model.as_ref(),
            tools.as_ref(),
            &mut record,
            &previous_model,
        )?;
        if record_changed {
            self.repository.save(&record).await?;
        }
        let events = self.event_hub(id).await?;
        let mut loaded = self.loaded.lock().await;
        if loaded.deleting.contains(id) {
            return Err(SessionServiceError::SessionDeleting(id.clone()));
        }
        if let Some(handle) = loaded.handles.get(id).cloned() {
            if !handle.is_terminated() {
                return Ok(handle);
            }
            loaded.handles.remove(id);
        }
        let handle = crate::session::SessionActor::spawn(
            record,
            transcript,
            SessionActorDependencies {
                events,
                repository: self.repository.clone(),
                model: self.model.clone(),
                auxiliary: self.auxiliary.clone(),
                tools,
                prompt_builder,
                collab: self.collab.clone(),
                service: Some(self.weak_ref()),
            },
        );
        loaded.handles.insert(id.clone(), handle.clone());
        handle.touch();
        Ok(handle)
    }

    pub async fn list(
        &self,
        query: SessionListQuery,
    ) -> Result<SessionListPage, SessionServiceError> {
        self.list_filtered(query, None, false).await
    }

    /// A targeted response must fit on one page: missing IDs are removals.
    pub async fn list_compact(
        &self,
        query: SessionListQuery,
        ids: Option<Vec<SessionId>>,
    ) -> Result<SessionListPage, SessionServiceError> {
        if let Some(ids) = &ids
            && (!(1..=64).contains(&ids.len())
                || query.archived
                || query.include_archived
                || query.cursor.unwrap_or(0) != 0
                || query.page_size() < ids.len())
        {
            return Err(SessionServiceError::InvalidConfig(
                "sessionIds requires 1–64 active IDs and a single page".into(),
            ));
        }
        self.list_filtered(query, ids, true).await
    }

    async fn list_filtered(
        &self,
        query: SessionListQuery,
        ids: Option<Vec<SessionId>>,
        compact: bool,
    ) -> Result<SessionListPage, SessionServiceError> {
        let deleting = self.loaded.lock().await.deleting.clone();
        let mut headers = if let Some(ids) = ids {
            self.repository.active_headers_by_id(ids).await?
        } else if query.archived {
            self.repository.list_archived_headers().await?
        } else if query.include_archived {
            // `--all`：活跃的在前，归档的接在后面。
            let mut both = self.repository.list_headers().await?;
            both.extend(self.repository.list_archived_headers().await?);
            both.sort_by_key(|header| std::cmp::Reverse(header.info.updated_at_ms));
            both
        } else {
            self.repository.list_headers().await?
        };
        for header in &mut headers {
            header.info.cwd =
                self.resolve_workspace_lossy(&header.info.id, &header.info.workspace)?;
        }
        headers.retain(|header| !deleting.contains(&header.info.id));
        if let Some(parent) = &query.parent_session_id {
            headers.retain(|header| header.info.parent_session_id.as_ref() == Some(parent));
        } else if query.roots_only {
            headers.retain(|header| header.info.parent_session_id.is_none());
        }
        if query.forked_only {
            headers.retain(|header| header.info.forked_from.is_some());
        }
        if let Some(cwd) = &query.cwd {
            headers.retain(|header| &header.info.cwd == cwd);
        }
        let total = headers.len();
        let offset = query.cursor.unwrap_or(0).min(headers.len());
        let limit = query.page_size();
        let end = offset.saturating_add(limit).min(total);
        let mut sessions = Vec::with_capacity(end.saturating_sub(offset));
        let loaded = self.loaded.lock().await.handles.clone();
        for header in headers.into_iter().skip(offset).take(limit) {
            let handle = loaded
                .get(&header.info.id)
                .filter(|handle| !handle.is_terminated());
            let runtime = match handle {
                Some(handle) => handle.runtime_summary(),
                None => SessionRuntimeSummary {
                    phase: RuntimePhase::Idle,
                    active_turn_id: None,
                    pending_approval: None,
                },
            };
            sessions.push(SessionListItem {
                session_id: header.info.id,
                cwd: header.info.cwd,
                title: header.info.title,
                created_at: header.info.created_at_ms,
                updated_at: header.info.updated_at_ms,
                status: runtime.phase,
                model: header.llm.model,
                reasoning: header.llm.reasoning,
                policy: header.info.mode,
                persistent: header.info.persistent,
                parent_session_id: header.info.parent_session_id.clone(),
                forked_from: header.info.forked_from.clone(),
                last_turn_finished_at_ms: header.info.last_turn_finished_at_ms,
                last_turn_status: header.info.last_turn_status,
                has_conversation: header.has_conversation,
                last_user_preview: header.info.last_user_preview.filter(|_| !compact),
                last_answer_preview: header.info.last_answer_preview.filter(|_| !compact),
                loaded: handle.is_some(),
                active_turn_id: runtime.active_turn_id,
                pending_approval: runtime.pending_approval,
                pending_questionnaire_id: header
                    .pending_questionnaire
                    .filter(|_| compact)
                    .map(|questionnaire| questionnaire.id),
            });
        }
        Ok(SessionListPage {
            sessions,
            next_cursor: (end < total).then_some(end),
        })
    }

    pub async fn status(
        &self,
        id: &SessionId,
    ) -> Result<SessionStatusSnapshot, SessionServiceError> {
        let mut record = self
            .repository
            .load_header(id)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(id.clone()))?;
        record.info.cwd = self.resolve_workspace_lossy(id, &record.info.workspace)?;
        let handle = {
            let loaded = self.loaded.lock().await;
            loaded
                .handles
                .get(id)
                .filter(|handle| !handle.is_terminated())
                .cloned()
        };
        let runtime = match handle {
            Some(handle) => handle.runtime_summary(),
            None => SessionRuntimeSummary {
                phase: RuntimePhase::Idle,
                active_turn_id: None,
                pending_approval: None,
            },
        };
        let limits = self.model.model_limits(&record.llm.model).ok();
        let usage = crate::events::SessionUsageSnapshot {
            used: record.current_tokens,
            size: limits
                .as_ref()
                .map(|limits| limits.context_window_tokens)
                .unwrap_or(record.current_tokens),
            compact_soft_tokens: limits.as_ref().and_then(|limits| {
                limits
                    .compact_soft_trigger_tokens
                    .or(Some(limits.compact_trigger_tokens))
            }),
            last_request: record.last_request_usage,
        };
        let last_answer = record.info.last_answer_preview.clone();
        let last_turn_status = record.info.last_turn_status;
        let last_turn_finished_at_ms = record.info.last_turn_finished_at_ms;
        Ok(SessionStatusSnapshot {
            last_answer,
            last_turn_status,
            last_turn_finished_at_ms,
            record,
            usage,
            phase: runtime.phase,
            active_turn_id: runtime.active_turn_id,
        })
    }

    /// Passive session view. It reads only the persisted header, turn index and
    /// a bounded transcript window. A cold session never creates an actor.
    pub async fn view(
        &self,
        id: &SessionId,
        turns: usize,
    ) -> Result<SessionView, SessionServiceError> {
        self.view_with_options(
            id,
            SessionViewOptions {
                turns,
                ..SessionViewOptions::default()
            },
        )
        .await
    }

    pub async fn view_with_options(
        &self,
        id: &SessionId,
        options: SessionViewOptions,
    ) -> Result<SessionView, SessionServiceError> {
        self.build_view(id, options, true).await
    }

    async fn build_view(
        &self,
        id: &SessionId,
        options: SessionViewOptions,
        include_turn_index: bool,
    ) -> Result<SessionView, SessionServiceError> {
        let mut header = self
            .repository
            .load_header(id)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(id.clone()))?;
        header.info.cwd = self.resolve_workspace_lossy(id, &header.info.workspace)?;
        let turns = options.turns.min(3);
        let spine_limit = options.spine_limit.clamp(1, 200);
        let handle = self.loaded.lock().await.handles.get(id).cloned();
        let mut view = match handle.filter(|handle| !handle.is_terminated()) {
            Some(handle) => {
                let mut view = handle.view(turns).await?;
                view.record.has_conversation = header.has_conversation;
                view
            }
            None => {
                let seq = self.repository.event_sequence(id).await?;
                let limits = self.model.model_limits(&header.llm.model).ok();
                SessionView {
                    record: header.clone(),
                    turns: Vec::new(),
                    spine: Vec::new(),
                    has_more_spine: false,
                    spine_reset: false,
                    transcript: Vec::new(),
                    usage: SessionUsageSnapshot {
                        used: header.current_tokens,
                        size: limits
                            .as_ref()
                            .map(|limits| limits.context_window_tokens)
                            .unwrap_or(header.current_tokens),
                        compact_soft_tokens: limits.as_ref().and_then(|limits| {
                            limits
                                .compact_soft_trigger_tokens
                                .or(Some(limits.compact_trigger_tokens))
                        }),
                        last_request: header.last_request_usage,
                    },
                    phase: RuntimePhase::Idle,
                    active_turn_id: None,
                    loaded: false,
                    active_step: None,
                    pending_permission: None,
                    terminal_views: Vec::new(),
                    live_terminal_ids: Vec::new(),
                    seq,
                }
            }
        };
        if include_turn_index {
            view.turns = self.repository.list_turns(id).await?;
            let (spine, has_more, reset) = self
                .repository
                .query_turn_spines(
                    id,
                    options.after_turn_id.as_ref(),
                    None,
                    spine_limit,
                    options.since_seq,
                )
                .await?;
            view.spine = spine;
            view.has_more_spine = has_more;
            view.spine_reset = reset;
        }
        if !view.loaded {
            view.transcript = self.repository.load_transcript_tail(id, turns).await?;
        }
        Ok(view)
    }

    pub async fn spine_page(
        &self,
        id: &SessionId,
        before_turn_id: Option<&TurnId>,
        limit: usize,
    ) -> Result<crate::SessionSpinePage, SessionServiceError> {
        if self.repository.load_header(id).await?.is_none() {
            return Err(SessionServiceError::SessionNotFound(id.clone()));
        }
        if let Some(handle) = self.loaded_handle(id).await {
            let _ = handle.view(0).await?;
        }
        let (spine, has_more, _) = self
            .repository
            .query_turn_spines(id, None, before_turn_id, limit.clamp(1, 200), None)
            .await?;
        Ok(crate::SessionSpinePage { spine, has_more })
    }

    pub async fn events_since(
        &self,
        id: &SessionId,
        after_seq: u64,
        through_seq: u64,
        anchor_turn_id: Option<&TurnId>,
        max_events: usize,
    ) -> Result<Option<Vec<ClientTranscriptEvent>>, SessionServiceError> {
        if self.repository.load_header(id).await?.is_none() {
            return Err(SessionServiceError::SessionNotFound(id.clone()));
        }
        Ok(self
            .repository
            .read_events_since(id, after_seq, through_seq, anchor_turn_id, max_events)
            .await?)
    }

    pub async fn history(
        &self,
        id: &SessionId,
        turn_id: &crate::TurnId,
        radius: usize,
    ) -> Result<Vec<ClientTranscriptEvent>, SessionServiceError> {
        if self.repository.load_header(id).await?.is_none() {
            return Err(SessionServiceError::SessionNotFound(id.clone()));
        }
        Ok(self
            .repository
            .load_turn_window(id, turn_id, radius.min(4))
            .await?)
    }

    /// Searches the full persisted history of a session across prompts, agent
    /// answers (rendered Markdown text), and terminal summary titles.
    pub async fn search(
        &self,
        id: &SessionId,
        query: &crate::SessionSearchQuery,
    ) -> Result<crate::SessionSearchResult, SessionServiceError> {
        if self.repository.load_header(id).await?.is_none() {
            return Err(SessionServiceError::SessionNotFound(id.clone()));
        }
        if query.query.is_empty() {
            return Ok(crate::SessionSearchResult::default());
        }
        let events = self.repository.load_transcript_history(id).await?;
        Ok(crate::session_search::search_transcript_events(
            &events, query,
        ))
    }

    pub async fn watch(&self, id: &SessionId) -> Result<crate::SessionWatch, SessionServiceError> {
        self.watch_with_options(id, SessionViewOptions::default())
            .await
    }

    pub async fn watch_with_options(
        &self,
        id: &SessionId,
        options: SessionViewOptions,
    ) -> Result<crate::SessionWatch, SessionServiceError> {
        // Serialize view + subscription with activation, unload and metadata edits.
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        let session_lock = self
            .session_locks
            .lock()
            .await
            .entry(id.clone())
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone();
        let _session = session_lock.lock().await;
        let mut watch = if let Some(handle) = self.loaded_handle(id).await {
            handle.subscribe().await?
        } else {
            let hub = self.event_hub(id).await?;
            let source = hub.subscribe();
            let snapshot = self
                .repository
                .watch_view(id, options.turns.min(3))
                .await?
                .ok_or_else(|| SessionServiceError::SessionNotFound(id.clone()))?;
            let mut header = snapshot.header;
            header.info.cwd = self.resolve_workspace_lossy(id, &header.info.workspace)?;
            let limits = self.model.model_limits(&header.llm.model).ok();
            let usage = SessionUsageSnapshot {
                used: header.current_tokens,
                size: limits
                    .as_ref()
                    .map(|limits| limits.context_window_tokens)
                    .unwrap_or(header.current_tokens),
                compact_soft_tokens: limits.as_ref().and_then(|limits| {
                    limits
                        .compact_soft_trigger_tokens
                        .or(Some(limits.compact_trigger_tokens))
                }),
                last_request: header.last_request_usage,
            };
            let view = SessionView {
                record: header,
                turns: snapshot.turns,
                spine: Vec::new(),
                has_more_spine: false,
                spine_reset: false,
                transcript: snapshot.transcript,
                usage,
                phase: RuntimePhase::Idle,
                active_turn_id: None,
                loaded: false,
                active_step: None,
                pending_permission: None,
                terminal_views: Vec::new(),
                live_terminal_ids: Vec::new(),
                seq: snapshot.seq,
            };
            crate::events::watch_events(view, source, id.clone(), hub)
        };
        // Actor views intentionally contain only the bounded live transcript.
        // Restore the durable turn index here as well: cold watches get it from
        // `RepositoryView`, and a hot watch must not look like a session whose
        // history starts at the three-turn transcript tail.
        if watch.view.loaded {
            watch.view.turns = self.repository.list_turns(id).await?;
        }
        if options.spine_limit > 0 {
            let spine_limit = options.spine_limit.clamp(1, 200);
            let (spine, has_more, reset) = self
                .repository
                .query_turn_spines(
                    id,
                    options.after_turn_id.as_ref(),
                    None,
                    spine_limit,
                    options.since_seq,
                )
                .await?;
            watch.view.spine = spine;
            watch.view.has_more_spine = has_more;
            watch.view.spine_reset = reset;
        }
        Ok(watch)
    }

    pub async fn unload(&self, id: &SessionId) -> Result<(), SessionServiceError> {
        let handle = {
            let loaded = self.loaded.lock().await;
            if loaded.deleting.contains(id) {
                return Err(SessionServiceError::SessionDeleting(id.clone()));
            }
            loaded.handles.get(id).cloned()
        };
        let Some(handle) = handle else {
            return if self.repository.load_header(id).await?.is_some() {
                Ok(())
            } else {
                Err(SessionServiceError::SessionNotFound(id.clone()))
            };
        };
        if !handle.is_terminated() {
            handle.unload().await?;
        }
        let mut loaded = self.loaded.lock().await;
        if loaded
            .handles
            .get(id)
            .is_some_and(|current| Arc::ptr_eq(current, &handle))
        {
            loaded.handles.remove(id);
        }
        drop(loaded);
        self.repository.shrink_memory().await;
        crate::reclaim_os_heaps();
        Ok(())
    }

    pub async fn unload_idle(&self, idle_for: std::time::Duration) {
        let cutoff = current_time_ms().saturating_sub(idle_for.as_millis() as u64);
        let handles = {
            let mut loaded = self.loaded.lock().await;
            loaded.handles.retain(|_, handle| !handle.is_terminated());
            loaded.handles.clone()
        };
        for (id, handle) in handles {
            if handle.is_terminated() || handle.last_activity_ms() > cutoff {
                continue;
            }
            let mutation = self.mutation_lock(&id).await;
            let _mutation = mutation.lock().await;
            let lock = self
                .session_locks
                .lock()
                .await
                .entry(id.clone())
                .or_insert_with(|| Arc::new(Mutex::new(())))
                .clone();
            let _session = lock.lock().await;
            let current = self.loaded.lock().await.handles.get(&id).cloned();
            if !current.is_some_and(|current| Arc::ptr_eq(&current, &handle))
                || handle.is_terminated()
                || handle.last_activity_ms() > cutoff
            {
                continue;
            }
            if matches!(handle.unload_if_idle(cutoff).await, Ok(true)) {
                let mut loaded = self.loaded.lock().await;
                if loaded
                    .handles
                    .get(&id)
                    .is_some_and(|current| Arc::ptr_eq(current, &handle))
                {
                    loaded.handles.remove(&id);
                }
            }
        }
        self.prune_idle_locks().await;
        self.repository.shrink_memory().await;
        crate::reclaim_os_heaps();
    }

    async fn prune_idle_locks(&self) {
        self.session_locks
            .lock()
            .await
            .retain(|_, lock| Arc::strong_count(lock) > 1);
        self.mutation_locks
            .lock()
            .await
            .retain(|_, lock| Arc::strong_count(lock) > 1);
    }

    async fn mutation_lock(&self, id: &SessionId) -> Arc<Mutex<()>> {
        self.mutation_locks
            .lock()
            .await
            .entry(id.clone())
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone()
    }

    pub async fn ensure_active(&self, id: &SessionId) -> Result<(), SessionServiceError> {
        if self.repository.is_archived(id).await? {
            return Err(SessionServiceError::SessionArchived(id.clone()));
        }
        Ok(())
    }

    pub async fn archive(&self, id: &SessionId) -> Result<(), SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        if self.status(id).await?.phase != RuntimePhase::Idle {
            return Err(SessionServiceError::SessionBusy(id.clone()));
        }
        self.unload(id).await?;
        let archived = self.repository.archive(id).await?;
        if !archived {
            return Err(SessionServiceError::SessionNotFound(id.clone()));
        }
        self.end_progress(id).await;
        self.notify_changed(id);
        Ok(())
    }

    /// 把归档的会话恢复回活跃列表（`session.unarchive`）：文件搬回根目录，
    /// 下次用到时按需重新加载。
    pub async fn unarchive(&self, id: &SessionId) -> Result<(), SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        if !self.repository.unarchive(id).await? {
            return Err(SessionServiceError::SessionNotFound(id.clone()));
        }
        if let Some(hub) = self.event_hubs.lock().await.get(id).and_then(Weak::upgrade) {
            hub.progress.restore();
        }
        self.notify_changed(id);
        Ok(())
    }

    pub async fn is_archived(&self, id: &SessionId) -> Result<bool, SessionServiceError> {
        Ok(self.repository.is_archived(id).await?)
    }

    pub async fn session_storage_stats(
        &self,
    ) -> Result<Vec<crate::SessionStorageStat>, SessionServiceError> {
        Ok(self.repository.session_storage_stats().await?)
    }

    /// Cheap header-only variant used by `storage.summary`; it never scans the
    /// document/chunk tables.
    pub async fn session_storage_headers(
        &self,
    ) -> Result<Vec<crate::SessionStorageStat>, SessionServiceError> {
        Ok(self.repository.session_storage_headers().await?)
    }

    pub async fn database_storage_stats(
        &self,
    ) -> Result<crate::DatabaseStorageStats, SessionServiceError> {
        Ok(self.repository.database_storage_stats().await?)
    }

    pub async fn vacuum_database(
        &self,
    ) -> Result<crate::DatabaseVacuumResult, SessionServiceError> {
        Ok(self.repository.vacuum_database().await?)
    }

    pub async fn query_model_usage_daily(
        &self,
        from_date: &str,
        to_date: &str,
    ) -> Result<Vec<crate::ModelUsageDailyRow>, SessionServiceError> {
        Ok(self
            .repository
            .query_model_usage_daily(from_date, to_date)
            .await?)
    }

    /// Lightweight metadata lookup (session_id -> (title, archived)) for usage
    /// enrichment. Reads only session headers, never scanning document/chunk tables.
    pub async fn session_titles_map(
        &self,
    ) -> Result<HashMap<String, (String, bool)>, SessionServiceError> {
        let (active, archived) = tokio::try_join!(
            self.repository.list_headers(),
            self.repository.list_archived_headers(),
        )?;
        let mut map = HashMap::with_capacity(active.len() + archived.len());
        for header in active {
            map.insert(header.info.id.to_string(), (header.info.title, false));
        }
        for header in archived {
            map.insert(header.info.id.to_string(), (header.info.title, true));
        }
        Ok(map)
    }

    pub async fn record_model_usage_delta(
        &self,
        delta: crate::ModelUsageDelta,
    ) -> Result<(), SessionServiceError> {
        Ok(self.repository.record_model_usage(delta).await?)
    }

    pub async fn delete(&self, id: &SessionId) -> Result<(), SessionServiceError> {
        let mutation_lock = self.mutation_lock(id).await;
        let _mutation = mutation_lock.lock().await;
        self.delete_locked(id).await
    }

    async fn delete_locked(&self, id: &SessionId) -> Result<(), SessionServiceError> {
        let session_lock = {
            self.session_locks
                .lock()
                .await
                .entry(id.clone())
                .or_insert_with(|| Arc::new(Mutex::new(())))
                .clone()
        };
        let _session = session_lock.lock().await;
        let handle = {
            let mut loaded = self.loaded.lock().await;
            if !loaded.deleting.insert(id.clone()) {
                return Err(SessionServiceError::SessionDeleting(id.clone()));
            }
            loaded.handles.remove(id)
        };
        let was_loaded = handle.is_some();

        if let Some(handle) = handle
            && !handle.is_terminated()
            && let Err(error) = handle.unload().await
        {
            self.loaded.lock().await.deleting.remove(id);
            return Err(error);
        }

        let workspace = self
            .repository
            .load_header(id)
            .await?
            .map(|record| record.info.workspace);
        let deleted = self.repository.delete(id).await;
        self.loaded.lock().await.deleting.remove(id);
        let deleted = deleted?;
        if !was_loaded && !deleted {
            return Err(SessionServiceError::SessionNotFound(id.clone()));
        }
        if let (Some(hook), Some(workspace)) = (
            self.deletion_hook
                .read()
                .expect("session deletion hook lock poisoned")
                .as_ref(),
            workspace.as_ref(),
        ) {
            hook(id, workspace);
        }
        self.end_progress(id).await;
        self.notify_changed(id);
        Ok(())
    }

    pub async fn set_config(
        &self,
        id: &SessionId,
        update: SessionConfigUpdate,
    ) -> Result<(), SessionServiceError> {
        let mut fields = SessionUpdate::default();
        match update {
            SessionConfigUpdate::Mode(mode) => fields.mode = Some(mode),
            SessionConfigUpdate::Persistent(enabled) => fields.persistent = Some(enabled),
            SessionConfigUpdate::Model(model) => fields.model = Some(model),
            SessionConfigUpdate::Reasoning(reasoning) => fields.reasoning = Some(reasoning),
        }
        self.set(id, fields).await
    }

    pub async fn set_origin_account(
        &self,
        id: &SessionId,
        account_id: Option<String>,
    ) -> Result<(), SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        if let Some(handle) = self.loaded_handle(id).await {
            return handle.set_origin_account(account_id).await;
        }
        let mut header = self.load_header_for_update(id).await?;
        if header.info.origin_account_id == account_id {
            return Ok(());
        }
        header.info.origin_account_id = account_id;
        self.repository.save_header(&header).await?;
        Ok(())
    }

    pub async fn set(
        &self,
        id: &SessionId,
        update: SessionUpdate,
    ) -> Result<(), SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        let loaded = self.loaded_handle(id).await;
        if let Some(handle) = loaded {
            return handle.set(update).await;
        }
        if update.regenerate_title == Some(true) {
            return self.load(id).await?.set(update).await;
        }
        let mut header = self.load_header_for_update(id).await?;
        let previous_config = header.config();
        let previous_title = header.info.title.clone();
        let model_changed = update.model.is_some();
        header.apply_update(&update, self.model.as_ref())?;
        let title_changed = previous_title != header.info.title;
        let config = header.config();
        let config_changed = previous_config != config;
        self.repository.save_header(&header).await?;
        let hub = self.event_hub(id).await?;
        if config_changed {
            hub.publish_live(id.clone(), SessionEventPayload::ConfigChanged { config });
        }
        if title_changed {
            if header.info.parent_session_id.is_none() {
                self.collab.update_root_title(id, &header.info.title);
            }
            hub.publish_live(
                id.clone(),
                SessionEventPayload::TitleChanged {
                    title: header.info.title.clone(),
                    updated_at_ms: header.info.updated_at_ms,
                },
            );
        }
        if model_changed {
            let used = header.current_tokens;
            let size = self
                .model
                .model_limits(&header.llm.model)
                .map(|limits| limits.context_window_tokens)
                .unwrap_or(used);
            hub.publish_live(
                id.clone(),
                SessionEventPayload::UsageChanged {
                    used,
                    size,
                    last_request: header.last_request_usage,
                },
            );
        }
        if config_changed || title_changed {
            self.notify_changed(id);
        }
        Ok(())
    }

    /// Re-point a project-owned session onto its project's current directory.
    ///
    /// Cold sessions update their metadata and rebuild the environment on the next prompt.
    pub async fn rebind_workspace(
        &self,
        id: &SessionId,
        workspace: SessionWorkspace,
        cwd: PathBuf,
    ) -> Result<(), SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        let cwd = std::fs::canonicalize(&cwd).map_err(anyhow::Error::from)?;
        let handle = self.loaded.lock().await.handles.get(id).cloned();
        if let Some(handle) = handle.filter(|handle| !handle.is_terminated()) {
            let record = handle.view(0).await?.record;
            let is_root = record.info.parent_session_id.is_none();
            let prompt_builder =
                self.prompt_builder(id, cwd.clone(), is_root, record.info.readonly);
            let tool_profile = if is_root {
                ToolProfile::Root
            } else {
                ToolProfile::Subagent {
                    readonly: record.info.readonly,
                }
            };
            let tools = Arc::new(ToolManager::new_with_profile(
                cwd.clone(),
                self.policy.clone(),
                self.file_edit.clone(),
                [("DWO_SESSION_ID".to_string(), id.to_string())],
                tool_profile,
            )?);
            handle
                .set_workspace(workspace, cwd, tools, prompt_builder)
                .await
        } else {
            let mut header = self.load_header_for_update(id).await?;
            header.info.workspace = workspace;
            header.info.cwd = cwd;
            header.info.updated_at_ms = current_time_ms();
            self.repository.save_header(&header).await?;
            self.notify_changed(id);
            Ok(())
        }
    }

    fn resolve_workspace(
        &self,
        id: &SessionId,
        workspace: &SessionWorkspace,
    ) -> Result<PathBuf, SessionServiceError> {
        let path = (self.workspace_resolver)(id, workspace)?;
        Ok(std::fs::canonicalize(path).map_err(anyhow::Error::from)?)
    }

    /// Lenient workspace resolution for listings: keep the raw path when it cannot be
    /// canonicalized so one stale session cannot break the whole list.
    fn resolve_workspace_lossy(
        &self,
        id: &SessionId,
        workspace: &SessionWorkspace,
    ) -> Result<PathBuf, SessionServiceError> {
        let path = (self.workspace_resolver)(id, workspace)?;
        Ok(std::fs::canonicalize(&path).unwrap_or(path))
    }

    /// Repair a missing workspace while a session is being loaded: create the managed
    /// workspace directory so the session can be re-pointed at it.
    async fn repair_workspace(&self, id: &SessionId) -> Result<PathBuf, SessionServiceError> {
        let path = (self.workspace_resolver)(id, &SessionWorkspace::Managed)?;
        tokio::fs::create_dir_all(&path)
            .await
            .map_err(anyhow::Error::from)?;
        Ok(std::fs::canonicalize(&path).unwrap_or(path))
    }

    pub async fn snapshot(
        &self,
        id: &SessionId,
    ) -> Result<crate::SessionSnapshot, SessionServiceError> {
        let mut snapshot = match self.loaded_handle(id).await {
            Some(handle) => handle.snapshot().await?,
            None => {
                let mut record = self
                    .repository
                    .load(id)
                    .await?
                    .ok_or_else(|| SessionServiceError::SessionNotFound(id.clone()))?;
                record.info.cwd = self.resolve_workspace_lossy(id, &record.info.workspace)?;
                let used = record.context.usage.current_tokens;
                let last_request = record.context.usage.last_request;
                let limits = self.model.model_limits(&record.llm.model).ok();
                let size = limits
                    .as_ref()
                    .map(|limits| limits.context_window_tokens)
                    .unwrap_or(used);
                let compact_soft_tokens = limits.as_ref().and_then(|limits| {
                    limits
                        .compact_soft_trigger_tokens
                        .or(Some(limits.compact_trigger_tokens))
                });
                crate::SessionSnapshot {
                    record,
                    transcript: Vec::new(),
                    usage: SessionUsageSnapshot {
                        used,
                        size,
                        compact_soft_tokens,
                        last_request,
                    },
                    phase: RuntimePhase::Idle,
                    active_turn_id: None,
                    active_step: None,
                    pending_permission: None,
                    terminal_views: Vec::new(),
                    live_terminal_ids: Vec::new(),
                    seq: 0,
                }
            }
        };
        snapshot.transcript = self.repository.load_transcript(id).await?;
        Ok(snapshot)
    }

    pub async fn prompt(
        &self,
        id: &SessionId,
        origin: EndpointId,
        content: MessageContent,
    ) -> Result<PromptAccepted, SessionServiceError> {
        self.prompt_with_relay(id, origin, content, None).await
    }

    /// Start a separate turn only while idle. The mutation lock keeps the idle
    /// check, optional settings and prompt together, so scheduled delivery never
    /// becomes a steer of a user's running turn.
    pub async fn prompt_when_idle(
        &self,
        id: &SessionId,
        origin: EndpointId,
        content: MessageContent,
        update: SessionUpdate,
    ) -> Result<PromptAccepted, SessionServiceError> {
        let content = normalize_prompt_images(content).await;
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        if self.status(id).await?.phase != RuntimePhase::Idle {
            return Err(SessionServiceError::SessionBusy(id.clone()));
        }
        let handle = self.load(id).await?;
        handle.set(update).await?;
        handle.prompt(origin, content, None).await
    }

    /// Submit a user prompt relayed by another session. The durable `content`
    /// stays bare; the model sees the sender id prefix through [`SessionRelay`].
    pub async fn prompt_with_relay(
        &self,
        id: &SessionId,
        origin: EndpointId,
        content: MessageContent,
        relay: Option<SessionRelay>,
    ) -> Result<PromptAccepted, SessionServiceError> {
        if let Some(relay) = relay {
            return self
                .contact(
                    id,
                    relay.session_id,
                    origin,
                    content,
                    uuid::Uuid::new_v4().to_string(),
                )
                .await;
        }
        let content = normalize_prompt_images(content).await;
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        self.repository
            .update_contacts(crate::a2a::ContactUpdate::Stop(id.clone(), false))
            .await?;
        self.load(id).await?.prompt(origin, content, None).await
    }

    /// Deliver a session message with relay metadata attached, without opening
    /// an A2A round. Used for subagent completion notifications so clients
    /// render them exactly like any other session-message row.
    pub async fn prompt_session_message(
        &self,
        id: &SessionId,
        origin: EndpointId,
        content: MessageContent,
        relay: SessionRelay,
    ) -> Result<PromptAccepted, SessionServiceError> {
        let content = normalize_prompt_images(content).await;
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        self.load(id)
            .await?
            .prompt(origin, content, Some(relay))
            .await
    }

    pub async fn prompt_internal(
        &self,
        id: &SessionId,
        content: MessageContent,
    ) -> Result<crate::TurnId, SessionServiceError> {
        if content.is_empty() {
            let (status, turn) = self.resume_contact(id, None).await?;
            if status == "cancelling" {
                return Err(SessionServiceError::PromptCancelled(id.clone()));
            }
            return turn.ok_or_else(|| SessionServiceError::SessionClosed(id.clone()));
        }
        let content = normalize_prompt_images(content).await;
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        self.load(id).await?.prompt_internal(content).await
    }

    pub async fn compact(
        &self,
        id: &SessionId,
        origin: EndpointId,
    ) -> Result<crate::CompactionAccepted, SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        self.load(id).await?.compact(origin).await
    }

    pub async fn cancel(
        &self,
        id: &SessionId,
        expected_turn_id: Option<crate::TurnId>,
    ) -> Result<(), SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.load_header_for_update(id).await?;
        self.repository
            .update_contacts(crate::a2a::ContactUpdate::Stop(id.clone(), true))
            .await?;
        if let Some(handle) = self.loaded_handle(id).await {
            // Compaction has no active turn id, but it is still cancellable
            // work. Forward every non-idle cancellation to the actor instead
            // of silently treating compaction as an already-idle session.
            if handle.runtime_summary().phase != RuntimePhase::Idle {
                handle.cancel(expected_turn_id).await
            } else {
                Ok(())
            }
        } else {
            self.load_header_for_update(id).await.map(|_| ())
        }
    }

    /// Kill a single terminal owned by `id`.
    ///
    /// The caller must not be able to address terminals from another session:
    /// terminals live in the session actor's own `TerminalManager`, and this
    /// path never falls back to a global lookup. Killing a terminal is
    /// independent of `cancel`, so the turn keeps running.
    pub async fn kill_terminal(
        &self,
        id: &SessionId,
        terminal_id: &str,
    ) -> Result<dwo_tools::TerminalSnapshot, SessionServiceError> {
        let terminal_id = dwo_tools::TerminalId::parse(terminal_id)
            .map_err(SessionServiceError::InvalidConfig)?;
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        let handle = self
            .loaded_handle(id)
            .await
            .ok_or_else(|| SessionServiceError::TerminalNotFound(terminal_id.to_string()))?;
        handle.kill_terminal(terminal_id).await
    }

    pub async fn respond_permission(
        &self,
        id: &SessionId,
        origin: EndpointId,
        request_id: String,
        decision: ConfirmationDecision,
    ) -> Result<(), SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.loaded_handle(id)
            .await
            .ok_or_else(|| SessionServiceError::SessionClosed(id.clone()))?
            .respond_permission(origin, request_id, decision)
            .await
    }

    pub async fn answer_questionnaire(
        &self,
        id: &SessionId,
        origin: EndpointId,
        questionnaire_id: Option<String>,
        reply: crate::QuestionnaireReply,
    ) -> Result<crate::QuestionnaireReceipt, SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        self.load(id)
            .await?
            .answer_questionnaire(origin, questionnaire_id, reply)
            .await
    }

    pub async fn publish_notification(
        &self,
        id: &SessionId,
        notification: SessionNotification,
    ) -> Result<crate::MessageId, SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        if let Some(handle) = self.loaded_handle(id).await {
            return handle.publish_notification(notification).await;
        }
        self.load_header_for_update(id).await?;
        let message_id = crate::MessageId::new();
        let payload = SessionEventPayload::Notification {
            message_id: message_id.clone(),
            turn_id: None,
            origin: notification.origin,
            category: notification.category,
            level: notification.level,
            text: notification.text,
            data: notification.data,
        };
        self.event_hub(id).await?.publish_live(id.clone(), payload);
        Ok(message_id)
    }

    pub async fn shutdown(&self) {
        use futures::future::join_all;

        let handles: Vec<_> = self
            .loaded
            .lock()
            .await
            .handles
            .drain()
            .map(|(_, handle)| handle)
            .collect();
        join_all(
            handles
                .into_iter()
                .map(|handle| async move { handle.unload().await }),
        )
        .await;
    }

    fn prompt_builder(
        &self,
        id: &SessionId,
        cwd: PathBuf,
        is_root: bool,
        readonly: bool,
    ) -> SystemPromptBuilder {
        let builder = SystemPromptBuilder::new(self.profile_root.clone(), cwd.clone())
            .with_external_skill_dirs(self.external_skill_dirs.clone())
            .with_disabled_skills(self.disabled_skills.clone());
        if is_root {
            let collab = self.collab.clone();
            let self_id = id.clone();
            builder
                .with_tool_prompt(dwo_tools::prompt::tools())
                .with_schedule_prompt(crate::prompt::SCHEDULE)
                .with_channel_prompt(crate::prompt::CHANNELS)
                .with_subsession_prompt(crate::prompt::SUBSESSIONS)
                .with_active_siblings_provider(Arc::new(move |dir: &std::path::Path| {
                    collab.active_siblings(&self_id, dir)
                }))
        } else {
            builder.with_tool_prompt(dwo_tools::prompt::subagent_tools(readonly))
        }
    }
}

fn current_time_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .try_into()
        .unwrap_or(u64::MAX)
}

fn repair_empty_title(record: &mut SessionRecord, transcript: &[ClientTranscriptEvent]) -> bool {
    if !record.info.title.trim().is_empty() {
        return false;
    }
    let Some(title) = transcript.iter().find_map(|event| match &event.payload {
        SessionEventPayload::UserPromptSubmitted { content, .. } => {
            title_from_user_content(content)
        }
        _ => None,
    }) else {
        return false;
    };
    record.set_automatic_title(title);
    true
}

#[cfg(test)]
#[path = "../questionnaire_flow_tests.rs"]
mod questionnaire_flow_tests;

#[cfg(test)]
#[path = "../session_service_tests.rs"]
mod tests;
