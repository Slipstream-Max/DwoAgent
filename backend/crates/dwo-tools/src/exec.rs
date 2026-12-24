use std::future::Future;
use std::pin::Pin;

use futures::stream::{FuturesUnordered, StreamExt};
use serde_json::{Value, json};

use crate::ToolEvent;
use crate::call::{ManageTaskArgs, ParsedToolCall, ToolCall};
use crate::manager::{ConfirmationRequest, ExecutionContext, ToolManager};
use crate::policy::Authorization;
use crate::result::ToolResult;
use crate::terminal::{TaskSummary, TerminalSnapshot, TerminalTelemetry};

pub(crate) async fn execute(
    manager: &ToolManager,
    call: ParsedToolCall,
    context: &ExecutionContext,
) -> ToolResult {
    let id = call.id.clone();
    let name = call.call.name().to_string();
    if !manager.profile.allows_tool(&name) {
        return blocked_result(
            &id,
            &name,
            format!("Tool '{name}' is not available in this session profile."),
        );
    }
    match manager.policy.authorize(context.mode, &call.call) {
        Authorization::Allow => {}
        Authorization::Confirm => {
            if manager.profile.is_readonly_subagent() {
                return blocked_result(
                    &id,
                    &name,
                    "Read-only subagent cannot execute commands requiring confirmation.",
                );
            }
            let Some(confirm) = &context.confirmation else {
                return result_error(
                    &id,
                    &name,
                    "Tool call requires confirmation, but no confirmation handler is available.",
                );
            };
            let decision = confirm(ConfirmationRequest {
                tool_call_id: id.clone(),
                tool_name: name.clone(),
                arguments: call.raw_arguments.clone(),
            })
            .await;
            if !decision.allowed {
                return blocked_result(
                    &id,
                    &name,
                    decision
                        .reason
                        .unwrap_or_else(|| "Tool call was not approved.".to_string()),
                );
            }
        }
    }

    let mut model_context = Vec::new();
    let mut telemetry_events = Vec::new();
    let mut model_text = String::new();
    let output = match call.call {
        ToolCall::RunTask(args) => {
            let long_task = args.wait_ms == 0 || args.detach;
            let result = if args.detach {
                manager
                    .terminals
                    .run_detached(args.command.clone(), args.description.clone())
                    .await
            } else {
                manager
                    .terminals
                    .run_task_with_events(
                        args.command,
                        args.description,
                        args.wait_ms,
                        args.timeout_ms,
                        long_task,
                        Some(TerminalTelemetry::new(id.clone(), context.events.clone())),
                        context.wait_interrupt.clone(),
                    )
                    .await
            };
            result.map(|snapshot| {
                model_text = task_model_text(&snapshot);
                task_output("run_task", None, snapshot)
            })
        }
        ToolCall::ManageTask(ManageTaskArgs::List) => {
            let tasks = manager.terminals.list_tasks().await;
            model_text = task_list_model_text(&tasks);
            Ok(json!({
                "tool": "manage_task",
                "action": "list",
                "kind": "other",
                "status": "completed",
                "tasks": tasks,
            }))
        }
        ToolCall::ManageTask(ManageTaskArgs::Check { task_id }) => manager
            .terminals
            .check(&task_id)
            .await
            .map(|snapshot| {
                model_text = task_model_text(&snapshot);
                task_output("manage_task", Some("check"), snapshot)
            }),
        ToolCall::ManageTask(ManageTaskArgs::Input {
            task_id,
            input,
            wait_ms,
        }) => manager
            .terminals
            .input_with_interrupt(
                &task_id,
                &input,
                wait_ms,
                context.wait_interrupt.clone(),
            )
            .await
            .map(|snapshot| {
                model_text = task_model_text(&snapshot);
                task_output("manage_task", Some("input"), snapshot)
            }),
        ToolCall::ManageTask(ManageTaskArgs::Kill { task_id }) => manager
            .terminals
            .kill(&task_id)
            .await
            .map(|snapshot| {
                model_text = task_model_text(&snapshot);
                task_output("manage_task", Some("kill"), snapshot)
            }),
        ToolCall::FileEdit(args) => manager
            .file_edit
            .execute_for_session(
                args.patch,
                manager.cwd.clone(),
                context.session_id.as_deref(),
                context.session_title.as_deref(),
            )
            .await
            .map(|result| {
                model_text = result.model_text(&manager.cwd);
                if !result.changes.is_empty() {
                    telemetry_events.push(ToolEvent::FileChanged {
                        tool_call_id: id.clone(),
                        changes: result.changes.clone(),
                        patch: result.patch,
                    });
                }
                match result.failure {
                    None => json!({
                        "tool": "file_edit",
                        "kind": "other",
                        "status": "completed",
                        "changes": result.changes,
                    }),
                    Some(failure) => {
                        let applied = result.changes.len();
                        let total = applied + 1 + result.skipped.len();
                        let skipped_note = if result.skipped.is_empty() {
                            String::new()
                        } else if result.skipped.len() == 1 {
                            format!(" Operation {} was skipped and not applied.", failure.step + 1)
                        } else {
                            format!(
                                " Operations {}-{total} were skipped and not applied.",
                                failure.step + 1
                            )
                        };
                        let summary = format!(
                            "Applied {applied} of {total} operations. Operation {} ({}) failed: {}{skipped_note}",
                            failure.step, failure.operation, failure.error
                        );
                        let mut output = json!({
                            "tool": "file_edit",
                            "kind": "other",
                            "status": if applied == 0 { "error" } else { "partial" },
                            "summary": summary,
                            "changes": result.changes,
                            "failed": {
                                "step": failure.step,
                                "operation": failure.operation,
                                "error": failure.error.clone(),
                            },
                            "skipped": result.skipped,
                        });
                        if applied == 0 {
                            output["error"] = json!(failure.error);
                        }
                        output
                    }
                }
            }),
        ToolCall::ReadFile(args) => {
            crate::read_file::execute(args, &manager.cwd, context.allow_image_input)
                .await
                .map(|result| {
                    for canonical in result.read_paths {
                        if let Some(session_id) = context.session_id.as_deref() {
                            manager.file_edit.record_read(session_id, &canonical);
                        }
                        telemetry_events.push(ToolEvent::FileRead {
                            tool_call_id: id.clone(),
                            path: canonical,
                        });
                    }
                    model_context = result.model_context;
                    model_text = result.model;
                    result.output
                })
        }
        ToolCall::GenUiPage(request) => {
            let Some(handler) = &context.genui_page else {
                return result_error(&id, &name, "Genui page handler is not available");
            };
            let action = request.action;
            handler(request).await.map(|page| {
                // Keep source in model context for read, never put it in the
                // transcript's tool result or in a change notification.
                model_text = page.to_string();
                json!({
                    "tool":"genui_page", "action": action, "kind":"other",
                    "status":"completed", "pageId":page["pageId"],
                    "title":page["title"], "revision":page["revision"],
                    "changed":page["changed"] == true
                })
            }).map_err(anyhow::Error::msg)
        }
        ToolCall::Todo(request) => {
            let Some(handler) = &context.todo else {
                return result_error(&id, &name, "todo handler is not available");
            };
            let action = request.action;
            handler(request)
                .await
                .map(|response| {
                    model_text = response.model_text(action);
                    json!({
                        "tool": "todo",
                        "action": action,
                        "kind": "other",
                        "status": "completed",
                        "updated": response.updated,
                        "cleared": response.cleared,
                        "entries": response.entries,
                    })
                })
                .map_err(anyhow::Error::msg)
        }
        ToolCall::Wait(request) => {
            if matches!(manager.profile, crate::manager::ToolProfile::Subagent { .. })
                && (!request.agents.is_empty() || !request.rounds.is_empty())
            {
                return result_error(
                    &id,
                    &name,
                    "Subagents may only wait on seconds and background tasks.",
                );
            }
            let Some(handler) = &context.wait else {
                return result_error(&id, &name, "rest handler is not available");
            };
            handler(request)
                .await
                .map(|response| {
                    model_text = response.model;
                    response.output
                })
                .map_err(anyhow::Error::msg)
        }
        ToolCall::RunSubagent(request) => {
            let Some(handler) = &context.subagent else {
                return result_error(&id, &name, "subagent handler is not available");
            };
            handler(crate::subagent::SubagentAction::Run(request))
                .await
                .map(|response| {
                    model_text = response.model;
                    response.output
                })
                .map_err(anyhow::Error::msg)
        }
        ToolCall::ManageSubagent(request) => {
            let Some(handler) = &context.subagent else {
                return result_error(&id, &name, "subagent handler is not available");
            };
            handler(crate::subagent::SubagentAction::Manage(request))
                .await
                .map(|response| {
                    model_text = response.model;
                    response.output
                })
                .map_err(anyhow::Error::msg)
        }
        ToolCall::A2a(request) => {
            let Some(handler) = &context.a2a else {
                return result_error(&id, &name, "a2a handler is not available");
            };
            handler(request)
                .await
                .map(|response| {
                    model_text = response.model;
                    response.output
                })
                .map_err(anyhow::Error::msg)
        }
    };

    if let Some(events) = context.events.as_ref() {
        for event in telemetry_events {
            events(event).await;
        }
    }
    let output = output.unwrap_or_else(|error| {
        model_text = format!("Error: {error:#}");
        error_output(&name, format!("{error:#}"))
    });
    ToolResult {
        tool_call_id: id,
        tool_name: name.clone(),
        output,
        model: model_text,
        model_context,
    }
}

