use std::time::Duration;

#[derive(Debug, thiserror::Error)]
pub enum ModelClientError {
    #[error("invalid model client configuration: {0}")]
    Config(String),
    #[error("unknown model alias: {0}")]
    UnknownModel(String),
    #[error("missing API key from environment variable: {0}")]
    MissingApiKey(String),
    #[error("model request was cancelled")]
    Cancelled,
    #[error(
        "model stream interrupted after {text_chars} chars of output (tool calls in flight: {has_tool_calls})"
    )]
    StreamInterrupted {
        text_chars: usize,
        has_tool_calls: bool,
    },
    #[error("model input exceeds the context window (HTTP {status}): {body}")]
    ContextLengthExceeded { status: u16, body: String },
    #[error("model provider authentication failed (HTTP {status}): {body}")]
    Authentication { status: u16, body: String },
    #[error("model provider rate limit exceeded: {body}")]
    RateLimited {
        body: String,
        retry_after_ms: Option<u64>,
    },
    #[error("model provider rejected the request (HTTP {status}): {body}")]
    InvalidRequest { status: u16, body: String },
    #[error("model provider returned HTTP {status}: {body}")]
    ProviderStatus {
        status: u16,
        body: String,
        retry_after_ms: Option<u64>,
    },
    #[error("model HTTP error: {0}")]
    Http(#[from] reqwest::Error),
    #[error("invalid model provider response: {0}")]
    Protocol(String),
    #[error("transient invalid model provider response: {0}")]
    InvalidResponse(String),
}

impl ModelClientError {
    pub(crate) fn config(message: impl Into<String>) -> Self {
        Self::Config(message.into())
    }

    pub(crate) fn protocol(message: impl Into<String>) -> Self {
        Self::Protocol(message.into())
    }

    /// Transient invalid provider response; the shared retry policy retries it.
    pub fn invalid_response(message: impl Into<String>) -> Self {
        Self::InvalidResponse(message.into())
    }

    pub fn is_context_length_exceeded(&self) -> bool {
        matches!(self, Self::ContextLengthExceeded { .. })
    }

    pub fn is_stream_interrupted(&self) -> bool {
        matches!(self, Self::StreamInterrupted { .. })
    }

    pub fn retry_after(&self) -> Option<Duration> {
        match self {
            Self::RateLimited { retry_after_ms, .. }
            | Self::ProviderStatus { retry_after_ms, .. } => {
                retry_after_ms.map(Duration::from_millis)
            }
            _ => None,
        }
    }
}

/// Parse a gateway rejection that caps the number of Responses `input` items,
/// for example `Maximum of 1000 items allowed in input`.
///
/// The number must be adjacent to `items` (only filler words may separate
/// them), so ordinary token-limit messages such as
/// `Maximum context length is 4096 tokens; reduce your input items` are not
/// mistaken for an item cap.
pub fn parse_input_item_limit(body: &str) -> Option<u64> {
    // Numeric separators are the only punctuation worth preserving inside a
    // number; drop commas so `1,000` becomes `1000` and `items,` becomes
    // `items`. Backticks (used by some gateways around `input`) are spaces.
    let normalized = body.to_ascii_lowercase().replace('`', " ").replace(',', "");
    let tokens: Vec<&str> = normalized
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|token| !token.is_empty())
        .collect();

    for (maximum_index, token) in tokens.iter().enumerate() {
        if *token != "maximum" {
            continue;
        }
        let Some(items_index) = tokens
            .iter()
            .enumerate()
            .skip(maximum_index + 1)
            .take(24)
            .find_map(|(index, token)| matches!(*token, "item" | "items").then_some(index))
        else {
            continue;
        };

        // Number immediately before `items`: "Maximum of 1000 items",
        // "Maximum 1000 input items".
        let mut cursor = items_index;
        while cursor > maximum_index + 1 {
            let previous = tokens[cursor - 1];
            if is_item_limit_number(previous) {
                if tokens[cursor..items_index]
                    .iter()
                    .all(|token| is_item_limit_filler(token))
                {
                    if let Some(limit) = parse_item_limit_number(previous) {
                        return Some(limit);
                    }
                }
                break;
            }
            if !is_item_limit_filler(previous) {
                break;
            }
            cursor -= 1;
        }

        // Number after `items`: "Maximum input items: 1000",
        // "Maximum number of items allowed in input is 1000".
        let mut cursor = items_index + 1;
        let end = (items_index + 9).min(tokens.len());
        while cursor < end {
            let token = tokens[cursor];
            if is_item_limit_number(token) {
                if tokens[items_index + 1..cursor]
                    .iter()
                    .all(|token| is_item_limit_filler(token))
                {
                    if let Some(limit) = parse_item_limit_number(token) {
                        return Some(limit);
                    }
                }
                break;
            }
            if !is_item_limit_filler(token) {
                break;
            }
            cursor += 1;
        }
    }
    None
}

fn is_item_limit_number(token: &str) -> bool {
    !token.is_empty() && token.chars().all(|c| c.is_ascii_digit())
}

fn parse_item_limit_number(token: &str) -> Option<u64> {
    token.parse::<u64>().ok().filter(|limit| *limit >= 10)
}

fn is_item_limit_filler(token: &str) -> bool {
    matches!(
        token,
        "of" | "number" | "input" | "the" | "allowed" | "in" | "is" | "are" | "a" | "total"
    )
}

#[cfg(test)]
mod item_limit_tests {
    use super::parse_input_item_limit;

    #[test]
    fn parses_gateway_item_caps() {
        assert_eq!(
            parse_input_item_limit(
                r#"{"error":{"type":"api_error","message":"Invalid input: Maximum of 1000 items allowed in input."}}"#
            ),
            Some(1000)
        );
        assert_eq!(
            parse_input_item_limit("Maximum of 1000 items allowed in the input"),
            Some(1000)
        );
        assert_eq!(
            parse_input_item_limit("Maximum of 1000 items allowed in `input`"),
            Some(1000)
        );
        assert_eq!(
            parse_input_item_limit("Maximum number of items allowed in input is 1000"),
            Some(1000)
        );
        assert_eq!(
            parse_input_item_limit("Maximum input items: 1,000"),
            Some(1000)
        );
        assert_eq!(parse_input_item_limit("maximum 42 input items"), Some(42));
        assert_eq!(
            parse_input_item_limit(
                "Maximum context length is 4096 tokens; reduce your input items"
            ),
            None
        );
        assert_eq!(
            parse_input_item_limit("maximum context length exceeded"),
            None
        );
        assert_eq!(parse_input_item_limit("invalid input"), None);
    }
}
