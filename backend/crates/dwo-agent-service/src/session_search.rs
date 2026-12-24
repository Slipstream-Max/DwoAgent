use std::collections::HashMap;

use dwo_context::{ContentBlock, TurnId};
use indexmap::IndexMap;
use regex::{Regex, RegexBuilder};
use serde::{Deserialize, Serialize};

use crate::{ClientTranscriptEvent, SessionEventPayload, SessionRelayKind, UserMessageSource};

pub const MAX_SESSION_SEARCH_MATCHES: usize = 5_000;
const MAX_REGEX_BYTES: usize = 4 * 1024 * 1024;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionSearchQuery {
    pub query: String,
    #[serde(default)]
    pub match_case: bool,
    #[serde(default)]
    pub whole_word: bool,
    #[serde(default)]
    pub use_regex: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionSearchTurnHit {
    pub turn_id: TurnId,
    pub match_count: usize,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionSearchResult {
    pub invalid_regex: bool,
    pub truncated: bool,
    pub total_matches: usize,
    pub turns: Vec<SessionSearchTurnHit>,
}

/// Searches a session's persisted history transcript across:
/// - user prompts (excluding session relay receipt notifications),
/// - agent answers (Markdown converted to visible plain text), and
/// - terminal run display titles (summary, or command fallback when summary is absent).
///
/// Thoughts, file reads, file diffs, terminal stdout, activities, and system notices
/// are intentionally excluded.
pub(crate) fn search_transcript_events(
    events: &[ClientTranscriptEvent],
    query: &SessionSearchQuery,
) -> SessionSearchResult {
    if query.query.is_empty() {
        return SessionSearchResult::default();
    }
    let pattern = if query.use_regex {
        query.query.clone()
    } else {
        regex::escape(&query.query)
    };
    let matcher = match RegexBuilder::new(&pattern)
        .case_insensitive(!query.match_case)
        .size_limit(MAX_REGEX_BYTES)
        .build()
    {
        Ok(re) => re,
        Err(_) => {
            return SessionSearchResult {
                invalid_regex: true,
                truncated: false,
                total_matches: 0,
                turns: Vec::new(),
            };
        }
    };

    // Group events by turn_id in chronological appearance order.
    let mut by_turn: IndexMap<TurnId, Vec<&SessionEventPayload>> = IndexMap::new();
    for event in events {
        if let Some(turn_id) = turn_id_of(&event.payload) {
            by_turn
                .entry(turn_id.clone())
                .or_default()
                .push(&event.payload);
        }
    }

    let mut total_matches = 0usize;
    let mut truncated = false;
    let mut turns = Vec::new();

    for (turn_id, payloads) in by_turn {
        if truncated {
            break;
        }
        let mut tool_summaries: HashMap<&str, &str> = HashMap::new();
        for payload in &payloads {
            match payload {
                SessionEventPayload::AssistantCompleted { tool_calls, .. } => {
                    for call in tool_calls {
                        if let Some(summary) = tool_description_json(&call.raw_input) {
                            tool_summaries.insert(call.tool_call_id.as_str(), summary);
                        }
                    }
                }
                SessionEventPayload::ToolStarted { call, .. }
                | SessionEventPayload::ToolUpdated { call, .. } => {
                    if let Some(summary) = tool_description_json(&call.raw_input) {
                        tool_summaries.insert(call.tool_call_id.as_str(), summary);
                    }
                }
                SessionEventPayload::ToolCompleted { result, .. } => {
                    if let Some(summary) = non_empty_trimmed_json(&result.output, "summary") {
                        tool_summaries
                            .entry(result.tool_call_id.as_str())
                            .or_insert(summary);
                    }
                }
                _ => {}
            }
        }

        let mut turn_matches = 0usize;
        let mut scan = |text: &str| -> bool {
            if truncated || text.is_empty() {
                return truncated;
            }
            let remaining = MAX_SESSION_SEARCH_MATCHES.saturating_sub(total_matches);
            let (found, hit_limit) = count_matches(&matcher, text, query.whole_word, remaining);
            turn_matches += found;
            total_matches += found;
            if hit_limit {
                truncated = true;
            }
            truncated
        };

        for payload in payloads {
            let mut hit_limit = false;
            match payload {
                SessionEventPayload::UserPromptSubmitted {
                    content,
                    source,
                    relay,
                    ..
                } => {
                    // Relay receipts (subagent/A2A result or system_status) render as
                    // activity tools in `mergeContinuationTurns`, not user prompt bubbles.
                    let is_relay_receipt = *source == Some(UserMessageSource::Session)
                        && relay.as_ref().is_some_and(|r| {
                            matches!(
                                r.kind,
                                SessionRelayKind::Result | SessionRelayKind::SystemStatus
                            )
                        });
                    if is_relay_receipt {
                        continue;
                    }
                    let mut prompt = String::new();
                    for block in content.as_blocks() {
                        if let ContentBlock::Text { text, .. } = block {
                            if !prompt.is_empty() && !text.is_empty() {
                                prompt.push('\n');
                            }
                            prompt.push_str(text);
                        }
                    }
                    hit_limit = scan(&prompt);
                }
                SessionEventPayload::AssistantCompleted { content, .. }
                | SessionEventPayload::AssistantInterrupted { content, .. } => {
                    if !has_visible_assistant_text(content) {
                        continue;
                    }
                    for segment in extract_markdown_search_text(content) {
                        if scan(&segment) {
                            hit_limit = true;
                            break;
                        }
                    }
                }
                SessionEventPayload::TerminalOpened {
                    tool_call_id,
                    summary,
                    command,
                    ..
                } => {
                    let display_title = summary
                        .as_deref()
                        .and_then(non_empty_trimmed)
                        .or_else(|| tool_summaries.get(tool_call_id.as_str()).copied())
                        .unwrap_or(command.as_str());
                    hit_limit = scan(display_title);
                }
                _ => {}
            }
            if hit_limit {
                break;
            }
        }

        if turn_matches > 0 {
            turns.push(SessionSearchTurnHit {
                turn_id,
                match_count: turn_matches,
            });
        }
    }

    SessionSearchResult {
        invalid_regex: false,
        truncated,
        total_matches,
        turns,
    }
}

fn turn_id_of(payload: &SessionEventPayload) -> Option<&TurnId> {
    match payload {
        SessionEventPayload::UserPromptSubmitted { turn_id, .. }
        | SessionEventPayload::AssistantCompleted { turn_id, .. }
        | SessionEventPayload::AssistantInterrupted { turn_id, .. }
        | SessionEventPayload::ToolStarted { turn_id, .. }
        | SessionEventPayload::ToolUpdated { turn_id, .. }
        | SessionEventPayload::ToolCompleted { turn_id, .. }
        | SessionEventPayload::TerminalOpened { turn_id, .. }
        | SessionEventPayload::TerminalExited { turn_id, .. }
        | SessionEventPayload::FileRead { turn_id, .. }
        | SessionEventPayload::FileChanged { turn_id, .. }
        | SessionEventPayload::PlanUpdated { turn_id, .. }
        | SessionEventPayload::TurnCompleted { turn_id }
        | SessionEventPayload::TurnCancelled { turn_id }
        | SessionEventPayload::TurnFailed { turn_id, .. } => Some(turn_id),
        SessionEventPayload::Notification { turn_id, .. } => turn_id.as_ref(),
        _ => None,
    }
}

fn non_empty_trimmed(text: &str) -> Option<&str> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed)
    }
}

