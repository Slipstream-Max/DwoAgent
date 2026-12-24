use std::sync::Arc;
use std::time::Duration;

use dwo_agent_service::SessionEventPayload::{AssistantDelta, AssistantReasoningDelta};
use dwo_agent_service::{MessageId, SessionEvent, TurnId};
use tokio::sync::mpsc;
use tokio::time::{Instant, timeout_at};

const WINDOW: Duration = Duration::from_millis(16);
const MAX_BYTES: usize = 4 * 1024;

/// A window starts when a text fragment is sent, never on an idle timer.
/// The first fragment after a pause or a stream boundary goes out immediately.
pub(super) struct WatchEvents {
    source: mpsc::Receiver<Arc<SessionEvent>>,
    coalesce: bool,
    previous: Option<(Arc<SessionEvent>, Instant)>,
    lookahead: Option<Arc<SessionEvent>>,
}

impl WatchEvents {
    pub(super) fn new(source: mpsc::Receiver<Arc<SessionEvent>>, coalesce: bool) -> Self {
        Self {
            source,
            coalesce,
            previous: None,
            lookahead: None,
        }
    }

    pub(super) async fn recv(&mut self) -> Option<Arc<SessionEvent>> {
        if !self.coalesce {
            return self.source.recv().await;
        }
        let mut event = match self.lookahead.take() {
            Some(event) => event,
            None => self.source.recv().await?,
        };
        let previous = self.previous.take();
        let Some(fragment) = text(&event) else {
            return Some(event);
        };
        let mut bytes = fragment.delta.len();
        if let Some((last, deadline)) = previous
            && follows(&last, &event)
        {
            while bytes < MAX_BYTES && Instant::now() < deadline {
                let Ok(Some(next)) = timeout_at(deadline, self.source.recv()).await else {
                    break;
                };
                if let Some(part) = text(&next)
                    && bytes + part.delta.len() <= MAX_BYTES
                    && follows(&event, &next)
                {
                    // The hub shares events with other subscribers. Only mutate
                    // this watch's copy, using the final snapshot watermark.
                    match &mut Arc::make_mut(&mut event).payload {
                        AssistantDelta {
                            revision, delta, ..
                        }
                        | AssistantReasoningDelta {
                            revision, delta, ..
                        } => {
                            delta.push_str(part.delta);
                            *revision = part.revision;
                            bytes = delta.len();
                        }
                        _ => unreachable!(),
                    }
                } else {
                    self.lookahead = Some(next);
                    break;
                }
            }
        }
        if bytes < MAX_BYTES {
            self.previous = Some((event.clone(), Instant::now() + WINDOW));
        }
        Some(event)
    }
}

struct Text<'a> {
    turn: &'a TurnId,
    message: &'a MessageId,
    step: u64,
    revision: u64,
    delta: &'a str,
}

fn text(event: &SessionEvent) -> Option<Text<'_>> {
    match &event.payload {
        AssistantDelta {
            turn_id,
            message_id,
            step_id,
            revision,
            delta,
        }
        | AssistantReasoningDelta {
            turn_id,
            message_id,
            step_id,
            revision,
            delta,
        } => Some(Text {
            turn: turn_id,
            message: message_id,
            step: *step_id,
            revision: *revision,
            delta,
        }),
        _ => None,
    }
}

fn follows(last: &SessionEvent, next: &SessionEvent) -> bool {
    let (Some(a), Some(b)) = (text(last), text(next)) else {
        return false;
    };
    last.session_id == next.session_id
        && last.seq == next.seq
        && std::mem::discriminant(&last.payload) == std::mem::discriminant(&next.payload)
        && a.turn == b.turn
        && a.message == b.message
        && a.step == b.step
        && a.revision.checked_add(1) == Some(b.revision)
}
