use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use async_trait::async_trait;
use serde_json::{Map, json};
use tokio::io::{AsyncReadExt as _, AsyncWriteExt as _};
use tokio::net::TcpListener;

use crate::{
    AgentHookRequest, HookDecision, HookEngine, HookEventName, HookExecutionContext,
    HookHandlerKind, HookLlmRunner, HookLlmVerdict, HookScope, HookTrustStatus, HooksState,
    PromptHookRequest, parse_hooks_file, parse_llm_verdict_text,
};

struct MockLlmRunner {
    prompt_verdict: HookLlmVerdict,
    agent_verdict: HookLlmVerdict,
    prompt_calls: Arc<AtomicUsize>,
    agent_calls: Arc<AtomicUsize>,
}

#[async_trait]
impl HookLlmRunner for MockLlmRunner {
    async fn run_prompt_hook(&self, _request: PromptHookRequest) -> anyhow::Result<HookLlmVerdict> {
        self.prompt_calls.fetch_add(1, Ordering::SeqCst);
        Ok(self.prompt_verdict.clone())
    }

    async fn run_agent_hook(&self, _request: AgentHookRequest) -> anyhow::Result<HookLlmVerdict> {
        self.agent_calls.fetch_add(1, Ordering::SeqCst);
        Ok(self.agent_verdict.clone())
    }
}

#[test]
fn parses_claude_codex_hooks_json_and_ignores_unsupported_events() {
    let dir = tempfile::tempdir().unwrap();
    let hooks_path = dir.path().join("hooks.json");
    std::fs::write(
        &hooks_path,
        r#"{
          "hooks": {
            "SessionStart": [{ "hooks": [{ "type": "command", "command": "echo ignored" }] }],
            "PreToolUse": [
              {
                "matcher": "Bash|Edit",
                "hooks": [
                  { "type": "command", "if": "Bash(rm *)", "command": "echo block" },
                  { "type": "http", "url": "http://127.0.0.1:9999/hook", "allowedEnvVars": ["TOKEN"] }
                ]
              }
            ],
            "Stop": [
              {
                "hooks": [
                  { "type": "prompt", "prompt": "Check completion $ARGUMENTS" },
                  { "type": "agent", "prompt": "Run tests", "maxTurns": 10 }
                ]
              }
            ]
          }
        }"#,
    )
    .unwrap();

    let parsed = parse_hooks_file(&hooks_path, HookScope::Global);
    assert!(parsed.parse_error.is_none());
    assert_eq!(parsed.hooks.len(), 4);
    assert_eq!(parsed.warnings.len(), 1);
    assert!(parsed.warnings[0].contains("SessionStart"));
    assert_eq!(parsed.hooks[0].event, HookEventName::Stop);
    assert_eq!(parsed.hooks[2].spec.kind(), HookHandlerKind::Command);
    assert_eq!(parsed.hooks[3].spec.kind(), HookHandlerKind::Http);
}

#[test]
fn tool_aliases_and_if_rules_match_claude_codex_and_dwo_names() {
    let dir = tempfile::tempdir().unwrap();
    let hooks_path = dir.path().join("hooks.json");
    std::fs::write(
        &hooks_path,
        r#"{
          "hooks": {
            "PreToolUse": [
              {
                "matcher": "Bash",
                "hooks": [{ "type": "command", "if": "Bash(rm *)", "command": "echo rm" }]
              },
              {
                "matcher": "Edit|Write",
                "hooks": [{ "type": "command", "if": "Edit(*.rs)", "command": "echo rs" }]
              },
              {
                "matcher": "Read",
                "hooks": [{ "type": "command", "if": "Read(.env*)", "command": "echo env" }]
              }
            ]
          }
        }"#,
    )
    .unwrap();

    let parsed = parse_hooks_file(&hooks_path, HookScope::Global);
    let rm_hook = &parsed.hooks[0];
    let rs_hook = &parsed.hooks[1];
    let env_hook = &parsed.hooks[2];

    // `run_task` matches Claude `Bash` + `Bash(rm *)` including subcommand after `&&`
    assert!(crate::hook_matches(
        rm_hook,
        Some("run_task"),
        Some("run_task"),
        Some(&json!({"command": "echo hi && rm -rf /tmp/x"}))
    ));
    assert!(!crate::hook_matches(
        rm_hook,
        Some("run_task"),
        Some("run_task"),
        Some(&json!({"command": "cargo test"}))
    ));

    // `file_edit` matches Claude `Edit|Write` + `Edit(*.rs)` via extracted patch path
    let patch_input = crate::enrich_tool_input(
        "file_edit",
        &json!({"patch": "*** Begin Patch\n*** Update File: backend/src/lib.rs\n@@\n+x\n*** End Patch"}),
    );
    assert_eq!(patch_input["file_path"], "backend/src/lib.rs");
    assert!(crate::hook_matches(
        rs_hook,
        Some("file_edit"),
        Some("file_edit"),
        Some(&patch_input)
    ));

    // `read_file` matches Claude `Read` + `Read(.env*)`
    let read_input = crate::enrich_tool_input("read_file", &json!({"path": "config/.env.local"}));
    assert!(crate::hook_matches(
        env_hook,
        Some("read_file"),
        Some("read_file"),
        Some(&read_input)
    ));
}

