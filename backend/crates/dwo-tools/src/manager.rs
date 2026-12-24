use std::collections::HashMap;
use std::future::Future;
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::Arc;

use anyhow::Result;
use serde_json::Value;
use tokio::sync::watch;

use crate::ToolEventHandler;
use crate::a2a_tool::A2aHandler;
use crate::call::ParsedToolCall;
use crate::file_edit::FileEditManager;
use crate::policy::{SessionMode, ToolPolicyEngine};
use crate::result::ToolResult;
use crate::subagent::SubagentHandler;
use crate::terminal::TerminalManager;
use crate::todo::TodoHandler;
use crate::wait::WaitHandler;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ToolProfile {
    #[default]
    Root,
    Subagent {
        readonly: bool,
    },
}

impl ToolProfile {
    pub fn allows_tool(self, name: &str) -> bool {
        match self {
            Self::Root => matches!(
                name,
                "run_task"
                    | "manage_task"
                    | "read_file"
                    | "file_edit"
                    | "rest"
                    | "todo"
                    | "genui_page"
                    | "run_subagent"
                    | "manage_subagent"
                    | "a2a"
            ),
            Self::Subagent { readonly } => {
                matches!(name, "run_task" | "manage_task" | "read_file" | "rest")
                    || (!readonly && name == "file_edit")
            }
        }
    }

    pub fn is_readonly_subagent(self) -> bool {
        matches!(self, Self::Subagent { readonly: true })
    }
}

pub type ConfirmationHandler = Arc<
    dyn Fn(ConfirmationRequest) -> Pin<Box<dyn Future<Output = ConfirmationDecision> + Send>>
        + Send
        + Sync,
>;

#[derive(Debug, Clone)]
pub struct ConfirmationRequest {
    pub tool_call_id: String,
    pub tool_name: String,
    pub arguments: serde_json::Map<String, Value>,
}

#[derive(Debug, Clone)]
pub struct ConfirmationDecision {
    pub allowed: bool,
    pub reason: Option<String>,
}

/// Per-batch values captured by the session before dispatch.
#[derive(Clone)]
pub struct ExecutionContext {
    pub mode: SessionMode,
    pub confirmation: Option<ConfirmationHandler>,
    pub allow_image_input: bool,
    pub events: Option<ToolEventHandler>,
    pub todo: Option<TodoHandler>,
    pub genui_page: Option<crate::genui::GenUiHandler>,
    pub subagent: Option<SubagentHandler>,
    pub a2a: Option<A2aHandler>,
    pub wait: Option<WaitHandler>,
    pub session_id: Option<String>,
    pub session_title: Option<String>,
    /// A user steer immediately ends waiting calls without stopping underlying
    /// background tasks or subagents.
    pub wait_interrupt: Option<watch::Receiver<bool>>,
}

impl ExecutionContext {
    pub fn new(mode: SessionMode) -> Self {
        Self {
            mode,
            confirmation: None,
            allow_image_input: false,
            events: None,
            todo: None,
            genui_page: None,
            subagent: None,
            a2a: None,
            wait: None,
            session_id: None,
            session_title: None,
            wait_interrupt: None,
        }
    }
}

/// The only public execution facade owned by a loaded session.
pub struct ToolManager {
    pub(crate) cwd: PathBuf,
    pub(crate) policy: Arc<ToolPolicyEngine>,
    pub(crate) terminals: Arc<TerminalManager>,
    pub(crate) file_edit: Arc<FileEditManager>,
    pub(crate) profile: ToolProfile,
    schemas: Arc<[Value]>,
}

impl ToolManager {
    pub fn new(
        cwd: PathBuf,
        policy: Arc<ToolPolicyEngine>,
        file_edit: Arc<FileEditManager>,
    ) -> Result<Self> {
        Self::new_with_profile(cwd, policy, file_edit, [], ToolProfile::Root)
    }

    pub fn new_with_environment(
        cwd: PathBuf,
        policy: Arc<ToolPolicyEngine>,
        file_edit: Arc<FileEditManager>,
        environment: impl IntoIterator<Item = (String, String)>,
    ) -> Result<Self> {
        Self::new_with_profile(cwd, policy, file_edit, environment, ToolProfile::Root)
    }

