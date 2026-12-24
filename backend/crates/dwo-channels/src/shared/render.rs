pub use dwo_agent_service::session_status::{display_path, policy_name};
pub use dwo_agent_service::session_status::{short_session_id, short_session_id_str};
use dwo_agent_service::{
    ActiveToolCall, ClientTranscriptEvent, MessageContent, PendingPermission, SessionEventPayload,
    SessionRelay, SessionView,
};
use dwo_context::ContentBlock;
use dwo_tools::QuestionnaireQuestion;
use std::collections::{HashMap, HashSet};

use crate::ChannelLanguage;

pub fn split_message(text: &str, max_chars: usize) -> Vec<String> {
    split_message_inner(text, max_chars, false)
}

pub fn split_message_trimmed(text: &str, max_chars: usize) -> Vec<String> {
    split_message_inner(text.trim(), max_chars, true)
}

fn split_message_inner(mut remaining: &str, max_chars: usize, trim: bool) -> Vec<String> {
    let max_chars = max_chars.max(1);
    let mut chunks = Vec::new();
    while remaining.chars().count() > max_chars {
        let hard_boundary = remaining
            .char_indices()
            .nth(max_chars)
            .map(|(index, _)| index)
            .unwrap_or(remaining.len());
        let preferred_boundary = remaining[..hard_boundary]
            .rfind("\n\n")
            .map(|index| index + 2)
            .filter(|index| remaining[..*index].chars().count() >= max_chars / 2);
        let boundary = preferred_boundary.unwrap_or(hard_boundary);
        let piece = if trim {
            remaining[..boundary].trim()
        } else {
            &remaining[..boundary]
        };
        if !trim || !piece.is_empty() {
            chunks.push(piece.to_string());
        }
        remaining = if trim {
            remaining[boundary..].trim_start()
        } else {
            &remaining[boundary..]
        };
    }
    if !remaining.is_empty() {
        chunks.push(remaining.to_string());
    }
    chunks
}

pub fn split_message_utf16(mut text: &str, max_units: usize) -> Vec<&str> {
    let max_units = max_units.max(2);
    let mut chunks = Vec::new();
    while !text.is_empty() {
        let mut units = 0;
        let end = text
            .char_indices()
            .find_map(|(i, ch)| {
                units += ch.len_utf16();
                (units > max_units).then_some(i)
            })
            .unwrap_or(text.len());
        let (head, tail) = text.split_at(end);
        chunks.push(head);
        text = tail;
    }
    chunks
}

pub fn render_status(snapshot: &SessionView) -> String {
    dwo_agent_service::session_status::render_status(
        snapshot,
        dwo_agent_service::session_status::SessionIdDisplay::Short,
    )
}

/// `/watch` is a one-shot snapshot. Keep it within one channel message where
/// possible; the latest block is always kept last.
const WATCH_MAX_CHARS: usize = 3_800;

/// Render the most recent `count` reasoning/reply blocks after the latest user
/// prompt. Tool calls are counted in the header but never rendered.
pub fn render_watch(view: &SessionView, count: usize) -> String {
    let count = count.max(1);
    let Some(prompt) = view.transcript.iter().rposition(|event| {
        matches!(
            event.payload,
            SessionEventPayload::UserPromptSubmitted { .. }
        )
    }) else {
        return "这个会话还没有提示，先发一条消息。".to_string();
    };

    let mut blocks = Vec::new();
    let mut reasoning_count = 0usize;
    let mut calls = HashSet::new();
    for event in &view.transcript[prompt + 1..] {
        match &event.payload {
            SessionEventPayload::AssistantCompleted {
                content,
                reasoning,
                tool_calls,
                ..
            } => {
                push_watch_blocks(
                    &mut blocks,
                    &mut reasoning_count,
                    reasoning.as_deref(),
                    content,
                );
                for call in tool_calls {
                    calls.insert(call.tool_call_id.clone());
                }
            }
            SessionEventPayload::AssistantInterrupted {
                content, reasoning, ..
            } => {
                push_watch_blocks(
                    &mut blocks,
                    &mut reasoning_count,
                    Some(reasoning.as_str()),
                    content,
                );
            }
            SessionEventPayload::ToolCompleted { result, .. } => {
                calls.insert(result.tool_call_id.clone());
            }
            _ => {}
        }
    }
    if let Some(step) = &view.active_step {
        if !step.reasoning.trim().is_empty() {
            reasoning_count += 1;
            blocks.push(format!("💭 思考：\n{}", step.reasoning.trim()));
        }
        if !step.response.trim().is_empty() {
            blocks.push(format!("✍️ 回复：\n{}", step.response.trim()));
        }
    }

    let header = format!(
        "从上次提示\n思考 {reasoning_count} 次 · 调用 {} 次",
        calls.len()
    );
    let body = watch_body(
        &blocks,
        count,
        WATCH_MAX_CHARS.saturating_sub(header.chars().count() + 2),
    );
    if body.is_empty() {
        format!("{header}\n\n上次提示后还没有思考或回复。")
    } else {
        format!("{header}\n\n{body}")
    }
}

