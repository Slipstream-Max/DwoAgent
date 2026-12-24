use super::*;
use dwo_agent_service::*;
use dwo_channel_api::ChannelSessionItem;
use std::path::Path;
use tokio::sync::mpsc;

struct TestHost {
    account_names: Mutex<Vec<(dwo_channel_api::ChannelKind, String, String)>>,
    views: Mutex<HashMap<SessionId, SessionView>>,
    watchers: Mutex<HashMap<SessionId, mpsc::Sender<Arc<SessionEvent>>>>,
    replies: Mutex<Vec<(SessionId, EndpointId, QuestionnaireReply)>>,
    prompts: Mutex<Vec<MessageContent>>,
}

#[async_trait]
impl ChannelHost for TestHost {
    async fn rename_channel_account(
        &self,
        channel: dwo_channel_api::ChannelKind,
        account_id: &str,
        name: &str,
    ) -> Result<()> {
        self.account_names
            .lock()
            .await
            .push((channel, account_id.into(), name.into()));
        Ok(())
    }

    fn profile_root_path(&self) -> &Path {
        Path::new(".")
    }
    async fn list_sessions(&self, _: bool, _: Option<&SessionId>) -> Result<Vec<SessionListItem>> {
        unreachable!()
    }
    async fn list_channel_sessions(&self, _: Option<&str>) -> Result<Vec<ChannelSessionItem>> {
        unreachable!()
    }
    async fn list_skills(&self, _: Option<&SessionId>) -> Result<Vec<(String, String)>> {
        unreachable!()
    }
    async fn session_options(&self, _: &SessionId) -> Result<dwo_protocol::SessionOptions> {
        unreachable!()
    }
    async fn create_session(&self, _: SessionCreateRequest) -> Result<SessionHeader> {
        unreachable!()
    }
    async fn cancel_session(&self, _: &SessionId, _: Option<TurnId>) -> Result<()> {
        unreachable!()
    }
    async fn compact_session(&self, _: &SessionId, _: EndpointId) -> Result<CompactionAccepted> {
        unreachable!()
    }
    async fn prompt_internal(&self, _: &SessionId, _: MessageContent) -> Result<TurnId> {
        unreachable!()
    }
    async fn set_session_config(&self, _: &SessionId, _: SessionConfigUpdate) -> Result<()> {
        unreachable!()
    }
    async fn resolve_session_permission(
        &self,
        _: &SessionId,
        _: EndpointId,
        _: String,
        _: ConfirmationDecision,
    ) -> Result<()> {
        unreachable!()
    }

    async fn watch_session(&self, id: &SessionId) -> Result<SessionWatch> {
        let view = self
            .views
            .lock()
            .await
            .get(id)
            .context("missing session")?
            .clone();
        let (sender, events) = mpsc::channel(16);
        self.watchers.lock().await.insert(id.clone(), sender);
        Ok(SessionWatch { view, events })
    }

    async fn prompt_session(
        &self,
        _: &SessionId,
        _: EndpointId,
        content: MessageContent,
    ) -> Result<PromptAccepted> {
        self.prompts.lock().await.push(content);
        Ok(PromptAccepted {
            turn_id: TurnId::new(),
            message_id: MessageId::new(),
            before_step: None,
        })
    }

    async fn answer_questionnaire(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
        reply: QuestionnaireReply,
    ) -> Result<QuestionnaireReceipt> {
        let pending = self
            .views
            .lock()
            .await
            .get_mut(id)
            .unwrap()
            .record
            .pending_questionnaire
            .take()
            .ok_or(SessionServiceError::QuestionnaireNotPending)?;
        self.replies
            .lock()
            .await
            .push((id.clone(), endpoint, reply));
        Ok(QuestionnaireReceipt {
            questionnaire_id: pending.id.to_string(),
            turn_id: TurnId::new(),
            message_id: Some(MessageId::new()),
        })
    }
}

struct Transport(mpsc::UnboundedSender<String>);

#[async_trait]
impl ConversationTransport for Transport {
    async fn send_text(&self, text: &str) -> Result<()> {
        Ok(self.0.send(text.to_string())?)
    }
    async fn save_selected_session(&self, _: Option<&str>) -> Result<()> {
        Ok(())
    }
}

