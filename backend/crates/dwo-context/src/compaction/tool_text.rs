use std::borrow::Cow;

use serde_json::Value;

use crate::{ContentBlock, ContextMessage, MessageContent, MessageRole};

const DSML_PREFIXES: [&str; 2] = ["｜DSML｜", "｜｜DSML｜｜"];
const QUOTE_OPEN: &str = "<historical_tool_call>";
const QUOTE_CLOSE: &str = "</historical_tool_call>";
const XML_PREVIEW_BYTES: u64 = 512;

/// Remove calls and quoted calls from a newly generated summary.
pub fn strip_tool_call_text(text: &str) -> Cow<'_, str> {
    rewrite_tool_call_text(text, false)
}

fn rewrite_tool_call_text(text: &str, quote_xml: bool) -> Cow<'_, str> {
    let mut output = String::new();
    let mut copied = 0;
    let mut scan = 0;
    while let Some(relative) = text[scan..].find(['<', '{', '[']) {
        let start = scan + relative;
        let candidate = &text[start..];
        scan = start + 1;
        let existing_quote = candidate
            .strip_prefix(QUOTE_OPEN)
            .and_then(|body| body.split_once(QUOTE_CLOSE).map(|(_, after)| after));
        if quote_xml && let Some(after) = existing_quote {
            scan = text.len() - after.len();
            continue;
        }
        let xml = candidate.starts_with('<');
        let after = if xml {
            existing_quote.or_else(|| xml_call_suffix(candidate))
        } else if let Some((value, size)) = json_at(candidate) {
            scan = start + size;
            is_tool_json(&value).then_some(&text[scan..])
        } else {
            None
        };
        let Some(after) = after else { continue };
        let end = text.len() - after.len();
        let (before, after) = remove_empty_fence(&text[copied..start], after);
        output.push_str(before);
        if quote_xml && xml {
            if !output.is_empty() && !output.ends_with('\n') {
                output.push('\n');
            }
            let preview = crate::token::cap_text_bytes(&text[start..end], XML_PREVIEW_BYTES);
            output.push_str(QUOTE_OPEN);
            output.push_str(&crate::prompt::xml_escape(&preview));
            output.push_str(QUOTE_CLOSE);
            if !after.is_empty() && !after.starts_with('\n') {
                output.push('\n');
            }
        } else if output.ends_with(char::is_alphanumeric)
            && after.starts_with(char::is_alphanumeric)
        {
            output.push(' ');
        }
        scan = text.len() - after.len();
        copied = scan;
    }
    if copied == 0 {
        return Cow::Borrowed(text);
    }
    output.push_str(&text[copied..]);
    Cow::Owned(output.trim().to_owned())
}

fn xml_call_suffix(text: &str) -> Option<&str> {
    let tag = &text[1..];
    let (prefix, tag) = DSML_PREFIXES
        .iter()
        .find_map(|&prefix| {
            tag.strip_prefix(prefix)
                .map(|tail| (prefix, tail.trim_start()))
        })
        .unwrap_or(("", tag));
    let dsml = !prefix.is_empty();
    let name = &tag[..tag.find(|ch: char| ch == '>' || ch.is_whitespace())?];
    let wrapper = matches!(
        name,
        "tool_call" | "tool_calls" | "function_call" | "function_calls"
    ) || (dsml && name == "calls");
    let invocation = dsml && is_dsml_invoke(tag);
    if !wrapper && !invocation {
        return None;
    }
    let (_, body) = tag.split_once('>')?;
    if !dsml {
        return body
            .split_once(&format!("</{name}>"))
            .map(|(_, after)| after);
    }
    let close_prefix = format!("</{prefix}");
    let matching_close = body
        .match_indices(close_prefix.as_str())
        .find_map(|(start, prefix)| strip_dsml_end(&body[start + prefix.len()..], name));
    let after = match matching_close {
        Some(after) => after,
        None if invocation => &text[text.len()..],
        None => {
            let invoke = body.trim_start();
            let tag = invoke.strip_prefix('<')?.strip_prefix(prefix)?.trim_start();
            if !is_dsml_invoke(tag) {
                return None;
            }
            xml_call_suffix(invoke)?
        }
    };
    let after = if invocation {
        after
            .trim_start()
            .strip_prefix(close_prefix.as_str())
            .and_then(|tail| {
                ["tool_calls", "function_calls", "calls"]
                    .into_iter()
                    .find_map(|name| strip_dsml_end(tail, name))
            })
            .unwrap_or(after)
    } else {
        after
    };
    Some(
        after
            .trim_start()
            .strip_prefix("<｜end▁of▁sentence｜>")
            .unwrap_or(after),
    )
}

fn is_dsml_invoke(tag: &str) -> bool {
    tag.strip_prefix("invoke").is_some_and(|attrs| {
        attrs.starts_with(char::is_whitespace) && attrs.trim_start().starts_with("name=")
    })
}

