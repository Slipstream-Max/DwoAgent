//! Daemon-wide human notifications.
//!
//! One session event fan-out feeds two consumers:
//! - desktop clients via the `session.notified` host event;
//! - channel accounts that opted into cross-session push.
//!
//! The session a channel account is currently attached to is skipped: that
//! conversation already receives the answer / permission request /
//! questionnaire through the normal bridge stream.

use std::sync::Arc;

use dwo_agent_service::{SessionEventNotice, SessionEventPayload, SessionId};
use dwo_channel_api::ChannelKind;
use serde_json::json;

use super::Host;

impl Host {
    pub(crate) fn start_session_notifier(self: &Arc<Self>) {
        let host = self.clone();
        let mut notices = self.service.subscribe_notices();
        let shutdown = self.shutdown.clone();
        tokio::spawn(async move {
            loop {
                let notice = tokio::select! {
                    _ = shutdown.cancelled() => break,
                    notice = notices.recv() => match notice {
                        Ok(notice) => notice,
                        Err(tokio::sync::broadcast::error::RecvError::Lagged(skipped)) => {
                            tracing::warn!(
                                event = "session.notice_lagged",
                                skipped,
                                "daemon-wide session notices were dropped for a slow consumer"
                            );
                            continue;
                        }
                        Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                    },
                };
                host.handle_session_notice(notice).await;
            }
        });
    }

    async fn handle_session_notice(self: &Arc<Self>, notice: SessionEventNotice) {
        let SessionEventNotice {
            session_id,
            payload,
        } = notice;
        // Page invalidations are machine events, never mobile push messages.
        if let SessionEventPayload::ToolCompleted { result, .. } = &payload
            && result.tool_name == "genui_page"
        {
            let r = &result.output;
            if r["changed"] == true && r["pageId"].is_string() {
                self.events
                    .publish(
                        "session.genui.changed",
                        json!({
                            "sessionId":session_id,"pageId":r["pageId"],"revision":r["revision"],
                            "deleted":r["action"]=="delete"
                        }),
                    )
                    .await;
            }
            return;
        }
        let Ok(status) = self.service.status(&session_id).await else {
            return;
        };
        let info = &status.record.info;
        // Subagents report completion back to their parent session; do not
        // spam desktop/channel human notifications when a child turn finishes.
        // Permission and questionnaire prompts still surface so the user can
        // respond when a child session needs approval.
        if info.parent_session_id.is_some()
            && matches!(&payload, SessionEventPayload::TurnCompleted { .. })
        {
            return;
        }
        let permission_notice = matches!(&payload, SessionEventPayload::PermissionRequested { .. });
        // Non-focused root sessions (and child permission/failure notices) may
        // need human attention; the channel account's selected session is
        // filtered later in push_to_channels.
        let short = dwo_agent_service::session_status::short_session_id(&session_id);
        let title = if info.title.trim().is_empty() {
            short.clone()
        } else {
            info.title.clone()
        };
        let permission_view = if permission_notice {
            self.service
                .watch(&session_id)
                .await
                .ok()
                .map(|watch| watch.view)
        } else {
            None
        };
        let Some(notice) = SessionNotice::from_payload(
            &title,
            &short,
            &payload,
            &status,
            permission_view.as_ref(),
        ) else {
            return;
        };

        // Desktop clients filter this by their own notification preferences.
        let mut event = json!({
            "kind": notice.kind,
            "sessionId": session_id.as_str(),
            "shortId": short,
            "title": title,
            "detail": notice.detail,
            "at": now_ms(),
        });
        // A manual schedule can reuse a chat session. Let its initiating client
        // replace just this turn's generic notice with the schedule result.
        if let SessionEventPayload::TurnCompleted { turn_id }
        | SessionEventPayload::TurnFailed { turn_id, .. } = &payload
        {
            event["turnId"] = json!(turn_id.to_string());
        }
        if let Some(approval) = notice.pending_approval {
            event["pendingApproval"] =
                serde_json::to_value(approval).unwrap_or(serde_json::Value::Null);
        }
        self.events.publish("session.notified", event).await;

        self.push_to_channels(
            &session_id,
            info.origin_account_id.as_deref(),
            &notice.channel_text,
        )
        .await;
    }

