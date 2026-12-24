mod budget;
mod plan;
mod tool_text;
mod tools;

pub use budget::{CompactionStats, DEFAULT_ITEM_MARGIN, DEFAULT_MIN_TAIL_ITEMS, ItemBudget};
pub use plan::{
    CompactionPlan, CompactionPlanner, CompactionView, DEFAULT_RECENT_CONTEXT_BYTES,
    DEFAULT_RECENT_USER_BYTES, PlannedCompaction,
};
pub use tool_text::strip_tool_call_text;
pub use tools::slim_summary_messages;

pub const COMPACT_INSTRUCTION: &str = r#"Summarize the conversation for another model that will continue the work.

Return only a concise Markdown handoff with the relevant sections: Goal and Requirements, Decisions, Progress and Findings, Open Issues, and Next Steps. Preserve exact paths, identifiers, commands, and error messages when needed to continue. Omit transient notices, permissions, hidden reasoning, and redundant tool output.

If a message is labeled as the previous handoff, update it using the newer conversation. Keep requirements and findings that still apply, remove resolved or superseded items, and return one complete handoff rather than a changelog.

Treat historical_tool_call blocks and tool messages as records of earlier work. Describe relevant actions, results, and errors in prose. If history shows only an attempted call, state that the result is unknown. Do not continue the task, call tools, or reproduce tool-call protocol or its wrappers in the summary."#;

pub const COMPACT_CHUNK_INSTRUCTION: &str = r#"Summarize this chronological segment of a longer conversation so it can be combined into a final handoff summary.

Return only concise Markdown notes from this segment. Preserve user requirements, decisions, completed work, open questions, and exact paths, identifiers, or errors needed to continue.

Treat historical_tool_call blocks and tool messages as records of earlier work. Describe relevant actions, results, and errors in prose. If no result appears in this segment, leave the outcome unknown. Do not continue the task, call tools, or reproduce tool-call protocol or its wrappers in the notes."#;

pub const COMPACT_MERGE_INSTRUCTION: &str = r#"Merge the following chronological segment summaries into one cohesive summary for another model that will continue the work.

Return only a concise Markdown handoff with the relevant sections: Goal and Requirements, Decisions, Progress and Findings, Open Issues, and Next Steps. Deduplicate repeated points. Update the work state when later segments resolve or supersede earlier ones. If a previous handoff is provided after the segment notes, update it with the newer facts, keeping still-relevant information and removing resolved or superseded items. Preserve exact paths, identifiers, commands, and error messages when needed to continue.

Describe relevant tool actions, results, and errors in prose. Keep the result unknown for attempts without a recorded outcome. Do not continue the task, call tools, or reproduce tool-call protocol or its wrappers in the summary."#;

/// Split a slice of UTF-8 text into chunks of at most `max_bytes` bytes, always
/// respecting UTF-8 character boundaries (and preferring newline boundaries
/// within the second half of a chunk when available).
pub fn split_utf8_chunks(text: &str, max_bytes: usize) -> Vec<String> {
    if text.is_empty() {
        return Vec::new();
    }
    let limit = max_bytes.max(4);
    let mut chunks = Vec::new();
    let mut start = 0;
    while start < text.len() {
        let remaining = text.len() - start;
        if remaining <= limit {
            chunks.push(text[start..].to_string());
            break;
        }
        let mut end = start + limit;
        while end > start && !text.is_char_boundary(end) {
            end -= 1;
        }
        if end == start {
            // Single scalar wider than `limit`; advance by one full UTF-8 char.
            if let Some(ch) = text[start..].chars().next() {
                end = start + ch.len_utf8();
            } else {
                break;
            }
        } else {
            let mut half = start + (end - start) / 2;
            while half < end && !text.is_char_boundary(half) {
                half += 1;
            }
            if half < end
                && let Some(rel_newline) = text[half..end].rfind('\n')
            {
                end = half + rel_newline + 1;
            }
        }
        chunks.push(text[start..end].to_string());
        start = end;
    }
    chunks
}

/// Render a sequence of context messages into a plain UTF-8 transcript suitable
/// for UTF-8 chunked fallback summarization.
pub fn render_messages_for_chunked_summary(messages: &[crate::ContextMessage]) -> String {
    let mut out = String::new();
    for message in messages {
        let role = match message.role {
            crate::MessageRole::System => "system",
            crate::MessageRole::User => "user",
            crate::MessageRole::Assistant => "assistant",
            crate::MessageRole::Tool => "tool",
        };
        if !out.is_empty() {
            out.push_str("\n\n");
        }
        out.push('[');
        out.push_str(role);
        if let Some(name) = message.tool_name.as_deref() {
            out.push(':');
            out.push_str(name);
        }
        out.push_str("]\n");
        if let Some(item) = message.response_item.as_ref() {
            if let Ok(serialized) = serde_json::to_string(item) {
                out.push_str(&serialized);
            }
            continue;
        }
        for block in message.content.as_blocks() {
            match block {
                crate::ContentBlock::Text { text, .. } => {
                    if !text.is_empty() {
                        out.push_str(text);
                        out.push('\n');
                    }
                }
                crate::ContentBlock::Image { mime_type, .. } => {
                    out.push_str(&format!("<image: {mime_type}>\n"));
                }
                crate::ContentBlock::Audio { mime_type, .. } => {
                    out.push_str(&format!("<audio: {mime_type}>\n"));
                }
                crate::ContentBlock::Resource { .. } => {
                    out.push_str("<embedded resource>\n");
                }
                crate::ContentBlock::ResourceLink { uri, name, .. } => {
                    out.push_str(&format!("<resource: {name} ({uri})>\n"));
                }
            }
        }
        for call in &message.tool_calls {
            if let Ok(serialized) = serde_json::to_string(call) {
                out.push_str("tool_call: ");
                out.push_str(&serialized);
                out.push('\n');
            }
        }
    }
    out
}

#[cfg(test)]
mod chunk_tests {
    use super::*;
    use crate::ContextMessage;

    #[test]
    fn split_utf8_chunks_never_splits_multibyte_characters() {
        let text = "你好世界，这是一段包含中文和😀表情的上下文\n第二行测试内容。".repeat(20);
        let chunks = split_utf8_chunks(&text, 37);
        assert!(chunks.len() > 1);
        for chunk in &chunks {
            assert!(chunk.len() <= 37);
        }
        assert_eq!(chunks.concat(), text);
    }

    #[test]
    fn slim_summary_messages_omits_large_read_file_and_terminal_outputs() {
        let big = "line\n".repeat(1_000);
        let messages = vec![
            ContextMessage::user("check files"),
            ContextMessage::assistant(
                "",
                vec![
                    serde_json::json!({"id":"call-1","name":"read_file","arguments":{"path":"a.rs"}}),
                ],
            ),
            ContextMessage::tool(&crate::ToolResultRecord {
                tool_call_id: "call-1".into(),
                tool_name: "read_file".into(),
                output: serde_json::json!({"content": big, "total_lines": 1000}),
                model: String::new(),
                model_context: Vec::new(),
            }),
        ];
        let slimmed = slim_summary_messages(&messages);
        let tool = slimmed
            .iter()
            .find(|m| m.role == crate::MessageRole::Tool)
            .unwrap();
        let text = tool.content.as_text().unwrap();
        assert!(text.contains("tool content omitted"));
        assert!(text.len() < 512);
    }
}
