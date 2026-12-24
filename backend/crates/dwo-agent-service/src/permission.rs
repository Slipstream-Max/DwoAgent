use std::collections::HashSet;
use std::sync::{Arc, Mutex as StdMutex};

use dwo_hooks::{HookDecision, HookEngine, HookEventName, HookExecutionContext};
use dwo_tools::{ConfirmationDecision, ConfirmationHandler};
use serde_json::{Map, Value, json};
use tokio::sync::{Mutex, mpsc, oneshot};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::TurnId;
use crate::error::SessionServiceError;
use crate::events::PendingPermission;
use crate::session::ActorEvent;

#[derive(Clone)]
pub(crate) struct PermissionRequester {
    turn_id: TurnId,
    cancellation: CancellationToken,
    gate: Arc<Mutex<()>>,
    requests: mpsc::UnboundedSender<ActorEvent>,
    hooks: Option<Arc<HookEngine>>,
    hook_ctx: Option<HookExecutionContext>,
    parent_session_id: Option<String>,
    preapproved: Arc<StdMutex<HashSet<String>>>,
}

impl PermissionRequester {
    pub(crate) fn new(
        turn_id: TurnId,
        cancellation: CancellationToken,
        requests: mpsc::UnboundedSender<ActorEvent>,
    ) -> Self {
        Self {
            turn_id,
            cancellation,
            gate: Arc::new(Mutex::new(())),
            requests,
            hooks: None,
            hook_ctx: None,
            parent_session_id: None,
            preapproved: Arc::new(StdMutex::new(HashSet::new())),
        }
    }

    pub(crate) fn with_hooks(
        mut self,
        hooks: Arc<HookEngine>,
        hook_ctx: HookExecutionContext,
        parent_session_id: Option<String>,
    ) -> Self {
        self.hooks = Some(hooks);
        self.hook_ctx = Some(hook_ctx);
        self.parent_session_id = parent_session_id;
        self
    }

    pub(crate) fn preapprove(&self, tool_call_id: &str) {
        if let Ok(mut guard) = self.preapproved.lock() {
            guard.insert(tool_call_id.to_string());
        }
    }

    fn take_preapproved(&self, tool_call_id: &str) -> bool {
        self.preapproved
            .lock()
            .map(|mut guard| guard.remove(tool_call_id))
            .unwrap_or(false)
    }

    pub(crate) fn confirmation_handler(&self) -> ConfirmationHandler {
        let requester = self.clone();
        Arc::new(move |request| {
            let requester = requester.clone();
            Box::pin(async move {
                if requester.cancellation.is_cancelled() {
                    return rejected("turn cancelled");
                }
                if requester.take_preapproved(&request.tool_call_id) {
                    return ConfirmationDecision {
                        allowed: true,
                        reason: Some("allowed by PreToolUse hook".to_string()),
                    };
                }
                if let (Some(hooks), Some(ctx)) = (&requester.hooks, &requester.hook_ctx) {
                    let tool_input = Value::Object(request.arguments.clone());
                    let mut extra = Map::new();
                    extra.insert("tool_call_id".to_string(), json!(request.tool_call_id));
                    let outcome = hooks
                        .dispatch(
                            HookEventName::PermissionRequest,
                            ctx,
                            requester.parent_session_id.as_deref(),
                            Some(&request.tool_name),
                            Some(&request.tool_name),
                            Some(&tool_input),
                            extra,
                            None,
                        )
                        .await;
                    for warning in &outcome.warnings {
                        tracing::warn!(
                            event = "hook.warning",
                            hook_event = "PermissionRequest",
                            tool = %request.tool_name,
                            warning = %warning,
                            "PermissionRequest hook warning"
                        );
                    }
                    match outcome.decision {
                        HookDecision::Allow => {
                            return ConfirmationDecision {
                                allowed: true,
                                reason: outcome.reason,
                            };
                        }
                        HookDecision::Deny => {
                            return rejected(
                                outcome
                                    .reason
                                    .unwrap_or_else(|| "Permission denied by hook".to_string()),
                            );
                        }
                        HookDecision::Ask | HookDecision::None => {}
                    }
                }

                let gate = requester.gate.clone();
                let _gate = tokio::select! {
                    _ = requester.cancellation.cancelled() => {
                        return rejected("turn cancelled");
                    }
                    guard = gate.lock_owned() => guard,
                };
                if requester.cancellation.is_cancelled() {
                    return rejected("turn cancelled");
                }

                let permission = PendingPermission {
                    request_id: format!("permission-{}", &Uuid::new_v4().simple().to_string()[..8]),
                    tool_call_id: request.tool_call_id,
                    tool_name: request.tool_name,
                };
                let (response, decision) = oneshot::channel();
                if requester
                    .requests
                    .send(ActorEvent::PermissionRequested(PermissionRequestEnvelope {
                        turn_id: requester.turn_id.clone(),
                        permission,
                        response,
                    }))
                    .is_err()
                {
                    return rejected("session closed while requesting permission");
                }

                tokio::select! {
                    _ = requester.cancellation.cancelled() => rejected("turn cancelled"),
                    decision = decision => decision.unwrap_or_else(|_| rejected("permission request was dropped")),
                }
            })
        })
    }
}

pub(crate) struct PermissionRequestEnvelope {
    pub(crate) turn_id: TurnId,
    pub(crate) permission: PendingPermission,
    response: oneshot::Sender<ConfirmationDecision>,
}

impl PermissionRequestEnvelope {
    pub(crate) fn reject(self, reason: impl Into<String>) {
        let _ = self.response.send(rejected(reason));
    }
}

#[derive(Default)]
pub(crate) struct PermissionState {
    pending: Option<PendingPermissionState>,
}

impl PermissionState {
    pub(crate) fn register(&mut self, request: PermissionRequestEnvelope) {
        self.reject("permission request was replaced");
        self.pending = Some(PendingPermissionState {
            turn_id: request.turn_id,
            view: request.permission,
            response: request.response,
        });
    }

    pub(crate) fn respond(
        &mut self,
        request_id: &str,
        decision: ConfirmationDecision,
    ) -> Result<ResolvedPermission, SessionServiceError> {
        let Some(pending) = self.pending.take() else {
            return Err(SessionServiceError::PermissionNotFound(
                request_id.to_string(),
            ));
        };
        if pending.view.request_id != request_id {
            self.pending = Some(pending);
            return Err(SessionServiceError::PermissionNotFound(
                request_id.to_string(),
            ));
        }
        let _ = pending.response.send(decision);
        Ok(ResolvedPermission {
            turn_id: pending.turn_id,
            request_id: pending.view.request_id,
        })
    }

    pub(crate) fn reject(&mut self, reason: impl Into<String>) {
        if let Some(pending) = self.pending.take() {
            let _ = pending.response.send(rejected(reason));
        }
    }

    pub(crate) fn snapshot(&self) -> Option<PendingPermission> {
        self.pending.as_ref().map(|pending| pending.view.clone())
    }
}

struct PendingPermissionState {
    turn_id: TurnId,
    view: PendingPermission,
    response: oneshot::Sender<ConfirmationDecision>,
}

pub(crate) struct ResolvedPermission {
    pub(crate) turn_id: TurnId,
    pub(crate) request_id: String,
}

fn rejected(reason: impl Into<String>) -> ConfirmationDecision {
    ConfirmationDecision {
        allowed: false,
        reason: Some(reason.into()),
    }
}