fn non_empty_trimmed_json<'a>(value: &'a serde_json::Value, key: &str) -> Option<&'a str> {
    value
        .as_object()
        .and_then(|map| map.get(key))
        .and_then(serde_json::Value::as_str)
        .and_then(non_empty_trimmed)
}

fn tool_description_json(value: &serde_json::Value) -> Option<&str> {
    non_empty_trimmed_json(value, "description")
        .or_else(|| non_empty_trimmed_json(value, "summary"))
}

fn has_visible_assistant_text(text: &str) -> bool {
    text.chars().any(|ch| {
        !ch.is_whitespace() && !matches!(ch, '\u{200B}' | '\u{200C}' | '\u{200D}' | '\u{FEFF}')
    })
}

fn is_ascii_word(ch: char) -> bool {
    ch.is_ascii_alphanumeric() || ch == '_'
}

fn count_matches(re: &Regex, text: &str, whole_word: bool, limit: usize) -> (usize, bool) {
    let mut count = 0usize;
    let mut pos = 0usize;

    while pos < text.len() {
        let Some(matched) = re.find_at(text, pos) else {
            break;
        };
        if matched.end() <= matched.start() {
            let next_char = text[matched.start()..]
                .chars()
                .next()
                .map_or(1, char::len_utf8);
            pos = matched.start() + next_char;
            continue;
        }
        let slice = matched.as_str();
        let accepted = if whole_word {
            let first = slice.chars().next();
            let last = slice.chars().next_back();
            let prev = text[..matched.start()].chars().next_back();
            let next = text[matched.end()..].chars().next();
            let left_ok = match (first, prev) {
                (Some(f), Some(p)) if is_ascii_word(f) => !is_ascii_word(p),
                _ => true,
            };
            let right_ok = match (last, next) {
                (Some(l), Some(n)) if is_ascii_word(l) => !is_ascii_word(n),
                _ => true,
            };
            left_ok && right_ok
        } else {
            true
        };

        if accepted {
            if count >= limit {
                return (count, true);
            }
            count += 1;
            pos = matched.end();
        } else {
            let step = slice.chars().next().map_or(1, char::len_utf8);
            pos = matched.start() + step;
        }
    }

    (count, false)
}

