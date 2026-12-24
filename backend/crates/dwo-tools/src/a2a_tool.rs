use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum A2aRequest {
    List,
    Send { to: String, message: String },
}

#[derive(Debug, Clone)]
pub struct A2aToolResponse {
    pub output: Value,
    pub model: String,
}

pub type A2aHandler = Arc<
    dyn Fn(A2aRequest) -> Pin<Box<dyn Future<Output = Result<A2aToolResponse, String>> + Send>>
        + Send
        + Sync,
>;
