use std::sync::Arc;

use dwo_context::{ContentBlock, ContextMessage, ContextMessages, MessageContent};
use dwo_model_client::{FinishReason, ModelClient, ModelSelection};
use tokio_util::sync::CancellationToken;

use crate::TurnId;
use crate::error::SessionServiceError;
use crate::events::{ClientTranscriptEvent, RuntimePhase, SessionEventPayload, SessionTurnSummary};
use crate::session_record::SessionId;

use super::SessionService;

impl SessionService {
    pub async fn suggest_next_input(
        &self,
        id: &SessionId,
        expected_turn_id: &TurnId,
        model: Option<&str>,
        reasoning: Option<&str>,
    ) -> Result<Option<String>, SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let mutation = lock.lock().await;
        self.ensure_active(id).await?;
        if !self
            .suggestion_turn_is_current(id, expected_turn_id)
            .await?
        {
            return Ok(None);
        }

        let status = self.status(id).await?;
        let events = self
            .repository
            .load_turn_window(id, expected_turn_id, 0)
            .await?;
        let Some(messages) = next_input_context(&events, expected_turn_id) else {
            return Ok(None);
        };
        let selection = ModelSelection {
            model: model
                .filter(|value| !value.trim().is_empty())
                .unwrap_or(&status.record.llm.model)
                .to_string(),
            reasoning: reasoning
                .filter(|value| !value.trim().is_empty())
                .map(str::to_string)
                .or_else(|| {
                    if model.is_some_and(|value| !value.trim().is_empty()) {
                        None
                    } else {
                        status.record.llm.reasoning.clone()
                    }
                }),
        };
        self.model
            .validate_selection(&selection)
            .map_err(|error| anyhow::Error::msg(error.to_string()))?;
        drop(mutation);

        let reply = tokio::time::timeout(
            std::time::Duration::from_secs(20),
            self.model.request(
                selection.clone(),
                &messages,
                None,
                None,
                CancellationToken::new(),
            ),
        )
        .await
        .map_err(|_| anyhow::anyhow!("input prediction timed out"))?;
        let reply = match reply {
            Ok(reply) => reply,
            Err(error) if error.is_context_length_exceeded() => return Ok(None),
            Err(error) => return Err(anyhow::Error::new(error).into()),
        };
        crate::usage_tracker::UsageTracker::new(Arc::clone(&self.repository)).record(
            id.clone(),
            status.record.info.title.clone(),
            self.model.as_ref(),
            &selection.model,
            reply.usage,
        );
        if !matches!(&reply.finish_reason, FinishReason::Stop)
            || !reply.tool_calls.is_empty()
            || !reply.remote_tool_calls.is_empty()
        {
            return Ok(None);
        }
        let suggestion = reply
            .content
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        if suggestion.is_empty() || suggestion.chars().count() > 240 {
            return Ok(None);
        }

        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        if !self
            .suggestion_turn_is_current(id, expected_turn_id)
            .await?
        {
            return Ok(None);
        }
        Ok(Some(suggestion))
    }

    async fn suggestion_turn_is_current(
        &self,
        id: &SessionId,
        expected_turn_id: &TurnId,
    ) -> Result<bool, SessionServiceError> {
        let status = self.status(id).await?;
        if status.phase != RuntimePhase::Idle || status.active_turn_id.is_some() {
            return Ok(false);
        }
        Ok(is_latest_completed_turn(
            &self.repository.list_turns(id).await?,
            expected_turn_id,
        ))
    }
}

pub(super) fn next_input_context(
    events: &[ClientTranscriptEvent],
    expected_turn_id: &TurnId,
) -> Option<ContextMessages> {
    let mut questions = Vec::new();
    let mut answer = None;
    for event in events {
        match &event.payload {
            SessionEventPayload::UserPromptSubmitted {
                turn_id,
                content,
                relay: None,
                ..
            } if turn_id == expected_turn_id => {
                let text = text_only_content(content);
                if !text.trim().is_empty() {
                    questions.push(text);
                }
                // An answer from before this steer cannot be the final reply.
                answer = None;
            }
            SessionEventPayload::AssistantCompleted {
                turn_id, content, ..
            } if turn_id == expected_turn_id => answer = Some(content.as_str()),
            _ => {}
        }
    }

    let answer = answer.filter(|text| !text.trim().is_empty())?;
    if questions.is_empty() {
        return None;
    }
    let mut messages = ContextMessages::default();
    messages.push(ContextMessage::system(
        "Suggest one concise message the user might send next in this conversation. ".to_string()
            + "Return only the message, without quotation marks or explanation. "
            + "Do not claim to have sent it or make decisions for the user. "
            + "Return an empty response if no useful suggestion is apparent.",
    ));
    messages.push(ContextMessage::user(questions.join("\n\n")));
    messages.push(ContextMessage::assistant(answer, Vec::new()));
    Some(messages)
}

pub(super) fn is_latest_completed_turn(turns: &[SessionTurnSummary], expected: &TurnId) -> bool {
    turns.last().is_some_and(|turn| {
        turn.turn_id == *expected
            && turn.terminal_status == Some(crate::TerminalTurnStatus::Completed)
    })
}

fn text_only_content(content: &MessageContent) -> String {
    content
        .as_blocks()
        .iter()
        .filter_map(|block| match block {
            ContentBlock::Text { text, .. } => Some(text.as_str()),
            _ => None,
        })
        .collect::<Vec<_>>()
        .join("\n")
}
