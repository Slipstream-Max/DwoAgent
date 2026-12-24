use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WaitMode {
    #[default]
    Any,
    All,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WaitRequest {
    pub timeout_ms: u64,
    #[serde(default)]
    pub tasks: Vec<String>,
    #[serde(default)]
    pub agents: Vec<String>,
    #[serde(default)]
    pub rounds: Vec<String>,
    #[serde(default)]
    pub mode: WaitMode,
}

#[derive(Debug, Clone)]
pub struct WaitToolResponse {
    pub output: Value,
    pub model: String,
}

pub type WaitHandler = Arc<
    dyn Fn(WaitRequest) -> Pin<Box<dyn Future<Output = Result<WaitToolResponse, String>> + Send>>
        + Send
        + Sync,
>;