/// Converts Markdown into visible text segments matching what `ChatMarkdown` renders:
/// keeps visible text & fenced code block bodies while omitting fence info strings,
/// link/image URLs, Markdown emphasis/heading/list markers, and table separator lines.
pub(crate) fn extract_markdown_search_text(markdown: &str) -> Vec<String> {
    let mut segments = Vec::new();
    let mut fence: Option<(char, usize)> = None;
    let mut code_buf = String::new();

    for raw_line in markdown.lines() {
        let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        if let Some((fence_char, fence_len)) = fence {
            if is_closing_fence(line, fence_char, fence_len) {
                if !code_buf.is_empty() {
                    segments.push(std::mem::take(&mut code_buf));
                }
                fence = None;
            } else {
                if !code_buf.is_empty() {
                    code_buf.push('\n');
                }
                code_buf.push_str(line);
            }
            continue;
        }

        if let Some(opened) = parse_opening_fence(line) {
            fence = Some(opened);
            code_buf.clear();
            continue;
        }

        let mut content = line.trim();
        if content.is_empty() || is_horizontal_rule(content) {
            continue;
        }

        // Strip blockquote prefixes (`> `).
        while let Some(rest) = content.strip_prefix('>') {
            content = rest.trim_start();
        }
        if content.is_empty() || is_horizontal_rule(content) {
            continue;
        }

        // Skip GFM table separator rows (`| --- | :---: |`).
        if is_table_separator(content) {
            continue;
        }

        // Strip ATX heading prefix (`# ` .. `###### `).
        if let Some(heading) = strip_atx_heading(content) {
            let plain = strip_inline_markdown(heading);
            if !plain.is_empty() {
                segments.push(plain);
            }
            continue;
        }

        // Strip unordered / ordered / task list markers.
        if let Some(item) = strip_list_marker(content) {
            content = item;
        }

        // Extract GFM table cells when line is a pipe-delimited table row.
        if is_table_row(content) {
            for cell in split_table_cells(content) {
                let plain = strip_inline_markdown(cell);
                if !plain.is_empty() {
                    segments.push(plain);
                }
            }
            continue;
        }

        let plain = strip_inline_markdown(content);
        if !plain.is_empty() {
            segments.push(plain);
        }
    }

    if !code_buf.is_empty() {
        segments.push(code_buf);
    }

    segments
}

fn parse_opening_fence(line: &str) -> Option<(char, usize)> {
    let trimmed = line.trim_start_matches(' ');
    let leading_spaces = line.len() - trimmed.len();
    if leading_spaces > 3 {
        return None;
    }
    let ch = trimmed.chars().next()?;
    if ch != '`' && ch != '~' {
        return None;
    }
    let count = trimmed.chars().take_while(|&c| c == ch).count();
    if count < 3 {
        return None;
    }
    let info = &trimmed[count..];
    if ch == '`' && info.contains('`') {
        return None;
    }
    Some((ch, count))
}

