use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::Arc;

use base64::{Engine as _, engine::general_purpose::STANDARD as BASE64};
use dwo_context::{ContentBlock, MessageContent};
use dwo_model_client::{ModelClient, ModelSelection};
use dwo_tools::SessionMode;
use tokio::sync::Mutex;

use crate::error::SessionServiceError;
use crate::events::{RuntimePhase, SessionTurnSummary};
use crate::session::{EndpointId, PromptAccepted};
use crate::session_record::{SessionId, SessionLlmSettings, SessionRecord, SessionWorkspace};
use crate::{MessageId, TurnId};

use super::SessionService;

#[derive(Default)]
pub struct NewSession {
    pub from: Option<SessionId>,
    /// Fork a prefix ending after this 1-based turn.
    pub fork_turn: Option<u32>,
    /// Fork a prefix ending after this turn id.
    pub fork_turn_id: Option<TurnId>,
    /// Fork through this durable prompt or assistant answer.
    pub fork_message_id: Option<MessageId>,
    /// Fork through the newest turn when no explicit turn is supplied.
    pub fork_latest: bool,
    pub id: Option<SessionId>,
    pub parent_session_id: Option<SessionId>,
    pub title: Option<String>,
    pub workspace: Option<SessionWorkspace>,
    /// Resolved runtime path. The persisted source of truth is `workspace`.
    pub cwd: Option<PathBuf>,
    pub mode: Option<SessionMode>,
    pub persistent: Option<bool>,
    pub llm: Option<SessionLlmSettings>,
}

#[derive(Clone)]
pub struct EditPrompt {
    pub turn_id: TurnId,
    pub message_id: MessageId,
    pub content: MessageContent,
    pub confirm_rewind: bool,
}

/// Re-encode every attached image through the one WebP pipeline before it can
/// reach the actor, so drag/drop, paste, remote clients and tool previews all
/// share a single quality. A decode/encode failure keeps the original block
/// instead of rejecting the prompt.
pub(super) async fn normalize_prompt_images(content: MessageContent) -> MessageContent {
    if !content.contains_images() {
        return content;
    }
    let fallback = content.clone();
    let normalized = tokio::task::spawn_blocking(move || {
        let mut blocks = Vec::with_capacity(content.as_blocks().len());
        for block in content.as_blocks() {
            let ContentBlock::Image {
                data,
                uri,
                annotations,
                meta,
                ..
            } = block
            else {
                blocks.push(block.clone());
                continue;
            };
            if meta
                .as_ref()
                .and_then(|meta| meta.get("dwo"))
                .and_then(|dwo| dwo.get("image"))
                .and_then(|value| value.as_str())
                == Some("webp-q90")
            {
                blocks.push(block.clone());
                continue;
            }
            let Ok(bytes) = BASE64.decode(data) else {
                blocks.push(block.clone());
                continue;
            };
            let Ok(image) = dwo_tools::images::normalize_image(&bytes) else {
                blocks.push(block.clone());
                continue;
            };
            let mut meta = meta.clone().unwrap_or_default();
            let mut dwo = meta
                .remove("dwo")
                .and_then(|value| value.as_object().cloned())
                .unwrap_or_default();
            dwo.insert("image".into(), serde_json::Value::String("webp-q90".into()));
            meta.insert("dwo".into(), serde_json::Value::Object(dwo));
            blocks.push(ContentBlock::Image {
                mime_type: image.mime_type.to_string(),
                data: BASE64.encode(&image.data),
                uri: uri.clone(),
                annotations: annotations.clone(),
                meta: Some(meta),
            });
        }
        MessageContent::blocks(blocks)
    })
    .await;
    normalized.unwrap_or(fallback)
}

struct ForkTarget {
    ordinal: u64,
    through_seq: u64,
    summary: SessionTurnSummary,
    /// Message-level forks need the partial turn summary reindexed from events.
    at_message: bool,
}

fn default_session_title(cwd: &std::path::Path) -> String {
    cwd.file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "session".to_string())
}

