use std::sync::Arc;

use chrono::Local;
use dwo_model_client::{ModelClient, ModelUsage};

use crate::{ModelUsageDelta, SessionId, SqliteSessionRepository};

/// Lightweight handle that persists one LLM call's token accounting into
/// `model_usage_daily` without blocking model execution.
#[derive(Clone)]
pub(crate) struct UsageTracker {
    repository: Arc<SqliteSessionRepository>,
}

impl UsageTracker {
    pub(crate) fn new(repository: Arc<SqliteSessionRepository>) -> Self {
        Self { repository }
    }

    pub(crate) fn record(
        &self,
        session_id: SessionId,
        session_title: String,
        model_client: &dyn ModelClient,
        model_id: &str,
        usage: ModelUsage,
    ) {
        let provider = model_client
            .provider_id(model_id)
            .ok()
            .unwrap_or_else(|| infer_provider(model_id));
        let now = Local::now();
        let date = now.format("%Y-%m-%d").to_string();
        let timestamp_ms = u64::try_from(now.timestamp_millis()).unwrap_or(0);
        let total_tokens = if usage.total_tokens > 0 {
            usage.total_tokens
        } else {
            usage.input_tokens.saturating_add(usage.output_tokens)
        };
        let delta = ModelUsageDelta {
            date,
            session_id,
            session_title,
            provider,
            model: model_id.to_string(),
            input_tokens: usage.input_tokens,
            cached_tokens: usage.cached_tokens,
            output_tokens: usage.output_tokens,
            total_tokens,
            request_count: 1,
            timestamp_ms,
        };
        let repository = Arc::clone(&self.repository);
        tokio::spawn(async move {
            if let Err(error) = repository.record_model_usage(delta).await {
                tracing::warn!(
                    event = "model.usage_persist_failed",
                    error = %error,
                    "failed to persist model usage"
                );
            }
        });
    }
}

fn infer_provider(model_id: &str) -> String {
    model_id
        .split_once('/')
        .map(|(provider, _)| provider.to_string())
        .unwrap_or_default()
}
