use super::*;
use crate::test_support::{
    RecordedRequest, next_request, test_service_with_channel_model, wait_turn_completed as terminal,
};
use crate::{QuestionnaireReply, SessionEvent, SqliteSessionRepository, UserMessageSource};
use dwo_context::ContentBlock;
use serde_json::json;

fn response() -> ModelReply {
    serde_json::from_value(json!({
        "content":"继续工作后的结果", "finish_reason":"stop","tool_calls":[],
        "usage":{"input_tokens":0,"output_tokens":0,"total_tokens":0}
    }))
    .unwrap()
}

async fn check_flow(running: bool, skip: bool) {
    let (root, repository, service, mut requests) = test_service_with_channel_model().await;
    let cwd = root.path().to_path_buf();
    let id = service
        .create(NewSession {
            title: Some("Questionnaire flow".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    // Simulate upgrading a database with a pending legacy questionnaire.
    let mut header = repository.load_header(&id).await.unwrap().unwrap();
    header.pending_questionnaire = Some(crate::PendingQuestionnaire {
        id: crate::QuestionnaireId::new(),
        questions: serde_json::from_value(json!([
            {"question":"默认显示方式？", "options":["收起","展开"]},
            {"question":"支持哪些格式？", "options":["Markdown","图片","SVG"], "multiple":true}
        ]))
        .unwrap(),
    });
    repository.save_header(&header).await.unwrap();
    let endpoint = EndpointId::parse("weixin-peer").unwrap();
    let mut events = service.watch(&id).await.unwrap().events;
    let first = service
        .prompt(&id, EndpointId::new(), MessageContent::text("优化聊天界面"))
        .await
        .unwrap();
    let continuation = next_request(&mut requests).await.respond;
    let pending = service
        .watch(&id)
        .await
        .unwrap()
        .view
        .record
        .pending_questionnaire
        .unwrap();
    if !running {
        continuation.send(response()).unwrap();
        terminal(&mut events).await;
        service.unload_idle(std::time::Duration::ZERO).await;
        assert!(!service.watch(&id).await.unwrap().view.loaded);
        assert!(
            service
                .watch(&id)
                .await
                .unwrap()
                .view
                .record
                .pending_questionnaire
                .is_some()
        );
    } else {
        // Keep the outstanding request alive until the IM reply is accepted.
        let raw = "1a 2bc\n默认收起，图片和 SVG 都要";
        let reply = if skip {
            QuestionnaireReply::Skip
        } else {
            QuestionnaireReply::Text { text: raw.into() }
        };
        let receipt = service
            .answer_questionnaire(&id, endpoint.clone(), None, reply)
            .await
            .unwrap();
        assert_eq!(receipt.turn_id, first.turn_id);
        continuation.send(response()).unwrap();
        finish_reply(
            &service,
            &repository,
            &id,
            &endpoint,
            &pending.id.to_string(),
            &mut requests,
            &mut events,
            raw,
            skip,
        )
        .await;
        service.shutdown().await;
        return;
    }
    let raw = "默认收起就好\n只用一句话回答，不用按题号整理";
    let reply = if skip {
        QuestionnaireReply::Skip
    } else {
        QuestionnaireReply::Text { text: raw.into() }
    };
    let receipt = service
        .answer_questionnaire(&id, endpoint.clone(), None, reply)
        .await
        .unwrap();
    assert_ne!(receipt.turn_id, first.turn_id);
    finish_reply(
        &service,
        &repository,
        &id,
        &endpoint,
        &pending.id.to_string(),
        &mut requests,
        &mut events,
        raw,
        skip,
    )
    .await;
    service.shutdown().await;
}

#[allow(clippy::too_many_arguments)]
async fn finish_reply(
    service: &SessionService,
    repository: &SqliteSessionRepository,
    id: &SessionId,
    endpoint: &EndpointId,
    questionnaire_id: &str,
    requests: &mut mpsc::UnboundedReceiver<RecordedRequest>,
    events: &mut mpsc::Receiver<Arc<SessionEvent>>,
    raw: &str,
    skip: bool,
) {
    let req = next_request(requests).await;
    let (messages, reply) = (req.messages, req.respond);
    let input = (0..messages.len())
        .map(|index| messages.read(index).unwrap())
        .flat_map(|message| message.content.clone().into_blocks())
        .filter_map(|block| match block {
            ContentBlock::Text { text, .. } => Some(text.to_string()),
            _ => None,
        })
        .collect::<Vec<_>>()
        .join("\n");
    if skip {
        assert!(input.contains("用户跳过了问卷。"));
    } else {
        assert!(input.contains(raw));
        assert!(input.contains("问题1：默认显示方式？\nA. 收起\nB. 展开"));
        assert!(input.contains("C. SVG"));
    }
    assert!(
        service
            .watch(id)
            .await
            .unwrap()
            .view
            .record
            .pending_questionnaire
            .is_none()
    );
    assert!(
        repository
            .load_header(id)
            .await
            .unwrap()
            .unwrap()
            .pending_questionnaire
            .is_none()
    );
    assert!(matches!(
        service
            .answer_questionnaire(id, endpoint.clone(), None, QuestionnaireReply::Skip)
            .await,
        Err(SessionServiceError::QuestionnaireNotPending)
    ));

    reply.send(response()).unwrap();
    terminal(events).await;
    let transcript = repository.load_transcript(id).await.unwrap();
    assert!(transcript.iter().any(|event| matches!(&event.payload,
        SessionEventPayload::QuestionnaireResolved { questionnaire_id: resolved } if resolved == questionnaire_id)));
    assert!(transcript.iter().any(|event| matches!(&event.payload,
        SessionEventPayload::UserPromptSubmitted { origin, source: Some(UserMessageSource::Questionnaire), .. } if origin == endpoint)));
}

#[tokio::test]
async fn free_text_answers_join_running_work_and_survive_idle_reload() {
    check_flow(true, false).await;
    check_flow(false, false).await;
}

#[tokio::test]
async fn skipping_resolves_pending_questionnaires_during_work_and_after_completion() {
    check_flow(true, true).await;
    check_flow(false, true).await;
}