pub(crate) async fn execute_batch(
    manager: &ToolManager,
    raw_calls: Vec<Value>,
    context: &ExecutionContext,
) -> Vec<ToolResult> {
    let mut outputs: Vec<Option<ToolResult>> = vec![None; raw_calls.len()];
    let mut concurrent_calls = Vec::new();
    let mut file_calls = Vec::new();
    let parsed_calls = raw_calls
        .into_iter()
        .map(ParsedToolCall::parse)
        .collect::<Vec<_>>();
    let file_edit_count = parsed_calls
        .iter()
        .filter(|parsed| match parsed {
            Ok(call) => matches!(call.call, ToolCall::FileEdit(_)),
            Err(error) => error.name == "file_edit",
        })
        .count();

    for (index, parsed) in parsed_calls.into_iter().enumerate() {
        match parsed {
            Ok(call) if matches!(call.call, ToolCall::FileEdit(_)) && file_edit_count > 1 => {
                outputs[index] = Some(result_error_with_code(
                    &call.id,
                    call.call.name(),
                    "multiple_file_edit_calls",
                    "Only one file_edit call is allowed per tool batch. Combine related file operations into one patch or issue later edits in a subsequent assistant response.",
                ));
            }
            Ok(call) if matches!(call.call, ToolCall::FileEdit(_)) => {
                file_calls.push((index, call));
            }
            Ok(call) => concurrent_calls.push((index, call)),
            Err(error) => {
                outputs[index] = Some(if error.name == "file_edit" && file_edit_count > 1 {
                    result_error_with_code(
                        &error.id,
                        &error.name,
                        "multiple_file_edit_calls",
                        format!(
                            "Only one file_edit call is allowed per tool batch. Original call error: {}",
                            error.message
                        ),
                    )
                } else {
                    result_error(&error.id, &error.name, error.message)
                });
            }
        }
    }

    type BatchFuture<'a> = Pin<Box<dyn Future<Output = Vec<(usize, ToolResult)>> + Send + 'a>>;
    let mut pending: FuturesUnordered<BatchFuture<'_>> = FuturesUnordered::new();
    for (index, call) in concurrent_calls {
        pending.push(Box::pin(async move {
            vec![(index, execute(manager, call, context).await)]
        }));
    }
    if !file_calls.is_empty() {
        pending.push(Box::pin(async move {
            let mut completed = Vec::with_capacity(file_calls.len());
            for (index, call) in file_calls {
                completed.push((index, execute(manager, call, context).await));
            }
            completed
        }));
    }
    while let Some(completed) = pending.next().await {
        for (index, output) in completed {
            outputs[index] = Some(output);
        }
    }

    outputs
        .into_iter()
        .map(|output| output.expect("every parsed or rejected call produces a result"))
        .collect()
}

