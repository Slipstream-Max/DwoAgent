use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

use dwo_context::{MessageContent, SystemPromptBuilder};
use dwo_tools::{ConfirmationDecision, ToolManager};
use tokio::sync::{mpsc, oneshot, watch};

use crate::TurnId;
use crate::error::SessionServiceError;
use crate::events::{SessionNotification, SessionRelay, SessionSnapshot, SessionView};
use crate::session_record::{SessionUpdate, SessionWorkspace};

use super::helpers::current_time_ms;
use super::{
    CompactionAccepted, EndpointId, MessageId, PromptAccepted, PromptInput, QuestionnaireReceipt,
    QuestionnaireReply, SessionRequest,
};

pub struct SessionHandle {
    pub(super) id: crate::SessionId,
    pub(super) request: mpsc::Sender<SessionRequest>,
    pub(super) runtime: watch::Receiver<crate::SessionRuntimeSummary>,
    pub(super) terminated: Arc<AtomicBool>,
    pub(super) last_activity_ms: Arc<AtomicU64>,
}

impl SessionHandle {
    pub(crate) async fn contact(
        &self,
        send: crate::a2a::ContactSend,
    ) -> Result<PromptAccepted, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Contact { send, response })
            .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn deliver_inbox(
        &self,
        message: crate::a2a::InboxMessage,
    ) -> Result<(), SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Inbox { message, response })
            .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    #[cfg(test)]
    pub(crate) async fn pause_for_test(&self) -> (oneshot::Receiver<()>, oneshot::Sender<()>) {
        let (entered, started) = oneshot::channel();
        let (release, waiting) = oneshot::channel();
        self.send(SessionRequest::Pause { entered, waiting })
            .await
            .unwrap();
        (started, release)
    }

    pub(crate) fn runtime_summary(&self) -> crate::SessionRuntimeSummary {
        // Listing/status must remain available while the actor awaits a disk
        // write or handles a large transcript. Never queue a read behind it.
        self.runtime.borrow().clone()
    }

    pub(crate) async fn synchronized_runtime_summary(
        &self,
    ) -> Result<crate::SessionRuntimeSummary, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::RuntimeSummary { response })
            .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))
    }

    pub(crate) async fn view(&self, turns: usize) -> Result<SessionView, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::View { turns, response }).await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn snapshot(&self) -> Result<SessionSnapshot, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Snapshot { response }).await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn subscribe(&self) -> Result<crate::SessionWatch, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Subscribe { response }).await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn prompt(
        &self,
        origin: EndpointId,
        content: impl Into<MessageContent>,
        relay: Option<SessionRelay>,
    ) -> Result<PromptAccepted, SessionServiceError> {
        let content = content.into();
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Prompt {
            input: PromptInput::User {
                origin,
                content,
                relay,
            },
            response,
        })
        .await?;
        let receipt = wait
            .await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))??;
        Ok(PromptAccepted {
            message_id: receipt
                .message_id
                .expect("user prompt acceptance includes a message id"),
            turn_id: receipt.turn_id,
            before_step: receipt.before_step,
        })
    }

    pub(crate) async fn edit_prompt(
        &self,
        origin: EndpointId,
        turn_id: TurnId,
        message_id: MessageId,
        content: impl Into<MessageContent>,
        before_step: Option<u64>,
        start_step: u64,
    ) -> Result<PromptAccepted, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::EditPrompt {
            origin,
            turn_id,
            message_id,
            content: content.into(),
            before_step,
            start_step,
            response,
        })
        .await?;
        let receipt = wait
            .await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))??;
        Ok(PromptAccepted {
            message_id: receipt
                .message_id
                .expect("edited prompt acceptance includes a message id"),
            turn_id: receipt.turn_id,
            before_step: receipt.before_step,
        })
    }

    pub(crate) async fn compact(
        &self,
        origin: EndpointId,
    ) -> Result<CompactionAccepted, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Compact { origin, response })
            .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn cancel(
        &self,
        expected_turn_id: Option<TurnId>,
    ) -> Result<(), SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Cancel {
            expected_turn_id,
            response,
        })
        .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn kill_terminal(
        &self,
        terminal_id: dwo_tools::TerminalId,
    ) -> Result<dwo_tools::TerminalSnapshot, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::KillTerminal {
            terminal_id,
            response,
        })
        .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn refresh_config_options(&self) -> Result<(), SessionServiceError> {
        self.send(SessionRequest::RefreshConfigOptions).await
    }

    pub(crate) async fn set(&self, update: SessionUpdate) -> Result<(), SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Set { update, response }).await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn set_origin_account(
        &self,
        account_id: Option<String>,
    ) -> Result<(), SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::SetOriginAccount {
            account_id,
            response,
        })
        .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn set_workspace(
        &self,
        workspace: SessionWorkspace,
        cwd: std::path::PathBuf,
        tools: Arc<ToolManager>,
        prompt_builder: SystemPromptBuilder,
    ) -> Result<(), SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::SetWorkspace {
            workspace,
            cwd,
            tools,
            prompt_builder: Box::new(prompt_builder),
            response,
        })
        .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn prompt_internal(
        &self,
        content: impl Into<MessageContent>,
    ) -> Result<TurnId, SessionServiceError> {
        let content = content.into();
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Prompt {
            input: PromptInput::Internal { content },
            response,
        })
        .await?;
        let receipt = wait
            .await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))??;
        Ok(receipt.turn_id)
    }

    pub(crate) async fn publish_notification(
        &self,
        notification: SessionNotification,
    ) -> Result<MessageId, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::PublishNotification {
            notification,
            response,
        })
        .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn respond_permission(
        &self,
        origin: EndpointId,
        request_id: String,
        decision: ConfirmationDecision,
    ) -> Result<(), SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::RespondPermission {
            origin,
            request_id,
            decision,
            response,
        })
        .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn unload_if_idle(&self, cutoff: u64) -> Result<bool, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::UnloadIfIdle { cutoff, response })
            .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn unload(&self) -> Result<(), SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::Unload { response }).await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    pub(crate) async fn answer_questionnaire(
        &self,
        origin: EndpointId,
        questionnaire_id: Option<String>,
        reply: QuestionnaireReply,
    ) -> Result<QuestionnaireReceipt, SessionServiceError> {
        let (response, wait) = oneshot::channel();
        self.send(SessionRequest::AnswerQuestionnaire {
            origin,
            questionnaire_id,
            reply,
            response,
        })
        .await?;
        wait.await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))?
    }

    async fn send(&self, request: SessionRequest) -> Result<(), SessionServiceError> {
        self.request
            .send(request)
            .await
            .map_err(|_| SessionServiceError::SessionClosed(self.id.clone()))
    }

    pub(crate) fn is_terminated(&self) -> bool {
        self.terminated.load(Ordering::Acquire)
    }

    pub(crate) fn touch(&self) {
        self.last_activity_ms
            .store(current_time_ms(), Ordering::Release);
    }

    pub(crate) fn last_activity_ms(&self) -> u64 {
        self.last_activity_ms.load(Ordering::Acquire)
    }
}