    pub fn new_with_profile(
        cwd: PathBuf,
        policy: Arc<ToolPolicyEngine>,
        file_edit: Arc<FileEditManager>,
        environment: impl IntoIterator<Item = (String, String)>,
        profile: ToolProfile,
    ) -> Result<Self> {
        let terminals = Arc::new(TerminalManager::new_with_environment(
            &cwd,
            environment.into_iter().collect::<HashMap<_, _>>(),
        )?);
        Ok(Self {
            cwd,
            policy,
            terminals,
            file_edit,
            profile,
            schemas: crate::schema::shared_tool_schemas_for(profile),
        })
    }

    pub fn profile(&self) -> ToolProfile {
        self.profile
    }

    pub fn terminals(&self) -> &Arc<TerminalManager> {
        &self.terminals
    }

    pub fn policy(&self) -> &Arc<ToolPolicyEngine> {
        &self.policy
    }

    pub fn file_edit(&self) -> &Arc<FileEditManager> {
        &self.file_edit
    }

    pub async fn execute(&self, call: ParsedToolCall, context: &ExecutionContext) -> ToolResult {
        crate::exec::execute(self, call, context).await
    }

    pub async fn execute_batch(
        &self,
        raw_calls: Vec<Value>,
        context: &ExecutionContext,
    ) -> Vec<ToolResult> {
        crate::exec::execute_batch(self, raw_calls, context).await
    }

    pub async fn shutdown(&self) {
        self.terminals.shutdown_all().await;
    }

