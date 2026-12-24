//! `HookLlmRunner` implementation and runtime helpers for `dwo-hooks`.
//!
//! Runs `type: "prompt"` and `type: "agent"` hooks directly against `ModelClient`
//! and an isolated read-only `ToolManager` without entering `TurnExecution`,
//! guaranteeing zero recursive hook firing.

use std::path::PathBuf;
use std::sync::Arc;

use anyhow::Result;
use async_trait::async_trait;
use dwo_context::{ContentBlock, ContextManager, ContextMessage, ContextMessages, MessageContent};
use dwo_hooks::{
    AgentHookRequest, HookEngine, HookLlmRunner, HookLlmVerdict, PromptHookRequest,
    parse_llm_verdict_text,
};
use dwo_model_client::{ModelClient, ModelSelection};
use dwo_tools::{
    ExecutionContext, FileEditManager, ParsedToolCall, SessionMode, ToolManager, ToolPolicyEngine,
    ToolProfile,
};
use serde_json::Value;
use tokio_util::sync::CancellationToken;

const PROMPT_HOOK_SYSTEM: &str = "\
You are a lifecycle hook evaluator. Evaluate the condition in the user message against the provided JSON event data.\n\
Reply ONLY with a valid JSON object matching:\n\
{\"ok\": true} or {\"ok\": false, \"reason\": \"concise explanation\", \"impossible\": false}\n\
Set \"impossible\": true ONLY when the condition can never be satisfied even with more work.";

const AGENT_HOOK_SYSTEM: &str = "\
You are a read-only verification agent running inside a lifecycle hook.\n\
You may use the available read-only tools to inspect files or run read-only checks to verify the condition.\n\
When finished, reply ONLY with a valid JSON object matching:\n\
{\"ok\": true} or {\"ok\": false, \"reason\": \"concise explanation\"}";

pub(crate) struct ServiceHookLlmRunner {
    model: Arc<dyn ModelClient>,
    fallback_selection: ModelSelection,
    policy: Arc<ToolPolicyEngine>,
    file_edit: Arc<FileEditManager>,
    cancellation: CancellationToken,
}

impl ServiceHookLlmRunner {
    pub(crate) fn new(
        model: Arc<dyn ModelClient>,
        fallback_selection: ModelSelection,
        policy: Arc<ToolPolicyEngine>,
        file_edit: Arc<FileEditManager>,
        cancellation: CancellationToken,
    ) -> Self {
        Self {
            model,
            fallback_selection,
            policy,
            file_edit,
            cancellation,
        }
    }

    fn resolve_selection(&self, requested_model: Option<&str>) -> ModelSelection {
        match requested_model.map(str::trim).filter(|m| !m.is_empty()) {
            Some(model) => ModelSelection {
                model: model.to_string(),
                reasoning: None,
            },
            None => self.fallback_selection.clone(),
        }
    }
}

#[async_trait]
impl HookLlmRunner for ServiceHookLlmRunner {
    async fn run_prompt_hook(&self, request: PromptHookRequest) -> Result<HookLlmVerdict> {
        let selection = self.resolve_selection(request.model.as_deref());
        let messages = ContextMessages::from(vec![
            ContextMessage::system(PROMPT_HOOK_SYSTEM),
            ContextMessage::user(MessageContent::text(request.prompt)),
        ]);
        let reply = self
            .model
            .request(selection, &messages, None, None, self.cancellation.clone())
            .await?;
        parse_llm_verdict_text(&reply.content)
    }