impl SessionService {
    async fn resolve_fork_target(
        &self,
        source: &SessionId,
        fork_turn: Option<u32>,
        fork_turn_id: Option<&TurnId>,
        fork_message_id: Option<&MessageId>,
        fork_latest: bool,
    ) -> Result<Option<ForkTarget>, SessionServiceError> {
        let explicit = [
            fork_turn.is_some(),
            fork_turn_id.is_some(),
            fork_message_id.is_some(),
        ]
        .into_iter()
        .filter(|value| *value)
        .count();
        if explicit > 1 {
            return Err(SessionServiceError::InvalidConfig(
                "fork accepts only one of turn, turn_id, or message_id".to_string(),
            ));
        }
        if explicit == 0 && !fork_latest {
            return Ok(None);
        }
        let turns = self.repository.list_turns(source).await?;
        let message = if let Some(id) = fork_message_id {
            Some(
                self.repository
                    .fork_message(source, Some(id))
                    .await?
                    .ok_or_else(|| {
                        SessionServiceError::InvalidConfig(format!(
                            "fork target message {id} does not exist"
                        ))
                    })?,
            )
        } else if fork_latest
            && turns
                .last()
                .is_some_and(|turn| turn.terminal_status.is_none())
        {
            self.repository.fork_message(source, None).await?
        } else {
            None
        };
        let (index, at_message, through_seq) = if let Some((message_id, location)) = message {
            let index = turns
                .iter()
                .position(|turn| turn.turn_id == location.turn_id)
                .ok_or_else(|| {
                    SessionServiceError::InvalidConfig(format!(
                        "fork target message {message_id} has no turn index"
                    ))
                })?;
            (index, true, location.seq)
        } else {
            let index = if let Some(id) = fork_turn_id {
                turns
                    .iter()
                    .position(|turn| &turn.turn_id == id)
                    .ok_or_else(|| {
                        SessionServiceError::InvalidConfig(format!(
                            "fork target turn {id} does not exist"
                        ))
                    })?
            } else if let Some(turn) = fork_turn {
                usize::try_from(turn)
                    .ok()
                    .and_then(|n| n.checked_sub(1))
                    .filter(|&i| i < turns.len())
                    .ok_or_else(|| {
                        SessionServiceError::InvalidConfig(format!(
                            "fork target turn {turn} does not exist"
                        ))
                    })?
            } else if let Some(last) = turns.len().checked_sub(1) {
                last
            } else {
                return Ok(None);
            };
            let through_seq = self
                .repository
                .turn_through_seq(source, &turns[index].turn_id)
                .await?
                .ok_or_else(|| {
                    SessionServiceError::InvalidConfig(
                        "fork target turn has no durable transcript".to_string(),
                    )
                })?;
            (index, false, through_seq)
        };
        let summary = turns[index].clone();
        if summary.terminal_status.is_none() && !at_message {
            return Err(SessionServiceError::InvalidConfig(
                "cannot fork a turn that is still running".to_string(),
            ));
        }
        Ok(Some(ForkTarget {
            ordinal: index as u64 + 1,
            through_seq,
            summary,
            at_message,
        }))
    }

    pub(super) async fn branch_title(
        &self,
        source: &SessionRecord,
        ordinal: u64,
    ) -> Result<String, SessionServiceError> {
        let base = format!("第{ordinal}轮 {}", source.info.title);
        let mut titles = HashSet::new();
        for header in self.repository.list_headers().await? {
            titles.insert(header.info.title);
        }
        for header in self.repository.list_archived_headers().await? {
            titles.insert(header.info.title);
        }
        if !titles.contains(&base) {
            return Ok(base);
        }
        for suffix in 1u64.. {
            let candidate = format!("{base} （{suffix}）");
            if !titles.contains(&candidate) {
                return Ok(candidate);
            }
        }
        unreachable!("fork title suffix space is unbounded")
    }

