use super::*;
use crate::adapters::qq::stream::{QqLiveStream, QqStreamWriter, tests::Writer};
use dwo_agent_service::{MessageId, SessionEvent};
use std::time::Duration;

struct TestQqTransport {
    writer: Arc<Writer>,
    interval: Duration,
}

impl TestQqTransport {
    fn new(writer: Arc<Writer>) -> Arc<Self> {
        Arc::new(Self {
            writer,
            interval: Duration::from_millis(20),
        })
    }
}

#[async_trait]
impl ConversationTransport for TestQqTransport {
    fn stream_interval(&self) -> Duration {
        self.interval
    }

    async fn begin_stream(&self, _turn_id: &TurnId) -> Option<Box<dyn LiveStream>> {
        Some(Box::new(QqLiveStream::new(self.writer.clone())))
    }

    async fn send_text(&self, text: &str) -> Result<()> {
        self.writer.write_chunk(text).await
    }

    async fn save_selected_session(&self, _: Option<&str>) -> Result<()> {
        Ok(())
    }
}

async fn wait_visible(writer: &Writer, expected: &str) {
    tokio::time::timeout(Duration::from_secs(5), async {
        while writer.visible().await != expected {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("expected streamed text before completion");
}

fn completed(turn_id: &TurnId, text: &str, step: u64) -> SessionEventPayload {
    SessionEventPayload::AssistantCompleted {
        turn_id: turn_id.clone(),
        message_id: MessageId::new(),
        thought_message_id: MessageId::new(),
        content: text.into(),
        reasoning: Some("private reasoning must not be sent".into()),
        tool_calls: vec![],
        step_id: Some(step),
    }
}

#[tokio::test]
async fn immediate_bridge_streams_live_deltas_and_seals_in_ordered_segments() {
    let writer = Arc::new(Writer::default());
    let transport = TestQqTransport::new(writer.clone());
    let session = SessionId::new();
    let turn = TurnId::new();
    let message = MessageId::new();
    let (tx, rx) = tokio::sync::mpsc::channel(8);
    let worker = tokio::spawn(stream_session_with_output_mode(
        transport,
        EndpointId::new(),
        session.clone(),
        rx,
        OutputMode::Immediate,
    ));
    let text = "甲𠮷b".repeat(1500);
    let mut previous = String::new();
    for (i, len) in [1700, 2200, 4100].into_iter().enumerate() {
        let partial: String = text.chars().take(len).collect();
        tx.send(Arc::new(SessionEvent {
            seq: i as u64,
            session_id: session.clone(),
            payload: SessionEventPayload::AssistantDelta {
                message_id: message.clone(),
                turn_id: turn.clone(),
                step_id: 0,
                revision: i as u64 + 1,
                delta: partial[previous.len()..].to_owned(),
            },
        }))
        .await
        .unwrap();
        previous = partial;
    }
    wait_visible(&writer, &previous).await;
    for (i, payload) in [
        completed(&turn, &text, 0),
        SessionEventPayload::TurnCompleted { turn_id: turn },
    ]
    .into_iter()
    .enumerate()
    {
        tx.send(Arc::new(SessionEvent {
            seq: 4 + i as u64,
            session_id: session.clone(),
            payload,
        }))
        .await
        .unwrap();
    }
    drop(tx);
    worker.await.unwrap();
    writer.assert_streams(3, true).await;
    assert_eq!(writer.visible().await, text);
}

#[tokio::test]
async fn live_long_reply_rolls_over_segments_and_seals_without_plain_repost() {
    let writer = Arc::new(Writer::default());
    let mut stream = Box::new(QqLiveStream::new(writer.clone()));
    let text = format!("completed\n{}", "结论𠮷".repeat(1500));
    let first: String = text.chars().take(2000).collect();
    let second: String = text.chars().take(4000).collect();
    stream.update(&first).await.unwrap();
    assert_eq!(writer.visible().await, first);
    stream.update(&second).await.unwrap();
    assert_eq!(writer.visible().await, second);
    stream.finish(&text).await.unwrap();
    writer.assert_streams(3, true).await;
    assert_eq!(writer.visible().await, text);
}

#[tokio::test]
async fn final_only_bridge_preserves_answer_selection_without_emitting_intermediate_steps() {
    let writer = Arc::new(Writer::default());
    let transport = TestQqTransport::new(writer.clone());
    let session = SessionId::new();
    let turn = TurnId::new();
    let (tx, rx) = tokio::sync::mpsc::channel(8);
    let worker = tokio::spawn(stream_session_with_output_mode(
        transport,
        EndpointId::new(),
        session.clone(),
        rx,
        OutputMode::Last,
    ));
    tx.send(Arc::new(SessionEvent {
        seq: 1,
        session_id: session.clone(),
        payload: completed(&turn, "intermediate answer", 0),
    }))
    .await
    .unwrap();
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert_eq!(writer.visible().await, "");
    let text = "结论𠮷".repeat(1500);
    for (i, payload) in [
        completed(&turn, &text, 1),
        SessionEventPayload::TurnCompleted { turn_id: turn },
    ]
    .into_iter()
    .enumerate()
    {
        tx.send(Arc::new(SessionEvent {
            seq: 2 + i as u64,
            session_id: session.clone(),
            payload,
        }))
        .await
        .unwrap();
    }
    let expected = render_completed_response(&text);
    wait_visible(&writer, &expected).await;
    drop(tx);
    worker.await.unwrap();
    writer.assert_streamed(&expected).await;
}

#[tokio::test]
async fn separate_immediate_steps_get_independent_segments_without_turn_end_replay() {
    let writer = Arc::new(Writer::default());
    let transport = TestQqTransport::new(writer.clone());
    let session = SessionId::new();
    let turn = TurnId::new();
    let (tx, rx) = tokio::sync::mpsc::channel(8);
    let worker = tokio::spawn(stream_session_with_output_mode(
        transport,
        EndpointId::new(),
        session.clone(),
        rx,
        OutputMode::Immediate,
    ));
    let first = "first step ".repeat(400);
    let second = "second step ".repeat(400);
    for (i, payload) in [
        completed(&turn, &first, 0),
        completed(&turn, &second, 1),
        SessionEventPayload::TurnCompleted { turn_id: turn },
    ]
    .into_iter()
    .enumerate()
    {
        tx.send(Arc::new(SessionEvent {
            seq: i as u64,
            session_id: session.clone(),
            payload,
        }))
        .await
        .unwrap();
    }
    drop(tx);
    worker.await.unwrap();
    writer.assert_streams(6, true).await;
    assert_eq!(writer.visible().await, format!("{first}{second}"));
}

#[tokio::test]
async fn qq_openui_never_streams_source_even_across_a_split_fence() {
    let writer = Arc::new(Writer::default());
    let session = SessionId::new();
    let turn = TurnId::new();
    let message = MessageId::new();
    let (tx, rx) = tokio::sync::mpsc::channel(8);
    let worker = tokio::spawn(stream_session_with_output_mode(
        TestQqTransport::new(writer.clone()),
        EndpointId::new(),
        session.clone(),
        rx,
        OutputMode::Immediate,
    ));
    let parts = [
        "出行安排\n~~~op",
        "enui\nroot = Stack([Table([\"日期\"], [[\"周六\"]])])\n~~~",
    ];
    for (i, piece) in parts.iter().enumerate() {
        tx.send(Arc::new(SessionEvent {
            seq: i as u64 + 1,
            session_id: session.clone(),
            payload: SessionEventPayload::AssistantDelta {
                message_id: message.clone(),
                turn_id: turn.clone(),
                step_id: 0,
                revision: i as u64 + 1,
                delta: piece.to_string(),
            },
        }))
        .await
        .unwrap();
        tokio::time::sleep(Duration::from_millis(45)).await;
        let shown = writer.visible().await;
        assert!("出行安排\n".starts_with(&shown), "{shown}");
    }
    for (i, payload) in [
        completed(&turn, &parts.concat(), 0),
        SessionEventPayload::TurnCompleted { turn_id: turn },
    ]
    .into_iter()
    .enumerate()
    {
        tx.send(Arc::new(SessionEvent {
            seq: i as u64 + 3,
            session_id: session.clone(),
            payload,
        }))
        .await
        .unwrap();
    }
    drop(tx);
    worker.await.unwrap();
    let shown = writer.visible().await;
    assert!(shown.contains("日期 周六"), "{shown}");
    assert_eq!(shown.matches("出行安排").count(), 1);
    assert!(!shown.contains("Stack(") && !shown.contains("~~~"));
}