fn view(id: &SessionId, pending: bool) -> SessionView {
    let record = SessionRecord::new(
        id.clone(),
        "Test".into(),
        SessionWorkspace::Managed,
        ".".into(),
        SessionMode::FullAccess,
        SessionLlmSettings::default(),
    );
    let turn_id = TurnId::new();
    SessionView {
        record: SessionHeader {
            info: record.info,
            llm: record.llm,
            current_plan: record.current_plan,
            pending_questionnaire: pending.then(questionnaire),
            auto_title_pending: false,
            has_conversation: true,
            current_tokens: 0,
            last_request_usage: None,
        },
        spine: Vec::new(),
        has_more_spine: false,
        spine_reset: false,
        transcript: vec![
            ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: turn_id.clone(),
                origin: EndpointId::new(),
                content: MessageContent::text("之前的问题"),
                source: None,
                relay: None,
                before_step: Some(0),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(),
                thought_message_id: MessageId::new(),
                turn_id,
                content: "之前的回答".into(),
                reasoning: None,
                tool_calls: Vec::new(),
                step_id: Some(0),
            }),
            // Resolved questionnaires remain in history and must not be
            // mistaken for the current pending questionnaire during /use.
            ClientTranscriptEvent::new(SessionEventPayload::QuestionnaireRequested {
                questionnaire_id: "questionnaire-historical".into(),
                turn_id: TurnId::new(),
                questions: vec![dwo_tools::QuestionnaireQuestion {
                    question: "已经回答的历史问题".into(),
                    options: Vec::new(),
                    multiple: false,
                }],
            }),
            ClientTranscriptEvent::new(SessionEventPayload::QuestionnaireResolved {
                questionnaire_id: "questionnaire-historical".into(),
            }),
        ],
        turns: Vec::new(),
        usage: SessionUsageSnapshot {
            used: 0,
            size: 1000,
            compact_soft_tokens: None,
            last_request: None,
        },
        phase: RuntimePhase::Idle,
        active_turn_id: None,
        loaded: false,
        active_step: None,
        pending_permission: None,
        terminal_views: Vec::new(),
        live_terminal_ids: Vec::new(),
        seq: 10,
    }
}

fn questionnaire() -> PendingQuestionnaire {
    PendingQuestionnaire {
        id: QuestionnaireId::parse("questionnaire-internal-only").unwrap(),
        questions: vec![dwo_tools::QuestionnaireQuestion {
            question: "默认收起还是展开？".into(),
            options: vec!["收起".into(), "展开".into()],
            multiple: false,
        }],
    }
}

fn setup(
    replay_turns: usize,
    pending: bool,
) -> (
    Arc<TestHost>,
    SessionBridge,
    mpsc::UnboundedReceiver<String>,
    SessionId,
) {
    let id = SessionId::parse("session-first").unwrap();
    let host = Arc::new(TestHost {
        account_names: Mutex::new(Vec::new()),
        views: Mutex::new(HashMap::from([(id.clone(), view(&id, pending))])),
        watchers: Mutex::new(HashMap::new()),
        replies: Mutex::new(Vec::new()),
        prompts: Mutex::new(Vec::new()),
    });
    let (sender, messages) = mpsc::unbounded_channel();
    let bridge = SessionBridge::new(
        host.clone(),
        ConversationId::new("weixin", "peer"),
        replay_turns,
        OutputMode::Last,
        None,
        Arc::new(Transport(sender)),
    );
    (host, bridge, messages, id)
}

#[tokio::test]
async fn name_command_targets_the_sending_account_without_a_session_or_prompt() {
    let (host, first, mut messages, _) = setup(0, false);
    let (sender, mut second_messages) = mpsc::unbounded_channel();
    let second = SessionBridge::new(
        host.clone(),
        ConversationId::new("weixin", "second-account"),
        0,
        OutputMode::Last,
        None,
        Arc::new(Transport(sender)),
    );
    assert_eq!(
        first
            .execute(crate::command::parse_command("/name 我的微信").unwrap())
            .await
            .unwrap(),
        vec!["账号备注已更新为：我的微信"]
    );
    second
        .execute(crate::command::parse_command("/name 工作号").unwrap())
        .await
        .unwrap();
    assert_eq!(
        *host.account_names.lock().await,
        vec![
            (
                dwo_channel_api::ChannelKind::Weixin,
                "peer".into(),
                "我的微信".into()
            ),
            (
                dwo_channel_api::ChannelKind::Weixin,
                "second-account".into(),
                "工作号".into()
            ),
        ]
    );
    assert!(host.prompts.lock().await.is_empty());
    assert!(host.watchers.lock().await.is_empty());
    assert!(first.selected_session_id.lock().await.is_none());
    assert!(second.selected_session_id.lock().await.is_none());
    assert!(messages.try_recv().is_err());
    assert!(second_messages.try_recv().is_err());
}