const TASK_STEER_NOTE: &str = "因用户插话提前结束等待";

fn task_output(tool: &str, action: Option<&str>, snapshot: TerminalSnapshot) -> Value {
    let mut output = json!({
        "tool": tool,
        "kind": "other",
        "task_id": snapshot.terminal_id,
        "terminal_id": snapshot.terminal_id,
        "summary": snapshot.summary,
        "status": snapshot.status,
        "exit_code": snapshot.exit_code,
        "output": snapshot.output,
        "cmd": snapshot.command,
        "command": snapshot.command,
        "cwd": snapshot.cwd,
        "long_task": snapshot.long_task,
    });
    if let Some(action) = action {
        output["action"] = json!(action);
    }
    if let Some(reason) = snapshot.wait_reason {
        output["wait_reason"] = json!(reason);
        output["note"] = json!(TASK_STEER_NOTE);
    }
    output
}

fn task_model_text(snapshot: &TerminalSnapshot) -> String {
    let exit_code = snapshot
        .exit_code
        .map_or_else(|| "none".to_string(), |code| code.to_string());
    let mut text = format!(
        "task {} ({}) status={} exit_code={exit_code}",
        snapshot.terminal_id, snapshot.summary, snapshot.status
    );
    if let Some(reason) = snapshot.wait_reason {
        text.push_str(&format!(
            "\nwait_reason={reason}: {TASK_STEER_NOTE}. This only ended the tool wait; the task continues in the background."
        ));
    }
    if !snapshot.output.is_empty() {
        text.push('\n');
        text.push_str(&snapshot.output);
    }
    text
}

