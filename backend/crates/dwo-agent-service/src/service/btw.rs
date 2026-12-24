use super::SessionService;
use crate::session_record::SessionId;
use dwo_context::{ContextMessage, ContextMessages};
use dwo_model_client::{ModelClient, ModelSelection, ModelStreamEvent};
use tokio_util::sync::CancellationToken;

pub struct BtwQuestion {
    pub request: String,
    pub context: String,
    pub history: Vec<(String, String)>,
    pub question: String,
    pub selection: Option<ModelSelection>,
}

// Drop the handle on every exit, including a disconnected RPC future.
struct Pending<'a>(&'a SessionService, (SessionId, String));

impl Drop for Pending<'_> {
    fn drop(&mut self) {
        self.0.btw_requests.lock().unwrap().remove(&self.1);
    }
}

impl SessionService {
    pub fn cancel_btw(&self, id: &SessionId, request: String) {
        if let Some(token) = self
            .btw_requests
            .lock()
            .unwrap()
            .get(&(id.clone(), request))
        {
            token.cancel();
        }
    }

    /// A side question has no turn, session events, tools, or stored transcript.
    /// The client owns the frozen context and the short-lived exchange.
    pub async fn ask_btw(
        &self,
        id: &SessionId,
        input: BtwQuestion,
        events: Option<tokio::sync::mpsc::Sender<ModelStreamEvent>>,
    ) -> anyhow::Result<String> {
        let BtwQuestion {
            request,
            context,
            history,
            question,
            selection,
        } = input;
        anyhow::ensure!(
            !request.is_empty() && request.len() <= 128 && !question.trim().is_empty(),
            "invalid side question"
        );
        anyhow::ensure!(
            history.len() <= 64
                && context.len()
                    + question.len()
                    + history
                        .iter()
                        .map(|(q, a)| q.len() + a.len())
                        .sum::<usize>()
                    <= 512 * 1024,
            "side question context is too large"
        );
        let key = (id.clone(), request);
        let token = CancellationToken::new();
        {
            let mut requests = self.btw_requests.lock().unwrap();
            anyhow::ensure!(!requests.contains_key(&key), "duplicate side question");
            requests.insert(key.clone(), token.clone());
        }
        let _guard = Pending(self, key);
        self.ensure_active(id).await?;
        let status = self.status(id).await?;
        // Each temporary tab may pick its own model. Never update the parent.
        let selection = selection.unwrap_or_else(|| ModelSelection {
            model: status.record.llm.model.clone(),
            reasoning: status.record.llm.reasoning.clone(),
        });
        self.model.validate_selection(&selection)?;
        let mut messages = ContextMessages::default();
        messages.push(ContextMessage::system(
            "Answer a temporary side question in the user's language. The quoted parent chat is context only. No tools are available and the parent session is unchanged.".to_string(),
        ));
        for (q, a) in history {
            messages.push(ContextMessage::user(q));
            messages.push(ContextMessage::assistant(a, Vec::new()));
        }
        messages.push(ContextMessage::user(format!(
            "<parent_chat>\n{context}\n</parent_chat>\n\n{question}"
        )));
        let result = tokio::select! {
            _=token.cancelled()=>anyhow::bail!("side question cancelled"),
            reply=tokio::time::timeout(std::time::Duration::from_secs(120),
                self.model.request(selection.clone(),&messages,None,events,token.clone()))=>reply?,
        };
        let reply = result.map_err(anyhow::Error::new)?;
        crate::usage_tracker::UsageTracker::new(std::sync::Arc::clone(&self.repository)).record(
            id.clone(),
            status.record.info.title.clone(),
            self.model.as_ref(),
            &selection.model,
            reply.usage,
        );
        anyhow::ensure!(
            !reply.content.is_empty()
                && reply.tool_calls.is_empty()
                && reply.remote_tool_calls.is_empty(),
            "empty side question answer"
        );
        Ok(reply.content)
    }
}