fn push_watch_blocks(
    blocks: &mut Vec<String>,
    reasoning_count: &mut usize,
    reasoning: Option<&str>,
    content: &str,
) {
    if let Some(reasoning) = reasoning.map(str::trim).filter(|text| !text.is_empty()) {
        *reasoning_count += 1;
        blocks.push(format!("💭 思考：\n{reasoning}"));
    }
    let plain = super::openui::render(content);
    let content = plain.trim();
    if !content.is_empty() {
        blocks.push(format!("✍️ 回复：\n{content}"));
    }
}

fn watch_body(blocks: &[String], count: usize, budget: usize) -> String {
    if blocks.is_empty() || budget == 0 {
        return String::new();
    }
    let mut selected = Vec::new();
    let mut used = 0usize;
    for block in blocks.iter().rev().take(count) {
        let length = block.chars().count();
        let separator = if selected.is_empty() { 0 } else { 2 };
        if used + length + separator <= budget {
            selected.push(block.clone());
            used += length + separator;
        } else if selected.is_empty() {
            selected.push(truncate_watch_block(block, budget));
            break;
        } else {
            break;
        }
    }
    selected.reverse();
    selected.join("\n\n")
}

fn truncate_watch_block(block: &str, max_chars: usize) -> String {
    if max_chars == 0 {
        return String::new();
    }
    let total = block.chars().count();
    if total <= max_chars {
        return block.to_string();
    }
    let Some((label, body)) = block.split_once('\n') else {
        return truncate_tail(block, max_chars);
    };
    let prefix = format!("{label}\n…");
    let prefix_len = prefix.chars().count();
    if prefix_len >= max_chars {
        return truncate_tail(block, max_chars);
    }
    let keep = max_chars - prefix_len;
    let body_len = body.chars().count();
    let tail: String = body.chars().skip(body_len.saturating_sub(keep)).collect();
    format!("{prefix}{tail}")
}

fn truncate_tail(text: &str, max_chars: usize) -> String {
    if max_chars == 0 {
        return String::new();
    }
    let total = text.chars().count();
    if total <= max_chars {
        return text.to_string();
    }
    let keep = max_chars.saturating_sub(1);
    let tail: String = text.chars().skip(total - keep).collect();
    format!("…{tail}")
}

/// Render a user prompt as ordered text segments for a channel broadcast.
/// Text blocks pass through and every other block becomes a visible
/// placeholder; images are never forwarded as real media.
pub fn render_user_prompt_segments(content: &MessageContent) -> Vec<String> {
    let mut segments = Vec::new();
    let mut text = String::new();
    for block in content.as_blocks() {
        match block {
            ContentBlock::Text {
                text: block_text, ..
            } => append_prompt_text(&mut text, block_text),
            ContentBlock::Image { .. } => {
                flush_prompt_text(&mut segments, &mut text);
                segments.push("[图片]".to_string());
            }
            ContentBlock::Audio { .. } => append_prompt_text(&mut text, "[音频]"),
            ContentBlock::Resource { .. } => append_prompt_text(&mut text, "[附件]"),
            ContentBlock::ResourceLink { name, .. } => {
                append_prompt_text(&mut text, &format!("[附件: {name}]"))
            }
        }
    }
    flush_prompt_text(&mut segments, &mut text);
    segments
}

/// Render a user prompt as plain text with placeholders for non-text blocks.
pub fn render_user_prompt_text(content: &MessageContent) -> Option<String> {
    let mut text = String::new();
    for segment in render_user_prompt_segments(content) {
        append_prompt_text(&mut text, &segment);
    }
    let text = text.trim();
    (!text.is_empty()).then(|| text.to_string())
}

/// Same as [`render_user_prompt_text`], with the sending session in front of
/// messages relayed by another session (the model sees the same id prefix).
pub fn render_user_prompt_text_with_relay(
    content: &MessageContent,
    relay: Option<&SessionRelay>,
) -> Option<String> {
    let text = render_user_prompt_text(content)?;
    Some(match relay {
        Some(relay) => {
            let label = relay
                .title
                .as_deref()
                .filter(|title| !title.trim().is_empty())
                .unwrap_or_else(|| relay.session_id.as_str());
            if relay.kind == dwo_agent_service::SessionRelayKind::SystemStatus {
                format!("[系统状态 · {label}] {text}")
            } else {
                format!("[{label}] {text}")
            }
        }
        None => text,
    })
}

/// Identity shown before a prompt in channel live output and replay.
/// Direct human input stays `User`; inter-session traffic is agent traffic;
/// A2A status messages are system traffic.
pub fn prompt_sender_label(relay: Option<&SessionRelay>) -> String {
    let Some(relay) = relay else {
        return "User".to_string();
    };
    let name = relay
        .title
        .as_deref()
        .filter(|title| !title.trim().is_empty())
        .unwrap_or_else(|| relay.session_id.as_str());
    match relay.kind {
        dwo_agent_service::SessionRelayKind::SystemStatus => format!("System [{name}]"),
        dwo_agent_service::SessionRelayKind::Prompt
        | dwo_agent_service::SessionRelayKind::Result => {
            format!("Agent [{name}]")
        }
    }
}