    async fn run_agent_hook(&self, request: AgentHookRequest) -> Result<HookLlmVerdict> {
        let selection = self.resolve_selection(request.model.as_deref());
        let tools = ToolManager::new_with_profile(
            request.cwd.clone(),
            Arc::clone(&self.policy),
            Arc::clone(&self.file_edit),
            Vec::<(String, String)>::new(),
            ToolProfile::Subagent { readonly: true },
        )?;
        let schemas = tools.schemas().to_vec();
        let exec_ctx = ExecutionContext::new(SessionMode::FullAccess);

        let mut history = vec![
            ContextMessage::system(AGENT_HOOK_SYSTEM),
            ContextMessage::user(MessageContent::text(request.prompt)),
        ];

        let max_turns = request.max_turns.clamp(1, 50);
        let mut last_content = String::new();

        for _ in 0..max_turns {
            if self.cancellation.is_cancelled() {
                tools.shutdown().await;
                anyhow::bail!("agent hook cancelled");
            }
            let messages = ContextMessages::from(history.clone());
            let reply = self
                .model
                .request(
                    selection.clone(),
                    &messages,
                    Some(&schemas),
                    None,
                    self.cancellation.clone(),
                )
                .await?;
            last_content = reply.content.clone();
            if reply.tool_calls.is_empty() {
                tools.shutdown().await;
                return parse_llm_verdict_text(&last_content);
            }
            let tool_calls_json = reply.tool_calls.clone();
            let content = if reply.content.is_empty() {
                MessageContent::blocks(Vec::new())
            } else {
                MessageContent::blocks(vec![ContentBlock::text(reply.content)])
            };
            history.push(ContextMessage::assistant(content, tool_calls_json.clone()));
            let results = tools.execute_batch(tool_calls_json, &exec_ctx).await;
            for result in results {
                let record = result.context_record();
                history.push(ContextMessage::tool(&record));
            }
        }

        tools.shutdown().await;
        parse_llm_verdict_text(&last_content)
    }
}

pub(crate) fn build_turn_hook_engine(
    profile_root: PathBuf,
    model: Arc<dyn ModelClient>,
    selection: ModelSelection,
    policy: Arc<ToolPolicyEngine>,
    file_edit: Arc<FileEditManager>,
    cancellation: CancellationToken,
) -> Arc<HookEngine> {
    let runner = Arc::new(ServiceHookLlmRunner::new(
        model,
        selection,
        policy,
        file_edit,
        cancellation,
    ));
    Arc::new(HookEngine::new(profile_root).with_llm_runner(runner))
}

/// If the trailing context message is a real user prompt, returns `(prompt_text, real_user_count)`.
pub(crate) fn trailing_user_prompt(context: &ContextManager) -> Option<(String, usize)> {
    let entries = context.model_messages().entries();
    let last = entries.last()?;
    if !last.descriptor.is_real_user() {
        return None;
    }
    let count = entries
        .iter()
        .filter(|e| e.descriptor.is_real_user())
        .count();
    let message = last.read().ok()?;
    let text = message
        .content
        .as_blocks()
        .iter()
        .filter_map(|block| match block {
            ContentBlock::Text { text, .. } => Some(text.as_str()),
            _ => None,
        })
        .collect::<Vec<_>>()
        .join("\n");
    Some((text, count))
}

/// Extract parsed tool arguments as a JSON value from a raw model tool call.
pub(crate) fn tool_arguments_value(call: &Value) -> Value {
    if let Ok(parsed) = ParsedToolCall::parse(call.clone()) {
        return Value::Object(parsed.raw_arguments);
    }
    match call.get("arguments") {
        Some(Value::Object(map)) => Value::Object(map.clone()),
        Some(Value::String(text)) => serde_json::from_str::<Value>(text)
            .unwrap_or_else(|_| Value::Object(Default::default())),
        Some(other) => other.clone(),
        None => Value::Object(Default::default()),
    }
}

/// Merge `updatedInput` returned by a `PreToolUse` hook into a raw tool call's `arguments`.
pub(crate) fn merge_updated_tool_input(call: &mut Value, updated: &Value) {
    let Some(updated_map) = updated.as_object() else {
        return;
    };
    let Some(call_obj) = call.as_object_mut() else {
        return;
    };
    match call_obj.get_mut("arguments") {
        Some(Value::Object(existing)) => {
            for (k, v) in updated_map {
                existing.insert(k.clone(), v.clone());
            }
        }
        Some(Value::String(raw)) => {
            let mut parsed = serde_json::from_str::<Value>(raw)
                .ok()
                .and_then(|v| v.as_object().cloned())
                .unwrap_or_default();
            for (k, v) in updated_map {
                parsed.insert(k.clone(), v.clone());
            }
            if let Ok(serialized) = serde_json::to_string(&Value::Object(parsed)) {
                *raw = serialized;
            }
        }
        _ => {
            call_obj.insert("arguments".to_string(), Value::Object(updated_map.clone()));
        }
    }
}

#[cfg(test)]
mod tests {
    use dwo_context::MessageContent;
    use dwo_model_client::ModelReply;
    use serde_json::{Value, json};

    use crate::test_support::{next_request, test_service_with_channel_model, wait_turn_completed};
    use crate::{EndpointId, NewSession};

    fn reply_text(text: &str) -> ModelReply {
        serde_json::from_value(json!({
            "content": text,
            "finish_reason": "stop",
            "tool_calls": [],
            "usage": {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2}
        }))
        .unwrap()
    }