fn is_closing_fence(line: &str, fence_char: char, fence_len: usize) -> bool {
    let trimmed = line.trim_start_matches(' ');
    let leading_spaces = line.len() - trimmed.len();
    if leading_spaces > 3 {
        return false;
    }
    let count = trimmed.chars().take_while(|&c| c == fence_char).count();
    count >= fence_len && trimmed[count..].trim().is_empty()
}

fn is_horizontal_rule(line: &str) -> bool {
    let mut marker: Option<char> = None;
    let mut count = 0usize;
    for ch in line.chars() {
        if ch.is_whitespace() {
            continue;
        }
        if !matches!(ch, '-' | '*' | '_') {
            return false;
        }
        if let Some(m) = marker {
            if m != ch {
                return false;
            }
        } else {
            marker = Some(ch);
        }
        count += 1;
    }
    count >= 3
}

fn is_table_separator(line: &str) -> bool {
    if !line.contains('-') || !line.contains('|') {
        return false;
    }
    let trimmed = line.trim().trim_matches('|');
    let mut has_cell = false;
    for cell in trimmed.split('|') {
        let cell = cell.trim();
        if cell.is_empty() {
            return false;
        }
        let core = cell
            .strip_prefix(':')
            .unwrap_or(cell)
            .strip_suffix(':')
            .unwrap_or(cell);
        if core.is_empty() || !core.chars().all(|c| c == '-') {
            return false;
        }
        has_cell = true;
    }
    has_cell
}

fn is_table_row(line: &str) -> bool {
    let trimmed = line.trim();
    trimmed.starts_with('|') && trimmed.ends_with('|') && trimmed.len() >= 2
}

fn split_table_cells(line: &str) -> Vec<&str> {
    let trimmed = line
        .trim()
        .strip_prefix('|')
        .unwrap_or(line.trim())
        .strip_suffix('|')
        .unwrap_or(line.trim());
    let mut cells = Vec::new();
    let bytes = trimmed.as_bytes();
    let mut start = 0usize;
    let mut i = 0usize;
    let mut in_code = false;
    while i < bytes.len() {
        match bytes[i] {
            b'\\' if !in_code => i += 2,
            b'`' => {
                in_code = !in_code;
                i += 1;
            }
            b'|' if !in_code => {
                cells.push(trimmed[start..i].trim());
                i += 1;
                start = i;
            }
            _ => i += 1,
        }
    }
    cells.push(trimmed[start..].trim());
    cells
}

fn strip_atx_heading(line: &str) -> Option<&str> {
    let hashes = line.bytes().take_while(|&b| b == b'#').count();
    if hashes == 0 || hashes > 6 {
        return None;
    }
    let rest = &line[hashes..];
    if !rest.is_empty() && !rest.starts_with(' ') && !rest.starts_with('\t') {
        return None;
    }
    let trimmed = rest.trim();
    let without_trailing = trimmed.trim_end_matches('#').trim_end();
    if trimmed.ends_with('#')
        && (without_trailing.is_empty()
            || trimmed.len() - without_trailing.len() > 1
            || trimmed[without_trailing.len()..].starts_with(' '))
    {
        Some(without_trailing)
    } else {
        Some(trimmed)
    }
}

fn strip_list_marker(line: &str) -> Option<&str> {
    let rest = if let Some(after) = line
        .strip_prefix("- ")
        .or_else(|| line.strip_prefix("* "))
        .or_else(|| line.strip_prefix("+ "))
    {
        after.trim_start()
    } else {
        let digits = line.bytes().take_while(u8::is_ascii_digit).count();
        if digits == 0 || digits > 9 {
            return None;
        }
        let after_digits = &line[digits..];
        let after_punct = after_digits
            .strip_prefix(". ")
            .or_else(|| after_digits.strip_prefix(") "))?;
        after_punct.trim_start()
    };

    // Strip optional task-list checkbox (`[x] `, `[X] `, `[ ] `).
    if let Some(after_box) = rest
        .strip_prefix("[x] ")
        .or_else(|| rest.strip_prefix("[X] "))
        .or_else(|| rest.strip_prefix("[ ] "))
    {
        Some(after_box.trim_start())
    } else {
        Some(rest)
    }
}

