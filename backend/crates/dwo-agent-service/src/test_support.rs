use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use dwo_context::ContextMessages;
use dwo_model_client::{
    ModelClient, ModelClientError, ModelLimits, ModelReply, ModelSelection, ModelStreamEvent,
};
use serde_json::Value;
use tokio::sync::{mpsc, oneshot};
use tokio_util::sync::CancellationToken;

use crate::{
    LoadedAgentProfile, SessionEvent, SessionEventPayload, SessionService, SqliteSessionRepository,
};

pub(crate) struct RecordedRequest {
    pub selection: ModelSelection,
    pub cache_key: Option<String>,
    pub tool_names: Vec<String>,
    pub messages: ContextMessages,
    pub events: Option<mpsc::WeakSender<ModelStreamEvent>>,
    pub respond: oneshot::Sender<ModelReply>,
}

pub(crate) struct ChannelModel(pub mpsc::UnboundedSender<RecordedRequest>);

#[async_trait]
impl ModelClient for ChannelModel {
    fn model_limits(&self, _: &str) -> Result<ModelLimits, ModelClientError> {
        Ok(ModelLimits {
            context_window_tokens: 1_000_000,
            max_output_tokens: 4_000,
            max_input_tokens: 996_000,
            compact_trigger_tokens: 900_000,
            compact_soft_trigger_tokens: None,
        })
    }

    async fn request(
        &self,
        selection: ModelSelection,
        messages: &ContextMessages,
        tools: Option<&[Value]>,
        events: Option<mpsc::Sender<ModelStreamEvent>>,
        cancellation: CancellationToken,
    ) -> Result<ModelReply, ModelClientError> {
        self.request_with_cache_key(selection, messages, tools, events, cancellation, None)
            .await
    }

    async fn request_with_cache_key(
        &self,
        selection: ModelSelection,
        messages: &ContextMessages,
        tools: Option<&[Value]>,
        events: Option<mpsc::Sender<ModelStreamEvent>>,
        cancellation: CancellationToken,
        cache_key: Option<&str>,
    ) -> Result<ModelReply, ModelClientError> {
        let (respond, reply) = oneshot::channel();
        let tool_names = tools
            .unwrap_or_default()
            .iter()
            .filter_map(|t| t["function"]["name"].as_str().map(str::to_string))
            .collect();
        self.0
            .send(RecordedRequest {
                selection,
                cache_key: cache_key.map(str::to_string),
                tool_names,
                messages: messages.clone(),
                events: events.as_ref().map(mpsc::Sender::downgrade),
                respond,
            })
            .unwrap();
        tokio::select! {
            reply = reply => Ok(reply.unwrap()),
            _ = cancellation.cancelled() => Err(ModelClientError::Cancelled),
        }
    }
}

pub(crate) async fn test_service_in(root: &Path) -> (Arc<SqliteSessionRepository>, SessionService) {
    std::fs::create_dir_all(root.join(".agents")).unwrap();
    std::fs::create_dir_all(root.join("config/models")).unwrap();
    std::fs::create_dir_all(root.join("config/providers")).unwrap();
    std::fs::write(root.join(".agents/SYSTEM.md"), "Test agent").unwrap();
    std::fs::write(
        root.join("config/models/model-extra.yaml"),
        r#"families:
  deepseek:
    models:
      deepseek-v4-pro:
        modelName: DeepSeek V4 Pro
        contextWindowTokens: 1000000
        maxOutputTokens: 65536
        reasoning:
          efforts: [off, low, medium, high, max]
          default: medium
      deepseek-flash:
        modelName: DeepSeek Flash
        contextWindowTokens: 1000000
        maxOutputTokens: 65536
        reasoning:
          efforts: [off, low, medium, high, max]
          default: medium
"#,
    )
    .unwrap();
    std::fs::write(
        root.join("config/providers/provider-extra.yaml"),
        r#"providers:
  deepseek:
    displayName: DeepSeek
    baseUrl: https://api.deepseek.com
    enabled: true
    models:
      DeepSeek V4 Pro:
        modelId: deepseek-v4-pro
        profile: deepseek/deepseek-v4-pro
      DeepSeek Flash:
        modelId: deepseek-flash
        profile: deepseek/deepseek-flash
"#,
    )
    .unwrap();
    std::fs::write(
        root.join("profile.yaml"),
        "policyMode: full_access\nmodel:\n  default:\n    model: deepseek/deepseek-v4-pro\n",
    )
    .unwrap();
    let repository = Arc::new(
        SqliteSessionRepository::new(root.join("sessions"))
            .await
            .unwrap(),
    );
    let cwd = root.to_path_buf();
    let service = SessionService::from_profile(
        repository.clone(),
        LoadedAgentProfile::load(root).unwrap(),
        Arc::new(move |_, _| Ok(cwd.clone())),
    )
    .unwrap();
    (repository, service)
}

pub(crate) async fn test_service_with_channel_model() -> (
    tempfile::TempDir,
    Arc<SqliteSessionRepository>,
    SessionService,
    mpsc::UnboundedReceiver<RecordedRequest>,
) {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = test_service_in(root.path()).await;
    let (tx, rx) = mpsc::unbounded_channel();
    service.replace_model_for_test(Arc::new(ChannelModel(tx)));
    (root, repository, service, rx)
}

pub(crate) async fn next_request(
    rx: &mut mpsc::UnboundedReceiver<RecordedRequest>,
) -> RecordedRequest {
    tokio::time::timeout(Duration::from_secs(10), rx.recv())
        .await
        .expect("timed out waiting for model request")
        .expect("model request channel closed")
}

pub(crate) async fn wait_turn_completed(events: &mut mpsc::Receiver<Arc<SessionEvent>>) {
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            match &events.recv().await.unwrap().payload {
                SessionEventPayload::TurnCompleted { .. } => return,
                SessionEventPayload::TurnFailed { error, .. } => {
                    panic!("unexpected TurnFailed: {error}");
                }
                _ => {}
            }
        }
    })
    .await
    .expect("timed out waiting for TurnCompleted");
}
