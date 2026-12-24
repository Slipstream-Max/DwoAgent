use std::collections::{HashSet, VecDeque};

use anyhow::{Result, bail};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::ChannelLanguage;

const RECENT_MESSAGE_LIMIT: usize = 256;

pub(super) fn image_filename_and_mime(message_id: &str, bytes: &[u8]) -> (String, String) {
    let (extension, mime_type) = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        ("png", "image/png")
    } else if bytes.starts_with(b"\xff\xd8\xff") {
        ("jpg", "image/jpeg")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        ("gif", "image/gif")
    } else if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        ("webp", "image/webp")
    } else {
        ("img", "application/octet-stream")
    };
    (
        format!("image-{message_id}.{extension}"),
        mime_type.to_string(),
    )
}

#[derive(Clone)]

pub(super) struct FeishuAction {
    pub(super) open_id: String,
    pub(super) chat_id: String,
    pub(super) action_id: String,
}

pub(super) fn feishu_permission_card(
    text: &str,
    allow: &str,
    deny: &str,
    language: ChannelLanguage,
) -> Value {
    let (allow_label, deny_label) = match language {
        ChannelLanguage::Zh => ("允许", "拒绝"),
        ChannelLanguage::En => ("Allow", "Deny"),
    };
    let button = |label: &str, element_id: &str, kind: &str, action_id: &str| {
        json!({
            "tag": "button",
            "element_id": element_id,
            "text": {"tag": "plain_text", "content": label},
            "type": kind,
            "width": "fill",
            "size": "medium",
            "behaviors": [{
                "type": "callback",
                "value": {"action_id": action_id}
            }]
        })
    };
    json!({
        "schema": "2.0",
        "config": {"update_multi": true},
        "body": {
            "elements": [
                {"tag": "markdown", "content": text},
                {
                    "tag": "column_set",
                    "flex_mode": "none",
                    "horizontal_spacing": "8px",
                    "columns": [
                        {
                            "tag": "column",
                            "width": "weighted",
                            "weight": 1,
                            "elements": [
                                button(allow_label, "allow_button", "primary_filled", allow)
                            ]
                        },
                        {
                            "tag": "column",
                            "width": "weighted",
                            "weight": 1,
                            "elements": [
                                button(deny_label, "deny_button", "danger_filled", deny)
                            ]
                        }
                    ]
                }
            ]
        }
    })
}

/// 出站正文的 markdown 卡片壳 —— 飞书 text 消息不认 markdown，卡片认。
pub(super) fn feishu_markdown_card(text: &str) -> Value {
    json!({
        "schema": "2.0",
        "config": {"update_multi": true},
        "body": {"elements": [{"tag": "markdown", "content": text}]}
    })
}

pub(super) struct IncomingMessage {
    pub(super) message_id: String,
    pub(super) open_id: String,
    pub(super) chat_id: String,
    pub(super) text: Option<String>,
    pub(super) media: Option<IncomingMedia>,
}

#[derive(Debug)]
pub(super) enum IncomingMedia {
    Image { image_key: String },
    File { file_key: String, file_name: String },
}

#[derive(Deserialize)]
struct EventEnvelope {
    header: EventHeader,
    event: MessageEvent,
}

#[derive(Deserialize)]
struct CardActionEnvelope {
    header: EventHeader,
    event: CardActionEvent,
}

#[derive(Deserialize)]
struct CardActionEvent {
    operator: CardActionOperator,
    action: CardActionData,
    context: CardActionContext,
}

#[derive(Deserialize)]
struct CardActionOperator {
    #[serde(default)]
    open_id: String,
    #[serde(default)]
    operator_id: Option<SenderId>,
}

impl CardActionOperator {
    fn open_id(self) -> String {
        if self.open_id.is_empty() {
            self.operator_id.map(|id| id.open_id).unwrap_or_default()
        } else {
            self.open_id
        }
    }
}

#[derive(Deserialize)]
struct CardActionData {
    value: CardActionValue,
}

#[derive(Deserialize)]
struct CardActionValue {
    #[serde(default)]
    action_id: String,
}

#[derive(Deserialize)]
struct CardActionContext {
    #[serde(default)]
    open_chat_id: String,
}

#[derive(Deserialize)]
struct EventHeader {
    event_type: String,
}

#[derive(Deserialize)]
struct MessageEvent {
    sender: EventSender,
    message: EventMessage,
}