    async fn push_to_channels(
        self: &Arc<Self>,
        session_id: &SessionId,
        origin_account_id: Option<&str>,
        text: &str,
    ) {
        for kind in ChannelKind::ALL {
            let summary = match self.channels().summary(kind).await {
                Ok(summary) => summary,
                Err(error) => {
                    tracing::warn!(
                        event = "channel.notify_summary_failed",
                        channel = kind.as_str(),
                        error = %format!("{error:#}"),
                        "read channel accounts for notification failed"
                    );
                    continue;
                }
            };
            for account in summary.accounts {
                if !account.enabled {
                    continue;
                }
                let is_origin = origin_account_id == Some(account.id.as_str());
                if !account.notify && !is_origin {
                    continue;
                }
                if account.selected_session_id.as_deref() == Some(session_id.as_str()) {
                    continue;
                }
                if let Err(error) = self
                    .gateway()
                    .send_message(kind, Some(&account.id), text)
                    .await
                {
                    tracing::warn!(
                        event = "channel.notify_send_failed",
                        channel = kind.as_str(),
                        account = %account.id,
                        session_id = %session_id,
                        error = %format!("{error:#}"),
                        "push cross-session notification failed"
                    );
                }
            }
        }
    }
}

struct SessionNotice {
    kind: &'static str,
    detail: String,
    channel_text: String,
    pending_approval: Option<dwo_agent_service::PendingApprovalSummary>,
}

impl SessionNotice {
    fn from_payload(
        title: &str,
        short: &str,
        payload: &SessionEventPayload,
        status: &dwo_agent_service::SessionStatusSnapshot,
        permission_view: Option<&dwo_agent_service::SessionView>,
    ) -> Option<Self> {
        match payload {
            SessionEventPayload::TurnCompleted { .. } => {
                let preview = status
                    .last_answer
                    .as_deref()
                    .map(preview_line)
                    .filter(|line| !line.is_empty())
                    .unwrap_or_default();
                Some(Self {
                    kind: "completed",
                    detail: preview,
                    channel_text: format!("{title} 已完成\n/use {short} 查看结果"),
                    pending_approval: None,
                })
            }
            SessionEventPayload::TurnFailed { error, .. } => {
                let detail = preview_line(error);
                Some(Self {
                    kind: "failed",
                    detail: detail.clone(),
                    channel_text: format!("{title} 执行失败\n{detail}\n/use {short} 查看详情"),
                    pending_approval: None,
                })
            }
            SessionEventPayload::PermissionRequested { permission, .. } => {
                let request = permission_request_text(permission, permission_view);
                Some(Self {
                    kind: "permission",
                    detail: request.clone(),
                    channel_text: format!(
                        "{title} 请求权限\n{request}\n/allow {short} 或 /deny {short}"
                    ),
                    pending_approval: Some(dwo_agent_service::PendingApprovalSummary {
                        id: permission.request_id.clone(),
                        tool_call_id: permission.tool_call_id.clone(),
                        title: permission.tool_name.clone(),
                        tool_name: permission.tool_name.clone(),
                    }),
                })
            }
            SessionEventPayload::QuestionnaireRequested { questions, .. } => {
                let detail = questions
                    .first()
                    .map(|question| preview_line(&question.question))
                    .unwrap_or_default();
                Some(Self {
                    kind: "questionnaire",
                    detail: detail.clone(),
                    channel_text: format!(
                        "{title} 在等你回答\n{detail}\n请在 DwoAgent 客户端里回答或跳过。"
                    ),
                    pending_approval: None,
                })
            }
            _ => None,
        }
    }
}

fn permission_request_text(
    permission: &dwo_agent_service::PendingPermission,
    view: Option<&dwo_agent_service::SessionView>,
) -> String {
    let raw_input = view.and_then(|view| {
        view.transcript.iter().rev().find_map(|event| {
            let dwo_agent_service::SessionEventPayload::AssistantCompleted { tool_calls, .. } =
                &event.payload
            else {
                return None;
            };
            tool_calls
                .iter()
                .find(|call| call.tool_call_id == permission.tool_call_id)
                .map(|call| call.raw_input.clone())
        })
    });
    let arguments = raw_input
        .map(|value| serde_json::to_string_pretty(&value).unwrap_or_else(|_| value.to_string()))
        .unwrap_or_else(|| "（请求参数不可用）".to_string());
    format!("工具：{}\n请求参数：\n{}", permission.tool_name, arguments)
}

fn preview_line(text: &str) -> String {
    let line = text
        .lines()
        .find(|line| !line.trim().is_empty())
        .unwrap_or("");
    let mut chars = line.trim().chars();
    let preview = chars.by_ref().take(80).collect::<String>();
    if chars.next().is_some() {
        format!("{preview}…")
    } else {
        preview
    }
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|elapsed| elapsed.as_millis() as u64)
        .unwrap_or(0)
}
