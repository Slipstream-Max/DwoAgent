use std::collections::{HashMap, HashSet};

use serde_json::Value;

use crate::{ContextMessage, MessageRole};

const FILE_PATCH_OMITTED_MARKER: &str = "file patch omitted";
const SLIM_TOOL_PAYLOAD_THRESHOLD_BYTES: usize = 2_048;
const TOOL_PREVIEW_BYTES: u64 = 256;

pub(super) fn compact_tool_slots(messages: &[ContextMessage]) -> Vec<Option<ContextMessage>> {
    let result_ids = messages
        .iter()
        .filter_map(|message| message.tool_call_id.clone())
        .collect::<HashSet<_>>();
    let response_call_ids = messages
        .iter()
        .filter_map(response_function_call_id)
        .filter(|id| result_ids.contains(*id))
        .map(str::to_string)
        .collect::<HashSet<_>>();
    let mut output = vec![None; messages.len()];
    let mut index = 0;
    while index < messages.len() {
        let message = &messages[index];
        if let Some(call_id) = response_function_call_id(message) {
            if response_call_ids.contains(call_id) {
                output[index] = Some(compact_response_function_call(message));
            }
            index += 1;
            continue;
        }
        if message.role == MessageRole::Tool {
            if message
                .tool_call_id
                .as_ref()
                .is_some_and(|id| response_call_ids.contains(id))
            {
                output[index] = Some(slim_summary_message(compact_tool_result(message)));
            }
            index += 1;
            continue;
        }
        if message.role == MessageRole::Assistant && !message.tool_calls.is_empty() {
            let mut end = index + 1;
            while end < messages.len() && messages[end].role == MessageRole::Tool {
                end += 1;
            }
            write_compacted_tool_exchange(
                message,
                &messages[index + 1..end],
                &mut output[index..end],
            );
            index = end;
            continue;
        }
        output[index] = Some(message.clone());
        index += 1;
    }
    output
}

fn response_function_call_id(message: &ContextMessage) -> Option<&str> {
    let item = message.response_item_value()?;
    (item.get("type").and_then(Value::as_str) == Some("function_call"))
        .then(|| tool_call_id(item))
        .flatten()
}

fn compact_response_function_call(message: &ContextMessage) -> ContextMessage {
    if message
        .response_item
        .as_ref()
        .and_then(|item| item.get("name"))
        .and_then(Value::as_str)
        != Some("file_edit")
    {
        return message.clone();
    }
    let mut compacted = message.clone();
    let Some(item) = compacted.response_item.as_mut() else {
        return compacted;
    };
    omit_response_file_patch(item);
    compacted
}

fn write_compacted_tool_exchange(
    assistant: &ContextMessage,
    results: &[ContextMessage],
    output: &mut [Option<ContextMessage>],
) {
    let result_by_id = results
        .iter()
        .filter_map(|result| result.tool_call_id.as_deref().map(|id| (id, result)))
        .collect::<HashMap<_, _>>();
    let mut paired_ids = HashSet::new();
    let tool_calls = assistant
        .tool_calls
        .iter()
        .filter(|call| {
            tool_call_id(call).is_some_and(|id| {
                let paired = result_by_id.contains_key(id);
                if paired {
                    paired_ids.insert(id.to_string());
                }
                paired
            })
        })
        .map(compact_tool_call)
        .collect::<Vec<_>>();
    let mut normalized = assistant.clone();
    normalized.tool_calls = tool_calls;
    // The native items contain the unabridged function calls. Clear them so the
    // Responses adapter reconstructs input from the compacted canonical calls.
    normalized.response_item = None;

    if !normalized.content.is_empty()
        || normalized.reasoning.is_some()
        || !normalized.tool_calls.is_empty()
    {
        output[0] = Some(normalized);
    }
    for (result, slot) in results.iter().zip(&mut output[1..]) {
        if result
            .tool_call_id
            .as_ref()
            .is_some_and(|id| paired_ids.contains(id))
        {
            *slot = Some(slim_summary_message(compact_tool_result(result)));
        }
    }
}