fn strip_inline_markdown(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = String::with_capacity(input.len());
    let mut i = 0usize;

    while i < bytes.len() {
        let b = bytes[i];
        // Backslash escape for ASCII punctuation.
        if b == b'\\' && i + 1 < bytes.len() && bytes[i + 1].is_ascii_punctuation() {
            out.push(bytes[i + 1] as char);
            i += 2;
            continue;
        }

        // Inline code span: `` `code` ``.
        if b == b'`' {
            let ticks = bytes[i..].iter().take_while(|&&c| c == b'`').count();
            if let Some(close_rel) = find_closing_ticks(&input[i + ticks..], ticks) {
                let inner = &input[i + ticks..i + ticks + close_rel];
                let normalized = if inner.len() >= 2
                    && inner.starts_with(' ')
                    && inner.ends_with(' ')
                    && inner.chars().any(|c| c != ' ')
                {
                    &inner[1..inner.len() - 1]
                } else {
                    inner
                };
                out.push_str(normalized);
                i = i + ticks + close_rel + ticks;
                continue;
            }
        }

        // Image `![alt](url)` or link `[label](url)`.
        if b == b'[' || (b == b'!' && i + 1 < bytes.len() && bytes[i + 1] == b'[') {
            let bracket_start = if b == b'!' { i + 1 } else { i };
            if let Some((label, after_link)) = parse_inline_link(input, bracket_start) {
                out.push_str(&strip_inline_markdown(label));
                i = after_link;
                continue;
            }
        }

        // Emphasis / strikethrough markers (`**`, `__`, `~~`, `*`, `_`).
        if let Some((delim_len, close_pos)) = match_emphasis_pair(input, i) {
            let inner = &input[i + delim_len..close_pos];
            out.push_str(&strip_inline_markdown(inner));
            i = close_pos + delim_len;
            continue;
        }

        // Common HTML entities.
        if b == b'&'
            && let Some((decoded, consumed)) = decode_html_entity(&input[i..])
        {
            out.push(decoded);
            i += consumed;
            continue;
        }

        let ch = input[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }

    out
}

fn find_closing_ticks(rest: &str, ticks: usize) -> Option<usize> {
    let bytes = rest.as_bytes();
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'`' {
            let run = bytes[i..].iter().take_while(|&&c| c == b'`').count();
            if run == ticks {
                return Some(i);
            }
            i += run;
        } else {
            i += 1;
        }
    }
    None
}

fn parse_inline_link(input: &str, bracket_start: usize) -> Option<(&str, usize)> {
    let bytes = input.as_bytes();
    let mut i = bracket_start + 1;
    let mut depth = 1usize;
    let mut in_code = false;
    while i < bytes.len() && depth > 0 {
        match bytes[i] {
            b'\\' if !in_code => i += 2,
            b'`' => {
                in_code = !in_code;
                i += 1;
            }
            b'[' if !in_code => {
                depth += 1;
                i += 1;
            }
            b']' if !in_code => {
                depth -= 1;
                if depth == 0 {
                    break;
                }
                i += 1;
            }
            _ => i += 1,
        }
    }
    if depth != 0 || i + 1 >= bytes.len() || bytes[i + 1] != b'(' {
        return None;
    }
    let label = &input[bracket_start + 1..i];
    let mut j = i + 2;
    let mut paren_depth = 1usize;
    while j < bytes.len() && paren_depth > 0 {
        match bytes[j] {
            b'\\' => j += 2,
            b'(' => {
                paren_depth += 1;
                j += 1;
            }
            b')' => {
                paren_depth -= 1;
                j += 1;
            }
            _ => j += 1,
        }
    }
    if paren_depth != 0 {
        return None;
    }
    Some((label, j))
}

fn match_emphasis_pair(input: &str, start: usize) -> Option<(usize, usize)> {
    let rest = &input[start..];
    let delim = if rest.starts_with("**") {
        "**"
    } else if rest.starts_with("__") {
        "__"
    } else if rest.starts_with("~~") {
        "~~"
    } else if rest.starts_with('*') {
        "*"
    } else if rest.starts_with('_') {
        "_"
    } else {
        return None;
    };

    let dlen = delim.len();
    let is_underscore = delim.starts_with('_');
    if is_underscore {
        let prev = input[..start].chars().next_back();
        if prev.is_some_and(is_ascii_word) {
            return None;
        }
    }
    let after_open = &input[start + dlen..];
    let first_inner = after_open.chars().next()?;
    if first_inner.is_whitespace() || after_open.starts_with(delim) {
        return None;
    }

    let bytes = input.as_bytes();
    let mut i = start + dlen;
    let mut in_code = false;
    while i + dlen <= bytes.len() {
        if bytes[i] == b'\\' && !in_code {
            i += 2;
            continue;
        }
        if bytes[i] == b'`' {
            in_code = !in_code;
            i += 1;
            continue;
        }
        if !in_code && input[i..].starts_with(delim) {
            let prev = input[start + dlen..i].chars().next_back();
            let next = input[i + dlen..].chars().next();
            let not_intraword = !is_underscore || !next.is_some_and(is_ascii_word);
            if prev.is_some_and(|c| !c.is_whitespace()) && not_intraword {
                return Some((dlen, i));
            }
        }
        let ch = input[i..].chars().next().unwrap();
        i += ch.len_utf8();
    }
    None
}