    pub fn schemas(&self) -> &[Value] {
        &self.schemas
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex as StdMutex;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Duration;

    use serde_json::json;

    use super::*;
    use crate::ToolEvent;

    fn manager(cwd: PathBuf) -> ToolManager {
        ToolManager::new(
            cwd,
            Arc::new(ToolPolicyEngine::new()),
            Arc::new(FileEditManager::new()),
        )
        .unwrap()
    }

    #[tokio::test]
    async fn batch_preserves_order_and_contains_per_call_errors() {
        let dir = tempfile::tempdir().unwrap();
        let outputs = manager(dir.path().to_path_buf())
            .execute_batch(
                vec![
                    json!({"id":"a", "name":"unknown", "arguments":{}}),
                    json!({"id":"b", "name":"file_edit", "arguments":{"patch":"*** Begin Patch\n*** Add File: x\n+x\n*** End Patch"}}),
                    json!({"id":"c", "name":"run_task", "arguments":{}}),
                ],
                &ExecutionContext::new(SessionMode::FullAccess),
            )
            .await;
        assert_eq!(outputs.len(), 3);
        assert_eq!(outputs[0].output["status"], "error");
        assert_eq!(outputs[1].output["status"], "completed");
        assert_eq!(outputs[2].output["status"], "error");
    }

    #[tokio::test]
    async fn confirmation_happens_at_the_single_policy_boundary() {
        let dir = tempfile::tempdir().unwrap();
        let count = Arc::new(AtomicUsize::new(0));
        let mut context = ExecutionContext::new(SessionMode::Confirm);
        context.confirmation = Some(Arc::new({
            let count = count.clone();
            move |_| {
                let count = count.clone();
                Box::pin(async move {
                    count.fetch_add(1, Ordering::SeqCst);
                    ConfirmationDecision {
                        allowed: false,
                        reason: Some("no".to_string()),
                    }
                })
            }
        }));
        let call = ParsedToolCall::parse(json!({
            "id":"a", "name":"file_edit", "arguments":{"patch":"*** Begin Patch\n*** Add File: x\n+x\n*** End Patch"}
        }))
        .unwrap();
        let output = manager(dir.path().to_path_buf())
            .execute(call, &context)
            .await;
        assert_eq!(output.output["status"], "blocked_by_policy");
        assert_eq!(count.load(Ordering::SeqCst), 1);
        assert!(!dir.path().join("x").exists());
    }

    #[tokio::test]
    async fn multiple_file_edits_in_one_batch_are_all_rejected() {
        let dir = tempfile::tempdir().unwrap();
        let terminal_command = "echo terminal-ok";
        let outputs = manager(dir.path().to_path_buf())
            .execute_batch(
                vec![
                    json!({"id":"a", "name":"file_edit", "arguments":{"patch":"*** Begin Patch\n*** Add File: x\n+one\n*** End Patch"}}),
                    json!({"id":"b", "name":"file_edit", "arguments":{"patch":"*** Begin Patch\n*** Update File: x\n@@\n-one\n+two\n*** End Patch"}}),
                    json!({"id":"terminal", "name":"run_task", "arguments":{"command":terminal_command, "description":"Echo ok"}}),
                ],
                &ExecutionContext::new(SessionMode::FullAccess),
            )
            .await;
        assert!(outputs[..2].iter().all(|output| {
            output.output["status"] == "error"
                && output.output["error"]
                    .as_str()
                    .is_some_and(|error| error.contains("Only one file_edit"))
        }));
        assert_eq!(outputs[2].output["status"], "completed");
        assert!(
            outputs[2].output["output"]
                .as_str()
                .is_some_and(|output| output.contains("terminal-ok"))
        );
        assert!(!dir.path().join("x").exists());
    }

    #[tokio::test]
    async fn one_file_edit_call_can_change_multiple_files() {
        let dir = tempfile::tempdir().unwrap();
        let outputs = manager(dir.path().to_path_buf())
            .execute_batch(
                vec![json!({
                    "id":"files",
                    "name":"file_edit",
                    "arguments":{
                        "patch":"*** Begin Patch\n*** Add File: x\n+x\n*** Add File: y\n+y\n*** End Patch"
                    }
                })],
                &ExecutionContext::new(SessionMode::FullAccess),
            )
            .await;
        assert_eq!(outputs[0].output["status"], "completed");
        assert_eq!(
            std::fs::read_to_string(dir.path().join("x")).unwrap(),
            "x\n"
        );
        assert_eq!(
            std::fs::read_to_string(dir.path().join("y")).unwrap(),
            "y\n"
        );
    }

    #[tokio::test]
    async fn file_edit_telemetry_contains_absolute_changes_and_git_patch() {
        let dir = tempfile::tempdir().unwrap();
        let recorded = Arc::new(StdMutex::new(Vec::new()));
        let mut context = ExecutionContext::new(SessionMode::FullAccess);
        context.events = Some(Arc::new({
            let recorded = recorded.clone();
            move |event| {
                let recorded = recorded.clone();
                Box::pin(async move {
                    recorded.lock().unwrap().push(event);
                })
            }
        }));
        let call = ParsedToolCall::parse(json!({
            "id": "edit-1",
            "name": "file_edit",
            "arguments": {
                "patch": "*** Begin Patch\n*** Add File: telemetry.txt\n+observed\n*** End Patch"
            }
        }))
        .unwrap();

        let result = manager(dir.path().to_path_buf())
            .execute(call, &context)
            .await;
        assert_eq!(result.output["status"], "completed");

        let events = recorded.lock().unwrap();
        let [
            ToolEvent::FileChanged {
                tool_call_id,
                changes,
                patch,
            },
        ] = events.as_slice()
        else {
            panic!("unexpected telemetry: {events:?}");
        };
        assert_eq!(tool_call_id, "edit-1");
        assert_eq!(changes.len(), 1);
        assert_eq!(changes[0].kind, "add");
        assert!(changes[0].path.is_absolute());
        assert!(patch.starts_with("diff --git "));
        assert!(patch.contains("+observed"));
    }

    #[tokio::test]
    async fn file_worker_runs_while_terminal_is_waiting() {
        let dir = tempfile::tempdir().unwrap();
        let manager = Arc::new(manager(dir.path().to_path_buf()));
        let terminal_command = "sleep 2";
        let task = tokio::spawn({
            let manager = manager.clone();
            let context = ExecutionContext::new(SessionMode::FullAccess);
            async move {
                manager
                    .execute_batch(
                        vec![
                            json!({"id":"terminal", "name":"run_task", "arguments":{"command":terminal_command, "description":"Sleep", "wait_sec":5}}),
                            json!({"id":"file", "name":"file_edit", "arguments":{"patch":"*** Begin Patch\n*** Add File: concurrent.txt\n+done\n*** End Patch"}}),
                        ],
                        &context,
                    )
                    .await
            }
        });
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert!(dir.path().join("concurrent.txt").is_file());
        assert_eq!(task.await.unwrap().len(), 2);
    }

    #[tokio::test]
    async fn read_file_only_adds_images_for_capable_models() {
        let dir = tempfile::tempdir().unwrap();
        let mut png = Vec::new();
        image::RgbaImage::from_pixel(8, 8, image::Rgba([9, 9, 9, 255]))
            .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
            .unwrap();
        std::fs::write(dir.path().join("image.bin"), &png).unwrap();
        let call = || {
            ParsedToolCall::parse(json!({
                "id":"image",
                "name":"read_file",
                "arguments":{"files":[{"path":"image.bin"}]}
            }))
            .unwrap()
        };
        let manager = manager(dir.path().to_path_buf());

        let denied = manager
            .execute(call(), &ExecutionContext::new(SessionMode::FullAccess))
            .await;
        assert_eq!(denied.output["status"], "error");
        assert!(denied.model_context.is_empty());

        let mut capable = ExecutionContext::new(SessionMode::FullAccess);
        capable.allow_image_input = true;
        let allowed = manager.execute(call(), &capable).await;
        assert_eq!(allowed.output["status"], "completed");
        assert_eq!(allowed.output["image"]["mime_type"], "image/webp");
        assert_eq!(allowed.output["image"]["resized"], false);
        assert_eq!(allowed.model_context.len(), 1);
        assert!(allowed.model_context[0].contains_images());
        let serialized = serde_json::to_value(&allowed).unwrap();
        assert_eq!(serialized["tool_call_id"], "image");
        assert_eq!(serialized["tool_name"], "read_file");
        assert_eq!(serialized["output"]["status"], "completed");
    }

    #[tokio::test]
    async fn multi_file_read_emits_telemetry_and_records_stale_read_guard_for_succeeded_files() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.txt"), "hello a\n").unwrap();
        std::fs::write(dir.path().join("b.txt"), "hello b\n").unwrap();

        let recorded = Arc::new(StdMutex::new(Vec::new()));
        let mut context = ExecutionContext::new(SessionMode::FullAccess);
        context.session_id = Some("sess-read".to_string());
        context.events = Some(Arc::new({
            let recorded = recorded.clone();
            move |event| {
                let recorded = recorded.clone();
                Box::pin(async move {
                    recorded.lock().unwrap().push(event);
                })
            }
        }));

        let call = ParsedToolCall::parse(json!({
            "id": "read-batch",
            "name": "read_file",
            "arguments": {
                "files": [
                    {"path": "a.txt"},
                    {"path": "missing.txt"},
                    {"path": "b.txt"}
                ]
            }
        }))
        .unwrap();

        let manager = manager(dir.path().to_path_buf());
        let result = manager.execute(call, &context).await;
        assert_eq!(result.output["status"], "partial");

        let events = recorded.lock().unwrap();
        assert_eq!(events.len(), 2);
        let paths: Vec<PathBuf> = events
            .iter()
            .map(|event| match event {
                ToolEvent::FileRead { tool_call_id, path } => {
                    assert_eq!(tool_call_id, "read-batch");
                    path.clone()
                }
                other => panic!("unexpected event: {other:?}"),
            })
            .collect();
        assert_eq!(
            paths,
            vec![
                std::fs::canonicalize(dir.path().join("a.txt")).unwrap(),
                std::fs::canonicalize(dir.path().join("b.txt")).unwrap(),
            ]
        );
    }