async fn next(messages: &mut mpsc::UnboundedReceiver<String>) -> String {
    tokio::time::timeout(std::time::Duration::from_secs(2), messages.recv())
        .await
        .unwrap()
        .unwrap()
}

#[tokio::test]
async fn use_replays_pending_questionnaire_after_history_and_keeps_listening() {
    let (host, bridge, mut messages, id) = setup(3, true);
    assert!(
        bridge
            .execute(crate::command::parse_command("/use session-first").unwrap())
            .await
            .unwrap()
            .is_empty()
    );
    let history = next(&mut messages).await;
    assert!(history.contains("之前的问题") && history.contains("之前的回答"));
    let pending = next(&mut messages).await;
    assert!(pending.contains("默认收起还是展开？") && pending.contains("DwoAgent"));
    assert!(!pending.contains("internal-only") && !pending.contains("questionnaire-"));

    // Duplicate delivery of the snapshot questionnaire is suppressed. A later
    // questionnaire from the selected session is forwarded without a new prompt.
    let sender = host.watchers.lock().await[&id].clone();
    for (index, pending) in [
        questionnaire(),
        PendingQuestionnaire {
            id: QuestionnaireId::new(),
            questions: vec![dwo_tools::QuestionnaireQuestion {
                question: "新的问题".into(),
                options: Vec::new(),
                multiple: false,
            }],
        },
    ]
    .into_iter()
    .enumerate()
    {
        sender
            .send(Arc::new(SessionEvent {
                session_id: id.clone(),
                seq: 11 + index as u64,
                payload: SessionEventPayload::QuestionnaireRequested {
                    questionnaire_id: pending.id.to_string(),
                    turn_id: TurnId::new(),
                    questions: pending.questions,
                },
            }))
            .await
            .unwrap();
    }
    assert!(next(&mut messages).await.contains("新的问题"));
    bridge.stop().await;
}

#[tokio::test]
async fn use_does_not_replay_resolved_questionnaires_and_plain_messages_do_not_answer() {
    let (host, bridge, mut messages, id) = setup(0, false);
    bridge
        .execute(crate::command::parse_command("/use session-first").unwrap())
        .await
        .unwrap();
    next(&mut messages).await;
    host.views
        .lock()
        .await
        .get_mut(&id)
        .unwrap()
        .record
        .pending_questionnaire = Some(questionnaire());
    bridge
        .submit_prompt(MessageContent::text("普通聊天，继续工作"))
        .await
        .unwrap();
    assert!(
        host.views.lock().await[&id]
            .record
            .pending_questionnaire
            .is_some()
    );
    assert!(host.replies.lock().await.is_empty());
    assert_eq!(host.prompts.lock().await.len(), 1);
    bridge.stop().await;
    assert!(
        messages.try_recv().is_err(),
        "history must not recreate a resolved questionnaire"
    );
}

#[tokio::test]
async fn use_during_work_preserves_the_final_response_from_its_snapshot() {
    let (host, bridge, mut messages, id) = setup(0, true);
    let active = {
        let mut views = host.views.lock().await;
        let view = views.get_mut(&id).unwrap();
        let SessionEventPayload::AssistantCompleted { turn_id, .. } = &view.transcript[1].payload
        else {
            unreachable!()
        };
        let active = turn_id.clone();
        view.active_turn_id = Some(active.clone());
        view.phase = RuntimePhase::Running;
        active
    };
    bridge
        .execute(crate::command::parse_command("/use session-first").unwrap())
        .await
        .unwrap();
    assert!(next(&mut messages).await.contains("Prompt turn is running"));
    assert!(next(&mut messages).await.contains("DwoAgent"));
    host.watchers.lock().await[&id]
        .send(Arc::new(SessionEvent {
            session_id: id.clone(),
            seq: 11,
            payload: SessionEventPayload::TurnCompleted { turn_id: active },
        }))
        .await
        .unwrap();
    assert_eq!(next(&mut messages).await, "之前的回答");
    bridge.stop().await;
}