fn append_prompt_text(text: &mut String, piece: &str) {
    if !text.is_empty() {
        text.push('\n');
    }
    text.push_str(piece);
}

fn flush_prompt_text(segments: &mut Vec<String>, text: &mut String) {
    let trimmed = text.trim();
    if !trimmed.is_empty() {
        segments.push(trimmed.to_string());
    }
    text.clear();
}

pub fn render_session_replay(snapshot: &SessionView, turns: usize) -> Vec<String> {
    let running = render_running_turn_replay(snapshot);
    let history_turns = turns.saturating_sub(usize::from(running.is_some()));
    let mut replay = render_replay_turns(
        &snapshot.transcript,
        history_turns,
        snapshot.active_turn_id.as_ref(),
    );
    replay.extend(running);
    replay
}

struct ReplayTurn {
    turn_id: dwo_agent_service::TurnId,
    prompts: Vec<(String, String)>,
    last_response: Option<String>,
}

fn render_running_turn_replay(snapshot: &SessionView) -> Option<String> {
    let active_turn_id = snapshot.active_turn_id.as_ref()?;
    let mut prompt = None;
    let mut latest_reasoning = None;
    let mut current_reasoning = String::new();
    for event in &snapshot.transcript {
        match &event.payload {
            SessionEventPayload::UserPromptSubmitted {
                turn_id,
                content,
                relay,
                ..
            } if turn_id == active_turn_id && prompt.is_none() => {
                prompt = render_user_prompt_text_with_relay(content, relay.as_ref())
                    .map(|text| (prompt_sender_label(relay.as_ref()), text));
            }
            SessionEventPayload::AssistantReasoningDelta { turn_id, delta, .. }
                if turn_id == active_turn_id =>
            {
                current_reasoning.push_str(delta);
            }
            SessionEventPayload::AssistantCompleted {
                turn_id, reasoning, ..
            } if turn_id == active_turn_id => {
                let reasoning = if current_reasoning.trim().is_empty() {
                    reasoning.as_deref().unwrap_or("")
                } else {
                    current_reasoning.as_str()
                };
                if !reasoning.trim().is_empty() {
                    latest_reasoning = Some(reasoning.trim().to_string());
                }
                current_reasoning.clear();
            }
            _ => {}
        }
    }
    if !current_reasoning.trim().is_empty() {
        latest_reasoning = Some(current_reasoning.trim().to_string());
    }
    if let Some(step) = snapshot.active_step.as_ref()
        && !step.reasoning.trim().is_empty()
    {
        latest_reasoning = Some(step.reasoning.trim().to_string());
    }

    let mut sections = Vec::new();
    if let Some((sender, prompt)) = prompt.filter(|(_, prompt)| !prompt.trim().is_empty()) {
        sections.push(format!("{sender}:\n{}", prompt.trim()));
    }
    if let Some(reasoning) = latest_reasoning {
        sections.push(format!("Reasoning:\n{reasoning}"));
    }
    if let Some(response) = snapshot
        .active_step
        .as_ref()
        .map(|step| step.response.trim())
        .filter(|response| !response.is_empty())
    {
        sections.push(format!("Assistant:\n{response}"));
    }
    sections.push("Prompt turn is running".to_string());
    Some(sections.join("\n\n"))
}

fn render_replay_turns(
    transcript: &[ClientTranscriptEvent],
    turns: usize,
    excluded_turn_id: Option<&dwo_agent_service::TurnId>,
) -> Vec<String> {
    let mut grouped = Vec::<ReplayTurn>::new();
    for event in transcript {
        let turn_id = match &event.payload {
            SessionEventPayload::UserPromptSubmitted { turn_id, .. }
            | SessionEventPayload::AssistantCompleted { turn_id, .. } => turn_id,
            _ => continue,
        };
        if grouped.last().is_none_or(|turn| turn.turn_id != *turn_id) {
            grouped.push(ReplayTurn {
                turn_id: turn_id.clone(),
                prompts: Vec::new(),
                last_response: None,
            });
        }
        let turn = grouped.last_mut().expect("replay turn was just inserted");
        match &event.payload {
            SessionEventPayload::UserPromptSubmitted { content, relay, .. } => {
                if let Some(text) = render_user_prompt_text_with_relay(content, relay.as_ref()) {
                    turn.prompts
                        .push((prompt_sender_label(relay.as_ref()), text));
                }
            }
            SessionEventPayload::AssistantCompleted { content, .. }
                if !content.trim().is_empty() =>
            {
                turn.last_response = Some(super::openui::render(content.trim()).into_owned());
            }
            _ => {}
        }
    }

    let rendered = grouped
        .into_iter()
        .filter(|turn| excluded_turn_id.is_none_or(|excluded| turn.turn_id != *excluded))
        .filter_map(|turn| {
            if turn.prompts.is_empty() && turn.last_response.is_none() {
                return None;
            }
            let mut sections = Vec::new();
            if !turn.prompts.is_empty() {
                sections.push(
                    turn.prompts
                        .iter()
                        .map(|(sender, prompt)| format!("{sender}:\n{prompt}"))
                        .collect::<Vec<_>>()
                        .join("\n\n"),
                );
            }
            if let Some(response) = &turn.last_response {
                sections.push(format!("Assistant:\n{response}"));
            }
            Some(sections.join("\n\n"))
        })
        .collect::<Vec<_>>();
    rendered[rendered.len().saturating_sub(turns)..].to_vec()
}