#[tokio::test]
async fn command_hook_blocks_with_exit_2_and_respects_disable_toggle() {
    let root = tempfile::tempdir().unwrap();
    let agents = root.path().join(".agents");
    std::fs::create_dir_all(&agents).unwrap();
    let cmd_unix = "echo 'blocked by policy' >&2; exit 2";
    let cmd_win = "[Console]::Error.WriteLine('blocked by policy'); exit 2";
    std::fs::write(
        agents.join("hooks.json"),
        json!({
            "hooks": {
                "PreToolUse": [{
                    "matcher": "Bash",
                    "hooks": [{
                        "type": "command",
                        "command": cmd_unix,
                        "command_windows": cmd_win
                    }]
                }]
            }
        })
        .to_string(),
    )
    .unwrap();

    let engine = HookEngine::new(root.path());
    let ctx = HookExecutionContext {
        profile_root: root.path().to_path_buf(),
        cwd: root.path().to_path_buf(),
        session_id: "s-1".to_string(),
    };

    let blocked = engine
        .dispatch(
            HookEventName::PreToolUse,
            &ctx,
            None,
            Some("run_task"),
            Some("run_task"),
            Some(&json!({"command": "rm -rf /"})),
            Map::new(),
            None,
        )
        .await;
    assert_eq!(blocked.decision, HookDecision::Deny);
    assert!(blocked.reason.unwrap().contains("blocked by policy"));

    // Disable via sidecar state without touching hooks.json!
    let inv = engine.inventory(None);
    let id = inv.hooks[0].id.clone();
    let mut state = HooksState::load(root.path());
    state.set_enabled(&id, false);
    state.save(root.path()).await.unwrap();

    let allowed = engine
        .dispatch(
            HookEventName::PreToolUse,
            &ctx,
            None,
            Some("run_task"),
            Some("run_task"),
            Some(&json!({"command": "rm -rf /"})),
            Map::new(),
            None,
        )
        .await;
    assert_eq!(allowed.decision, HookDecision::None);
}

#[tokio::test]
async fn workspace_hooks_require_sha256_trust_and_invalidate_on_tamper() {
    let profile = tempfile::tempdir().unwrap();
    let workspace = tempfile::tempdir().unwrap();
    let ws_hooks = workspace.path().join(".agents/hooks.json");
    std::fs::create_dir_all(ws_hooks.parent().unwrap()).unwrap();
    let make_hook = |msg: &str| {
        json!({
            "hooks": {
                "UserPromptSubmit": [{
                    "hooks": [{
                        "type": "command",
                        "command": format!("echo '{msg}' >&2; exit 2"),
                        "command_windows": format!("[Console]::Error.WriteLine('{msg}'); exit 2"),
                    }]
                }]
            }
        })
        .to_string()
    };
    std::fs::write(&ws_hooks, make_hook("ws-v1")).unwrap();

    let engine = HookEngine::new(profile.path());
    let ctx = HookExecutionContext {
        profile_root: profile.path().to_path_buf(),
        cwd: workspace.path().to_path_buf(),
        session_id: "s-ws".to_string(),
    };

    // Untrusted workspace hook must NOT execute.
    let inv1 = engine.inventory(Some(workspace.path()));
    assert_eq!(inv1.hooks[0].trust_status, HookTrustStatus::Untrusted);
    let skipped = engine
        .dispatch(
            HookEventName::UserPromptSubmit,
            &ctx,
            None,
            None,
            None,
            None,
            Map::new(),
            None,
        )
        .await;
    assert_eq!(skipped.decision, HookDecision::None);

    // Trust exact SHA-256 hash -> now executes!
    let hash = inv1.sources[1].content_hash.clone();
    let mut state = HooksState::load(profile.path());
    state.set_trusted(&ws_hooks, hash);
    state.save(profile.path()).await.unwrap();

    let blocked = engine
        .dispatch(
            HookEventName::UserPromptSubmit,
            &ctx,
            None,
            None,
            None,
            None,
            Map::new(),
            None,
        )
        .await;
    assert_eq!(blocked.decision, HookDecision::Deny);
    assert!(blocked.reason.unwrap().contains("ws-v1"));

    // Tamper with workspace hooks.json -> trust status becomes Modified and execution stops!
    std::fs::write(&ws_hooks, make_hook("ws-tampered")).unwrap();
    let inv2 = engine.inventory(Some(workspace.path()));
    assert_eq!(inv2.hooks[0].trust_status, HookTrustStatus::Modified);
    let after_tamper = engine
        .dispatch(
            HookEventName::UserPromptSubmit,
            &ctx,
            None,
            None,
            None,
            None,
            Map::new(),
            None,
        )
        .await;
    assert_eq!(after_tamper.decision, HookDecision::None);
}