#[derive(Deserialize)]
struct EventSender {
    sender_id: SenderId,
}

#[derive(Deserialize)]
struct SenderId {
    #[serde(default)]
    open_id: String,
}

#[derive(Deserialize)]
struct EventMessage {
    #[serde(default)]
    message_id: String,
    #[serde(default)]
    chat_id: String,
    #[serde(default)]
    chat_type: String,
    #[serde(default)]
    message_type: String,
    #[serde(default)]
    content: String,
}

#[derive(Deserialize)]
struct TextContent {
    #[serde(default)]
    text: String,
}

#[derive(Deserialize)]
struct ImageContent {
    #[serde(default)]
    image_key: String,
}

#[derive(Deserialize)]
struct FileContent {
    #[serde(default)]
    file_key: String,
    #[serde(default)]
    file_name: String,
}

pub(super) fn parse_incoming(payload: &[u8]) -> Result<Option<IncomingMessage>> {
    let envelope: EventEnvelope = serde_json::from_slice(payload)?;
    if envelope.header.event_type != "im.message.receive_v1"
        || envelope.event.message.chat_type != "p2p"
    {
        return Ok(None);
    }
    let message = envelope.event.message;
    if message.message_id.is_empty()
        || message.chat_id.is_empty()
        || envelope.event.sender.sender_id.open_id.is_empty()
    {
        bail!("Feishu private message event omitted identity fields");
    }
    let (text, media) = match message.message_type.as_str() {
        "text" => {
            let content: TextContent = serde_json::from_str(&message.content)?;
            let text = content.text.trim().to_string();
            if text.is_empty() {
                return Ok(None);
            }
            (Some(text), None)
        }
        "image" => {
            let content: ImageContent = serde_json::from_str(&message.content)?;
            if content.image_key.is_empty() {
                bail!("Feishu image message omitted image_key");
            }
            (
                None,
                Some(IncomingMedia::Image {
                    image_key: content.image_key,
                }),
            )
        }
        "file" => {
            let content: FileContent = serde_json::from_str(&message.content)?;
            if content.file_key.is_empty() {
                bail!("Feishu file message omitted file_key");
            }
            let file_name = if content.file_name.trim().is_empty() {
                format!("file-{}.bin", message.message_id)
            } else {
                content.file_name
            };
            (
                None,
                Some(IncomingMedia::File {
                    file_key: content.file_key,
                    file_name,
                }),
            )
        }
        _ => return Ok(None),
    };
    Ok(Some(IncomingMessage {
        message_id: message.message_id,
        open_id: envelope.event.sender.sender_id.open_id,
        chat_id: message.chat_id,
        text,
        media,
    }))
}

pub(super) fn parse_feishu_action(payload: &[u8]) -> Result<Option<FeishuAction>> {
    let value: Value = serde_json::from_slice(payload)?;
    if value["header"]["event_type"].as_str() != Some("card.action.trigger") {
        return Ok(None);
    }
    let envelope: CardActionEnvelope = serde_json::from_value(value)?;
    let open_id = envelope.event.operator.open_id();
    let chat_id = envelope.event.context.open_chat_id;
    let action_id = envelope.event.action.value.action_id;
    if envelope.header.event_type != "card.action.trigger"
        || open_id.is_empty()
        || chat_id.is_empty()
        || action_id.is_empty()
    {
        bail!("Feishu card action omitted identity fields");
    }
    Ok(Some(FeishuAction {
        open_id,
        chat_id,
        action_id,
    }))
}

pub fn bind_identity(payload: &[u8], code: &str) -> Option<(String, String)> {
    let incoming = parse_incoming(payload).ok()??;
    let text = incoming.text.as_deref()?;
    let mut parts = text.split_whitespace();
    let command = parts.next()?;
    (command == "/bind" && parts.next() == Some(code) && parts.next().is_none())
        .then_some((incoming.open_id, incoming.chat_id))
}

#[derive(Default)]
pub(super) struct RecentMessages {
    order: VecDeque<String>,
    ids: HashSet<String>,
}

impl RecentMessages {
    pub(super) fn insert(&mut self, message_id: &str) -> bool {
        if !self.ids.insert(message_id.to_string()) {
            return false;
        }
        self.order.push_back(message_id.to_string());
        if self.order.len() > RECENT_MESSAGE_LIMIT
            && let Some(oldest) = self.order.pop_front()
        {
            self.ids.remove(&oldest);
        }
        true
    }
}
