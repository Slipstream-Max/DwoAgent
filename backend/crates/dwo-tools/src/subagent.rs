use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::wait::WaitMode;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RunSubagentSpec {
    pub prompt: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default)]
    pub readonly: bool,
    #[serde(default)]
    pub fork: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RunSubagentRequest {
    pub agents: Vec<RunSubagentSpec>,
    pub wait_ms: u64,
    #[serde(default = "default_subagent_wait_mode")]
    pub wait_mode: WaitMode,
}

fn default_subagent_wait_mode() -> WaitMode {
    WaitMode::All
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum ManageSubagentRequest {
    List,
    Check {
        agent_id: String,
    },
    Input {
        agent_id: String,
        message: String,
        wait_ms: u64,
    },
    Close {
        agent_id: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SubagentAction {
    Run(RunSubagentRequest),
    Manage(ManageSubagentRequest),
}

#[derive(Debug, Clone)]
pub struct SubagentToolResponse {
    pub output: Value,
    pub model: String,
}

pub type SubagentHandler = Arc<
    dyn Fn(
            SubagentAction,
        ) -> Pin<Box<dyn Future<Output = Result<SubagentToolResponse, String>> + Send>>
        + Send
        + Sync,
>;