fn task_list_model_text(tasks: &[TaskSummary]) -> String {
    if tasks.is_empty() {
        return "No active or recent tasks.".to_string();
    }
    let mut lines = Vec::with_capacity(tasks.len() + 1);
    lines.push(format!("Tasks ({}):", tasks.len()));
    for task in tasks {
        let exit_code = task
            .exit_code
            .map_or_else(|| "none".to_string(), |code| code.to_string());
        let long_flag = if task.long_task {
            " long_task=true"
        } else {
            ""
        };
        lines.push(format!(
            "- {} [{}] exit_code={exit_code}{long_flag}: {}",
            task.task_id, task.status, task.summary
        ));
    }
    lines.join("\n")
}

fn blocked_result(id: &str, name: &str, message: impl Into<String>) -> ToolResult {
    let message = message.into();
    let model = format!("Blocked by policy: {message}");
    ToolResult {
        tool_call_id: id.to_string(),
        tool_name: name.to_string(),
        output: json!({
            "tool": name,
            "kind": "other",
            "status": "blocked_by_policy",
            "message": message,
        }),
        model,
        model_context: Vec::new(),
    }
}

fn result_error(id: &str, name: &str, message: impl Into<String>) -> ToolResult {
    let message = message.into();
    let model = format!("Error: {message}");
    ToolResult {
        tool_call_id: id.to_string(),
        tool_name: name.to_string(),
        output: error_output(name, message),
        model,
        model_context: Vec::new(),
    }
}

fn result_error_with_code(
    id: &str,
    name: &str,
    code: &str,
    message: impl Into<String>,
) -> ToolResult {
    let message = message.into();
    let model = format!("Error: {message}");
    ToolResult {
        tool_call_id: id.to_string(),
        tool_name: name.to_string(),
        output: json!({
            "tool": name,
            "kind": "other",
            "status": "error",
            "code": code,
            "error": message,
        }),
        model,
        model_context: Vec::new(),
    }
}

fn error_output(name: &str, message: impl Into<String>) -> Value {
    json!({
        "tool": name,
        "kind": "other",
        "status": "error",
        "error": message.into(),
    })
}
