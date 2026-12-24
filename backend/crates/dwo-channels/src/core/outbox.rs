//! Persisted outbox wrapper for channel conversations.
//!
//! Chat transports fail transiently: the connection drops, a credential
//! expires, the platform times a send out. Instead of dropping the text, the
//! wrapper persists it in the account state and replays it after a later send
//! succeeds, which in practice means "as soon as the channel works again".

use std::sync::Arc;
use std::time::Duration;

use anyhow::Result;
use async_trait::async_trait;
use dwo_agent_service::{ActiveToolCall, PendingPermission, SessionId, TurnId};

use crate::ChannelLanguage;

use super::bridge::{ConversationTransport, LiveStream, SelectedSessionState};

pub(crate) struct DeferredTransport<T> {
    inner: Arc<dyn ConversationTransport>,
    state: SelectedSessionState<T>,
}

impl<T: serde::Serialize + Send + Sync + 'static> DeferredTransport<T> {
    pub(crate) fn new(
        inner: Arc<dyn ConversationTransport>,
        state: SelectedSessionState<T>,
    ) -> Self {
        Self { inner, state }
    }

    /// Replays the outbox as soon as the adapter comes up, so a restart after
    /// the platform recovered does not wait for the next reply.
    pub(crate) fn spawn_initial_flush(self: &Arc<Self>) {
        let this = self.clone();
        tokio::spawn(async move { this.flush().await });
    }

    async fn flush(&self) {
        if self.state.deferred_len().await == 0 {
            return;
        }
        let pending = self.state.take_deferred().await;
        let mut failed_at = None;
        for (index, text) in pending.iter().enumerate() {
            if self.inner.send_text(text).await.is_err() {
                failed_at = Some(index);
                break;
            }
        }
        if let Some(index) = failed_at {
            self.state.restore_deferred(pending[index..].to_vec()).await;
        }
    }
}

#[async_trait]
impl<T: serde::Serialize + Send + Sync + 'static> ConversationTransport for DeferredTransport<T> {
    fn stream_interval(&self) -> Duration {
        self.inner.stream_interval()
    }

    fn completion_settle(&self) -> Duration {
        self.inner.completion_settle()
    }

    async fn begin_stream(&self, turn_id: &TurnId) -> Option<Box<dyn LiveStream>> {
        self.inner.begin_stream(turn_id).await
    }

    async fn send_text(&self, text: &str) -> Result<()> {
        match self.inner.send_text(text).await {
            Ok(()) => {
                self.flush().await;
                Ok(())
            }
            Err(error) => {
                self.state.defer_text(text).await;
                Err(error)
            }
        }
    }

    async fn send_permission_request(
        &self,
        session_id: &SessionId,
        call: &ActiveToolCall,
        permission: &PendingPermission,
        language: ChannelLanguage,
    ) -> Result<()> {
        self.inner
            .send_permission_request(session_id, call, permission, language)
            .await
    }

    async fn save_selected_session(&self, session_id: Option<&str>) -> Result<()> {
        self.inner.save_selected_session(session_id).await
    }
}