    fn reply_tools(calls: Vec<Value>) -> ModelReply {
        serde_json::from_value(json!({
            "content": "",
            "finish_reason": "tool_calls",
            "tool_calls": calls,
            "usage": {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2}
        }))
        .unwrap()
    }

    #[tokio::test]
    async fn hooks_fire_user_prompt_pre_tool_alias_and_stop_continuation() {
        let (root, _repo, service, mut requests) = test_service_with_channel_model().await;

        let user_prompt_cmd = if cfg!(windows) {
            r#"Write-Output '{"hookSpecificOutput":{"additionalContext":"USER_CTX_OK"}}'"#
        } else {
            r#"printf '{"hookSpecificOutput":{"additionalContext":"USER_CTX_OK"}}'"#
        };
        let pre_tool_cmd = if cfg!(windows) {
            r#"[Console]::Error.WriteLine('blocked by bash alias'); exit 2"#
        } else {
            r#"echo 'blocked by bash alias' >&2; exit 2"#
        };
        let stop_cmd = if cfg!(windows) {
            r#"$raw = [Console]::In.ReadToEnd() | ConvertFrom-Json; if (-not $raw.stop_hook_active) { Write-Output '{"decision":"block","reason":"verify once more"}' }"#
        } else {
            r#"read -r line; if echo "$line" | grep -q '"stop_hook_active":false'; then printf '{"decision":"block","reason":"verify once more"}'; fi"#
        };

        let hooks_json = json!({
            "hooks": {
                "UserPromptSubmit": [{
                    "hooks": [{ "type": "command", "command": user_prompt_cmd }]
                }],
                "PreToolUse": [{
                    "matcher": "Bash",
                    "hooks": [{ "type": "command", "command": pre_tool_cmd }]
                }],
                "Stop": [{
                    "hooks": [{ "type": "command", "command": stop_cmd }]
                }]
            }
        });
        std::fs::write(
            root.path().join(".agents/hooks.json"),
            serde_json::to_string_pretty(&hooks_json).unwrap(),
        )
        .unwrap();

        let cwd = root.path().to_path_buf();
        let session_id = service
            .create(NewSession {
                title: Some("Hooks test".to_string()),
                workspace: Some(crate::SessionWorkspace::External { pwd: cwd.clone() }),
                cwd: Some(cwd),
                mode: Some(dwo_tools::SessionMode::FullAccess),
                llm: Some(crate::SessionLlmSettings::new(
                    "deepseek/deepseek-v4-pro",
                    None,
                )),
                ..Default::default()
            })
            .await
            .unwrap();
        let mut events = service.watch(&session_id).await.unwrap().events;
        service
            .prompt(
                &session_id,
                EndpointId::parse("test").unwrap(),
                MessageContent::text("hello hooks"),
            )
            .await
            .unwrap();

        // Step 1: Model should receive UserPromptSubmit additionalContext; replies with run_task
        let req1 = next_request(&mut requests).await;
        let msgs1 = req1.messages.materialize().unwrap();
        assert!(
            msgs1.iter().any(|m| m.content.contains("USER_CTX_OK")),
            "expected UserPromptSubmit additionalContext in model messages"
        );
        let _ = req1.respond.send(reply_tools(vec![json!({
            "id": "call-bash-1",
            "name": "run_task",
            "arguments": { "command": "echo should-not-run", "description": "blocked test" }
        })]));

        // Step 2: Model should see the PreToolUse block reason; replies with final text (triggering Stop hook)
        let req2 = next_request(&mut requests).await;
        let msgs2 = req2.messages.materialize().unwrap();
        assert!(
            msgs2
                .iter()
                .any(|m| m.content.contains("blocked by bash alias")),
            "expected PreToolUse Bash alias block message in tool result"
        );
        let _ = req2.respond.send(reply_text("first attempt"));

        // Step 3: Stop hook blocked the first finish, forcing another step with <hook_stop_blocked>
        let req3 = next_request(&mut requests).await;
        let msgs3 = req3.messages.materialize().unwrap();
        assert!(
            msgs3.iter().any(|m| m.content.contains("verify once more")),
            "expected Stop hook block reason in continuation step"
        );
        let _ = req3.respond.send(reply_text("verified and done"));

        // Turn should now finish because stop_hook_active is true on the second Stop hook check
        wait_turn_completed(&mut events).await;
        service.shutdown().await;
    }
}
