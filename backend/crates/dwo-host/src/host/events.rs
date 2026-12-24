use std::collections::VecDeque;
use std::sync::Arc;

use dwo_agent_service::{SessionId, SessionListQuery, SessionService};
use serde::Serialize;
use serde_json::{Value, json};
use tokio::sync::{Mutex, broadcast};

const HISTORY_LIMIT: usize = 256;
const BROADCAST_CAPACITY: usize = 64;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HostEvent {
    pub seq: u64,
    pub event: String,
    pub params: Value,
    // The same sequence is used by legacy and state-aware clients. Never
    // serialize the richer payload until an authorized peer opts in.
    #[serde(skip)]
    state_params: Option<Arc<Value>>,
}

impl HostEvent {
    pub fn include_session_state(&mut self) {
        if let Some(params) = self.state_params.take() {
            self.params = Arc::unwrap_or_clone(params);
        } else if self.event == "session.notified" && self.params["kind"] == "permission" {
            // Legacy permission notifications include the full tool input.
            // State clients inspect that in the approval view instead.
            let tool = self.params["pendingApproval"]["toolName"]
                .as_str()
                .unwrap_or_default()
                .chars()
                .take(96)
                .collect::<String>();
            self.params["detail"] = json!(tool);
            if let Some(approval) = self.params["pendingApproval"].as_object_mut() {
                approval.insert("toolName".into(), json!(tool));
                approval.insert("title".into(), json!(tool));
            }
        }
    }
}

struct EventState {
    next_seq: u64,
    history: VecDeque<HostEvent>,
}

pub(crate) struct HostEventHub {
    boot_id: String,
    state: Mutex<EventState>,
    tx: broadcast::Sender<HostEvent>,
}

impl HostEventHub {
    pub(crate) fn new() -> Self {
        let (tx, _) = broadcast::channel(BROADCAST_CAPACITY);
        Self {
            boot_id: uuid::Uuid::new_v4().to_string(),
            state: Mutex::new(EventState {
                next_seq: 1,
                history: VecDeque::new(),
            }),
            tx,
        }
    }

    pub(crate) fn boot_id(&self) -> &str {
        &self.boot_id
    }

    pub(crate) async fn current_cursor(&self) -> u64 {
        self.state.lock().await.next_seq.saturating_sub(1)
    }

    pub(crate) async fn publish(&self, event: impl Into<String>, params: Value) -> HostEvent {
        self.publish_inner(event.into(), params, None).await
    }

    /// Capture once per change, before assigning its cursor. Replaying a
    /// cursor must not read today's state for a historical event.
    pub(crate) async fn publish_session_change(&self, service: &SessionService, id: SessionId) {
        let params = json!({"sessionId": id});
        let state_params = match service
            .list_compact(SessionListQuery::default(), Some(vec![id.clone()]))
            .await
        {
            Ok(mut page) => match page.sessions.pop() {
                Some(mut row) => {
                    if let Some(approval) = &mut row.pending_approval {
                        approval.tool_name = approval.tool_name.chars().take(96).collect();
                        approval.title.clone_from(&approval.tool_name);
                    }
                    // Invalid paths or oversized metadata fall back to the
                    // legacy ID hint. A failed read must never imply deletion.
                    serde_json::to_value(row).ok().and_then(|session| {
                        let bytes = serde_json::to_vec(&session).ok()?;
                        (bytes.len() <= 4096).then(|| json!({"sessionId": id, "session": session}))
                    })
                }
                None => Some(json!({"sessionId": id, "removed": true})),
            },
            Err(_) => None,
        };
        self.publish_inner("session.changed".into(), params, state_params.map(Arc::new))
            .await;
    }

    async fn publish_inner(
        &self,
        event: String,
        params: Value,
        state_params: Option<Arc<Value>>,
    ) -> HostEvent {
        {
            let mut state = self.state.lock().await;
            let event = HostEvent {
                seq: state.next_seq,
                event,
                params,
                state_params,
            };
            state.next_seq = state.next_seq.saturating_add(1);
            state.history.push_back(event.clone());
            if state.history.len() > HISTORY_LIMIT {
                state.history.pop_front();
            }
            // Broadcast under the sequence lock so concurrent publishers cannot
            // deliver a later patch ahead of an earlier one.
            let _ = self.tx.send(event.clone());
            event
        }
    }

    pub(crate) async fn read(
        &self,
        cursor: Option<u64>,
        limit: usize,
        event_name: Option<&str>,
    ) -> EventReadResult {
        self.read_for_boot(cursor, limit, event_name, None).await
    }

