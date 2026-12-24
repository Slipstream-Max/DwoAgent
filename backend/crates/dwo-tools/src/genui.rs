//! Only the root agent can publish a page. The owning session is supplied by
//! the runtime and never accepted from the model.
use std::{future::Future, pin::Pin, sync::Arc};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum GenUiAction {
    List,
    Read,
    Create,
    Update,
    Delete,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct GenUiRequest {
    pub action: GenUiAction,
    #[serde(alias = "pageId")]
    pub page_id: Option<String>,
    pub title: Option<String>,
    pub source: Option<String>,
    #[serde(alias = "expectedRevision")]
    pub expected_revision: Option<u64>,
}

impl GenUiRequest {
    pub fn parse(value: Value) -> Result<Self, String> {
        let req: Self = serde_json::from_value(value)
            .map_err(|e| format!("Invalid genui_page arguments: {e}"))?;
        use GenUiAction::*;
        let valid = match req.action {
            List => {
                req.page_id.is_none()
                    && req.title.is_none()
                    && req.source.is_none()
                    && req.expected_revision.is_none()
            }
            Read => {
                req.page_id.is_some()
                    && req.title.is_none()
                    && req.source.is_none()
                    && req.expected_revision.is_none()
            }
            Create => {
                req.page_id.is_none()
                    && req.title.is_some()
                    && req.source.is_some()
                    && req.expected_revision.is_none()
            }
            Update => {
                req.page_id.is_some()
                    && req.expected_revision.is_some()
                    && (req.title.is_some() || req.source.is_some())
            }
            Delete => {
                req.page_id.is_some()
                    && req.expected_revision.is_some()
                    && req.title.is_none()
                    && req.source.is_none()
            }
        };
        if !valid
            || req
                .page_id
                .as_ref()
                .is_some_and(|s| s.trim().is_empty() || s.len() > 96)
        {
            return Err("Use list with no fields, read with page_id, create with title and source, update with page_id + expected_revision and source and/or title, or delete with page_id + expected_revision. Omit unused fields or set them to null.".into());
        }
        Ok(req)
    }
}

pub type GenUiHandler = Arc<
    dyn Fn(GenUiRequest) -> Pin<Box<dyn Future<Output = Result<Value, String>> + Send>>
        + Send
        + Sync,
>;

pub fn schema() -> Value {
    json!({
        "type":"function",
        "function":{
            "name":"genui_page",
            "description":"Manage saved Genui pages in this conversation. Use only for durable pages or to change an existing page. In chat, fenced openui blocks are temporary. Consult the dwo-genui skill. List/read first for page_id and revision. Create requires title and full source. Update replaces source and/or renames, keeping the same page_id. Update/delete require expected_revision. Delete only when asked. Supply null for unused fields.",
            "parameters":{
                "type":"object",
                "properties":{
                    "action":{"type":"string","enum":["list","read","create","update","delete"]},
                    "page_id":{"type":["string","null"]},
                    "expected_revision":{"type":["integer","null"]},
                    "title":{"type":["string","null"],"maxLength":120},
                    "source":{"type":["string","null"],"description":"Complete Genui program, starting with root = Stack(...), Col(...) or Dashboard(...), without Markdown fences."}
                },
                "required":["action","page_id","expected_revision","title","source"],
                "additionalProperties":false
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strict_page_calls_are_session_scoped_and_versioned() {
        assert!(GenUiRequest::parse(json!({"action":"list"})).is_ok());
        assert!(GenUiRequest::parse(json!({"action":"list","sessionId":"other"})).is_err());
        assert!(GenUiRequest::parse(json!({"action":"create","title":"Test","source":"root=Col([])","page_id":null,"expected_revision":null})).is_ok());
        assert!(
            GenUiRequest::parse(json!({"action":"update","page_id":"p","title":"New"})).is_err()
        );
        assert!(GenUiRequest::parse(json!({"action":"delete","page_id":"p"})).is_err());
        assert!(
            GenUiRequest::parse(
                json!({"action":"update","page_id":"p","expected_revision":2,"title":"New"})
            )
            .is_ok()
        );
    }
}