fn strip_dsml_end<'a>(tag: &'a str, name: &str) -> Option<&'a str> {
    tag.trim_start()
        .strip_prefix(name)?
        .trim_start()
        .strip_prefix('>')
}

fn json_at(text: &str) -> Option<(Value, usize)> {
    let first = text[1..].trim_start();
    if (text.starts_with('{') && !first.starts_with('"'))
        || (text.starts_with('[') && !first.starts_with('{'))
    {
        return None;
    }
    let mut json = serde_json::Deserializer::from_str(text).into_iter::<Value>();
    Some((json.next()?.ok()?, json.byte_offset()))
}

fn is_tool_json(value: &Value) -> bool {
    let all_calls = |calls: &[Value]| !calls.is_empty() && calls.iter().all(is_json_call);
    is_json_call(value)
        || value.as_array().is_some_and(|calls| all_calls(calls))
        || value.as_object().is_some_and(|object| {
            object.len() == 1
                && object
                    .get("tool_calls")
                    .and_then(Value::as_array)
                    .is_some_and(|calls| all_calls(calls))
        })
}

fn is_json_call(value: &Value) -> bool {
    let named = |call: &Value, field| {
        call.get("name")
            .and_then(Value::as_str)
            .is_some_and(|name| !name.is_empty())
            && call
                .get(field)
                .is_some_and(|args| args.is_object() || args.is_string())
    };
    match value.get("type").and_then(Value::as_str) {
        Some("function_call") => named(value, "arguments"),
        Some("tool_use") => named(value, "input"),
        Some("function") => value
            .get("function")
            .is_some_and(|call| named(call, "arguments")),
        _ => {
            value
                .get("id")
                .or_else(|| value.get("call_id"))
                .is_some_and(Value::is_string)
                && named(value, "arguments")
        }
    }
}

fn remove_empty_fence<'a>(before: &'a str, after: &'a str) -> (&'a str, &'a str) {
    let opening = before.trim_end_matches([' ', '\t', '\r', '\n']);
    let line_start = opening.rfind('\n').map_or(0, |index| index + 1);
    if before[opening.len()..].contains('\n')
        && let Some(language) = opening[line_start..].trim_start().strip_prefix("```")
        && language.chars().all(|ch| ch.is_ascii_alphanumeric())
    {
        let tail = after.trim_start();
        if after[..after.len() - tail.len()].contains('\n')
            && let Some(rest) = tail.strip_prefix("```")
        {
            let (line, rest) = rest.split_once('\n').unwrap_or((rest, ""));
            if line.trim().is_empty() {
                return (&before[..line_start], rest);
            }
        } else if after.is_empty() {
            return (&before[..line_start], after);
        }
    }
    match (before.strip_suffix('`'), after.strip_prefix('`')) {
        (Some(before), Some(after)) => (before, after),
        _ => (before, after),
    }
}

pub(super) fn clean_assistant_tool_text(mut message: ContextMessage) -> Option<ContextMessage> {
    if message.role != MessageRole::Assistant {
        return Some(message);
    }
    if let Some(item) = message.response_item_value() {
        if item.get("type").and_then(Value::as_str) != Some("message") {
            return Some(message);
        }
        if let Some(blocks) = item.get("content").and_then(Value::as_array)
            && let Some(cleaned) = strip_blocks(
                blocks,
                |block| match block.get("type").and_then(Value::as_str) {
                    Some("output_text" | "text") => block.get("text").and_then(Value::as_str),
                    _ => None,
                },
                |block, text| block["text"] = Value::String(text),
            )
        {
            if cleaned.is_empty() {
                return None;
            }
            message.response_item.as_mut().expect("native message")["content"] =
                Value::Array(cleaned);
        }
    } else if let Some(blocks) = strip_blocks(
        message.content.as_blocks(),
        |block| match block {
            ContentBlock::Text { text, .. } => Some(text.as_str()),
            _ => None,
        },
        |block, cleaned| {
            if let ContentBlock::Text { text, .. } = block {
                *text = cleaned.into();
            }
        },
    ) {
        message.content = MessageContent::blocks(blocks);
        if message.content.is_empty()
            && message.reasoning.is_none()
            && message.tool_calls.is_empty()
        {
            return None;
        }
    }
    Some(message)
}

fn strip_blocks<T: Clone>(
    blocks: &[T],
    text: impl Fn(&T) -> Option<&str>,
    set_text: impl Fn(&mut T, String),
) -> Option<Vec<T>> {
    let mut cleaned: Option<Vec<T>> = None;
    for (index, block) in blocks.iter().enumerate() {
        if let Some(Cow::Owned(result)) = text(block).map(|text| rewrite_tool_call_text(text, true))
        {
            let output = cleaned.get_or_insert_with(|| blocks[..index].to_vec());
            if !result.is_empty() {
                let mut block = block.clone();
                set_text(&mut block, result);
                output.push(block);
            }
        } else if let Some(output) = &mut cleaned {
            output.push(block.clone());
        }
    }
    cleaned
}