#[derive(Default)]
pub struct SessionStreamState {
    last_response: Option<String>,
    deferred_response: Option<String>,
    tools: HashMap<String, ActiveToolCall>,
    permission_messages: HashSet<String>,
    questionnaires_sent: HashSet<String>,
    background_terminals: HashSet<String>,
}

impl SessionStreamState {
    /// 每个 AssistantCompleted 都覆盖上一条：只留最后的回答。
    pub fn remember_response(&mut self, content: String) {
        let content = content.trim();
        if !content.is_empty() {
            self.last_response = Some(super::openui::render(content).into_owned());
        }
    }

    pub fn take_response(&mut self) -> Option<String> {
        self.last_response.take()
    }

    /// Keep the last answer of a turn that ended while a background terminal
    /// was still running. The wake turn will normally supply the real final
    /// answer, so this is only a fallback for a cancelled/failed wake.
    pub fn defer_response(&mut self, response: String) {
        self.deferred_response = Some(response);
    }

    pub fn take_deferred_response(&mut self) -> Option<String> {
        self.deferred_response.take()
    }

    pub fn observe_tool_result(&mut self, result: &dwo_tools::ToolResult) {
        if !matches!(result.tool_name.as_str(), "run_task" | "manage_task") {
            return;
        }
        let Some(terminal_id) = result
            .output
            .get("terminal_id")
            .or_else(|| result.output.get("task_id"))
            .and_then(serde_json::Value::as_str)
        else {
            return;
        };
        if result
            .output
            .get("status")
            .and_then(serde_json::Value::as_str)
            == Some("running")
        {
            self.background_terminals.insert(terminal_id.to_string());
        } else {
            self.background_terminals.remove(terminal_id);
        }
    }

    pub fn background_exited(&mut self, terminal_id: &str) {
        self.background_terminals.remove(terminal_id);
    }

    pub fn has_background_work(&self) -> bool {
        !self.background_terminals.is_empty()
    }

    pub fn remember_tool(&mut self, call: ActiveToolCall) {
        self.tools.insert(call.tool_call_id.clone(), call);
    }

    pub fn tool(&self, tool_call_id: &str) -> Option<&ActiveToolCall> {
        self.tools.get(tool_call_id)
    }

    pub fn mark_permission_sent(&mut self, tool_call_id: &str) -> bool {
        self.permission_messages.insert(tool_call_id.to_string())
    }

    /// Send each questionnaire once per observer, including one restored from
    /// its initial snapshot. IDs stay internal and do not reset between turns.
    pub fn mark_questionnaire_sent(&mut self, questionnaire_id: &str) -> bool {
        self.questionnaires_sent
            .insert(questionnaire_id.to_string())
    }

    pub fn forget_tool(&mut self, tool_call_id: &str) {
        self.tools.remove(tool_call_id);
        self.permission_messages.remove(tool_call_id);
    }

    pub fn finish_turn(&mut self) {
        self.last_response = None;
        self.tools.clear();
        self.permission_messages.clear();
    }
}

pub fn render_tool_call(call: &ActiveToolCall, id_label: &str, id: &str) -> String {
    let content = match call.tool_name.as_str() {
        "run_task" => {
            let summary = call
                .raw_input
                .get("description")
                .or_else(|| call.raw_input.get("summary"))
                .and_then(serde_json::Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty());
            let cmd = call
                .raw_input
                .get("command")
                .or_else(|| call.raw_input.get("cmd"))
                .and_then(serde_json::Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty());
            match (summary, cmd) {
                (Some(summary), Some(cmd)) => Some(format!("# {summary}\n{cmd}")),
                (_, Some(cmd)) => Some(cmd.to_string()),
                (Some(summary), None) => Some(summary.to_string()),
                (None, None) => None,
            }
        }
        "manage_task" => {
            let action = call
                .raw_input
                .get("action")
                .and_then(serde_json::Value::as_str)
                .unwrap_or("manage_task");
            let task_id = call
                .raw_input
                .get("task_id")
                .and_then(serde_json::Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty());
            let input = call
                .raw_input
                .get("input")
                .and_then(serde_json::Value::as_str);
            match (action, task_id, input) {
                ("input", Some(task_id), Some(input)) => {
                    Some(format!("input ({task_id}): {input}"))
                }
                (_, Some(task_id), _) => Some(format!("{action} ({task_id})")),
                _ => Some(action.to_string()),
            }
        }
        "file_edit" => call
            .raw_input
            .get("patch")
            .and_then(serde_json::Value::as_str)
            .map(str::to_string),
        _ => None,
    }
    .unwrap_or_else(|| {
        serde_json::to_string_pretty(&call.raw_input).unwrap_or_else(|_| call.tool_name.clone())
    });
    format!("🔧Tool Call:\n{}\n{id_label}：{id}", fenced(&content))
}