fn decode_html_entity(rest: &str) -> Option<(char, usize)> {
    for (entity, ch) in [
        ("&amp;", '&'),
        ("&lt;", '<'),
        ("&gt;", '>'),
        ("&quot;", '"'),
        ("&#39;", '\''),
        ("&apos;", '\''),
        ("&nbsp;", ' '),
    ] {
        if rest.starts_with(entity) {
            return Some((ch, entity.len()));
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use dwo_context::MessageContent;

    use super::*;
    use crate::{
        ActiveToolCall, EndpointId, FileChange, MessageId, NotificationLevel, SessionRelay,
    };

    #[test]
    fn extract_markdown_search_text_matches_rendered_gfm_and_drops_syntax() {
        let md = "\
# 标题里的 alpha

普通段落含 **alpha** 和行内 `alpha` 以及 [alpha 链接](https://example.com/alpha) 还有 DWO_TUNNEL_TARGET 与 alpha。

- 列表项 alpha
- 第二项

> 引用里的 alpha

| 列一 | 列二 |
| --- | --- |
| 表格 alpha | ok |

```dart
final alpha = 'alpha';
```
";
        let segments = extract_markdown_search_text(md);
        let re = RegexBuilder::new("alpha")
            .case_insensitive(true)
            .build()
            .unwrap();
        let total: usize = segments
            .iter()
            .map(|seg| count_matches(&re, seg, false, 100).0)
            .sum();
        assert_eq!(total, 10, "segments: {segments:?}");
        assert!(segments.iter().any(|s| s.contains("DWO_TUNNEL_TARGET")));
        assert!(!segments.iter().any(|s| s.contains("https://example.com")));
        assert!(!segments.iter().any(|s| s.contains("dart")));
    }

    #[test]
    fn search_transcript_events_scopes_to_prompts_answers_and_terminal_summaries() {
        let t1 = TurnId::new();
        let t2 = TurnId::new();
        let events = vec![
            ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: t1.clone(),
                origin: EndpointId::new(),
                content: MessageContent::blocks(vec![
                    ContentBlock::text("排查 DWO_TUNNEL_TARGET 和 tunnel 端口"),
                    ContentBlock::image("image/png", "tunnel-in-image-base64"),
                ]),
                source: None,
                relay: None,
                before_step: None,
            }),
            ClientTranscriptEvent::new(SessionEventPayload::TerminalOpened {
                turn_id: t1.clone(),
                tool_call_id: "call-1".to_string(),
                terminal_id: "term-1".to_string(),
                summary: Some("验证 tunnel 端口转发".to_string()),
                command: "cargo test -p dwo-tunnels --ignored-tunnel-cmd".to_string(),
                cwd: PathBuf::from("/workspace/tunnel"),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::TerminalExited {
                turn_id: t1.clone(),
                terminal_id: "term-1".to_string(),
                exit_code: Some(0),
                status: "exited".to_string(),
                output: b"stdout also mentions tunnel output".to_vec(),
                dropped_bytes: 0,
            }),
            ClientTranscriptEvent::new(SessionEventPayload::FileChanged {
                turn_id: t1.clone(),
                tool_call_id: "call-2".to_string(),
                changes: vec![FileChange {
                    path: PathBuf::from("src/tunnel.rs"),
                    kind: "edit".to_string(),
                    moved_to: None,
                    added_lines: None,
                    removed_lines: None,
                }],
                patch: "+fn tunnel_diff() {}".to_string(),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: t1.clone(),
                origin: EndpointId::new(),
                content: MessageContent::text("顺便看下 tunnel 超时"),
                source: None,
                relay: None,
                before_step: Some(1),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(),
                thought_message_id: MessageId::new(),
                turn_id: t1.clone(),
                content: "通过 `DWO_TUNNEL_TARGET` 把 **tunnel** 请求转到本地。".to_string(),
                reasoning: Some("内部思考 tunnel 不应被搜到".to_string()),
                tool_calls: vec![ActiveToolCall {
                    tool_call_id: "call-1".to_string(),
                    tool_name: "run_task".to_string(),
                    raw_input: serde_json::json!({"description": "验证 tunnel 端口转发"}),
                    status: "completed".to_string(),
                }],
                step_id: Some(1),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::Notification {
                message_id: MessageId::new(),
                turn_id: Some(t1.clone()),
                origin: None,
                category: "info".to_string(),
                level: NotificationLevel::Info,
                text: "notification tunnel ignored".to_string(),
                data: serde_json::json!({}),
            }),
            // Relay receipt turn (UserMessageSource::Session + Result) should NOT match prompt text.
            ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: t2.clone(),
                origin: EndpointId::new(),
                content: MessageContent::text("relay receipt tunnel ignored"),
                source: Some(UserMessageSource::Session),
                relay: Some(SessionRelay {
                    session_id: crate::SessionId::new(),
                    title: Some("child".to_string()),
                    kind: SessionRelayKind::Result,
                    status: None,
                    about_session_id: None,
                    model: None,
                    reasoning: None,
                }),
                before_step: None,
            }),
            ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                message_id: MessageId::new(),
                thought_message_id: MessageId::new(),
                turn_id: t2.clone(),
                content: "第二轮回复里的 tunnel 命中。".to_string(),
                reasoning: None,
                tool_calls: Vec::new(),
                step_id: Some(0),
            }),
        ];

        // Case-insensitive substring:
        // t1: 2 (question) + 1 (terminal summary) + 1 (steer) + 2 (answer) = 6
        // t2: 0 (relay receipt excluded) + 1 (answer) = 1
        let plain = search_transcript_events(
            &events,
            &SessionSearchQuery {
                query: "tunnel".to_string(),
                ..Default::default()
            },
        );
        assert!(!plain.invalid_regex);
        assert_eq!(plain.total_matches, 7);
        assert_eq!(plain.turns.len(), 2);
        assert_eq!(plain.turns[0].turn_id, t1);
        assert_eq!(plain.turns[0].match_count, 6);
        assert_eq!(plain.turns[1].turn_id, t2);
        assert_eq!(plain.turns[1].match_count, 1);

        // Whole word excludes `DWO_TUNNEL_TARGET` (2 occurrences).
        let whole = search_transcript_events(
            &events,
            &SessionSearchQuery {
                query: "tunnel".to_string(),
                whole_word: true,
                ..Default::default()
            },
        );
        assert_eq!(whole.total_matches, 5);

        // Case sensitive `TUNNEL` hits only the 2 `DWO_TUNNEL_TARGET` occurrences.
        let cased = search_transcript_events(
            &events,
            &SessionSearchQuery {
                query: "TUNNEL".to_string(),
                match_case: true,
                ..Default::default()
            },
        );
        assert_eq!(cased.total_matches, 2);

        // CJK whole word works without ASCII boundary false-negatives.
        let cjk = search_transcript_events(
            &events,
            &SessionSearchQuery {
                query: "端口".to_string(),
                whole_word: true,
                ..Default::default()
            },
        );
        assert_eq!(cjk.total_matches, 2);

        // Invalid regex returns `invalid_regex: true`.
        let invalid = search_transcript_events(
            &events,
            &SessionSearchQuery {
                query: "[unclosed".to_string(),
                use_regex: true,
                ..Default::default()
            },
        );
        assert!(invalid.invalid_regex);
        assert_eq!(invalid.total_matches, 0);
        assert!(invalid.turns.is_empty());

        // Zero-length regex does not loop or emit empty hits.
        let zero = search_transcript_events(
            &events,
            &SessionSearchQuery {
                query: "^".to_string(),
                use_regex: true,
                ..Default::default()
            },
        );
        assert!(!zero.invalid_regex);
        assert_eq!(zero.total_matches, 0);
    }
}