    #[test]
    fn retired_questionnaire_is_neither_advertised_nor_executable() {
        assert!(!ToolProfile::Root.allows_tool("questionnaire"));
        assert!(
            ParsedToolCall::parse(json!({
                "id":"ask",
                "name":"questionnaire",
                "arguments":{"questions":[{"question":"Which model?","options":["a","b"]}]}
            }))
            .is_err()
        );
    }

    #[tokio::test]
    async fn tool_profiles_filter_schemas_and_enforce_readonly_policy() {
        let dir = tempfile::tempdir().unwrap();
        let root = ToolManager::new_with_profile(
            dir.path().to_path_buf(),
            Arc::new(ToolPolicyEngine::new()),
            Arc::new(FileEditManager::new()),
            [],
            ToolProfile::Root,
        )
        .unwrap();
        let root_names: Vec<&str> = root
            .schemas()
            .iter()
            .filter_map(|s| s["function"]["name"].as_str())
            .collect();
        assert_eq!(root_names.len(), 10);
        for expected in [
            "read_file",
            "file_edit",
            "run_task",
            "manage_task",
            "rest",
            "todo",
            "genui_page",
            "run_subagent",
            "manage_subagent",
            "a2a",
        ] {
            assert!(root_names.contains(&expected), "missing {expected}");
        }
        let root_rest = root
            .schemas()
            .iter()
            .find(|s| s["function"]["name"] == "rest")
            .unwrap();
        assert!(!root_names.contains(&"wait"));
        let seconds = &root_rest["function"]["parameters"]["properties"]["seconds"];
        assert_eq!(seconds["minimum"], 1);
        assert_eq!(seconds["maximum"], 43_200);
        assert_eq!(seconds["default"], 60);
        assert!(
            root_rest["function"]["parameters"]["properties"]
                .get("agents")
                .is_some()
        );
        assert!(
            root_rest["function"]["parameters"]["properties"]
                .get("rounds")
                .is_some()
        );

        let sub = ToolManager::new_with_profile(
            dir.path().to_path_buf(),
            Arc::new(ToolPolicyEngine::new()),
            Arc::new(FileEditManager::new()),
            [],
            ToolProfile::Subagent { readonly: false },
        )
        .unwrap();
        let sub_names: Vec<&str> = sub
            .schemas()
            .iter()
            .filter_map(|s| s["function"]["name"].as_str())
            .collect();
        assert_eq!(
            sub_names,
            vec!["run_task", "manage_task", "read_file", "file_edit", "rest"]
        );
        let sub_rest = sub
            .schemas()
            .iter()
            .find(|s| s["function"]["name"] == "rest")
            .unwrap();
        assert_eq!(
            &sub_rest["function"]["parameters"]["properties"]["seconds"],
            seconds
        );
        assert!(
            sub_rest["function"]["parameters"]["properties"]
                .get("agents")
                .is_none()
        );
        assert!(
            sub_rest["function"]["parameters"]["properties"]
                .get("rounds")
                .is_none()
        );
        let disallowed = sub
            .execute_batch(
                vec![json!({"id":"s1","name":"run_subagent","arguments":{"prompt":"hi"}})],
                &ExecutionContext::new(SessionMode::FullAccess),
            )
            .await;
        assert_eq!(disallowed[0].output["status"], "blocked_by_policy");
        assert!(
            disallowed[0].output["message"]
                .as_str()
                .is_some_and(|e| e.contains("not available"))
        );

        let ro = ToolManager::new_with_profile(
            dir.path().to_path_buf(),
            Arc::new(ToolPolicyEngine::new()),
            Arc::new(FileEditManager::new()),
            [],
            ToolProfile::Subagent { readonly: true },
        )
        .unwrap();
        let ro_names: Vec<&str> = ro
            .schemas()
            .iter()
            .filter_map(|s| s["function"]["name"].as_str())
            .collect();
        assert_eq!(
            ro_names,
            vec!["run_task", "manage_task", "read_file", "rest"]
        );

        // Readonly subagent must auto-deny confirm-level commands without asking the user.
        let confirm_calls = Arc::new(AtomicUsize::new(0));
        let mut ctx = ExecutionContext::new(SessionMode::Confirm);
        ctx.confirmation = Some(Arc::new({
            let confirm_calls = confirm_calls.clone();
            move |_| {
                let confirm_calls = confirm_calls.clone();
                Box::pin(async move {
                    confirm_calls.fetch_add(1, Ordering::SeqCst);
                    ConfirmationDecision {
                        allowed: true,
                        reason: None,
                    }
                })
            }
        }));
        let blocked = ro
            .execute_batch(
                vec![json!({
                    "id":"cmd1",
                    "name":"run_task",
                    "arguments":{"command":"mkdir ro_should_fail","description":"Try write"}
                })],
                &ctx,
            )
            .await;
        assert_eq!(blocked[0].output["status"], "blocked_by_policy");
        assert_eq!(confirm_calls.load(Ordering::SeqCst), 0);
        assert!(!dir.path().join("ro_should_fail").exists());
    }
}