    pub async fn create(&self, new_session: NewSession) -> Result<SessionId, SessionServiceError> {
        let id = new_session.id.clone().unwrap_or_default();
        let _source_mutation = if let Some(source) = &new_session.from {
            Some(self.mutation_lock(source).await.lock_owned().await)
        } else {
            None
        };
        let (mut record, rollback_on_error, fork_through, reindex_message) =
            if let Some(source_id) = &new_session.from {
                let loaded = self.loaded.lock().await.handles.get(source_id).cloned();
                if new_session.fork_turn.is_none()
                    && new_session.fork_turn_id.is_none()
                    && new_session.fork_message_id.is_none()
                    && !new_session.fork_latest
                    && let Some(handle) = loaded.filter(|handle| !handle.is_terminated())
                    && handle.synchronized_runtime_summary().await?.phase != RuntimePhase::Idle
                {
                    return Err(SessionServiceError::SessionBusy(source_id.clone()));
                }
                let source = self
                    .repository
                    .load(source_id)
                    .await?
                    .ok_or_else(|| SessionServiceError::SessionNotFound(source_id.clone()))?;
                let target = self
                    .resolve_fork_target(
                        source_id,
                        new_session.fork_turn,
                        new_session.fork_turn_id.as_ref(),
                        new_session.fork_message_id.as_ref(),
                        new_session.fork_latest,
                    )
                    .await?;
                let explicit_title = new_session
                    .title
                    .map(|title| title.trim().to_string())
                    .filter(|title| !title.is_empty());
                let title = if let Some(title) = explicit_title {
                    title
                } else if let Some(target) = &target {
                    self.branch_title(&source, target.ordinal).await?
                } else {
                    source.info.title.clone()
                };
                let context = if let Some(target) = &target {
                    self.repository
                        .load_at(source_id, target.through_seq)
                        .await?
                        .ok_or_else(|| SessionServiceError::SessionNotFound(source_id.clone()))?
                        .context
                } else {
                    source.context.clone()
                };
                let mut record = SessionRecord::new(
                    id.clone(),
                    title,
                    new_session
                        .workspace
                        .unwrap_or_else(|| source.info.workspace.clone()),
                    new_session.cwd.unwrap_or_else(|| source.info.cwd.clone()),
                    new_session.mode.unwrap_or(source.info.mode),
                    new_session.llm.unwrap_or_else(|| source.llm.clone()),
                );
                record.set_parent_session_id(
                    new_session
                        .parent_session_id
                        .or_else(|| source.info.parent_session_id.clone()),
                );
                // fork（`--from`）出来的会话把来源记下来，`session list --forked` 靠它筛。
                record.info.forked_from = new_session.from.clone();
                // A user fork inherits the preference. A spawned worker has its own task.
                record.info.persistent = new_session
                    .persistent
                    .unwrap_or(record.info.parent_session_id.is_none() && source.info.persistent);
                record.context = context;
                crate::persistent::prepare_fork(&mut record.context, record.info.persistent);
                record.current_plan = if target.as_ref().is_some_and(|target| {
                    target.at_message
                        || target.ordinal != source.info.turn_count
                        || target.summary.terminal_status.is_none()
                }) {
                    None
                } else {
                    source.current_plan
                };
                if target.as_ref().is_some_and(|target| target.at_message) {
                    record.pending_questionnaire = None;
                }
                if let Some(target) = &target {
                    record.info.turn_count = target.ordinal;
                    record.info.last_user_preview = target.summary.user_preview.clone();
                    record.info.last_answer_preview = target.summary.answer_preview.clone();
                    record.info.last_turn_status = target.summary.terminal_status;
                    record.info.last_turn_finished_at_ms = (target.ordinal
                        == source.info.turn_count)
                        .then_some(source.info.last_turn_finished_at_ms)
                        .flatten();
                } else {
                    record.info.turn_count = source.info.turn_count;
                    record.info.last_user_preview = source.info.last_user_preview;
                    record.info.last_answer_preview = source.info.last_answer_preview;
                    record.info.last_turn_status = source.info.last_turn_status;
                    record.info.last_turn_finished_at_ms = source.info.last_turn_finished_at_ms;
                }
                let reindex_message = target
                    .as_ref()
                    .filter(|target| target.at_message)
                    .map(|target| (target.summary.turn_id.clone(), target.through_seq));
                (
                    record,
                    true,
                    target.map(|target| target.through_seq),
                    reindex_message,
                )
            } else {
                let cwd = new_session.cwd.ok_or_else(|| {
                    SessionServiceError::InvalidConfig("new session requires cwd".to_string())
                })?;
                let workspace = new_session.workspace.ok_or_else(|| {
                    SessionServiceError::InvalidConfig("new session requires workspace".to_string())
                })?;
                let mode = new_session.mode.ok_or_else(|| {
                    SessionServiceError::InvalidConfig("new session requires mode".to_string())
                })?;
                let llm = new_session.llm.ok_or_else(|| {
                    SessionServiceError::InvalidConfig("new session requires llm".to_string())
                })?;
                let cwd = std::fs::canonicalize(cwd).map_err(anyhow::Error::from)?;
                let explicit_title = new_session
                    .title
                    .map(|title| title.trim().to_string())
                    .filter(|title| !title.is_empty());
                let automatic_title = explicit_title.is_none();
                let title = explicit_title.unwrap_or_else(|| default_session_title(&cwd));
                let mut record = SessionRecord::new(id.clone(), title, workspace, cwd, mode, llm);
                record.set_parent_session_id(new_session.parent_session_id);
                record.info.persistent = new_session.persistent.unwrap_or(false);
                if automatic_title {
                    record.enable_auto_title();
                }
                (record, false, None, None)
            };

        self.model
            .validate_selection(&ModelSelection {
                model: record.llm.model.clone(),
                reasoning: record.llm.reasoning.clone(),
            })
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
        let id = record.info.id.clone();
        let session_lock = {
            self.session_locks
                .lock()
                .await
                .entry(id.clone())
                .or_insert_with(|| Arc::new(Mutex::new(())))
                .clone()
        };
        {
            let _session = session_lock.lock().await;
            let persisted = async {
                if let Some(source) = &new_session.from {
                    if let Some(through) = fork_through {
                        self.repository.fork_at(source, &record, through).await?;
                        if let Some((turn_id, cut_seq)) = &reindex_message {
                            self.repository
                                .rewind_to_prompt(&record.info.id, *cut_seq, &record, turn_id)
                                .await?;
                        }
                        Ok(())
                    } else {
                        self.repository.fork(source, &record).await
                    }
                } else {
                    self.repository.save(&record).await
                }
            }
            .await;
            if let Err(error) = persisted {
                if rollback_on_error {
                    let _ = self.repository.delete(&id).await;
                }
                return Err(error.into());
            }
        }
        if reindex_message.is_some() {
            let adjusted = async {
                let turns = self.repository.list_turns(&id).await?;
                record.info.turn_count = turns.len() as u64;
                match turns.last() {
                    Some(last) => {
                        record.info.last_user_preview = last.user_preview.clone();
                        record.info.last_answer_preview = last.answer_preview.clone();
                        record.info.last_turn_status = last.terminal_status;
                        record.info.last_turn_finished_at_ms = None;
                    }
                    None => {
                        record.info.last_user_preview = None;
                        record.info.last_answer_preview = None;
                        record.info.last_turn_status = None;
                        record.info.last_turn_finished_at_ms = None;
                    }
                }
                self.repository.save_header(&record.header()).await?;
                Ok::<(), anyhow::Error>(())
            }
            .await;
            if let Err(error) = adjusted {
                let _ = self.repository.delete(&id).await;
                return Err(error.into());
            }
        }

        self.notify_changed(&id);
        Ok(id)
    }