pub fn render_permission_request(
    call: &ActiveToolCall,
    permission: &PendingPermission,
    language: ChannelLanguage,
) -> String {
    let hint = match language {
        ChannelLanguage::Zh => "回复 /allow 允许本次操作\n回复 /deny 拒绝本次操作",
        ChannelLanguage::En => "Reply /allow to allow this action\nReply /deny to deny this action",
    };
    format!(
        "{}\n\n{hint}",
        render_tool_call(call, "request id", &permission.request_id)
    )
}

/// Every chat channel chunks long text at the same character count, so one
/// answer breaks at the same place wherever it is read. Platform hard caps are
/// larger (Telegram 4096, Feishu 8000, WeCom 20480 bytes, Discord 2000 UTF-16
/// units), and 1800 stays inside all of them.
pub const CHANNEL_TEXT_CHUNK_CHARS: usize = 1_800;

/// The final answer is delivered as-is: transports split it into
/// [`CHANNEL_TEXT_CHUNK_CHARS`] chunks and send them back to back, so a
/// settled answer arrives complete, in order, and without a preview step.
pub fn render_completed_response(response: &str) -> String {
    response.trim().to_string()
}

fn preview_text(text: &str, max_chars: usize) -> String {
    let mut preview = text.chars().take(max_chars).collect::<String>();
    if text.chars().count() > max_chars {
        preview.push('…');
    }
    preview
}

/// Only old sessions can still have an outstanding native form.
pub fn render_questionnaire(questions: &[QuestionnaireQuestion]) -> String {
    let mut lines = vec![format!("📋 问卷 · {} 题", questions.len())];
    const QUESTION_PREVIEW_COUNT: usize = 3;
    for (index, question) in questions.iter().take(QUESTION_PREVIEW_COUNT).enumerate() {
        lines.push(String::new());
        let suffix = if question.multiple {
            "（可多选）"
        } else {
            ""
        };
        lines.push(format!(
            "{}. {}{suffix}",
            index + 1,
            preview_text(&question.question, 320)
        ));
        for (option_index, option) in question.options.iter().enumerate() {
            let letter = char::from(b'A' + option_index as u8);
            lines.push(format!("   {letter}. {option}"));
        }
    }
    if questions.len() > QUESTION_PREVIEW_COUNT {
        lines.push(String::new());
        lines.push(format!(
            "……还有 {} 题，完整内容请回到 DwoAgent 查看",
            questions.len() - QUESTION_PREVIEW_COUNT
        ));
    }
    lines.push(String::new());
    lines.push("这是一份旧版问卷，请在 DwoAgent 客户端里回答或跳过。".to_string());
    lines.join("\n")
}

fn fenced(content: &str) -> String {
    let mut longest_run = 0usize;
    let mut current_run = 0usize;
    for character in content.chars() {
        if character == '`' {
            current_run += 1;
            longest_run = longest_run.max(current_run);
        } else {
            current_run = 0;
        }
    }
    let fence = "`".repeat(longest_run.saturating_add(1).max(3));
    format!("{fence}\n{content}\n{fence}")
}

#[cfg(test)]
mod tests {
    use super::*;
    use dwo_agent_service::{
        ActiveStepSnapshot, EndpointId, MessageId, RuntimePhase, SessionHeader, SessionId,
        SessionLlmSettings, SessionRecord, SessionRelay, SessionRelayKind, SessionUsageSnapshot,
        TurnId,
    };
    use dwo_tools::{QuestionnaireQuestion, SessionMode};
    use serde_json::json;
    use std::path::{Path, PathBuf};

    #[test]
    fn completed_response_keeps_the_whole_answer() {
        let answer = "结论".repeat(900);
        let rendered = render_completed_response(&answer);

        assert_eq!(rendered, answer);
    }

    #[test]
    fn completed_response_never_truncates_even_very_long_answers() {
        let answer = "字".repeat(40_000);
        let rendered = render_completed_response(&answer);

        assert_eq!(rendered, answer);
    }

    #[test]
    fn responses_keep_only_the_last_message() {
        let mut stream = SessionStreamState::default();
        stream.remember_response("先检查项目".to_string());
        stream.remember_response("  ".to_string());
        stream.remember_response("检查完成".to_string());

        assert_eq!(stream.take_response().as_deref(), Some("检查完成"));
        assert_eq!(stream.take_response(), None);
    }

    #[test]
    fn questionnaire_renders_questions_options_and_hint() {
        let questions = vec![
            QuestionnaireQuestion {
                question: "翻页用着怎么样？".to_string(),
                options: vec!["顺手".to_string(), "要调".to_string()],
                multiple: false,
            },
            QuestionnaireQuestion {
                question: "还要加什么？".to_string(),
                options: vec!["键盘操作".to_string()],
                multiple: true,
            },
        ];

        assert_eq!(
            render_questionnaire(&questions),
            "📋 问卷 · 2 题\n\n1. 翻页用着怎么样？\n   A. 顺手\n   B. 要调\n\n2. 还要加什么？（可多选）\n   A. 键盘操作\n\n这是一份旧版问卷，请在 DwoAgent 客户端里回答或跳过。"
        );
    }