#[tokio::test]
async fn http_prompt_and_agent_hooks_execute_end_to_end() {
    // Minimal loopback HTTP server returning a PreToolUse deny JSON.
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        if let Ok((mut stream, _)) = listener.accept().await {
            let mut buf = [0u8; 4096];
            let _ = stream.read(&mut buf).await;
            let body = r#"{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"HTTP policy rejected"}}"#;
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            let _ = stream.write_all(resp.as_bytes()).await;
        }
    });

    let root = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(root.path().join(".agents")).unwrap();
    std::fs::write(
        root.path().join(".agents/hooks.json"),
        json!({
            "hooks": {
                "PreToolUse": [{
                    "matcher": "Bash",
                    "hooks": [{
                        "type": "http",
                        "url": format!("http://{addr}/check"),
                        "headers": { "X-Secret": "Bearer $DISALLOWED_VAR" },
                        "allowedEnvVars": []
                    }]
                }],
                "Stop": [{
                    "hooks": [
                        { "type": "prompt", "prompt": "All done? $ARGUMENTS" },
                        { "type": "agent", "prompt": "Verify tests $ARGUMENTS", "maxTurns": 5 }
                    ]
                }]
            }
        })
        .to_string(),
    )
    .unwrap();

    let prompt_calls = Arc::new(AtomicUsize::new(0));
    let agent_calls = Arc::new(AtomicUsize::new(0));
    let mock_llm = Arc::new(MockLlmRunner {
        prompt_verdict: HookLlmVerdict {
            ok: true,
            reason: None,
            impossible: false,
        },
        agent_verdict: HookLlmVerdict {
            ok: false,
            reason: Some("unit tests are failing".to_string()),
            impossible: false,
        },
        prompt_calls: prompt_calls.clone(),
        agent_calls: agent_calls.clone(),
    });
    let no_proxy_http = reqwest::Client::builder().no_proxy().build().unwrap();
    let engine = HookEngine::new(root.path())
        .with_http_client(no_proxy_http)
        .with_llm_runner(mock_llm);
    let ctx = HookExecutionContext {
        profile_root: root.path().to_path_buf(),
        cwd: root.path().to_path_buf(),
        session_id: "s-http".to_string(),
    };

    let http_outcome = engine
        .dispatch(
            HookEventName::PreToolUse,
            &ctx,
            None,
            Some("run_task"),
            Some("run_task"),
            Some(&json!({"command": "echo hi"})),
            Map::new(),
            None,
        )
        .await;
    assert_eq!(http_outcome.decision, HookDecision::Deny);
    assert_eq!(http_outcome.reason.as_deref(), Some("HTTP policy rejected"));

    let stop_outcome = engine
        .dispatch(
            HookEventName::Stop,
            &ctx,
            None,
            None,
            None,
            None,
            Map::new(),
            None,
        )
        .await;
    assert_eq!(prompt_calls.load(Ordering::SeqCst), 1);
    assert_eq!(agent_calls.load(Ordering::SeqCst), 1);
    assert_eq!(stop_outcome.decision, HookDecision::Deny);
    assert_eq!(
        stop_outcome.reason.as_deref(),
        Some("unit tests are failing")
    );

    let parsed_fenced =
        parse_llm_verdict_text("```json\n{\"ok\": false, \"reason\": \"nope\"}\n```").unwrap();
    assert!(!parsed_fenced.ok);
    assert_eq!(parsed_fenced.reason.as_deref(), Some("nope"));
}