    pub async fn edit_prompt(
        &self,
        id: &SessionId,
        origin: EndpointId,
        edit: EditPrompt,
    ) -> Result<PromptAccepted, SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        if self.status(id).await?.phase != RuntimePhase::Idle {
            return Err(SessionServiceError::SessionBusy(id.clone()));
        }
        let location = self
            .repository
            .locate_prompt(id, Some(&edit.message_id), Some(&edit.turn_id))
            .await?
            .ok_or_else(|| {
                SessionServiceError::InvalidConfig(format!(
                    "user prompt {} does not exist",
                    edit.message_id
                ))
            })?;
        // Resuming after a cancel can pair a visible bubble with a later turn.
        if location.turn_id != edit.turn_id {
            tracing::warn!(
                event = "session.edit_prompt.turn_adjusted",
                session = %id,
                requested = %edit.turn_id,
                prompt_turn = %location.turn_id,
                "editing the prompt's own turn"
            );
        }
        let turns = self.repository.list_turns(id).await?;
        let target_index = turns
            .iter()
            .position(|turn| turn.turn_id == location.turn_id)
            .ok_or_else(|| {
                SessionServiceError::InvalidConfig(format!(
                    "edit target turn {} does not exist",
                    location.turn_id
                ))
            })?;
        let target = turns[target_index].clone();
        // An open turn is not necessarily running: fork-at-prompt and
        // edit-rewind intentionally leave the target turn open so the next
        // prompt continues it. RuntimePhase::Idle above already proves that
        // no turn is live.
        let removed_turns = turns.len().saturating_sub(target_index + 1) as u64;
        if removed_turns > 0 && !edit.confirm_rewind {
            return Err(SessionServiceError::EditConfirmationRequired(removed_turns));
        }
        let cut_seq = location.seq.saturating_sub(1);
        let mut prefix = self
            .repository
            .load_at(id, cut_seq)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(id.clone()))?;
        prefix.info.turn_count = target_index as u64 + 1;
        prefix.info.last_user_preview = target.user_preview.clone();
        prefix.info.last_answer_preview = None;
        prefix.info.last_turn_status = None;
        prefix.info.last_turn_finished_at_ms = None;
        prefix.current_plan = None;
        prefix.pending_questionnaire = None;

        let hub = self.event_hub(id).await?;
        self.unload(id).await?;
        self.repository
            .rewind_to_prompt(id, cut_seq, &prefix, &location.turn_id)
            .await?;
        hub.rewound(cut_seq).await;
        let handle = self.load(id).await?;
        let content = normalize_prompt_images(edit.content.clone()).await;
        let receipt = handle
            .edit_prompt(
                origin,
                location.turn_id.clone(),
                edit.message_id,
                content,
                location.before_step,
                location.before_step.unwrap_or(0).max(1),
            )
            .await?;
        self.notify_changed(id);
        Ok(receipt)
    }
}