fn compact_tool_result(result: &ContextMessage) -> ContextMessage {
    let mut compacted = result.clone();
    if !matches!(
        result.tool_name.as_deref(),
        Some("run_task" | "manage_task")
    ) {
        return compacted;
    }
    let Some(content) = result.content.as_text() else {
        return compacted;
    };
    if let Ok(mut value) = serde_json::from_str::<Value>(content) {
        let Some(output) = value.get_mut("output") else {
            return compacted;
        };
        if let Some(text) = output.as_str() {
            if text.len() as u64 <= TOOL_PREVIEW_BYTES {
                return compacted;
            }
            *output = Value::String(crate::token::cap_text_bytes(text, TOOL_PREVIEW_BYTES));
        } else {
            return compacted;
        }
        compacted.content = value.to_string().into();
        return compacted;
    }
    if content.starts_with("task ")
        && let Some((header, rest)) = content.split_once('\n')
    {
        let (header, output) = if let Some((steer_line, after_steer)) = rest.split_once('\n')
            && steer_line.starts_with("wait_reason=")
        {
            (format!("{header}\n{steer_line}"), after_steer)
        } else {
            (header.to_string(), rest)
        };
        if output.len() as u64 > TOOL_PREVIEW_BYTES {
            let preview = crate::token::cap_text_bytes(output, TOOL_PREVIEW_BYTES);
            compacted.content = format!("{header}\n{preview}").into();
        }
    }
    compacted
}

/// Produce a slimmer copy of compaction summary history by stripping large
/// tool payloads (`file_edit` patches, `run_task`/`manage_task` outputs, bulky
/// `read_file` contents, and oversized generic tool outputs) while keeping tool
/// call/result pairing intact.
pub fn slim_summary_messages(messages: &[ContextMessage]) -> Vec<ContextMessage> {
    compact_tool_slots(messages).into_iter().flatten().collect()
}

fn slim_summary_message(mut message: ContextMessage) -> ContextMessage {
    if message.role != MessageRole::Tool {
        return message;
    }
    let Some(raw) = message.content.as_text() else {
        return message;
    };
    if raw.len() <= SLIM_TOOL_PAYLOAD_THRESHOLD_BYTES {
        return message;
    }
    if let Ok(mut value) = serde_json::from_str::<Value>(raw) {
        let mut changed = false;
        if let Some(object) = value.as_object_mut() {
            for field in ["content", "output", "stdout", "stderr", "patch", "body"] {
                if let Some(entry) = object.get_mut(field) {
                    let bytes = match &*entry {
                        Value::String(text) => text.len(),
                        other => serde_json::to_vec(other).map_or(0, |buf| buf.len()),
                    };
                    if bytes > SLIM_TOOL_PAYLOAD_THRESHOLD_BYTES {
                        let raw = entry
                            .as_str()
                            .map(str::to_owned)
                            .unwrap_or_else(|| entry.to_string());
                        *entry = Value::String(format!(
                            "<tool {field} omitted: {bytes} UTF-8 bytes>\n{}",
                            crate::token::cap_text_bytes(&raw, TOOL_PREVIEW_BYTES),
                        ));
                        changed = true;
                    }
                }
            }
        }
        if changed {
            message.content = value.to_string().into();
            return message;
        }
    }
    message.content =
        crate::token::cap_text_bytes(raw, SLIM_TOOL_PAYLOAD_THRESHOLD_BYTES as u64).into();
    message
}

fn tool_call_id(call: &Value) -> Option<&str> {
    call.get("call_id")
        .and_then(Value::as_str)
        .or_else(|| call.get("id").and_then(Value::as_str))
        .or_else(|| call.get("tool_call_id").and_then(Value::as_str))
}

fn compact_tool_call(call: &Value) -> Value {
    let mut call = call.clone();
    omit_file_patch(&mut call);
    call
}

fn omit_file_patch(call: &mut Value) -> bool {
    let is_file_edit = call
        .get("name")
        .and_then(Value::as_str)
        .is_some_and(|name| name == "file_edit");
    if !is_file_edit {
        return false;
    }
    call.get_mut("arguments")
        .and_then(|arguments| arguments.get_mut("patch"))
        .is_some_and(replace_with_omission)
}

