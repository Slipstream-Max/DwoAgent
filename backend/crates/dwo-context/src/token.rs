use serde::Serialize;
use serde_json::Value;

use crate::{
    ContentBlock, ContextMessage, ContextMessages, EmbeddedResourceContents, MessageContent,
};

const ASCII_UNITS_PER_TOKEN: u64 = 4;
const NON_ASCII_UNITS: u64 = ASCII_UNITS_PER_TOKEN;
const IMAGE_TOKENS: u64 = 1_200;
const MESSAGE_OVERHEAD_TOKENS: u64 = 4;
const CONTENT_BLOCK_OVERHEAD_TOKENS: u64 = 2;
const OMITTED_MARKER: &str = "\n... content omitted ...\n";

pub fn estimate_text_tokens(text: &str) -> u64 {
    units_to_tokens(text_units(text))
}

pub fn estimate_content_tokens(content: &MessageContent) -> u64 {
    content
        .as_blocks()
        .iter()
        .map(estimate_block_tokens)
        .fold(0, u64::saturating_add)
}

pub fn estimate_message_tokens(message: &ContextMessage) -> u64 {
    if let Some(item) = &message.response_item {
        return MESSAGE_OVERHEAD_TOKENS.saturating_add(estimate_serialized_tokens(item));
    }
    let mut tokens =
        MESSAGE_OVERHEAD_TOKENS.saturating_add(estimate_content_tokens(&message.content));
    if let Some(reasoning) = &message.reasoning {
        tokens = tokens.saturating_add(estimate_text_tokens(reasoning));
    }
    for call in &message.tool_calls {
        tokens = tokens.saturating_add(estimate_serialized_tokens(call));
    }
    if let Some(id) = &message.tool_call_id {
        tokens = tokens.saturating_add(estimate_text_tokens(id));
    }
    if let Some(name) = &message.tool_name {
        tokens = tokens.saturating_add(estimate_text_tokens(name));
    }
    tokens
}

pub fn estimate_context_tokens(messages: &ContextMessages, tools: &[Value]) -> u64 {
    let message_tokens = messages.tokens();
    message_tokens.saturating_add(estimate_tool_tokens(tools))
}

pub fn estimate_tool_tokens(tools: &[Value]) -> u64 {
    estimate_serialized_tokens(tools)
}

pub(crate) fn utf8_content_bytes(content: &MessageContent) -> u64 {
    content
        .as_blocks()
        .iter()
        .map(content_block_bytes)
        .fold(0, u64::saturating_add)
}

fn content_block_bytes(block: &ContentBlock) -> u64 {
    match block {
        ContentBlock::Text { text, .. } => text.len() as u64,
        block => serde_json::to_vec(block).map_or(0, |encoded| encoded.len() as u64),
    }
}

pub(crate) fn utf8_message_bytes(message: &ContextMessage) -> u64 {
    if let Some(item) = &message.response_item {
        return serde_json::to_vec(item).map_or(0, |encoded| encoded.len() as u64);
    }
    let mut bytes = utf8_content_bytes(&message.content);
    if let Some(reasoning) = &message.reasoning {
        bytes = bytes.saturating_add(reasoning.len() as u64);
    }
    for call in &message.tool_calls {
        bytes = bytes
            .saturating_add(serde_json::to_vec(call).map_or(0, |encoded| encoded.len() as u64));
    }
    if let Some(id) = &message.tool_call_id {
        bytes = bytes.saturating_add(id.len() as u64);
    }
    if let Some(name) = &message.tool_name {
        bytes = bytes.saturating_add(name.len() as u64);
    }
    bytes
}

pub(crate) fn cap_content_bytes(content: &MessageContent, budget: u64) -> MessageContent {
    if utf8_content_bytes(content) <= budget {
        return content.clone();
    }

    let mut remaining = budget;
    let mut blocks = Vec::new();
    for mut block in content.clone().into_blocks() {
        let block_bytes = content_block_bytes(&block);
        if block_bytes <= remaining {
            remaining = remaining.saturating_sub(block_bytes);
            blocks.push(block);
            continue;
        }

        let ContentBlock::Text { text, .. } = &mut block else {
            break;
        };
        *text = cap_text_bytes(text, remaining).into();
        if !text.is_empty() {
            blocks.push(block);
        }
        break;
    }
    MessageContent::blocks(blocks)
}