    #[test]
    fn questionnaires_are_delivered_once_per_id() {
        let mut stream = SessionStreamState::default();
        assert!(stream.mark_questionnaire_sent("questionnaire-1"));
        assert!(!stream.mark_questionnaire_sent("questionnaire-1"));
        assert!(stream.mark_questionnaire_sent("questionnaire-2"));
    }

    #[test]
    fn status_uses_the_short_session_id() {
        let id = SessionId::parse("session-1234567890abcdef").unwrap();
        assert_eq!(short_session_id(&id), "12345678");
    }

    fn watch_prompt(turn_id: &TurnId, text: &str) -> ClientTranscriptEvent {
        ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
            message_id: MessageId::new(),
            turn_id: turn_id.clone(),
            origin: EndpointId::new(),
            content: MessageContent::text(text),
            source: None,
            relay: None,
            before_step: Some(0),
        })
    }

    fn watch_completed(
        turn_id: &TurnId,
        reasoning: Option<&str>,
        content: &str,
        tool_calls: Vec<ActiveToolCall>,
    ) -> ClientTranscriptEvent {
        ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
            message_id: MessageId::new(),
            thought_message_id: MessageId::new(),
            turn_id: turn_id.clone(),
            content: content.to_string(),
            reasoning: reasoning.map(str::to_string),
            tool_calls,
            step_id: Some(0),
        })
    }

    fn watch_call(id: &str) -> ActiveToolCall {
        ActiveToolCall {
            tool_call_id: id.to_string(),
            tool_name: "run_task".to_string(),
            raw_input: json!({"cmd": "secret-command", "summary": "Secret"}),
            status: "completed".to_string(),
        }
    }

    fn watch_view(
        transcript: Vec<ClientTranscriptEvent>,
        active_step: Option<ActiveStepSnapshot>,
    ) -> SessionView {
        let session_id = SessionId::parse("session-watch").unwrap();
        let record = SessionRecord::new(
            session_id,
            "Watch".to_string(),
            dwo_agent_service::SessionWorkspace::External {
                pwd: PathBuf::from("."),
            },
            PathBuf::from("."),
            SessionMode::Confirm,
            SessionLlmSettings::default(),
        );
        SessionView {
            record: SessionHeader {
                info: record.info,
                llm: record.llm,
                current_plan: record.current_plan,
                pending_questionnaire: record.pending_questionnaire,
                auto_title_pending: false,
                has_conversation: false,
                current_tokens: record.context.usage.current_tokens,
                last_request_usage: None,
            },
            turns: Vec::new(),
            spine: Vec::new(),
            has_more_spine: false,
            spine_reset: false,
            transcript,
            usage: SessionUsageSnapshot {
                used: 1,
                size: 2,
                compact_soft_tokens: None,
                last_request: None,
            },
            phase: RuntimePhase::Running,
            active_turn_id: active_step.as_ref().map(|step| step.turn_id.clone()),
            active_step,
            pending_permission: None,
            terminal_views: Vec::new(),
            live_terminal_ids: Vec::new(),
            seq: 1,
            loaded: true,
        }
    }

    #[test]
    fn watch_renders_last_blocks_since_the_latest_prompt() {
        let previous = TurnId::new();
        let current = TurnId::new();
        let transcript = vec![
            watch_prompt(&previous, "old prompt"),
            watch_completed(&previous, Some("old thinking"), "old reply", Vec::new()),
            watch_prompt(&current, "new prompt"),
            watch_completed(&current, Some("think 1"), "", vec![watch_call("call-1")]),
            watch_completed(
                &current,
                Some("think 2"),
                "reply 2",
                vec![watch_call("call-2"), watch_call("call-3")],
            ),
        ];
        let active_step = ActiveStepSnapshot {
            turn_id: current,
            step_id: 3,
            revision: 1,
            message_id: MessageId::new(),
            thought_message_id: MessageId::new(),
            reasoning: "think 3".to_string(),
            response: "partial 3".to_string(),
        };
        let view = watch_view(transcript, Some(active_step));

        let rendered = render_watch(&view, 3);
        assert!(rendered.starts_with("从上次提示\n思考 3 次 · 调用 3 次\n\n"));
        assert!(!rendered.contains("old prompt"));
        assert!(!rendered.contains("old thinking"));
        assert!(!rendered.contains("old reply"));
        assert!(!rendered.contains("secret-command"));
        assert!(!rendered.contains("call-1"));

        let reply_two = rendered.find("✍️ 回复：\nreply 2").unwrap();
        let think_three = rendered.find("💭 思考：\nthink 3").unwrap();
        let partial_three = rendered.find("✍️ 回复：\npartial 3").unwrap();
        assert!(reply_two < think_three);
        assert!(think_three < partial_three);
        assert!(rendered.ends_with("✍️ 回复：\npartial 3"));

        let all = render_watch(&view, 5);
        assert!(all.contains("💭 思考：\nthink 1"));
    }

    #[test]
    fn watch_reports_missing_prompts_and_empty_turns() {
        let empty = watch_view(Vec::new(), None);
        assert_eq!(
            render_watch(&empty, 3),
            "这个会话还没有提示，先发一条消息。"
        );

        let turn_id = TurnId::new();
        let prompted = watch_view(vec![watch_prompt(&turn_id, "do it")], None);
        assert_eq!(
            render_watch(&prompted, 3),
            "从上次提示\n思考 0 次 · 调用 0 次\n\n上次提示后还没有思考或回复。"
        );
    }

    #[test]
    fn watch_keeps_the_latest_block_tail_within_the_message_budget() {
        let turn_id = TurnId::new();
        let latest = format!("head-{}-tail-end", "中".repeat(WATCH_MAX_CHARS));
        let view = watch_view(
            vec![
                watch_prompt(&turn_id, "long"),
                watch_completed(&turn_id, None, &latest, Vec::new()),
            ],
            None,
        );

        let rendered = render_watch(&view, 1);
        assert!(rendered.chars().count() <= WATCH_MAX_CHARS);
        assert!(rendered.contains("✍️ 回复：\n…"));
        assert!(rendered.ends_with("-tail-end"));
    }

    #[test]
    fn user_prompt_segments_keep_block_order_with_placeholders() {
        let content = MessageContent::blocks(vec![
            ContentBlock::text("look at this"),
            ContentBlock::image("image/png", "SECRETBYTES"),
            ContentBlock::text("thanks"),
        ]);
        let segments = render_user_prompt_segments(&content);
        assert_eq!(segments, ["look at this", "[图片]", "thanks"]);
        assert!(
            segments
                .iter()
                .all(|segment| !segment.contains("SECRETBYTES"))
        );
    }

    #[test]
    fn user_prompt_text_uses_placeholders_instead_of_base64() {
        let content = MessageContent::blocks(vec![
            ContentBlock::text("before"),
            ContentBlock::image("image/png", "!!not-base64!!"),
            ContentBlock::text("after"),
        ]);

        assert_eq!(
            render_user_prompt_text(&content).as_deref(),
            Some("before\n[图片]\nafter")
        );
    }

    #[test]
    fn prompt_image_blocks_stay_placeholders_even_if_undecodable() {
        let content = MessageContent::blocks(vec![ContentBlock::image("image/png", "!!bad!!")]);
        assert_eq!(render_user_prompt_segments(&content), ["[图片]"]);
    }

    #[test]
    fn user_prompt_text_still_renders_plain_text() {
        assert_eq!(
            render_user_prompt_text(&MessageContent::text("  inspect the project  ")).as_deref(),
            Some("inspect the project")
        );
        assert_eq!(render_user_prompt_text(&MessageContent::text("  ")), None);
    }

    #[test]
    fn relayed_prompt_text_names_the_sending_session_once() {
        let content = MessageContent::text("final answer");
        let relay = SessionRelay {
            session_id: SessionId::parse("session-child").unwrap(),
            title: Some("音频抖动排查".to_string()),
            kind: SessionRelayKind::Result,
            status: None,
            about_session_id: None,
            model: None,
            reasoning: None,
        };
        assert_eq!(
            render_user_prompt_text_with_relay(&content, Some(&relay)).as_deref(),
            Some("[音频抖动排查] final answer")
        );
        let fallback = SessionRelay {
            session_id: SessionId::parse("session-child").unwrap(),
            title: None,
            kind: SessionRelayKind::Result,
            status: None,
            about_session_id: None,
            model: None,
            reasoning: None,
        };
        assert_eq!(
            render_user_prompt_text_with_relay(&content, Some(&fallback)).as_deref(),
            Some("[session-child] final answer")
        );
        assert_eq!(
            render_user_prompt_text_with_relay(&content, None).as_deref(),
            Some("final answer")
        );
        assert_eq!(prompt_sender_label(None), "User");
        assert_eq!(prompt_sender_label(Some(&relay)), "Agent [音频抖动排查]");
        assert_eq!(
            prompt_sender_label(Some(&SessionRelay {
                session_id: SessionId::parse("session-system").unwrap(),
                title: Some("系统状态".to_string()),
                kind: SessionRelayKind::SystemStatus,
                status: Some("replied".to_string()),
                about_session_id: None,
                model: None,
                reasoning: None,
            })),
            "System [系统状态]"
        );
    }

    #[test]
    fn replay_keeps_only_the_last_response_per_turn() {
        let first = dwo_agent_service::TurnId::new();
        let second = dwo_agent_service::TurnId::new();
        let transcript = vec![
            ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: first.clone(),
                origin: EndpointId::new(),
                content: MessageContent::text("first question"),
                source: None,
                relay: None,
                before_step: Some(0),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(),
                thought_message_id: MessageId::new(),
                turn_id: first.clone(),
                content: "intermediate".to_string(),
                reasoning: None,
                tool_calls: Vec::new(),
                step_id: Some(0),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(),
                thought_message_id: MessageId::new(),
                turn_id: first,
                content: "first answer".to_string(),
                reasoning: None,
                tool_calls: Vec::new(),
                step_id: Some(0),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: second.clone(),
                origin: EndpointId::new(),
                content: MessageContent::text("second question"),
                source: None,
                relay: None,
                before_step: Some(0),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(),
                thought_message_id: MessageId::new(),
                turn_id: second,
                content: "second answer".to_string(),
                reasoning: None,
                tool_calls: Vec::new(),
                step_id: Some(0),
            }),
        ];

        assert_eq!(
            render_replay_turns(&transcript, 1, None),
            vec!["User:\nsecond question\n\nAssistant:\nsecond answer"]
        );
        assert_eq!(
            render_replay_turns(&transcript, 10, None)[0],
            "User:\nfirst question\n\nAssistant:\nfirst answer"
        );
    }

    #[test]
    fn replay_replaces_the_active_turn_with_prompt_latest_reasoning_and_running_notice() {
        let session_id = dwo_agent_service::SessionId::parse("session-test").unwrap();
        let turn_id = dwo_agent_service::TurnId::parse("turn-test").unwrap();
        let record = SessionRecord::new(
            session_id,
            "Test".to_string(),
            dwo_agent_service::SessionWorkspace::External {
                pwd: PathBuf::from("."),
            },
            PathBuf::from("."),
            SessionMode::Confirm,
            SessionLlmSettings::default(),
        );
        let snapshot = SessionView {
            record: SessionHeader {
                info: record.info,
                llm: record.llm,
                current_plan: record.current_plan,
                pending_questionnaire: record.pending_questionnaire,
                auto_title_pending: false,
                has_conversation: false,
                current_tokens: record.context.usage.current_tokens,
                last_request_usage: None,
            },
            turns: Vec::new(),
            spine: Vec::new(),
            has_more_spine: false,
            spine_reset: false,
            transcript: vec![
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    origin: EndpointId::new(),
                    content: MessageContent::text("inspect the project"),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantReasoningDelta {
                    message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    step_id: 1,
                    revision: 1,
                    delta: "old reasoning".to_string(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    content: String::new(),
                    reasoning: Some("duplicated old reasoning".to_string()),
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantReasoningDelta {
                    message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    step_id: 2,
                    revision: 1,
                    delta: "latest ".to_string(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantReasoningDelta {
                    message_id: MessageId::new(),
                    turn_id: turn_id.clone(),
                    step_id: 2,
                    revision: 2,
                    delta: "reasoning".to_string(),
                }),
            ],
            usage: SessionUsageSnapshot {
                used: 1,
                size: 2,
                compact_soft_tokens: None,
                last_request: None,
            },
            phase: RuntimePhase::Running,
            active_turn_id: Some(turn_id),
            active_step: None,
            pending_permission: None,
            terminal_views: Vec::new(),
            live_terminal_ids: Vec::new(),
            seq: 1,
            loaded: true,
        };

        let status = dwo_agent_service::session_status::render_status(
            &snapshot,
            dwo_agent_service::session_status::SessionIdDisplay::Full,
        );
        assert!(status.contains("ID: session-test"));
        assert!(status.contains("Model: scripted-test-model"));
        assert!(status.contains("Reasoning: default"));

        assert_eq!(
            render_session_replay(&snapshot, 5),
            vec![
                "User:\ninspect the project\n\nReasoning:\nlatest reasoning\n\nPrompt turn is running"
            ]
        );
    }

    #[test]
    fn run_task_and_file_edit_calls_render_their_useful_arguments() {
        let run_task = ActiveToolCall {
            tool_call_id: "call-task".to_string(),
            tool_name: "run_task".to_string(),
            raw_input: json!({"command":"ls -a", "description":"List files"}),
            status: "in_progress".to_string(),
        };
        let rendered = render_tool_call(&run_task, "request id", "permission-1");
        assert_eq!(
            rendered,
            "🔧Tool Call:\n```\n# List files\nls -a\n```\nrequest id：permission-1"
        );

        let file_edit = ActiveToolCall {
            tool_call_id: "call-edit".to_string(),
            tool_name: "file_edit".to_string(),
            raw_input: json!({"patch":"*** Begin Patch\n```\n*** End Patch"}),
            status: "in_progress".to_string(),
        };
        let rendered = render_tool_call(&file_edit, "tool call id", "call-edit");
        assert!(rendered.contains("````\n*** Begin Patch\n```\n*** End Patch\n````"));
    }

    #[test]
    fn permission_request_includes_language_specific_allow_and_deny_commands() {
        let call = ActiveToolCall {
            tool_call_id: "call-1".into(),
            tool_name: "run_task".into(),
            raw_input: serde_json::json!({"cmd": "python --version"}),
            status: "pending".into(),
        };
        let permission = PendingPermission {
            request_id: "permission-1".into(),
            tool_call_id: "call-1".into(),
            tool_name: "run_task".into(),
        };
        let zh = render_permission_request(&call, &permission, ChannelLanguage::Zh);
        assert!(zh.contains("回复 /allow 允许本次操作"));
        assert!(zh.contains("回复 /deny 拒绝本次操作"));
        assert!(zh.contains("permission-1"));
        let en = render_permission_request(&call, &permission, ChannelLanguage::En);
        assert!(en.contains("Reply /allow to allow this action"));
        assert!(en.contains("Reply /deny to deny this action"));
    }

    #[test]
    fn windows_verbatim_paths_are_hidden_in_user_facing_text() {
        let path = Path::new(r"\\?\C:\Users\Example User\paper.pdf");
        assert_eq!(display_path(path), r"C:\Users\Example User\paper.pdf");
    }
}