fn omit_response_file_patch(call: &mut Value) -> bool {
    if call.get("name").and_then(Value::as_str) != Some("file_edit") {
        return false;
    }
    let Some(arguments) = call.get_mut("arguments") else {
        return false;
    };
    if let Some(encoded) = arguments.as_str() {
        let Ok(mut parsed) = serde_json::from_str::<Value>(encoded) else {
            return false;
        };
        let changed = parsed.get_mut("patch").is_some_and(replace_with_omission);
        if changed {
            *arguments = Value::String(parsed.to_string());
        }
        return changed;
    }
    arguments
        .get_mut("patch")
        .is_some_and(replace_with_omission)
}

fn replace_with_omission(value: &mut Value) -> bool {
    if value.as_str().is_some_and(|text| {
        text.strip_prefix("<file patch omitted: ")
            .and_then(|size| size.strip_suffix(" UTF-8 bytes>"))
            .is_some_and(|size| size.parse::<usize>().is_ok())
    }) {
        return false;
    }
    let bytes = match &*value {
        Value::String(text) => text.len(),
        value => serde_json::to_vec(value).map_or(0, |encoded| encoded.len()),
    };
    *value = Value::String(format!(
        "<{FILE_PATCH_OMITTED_MARKER}: {bytes} UTF-8 bytes>"
    ));
    true
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::ToolResultRecord;

    #[test]
    fn history_compaction_preserves_tool_envelope_and_omits_file_patch() {
        let compacted = compact_tool_call(&json!({
            "id":"edit-1",
            "name":"file_edit",
            "arguments":{"patch":"*** Begin Patch\nlarge body\n*** End Patch"}
        }));

        assert_eq!(compacted["id"], "edit-1");
        assert_eq!(compacted["name"], "file_edit");
        assert!(
            compacted["arguments"]["patch"]
                .as_str()
                .unwrap()
                .contains("file patch omitted")
        );
    }

    #[test]
    fn history_compaction_compacts_run_task_and_manage_task_outputs() {
        for tool_name in ["run_task", "manage_task"] {
            let long_output = format!("HEAD{}TAIL", "very long output ".repeat(100));
            let json_msg = ContextMessage::tool(&ToolResultRecord {
                tool_call_id: "call-1".to_string(),
                tool_name: tool_name.to_string(),
                output: json!({"task_id": "task-1", "status": "completed", "output": &long_output}),
                model: String::new(),
                model_context: Vec::new(),
            });
            let compacted = compact_tool_result(&json_msg);
            let parsed: Value = serde_json::from_str(compacted.content.as_text().unwrap()).unwrap();
            assert_eq!(parsed["status"], "completed");
            let preview = parsed["output"].as_str().unwrap();
            assert!(preview.len() <= TOOL_PREVIEW_BYTES as usize);
            assert!(preview.starts_with("HEAD") && preview.ends_with("TAIL"));

            let text_msg = ContextMessage::tool(&ToolResultRecord {
                tool_call_id: "call-2".to_string(),
                tool_name: tool_name.to_string(),
                output: json!({}),
                model: format!("task task-1 (Build) status=completed exit_code=0\n{long_output}"),
                model_context: Vec::new(),
            });
            let compacted_text = compact_tool_result(&text_msg);
            assert_eq!(
                compacted_text.content.as_text().unwrap(),
                format!("task task-1 (Build) status=completed exit_code=0\n{preview}")
            );
        }

        let list_msg = ContextMessage::tool(&ToolResultRecord {
            tool_call_id: "call-3".to_string(),
            tool_name: "manage_task".to_string(),
            output: json!({"action": "list", "tasks": [{"task_id": "task-1", "summary": "Build"}]}),
            model: "Tasks (1):\n- task-1 [running] exit_code=none: Build".to_string(),
            model_context: Vec::new(),
        });
        let compacted_list = compact_tool_result(&list_msg);
        assert_eq!(compacted_list.content, list_msg.content);
    }
}