fn estimate_block_tokens(block: &ContentBlock) -> u64 {
    let content = match block {
        ContentBlock::Text { text, .. } => estimate_text_tokens(text),
        ContentBlock::Image { .. } => IMAGE_TOKENS,
        ContentBlock::Audio { data, .. } => estimate_text_tokens(data),
        ContentBlock::Resource { resource, .. } => match resource {
            EmbeddedResourceContents::Text { uri, text, .. } => {
                estimate_text_tokens(uri).saturating_add(estimate_text_tokens(text))
            }
            EmbeddedResourceContents::Blob { uri, blob, .. } => {
                estimate_text_tokens(uri).saturating_add(estimate_text_tokens(blob))
            }
        },
        ContentBlock::ResourceLink {
            uri,
            name,
            title,
            description,
            ..
        } => {
            let mut tokens = estimate_text_tokens(uri).saturating_add(estimate_text_tokens(name));
            if let Some(title) = title {
                tokens = tokens.saturating_add(estimate_text_tokens(title));
            }
            if let Some(description) = description {
                tokens = tokens.saturating_add(estimate_text_tokens(description));
            }
            tokens
        }
    };
    CONTENT_BLOCK_OVERHEAD_TOKENS.saturating_add(content)
}

fn estimate_serialized_tokens<T: Serialize + ?Sized>(value: &T) -> u64 {
    struct Counter(u64);
    impl std::io::Write for Counter {
        fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
            for byte in bytes {
                self.0 = self.0.saturating_add(if byte.is_ascii() {
                    1
                } else if byte & 0xc0 != 0x80 {
                    NON_ASCII_UNITS
                } else {
                    0
                });
            }
            Ok(bytes.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    let mut counter = Counter(0);
    if serde_json::to_writer(&mut counter, value).is_err() {
        return 0;
    }
    units_to_tokens(counter.0)
}

pub(crate) fn cap_text_bytes(value: &str, budget: u64) -> String {
    if value.len() as u64 <= budget {
        return value.to_string();
    }
    if budget == 0 {
        return String::new();
    }

    if budget <= OMITTED_MARKER.len() as u64 {
        return value[..value.floor_char_boundary(budget as usize)].to_string();
    }
    let content_budget = budget - OMITTED_MARKER.len() as u64;
    let head_budget = content_budget / 2;
    let tail_budget = content_budget - head_budget;
    let head = &value[..value.floor_char_boundary(head_budget as usize)];
    let tail = &value[value.ceil_char_boundary(value.len() - tail_budget as usize)..];
    format!("{head}{OMITTED_MARKER}{tail}")
}

fn text_units(text: &str) -> u64 {
    text.chars().map(char_units).fold(0, u64::saturating_add)
}

fn char_units(character: char) -> u64 {
    if character.is_ascii() {
        1
    } else {
        NON_ASCII_UNITS
    }
}

fn units_to_tokens(units: u64) -> u64 {
    units.saturating_add(ASCII_UNITS_PER_TOKEN - 1) / ASCII_UNITS_PER_TOKEN
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::{ContextMessage, MessageContent};

    #[test]
    fn estimates_ascii_and_non_ascii_text_in_tokens() {
        assert_eq!(estimate_text_tokens("abcd"), 1);
        assert_eq!(estimate_text_tokens("abcde"), 2);
        assert_eq!(estimate_text_tokens("你好"), 2);
    }

    #[test]
    fn context_estimate_includes_reasoning_calls_results_and_schemas() {
        let messages = ContextMessages::from(vec![ContextMessage::assistant_with_reasoning(
            "answer",
            Some("reasoning".to_string()),
            vec![json!({"id":"call-1","name":"terminal","arguments":{"command":"echo hi"}})],
        )]);
        let without_tools = estimate_context_tokens(&messages, &[]);
        let with_tools = estimate_context_tokens(
            &messages,
            &[json!({"type":"function","function":{"name":"terminal"}})],
        );

        assert!(without_tools > estimate_content_tokens(&MessageContent::text("answer")));
        assert!(with_tools > without_tools);
    }

    #[test]
    fn native_response_item_is_counted_without_projected_content() {
        let item = json!({
            "type":"message",
            "role":"assistant",
            "content":[{"type":"output_text","text":"answer"}]
        });
        let message = ContextMessage::response_item(item.clone(), None);
        assert_eq!(
            estimate_message_tokens(&message),
            MESSAGE_OVERHEAD_TOKENS + estimate_serialized_tokens(&item)
        );
    }
}