    pub(crate) async fn read_for_boot(
        &self,
        cursor: Option<u64>,
        limit: usize,
        event_name: Option<&str>,
        expected_boot: Option<&str>,
    ) -> EventReadResult {
        let limit = limit.clamp(1, HISTORY_LIMIT);
        let state = self.state.lock().await;
        let head = state.next_seq.saturating_sub(1);
        let start = cursor.unwrap_or(0).min(head);
        let oldest_cursor = state.history.front().map_or(start, |event| event.seq);
        let truncated =
            cursor.is_some_and(|value| value > head || value.saturating_add(1) < oldest_cursor);
        // State clients with a boot ID must refresh a discontinuous snapshot.
        // Take the watermark under the same lock and skip cloning unusable rows.
        if expected_boot.is_some_and(|boot| boot != self.boot_id || truncated) {
            return EventReadResult {
                boot_id: self.boot_id.clone(),
                cursor: start,
                next_cursor: head,
                oldest_cursor,
                truncated: true,
                events: Vec::new(),
            };
        }
        let events = state
            .history
            .iter()
            .filter(|event| event.seq > start)
            .filter(|event| event_name.is_none_or(|name| name == event.event))
            .take(limit)
            .cloned()
            .collect::<Vec<_>>();
        let next_cursor = events.last().map_or(start, |event| event.seq);
        EventReadResult {
            boot_id: self.boot_id.clone(),
            cursor: start,
            next_cursor,
            oldest_cursor,
            truncated,
            events,
        }
    }

    pub(crate) fn subscribe(&self) -> broadcast::Receiver<HostEvent> {
        self.tx.subscribe()
    }

    #[cfg(test)]
    pub(crate) async fn cursor(&self) -> u64 {
        self.state.lock().await.next_seq.saturating_sub(1)
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EventReadResult {
    pub boot_id: String,
    pub cursor: u64,
    pub next_cursor: u64,
    pub oldest_cursor: u64,
    pub truncated: bool,
    pub events: Vec<HostEvent>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn events_have_monotonic_cursors_and_replay() {
        let hub = HostEventHub::new();
        hub.publish("config.changed", serde_json::json!({"source": "api"}))
            .await;
        hub.publish("skill.changed", serde_json::json!({"name": "demo"}))
            .await;

        let result = hub.read(Some(0), 10, None).await;
        assert_eq!(result.events.len(), 2);
        assert_eq!(result.events[0].seq, 1);
        assert_eq!(result.events[1].seq, 2);
        assert_eq!(result.next_cursor, 2);
        assert!(!result.truncated);

        let filtered = hub.read(Some(0), 10, Some("skill.changed")).await;
        assert_eq!(filtered.events.len(), 1);
        assert_eq!(filtered.events[0].seq, 2);

        let current = hub
            .read_for_boot(Some(1), 10, None, Some(hub.boot_id()))
            .await;
        assert!(!current.truncated);
        assert_eq!(current.events.len(), 1);
        let restarted = hub.read_for_boot(Some(1), 10, None, Some("old")).await;
        assert!(restarted.truncated);
        assert!(restarted.events.is_empty());
        assert_eq!(restarted.next_cursor, 2);
    }

    #[tokio::test]
    async fn sustained_publish_load_has_bounded_history_and_runtime() {
        let hub = HostEventHub::new();
        let total = HISTORY_LIMIT * 4;
        tokio::time::timeout(std::time::Duration::from_secs(5), async {
            for index in 0..total {
                hub.publish("load.test", serde_json::json!({"index": index}))
                    .await;
            }
        })
        .await
        .expect("publishing bounded events took more than five seconds");

        let state = hub.state.lock().await;
        assert_eq!(state.history.len(), HISTORY_LIMIT);
        assert_eq!(
            state.history.front().unwrap().seq,
            (total - HISTORY_LIMIT + 1) as u64
        );
        assert_eq!(state.history.back().unwrap().seq, total as u64);
        drop(state);

        let replay = hub.read(Some(0), 200, None).await;
        assert!(replay.truncated);
        assert_eq!(replay.events.len(), 200);
        assert_eq!(replay.oldest_cursor, (total - HISTORY_LIMIT + 1) as u64);
        let expired = hub
            .read_for_boot(Some(0), 200, None, Some(hub.boot_id()))
            .await;
        assert!(expired.truncated);
        assert!(expired.events.is_empty());
        assert_eq!(expired.next_cursor, total as u64);
    }
}
