use dwo_context::{
    CompactionPlanner, ContentBlock, ContextManager, ContextMessage, MessageContent, MessageKind,
    MessageRole, SessionContext, SystemPromptBuilder, ToolResultRecord, estimate_context_tokens,
};
use serde_json::json;

fn write(path: &std::path::Path, content: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, content).unwrap();
}

fn minimal_profile(root: &std::path::Path) -> std::path::PathBuf {
    let profile = root.join("profile");
    write(&profile.join(".agents/SYSTEM.md"), "Test agent");
    profile
}

#[test]
fn committed_context_stays_immutable_while_execution_changes_shared_history() {
    let mut manager = ContextManager::new(SessionContext::default());
    manager.append_user(MessageContent::blocks(vec![
        ContentBlock::text("history".repeat(16_384)),
        ContentBlock::image("image/png", "large-image-data"),
    ]));
    manager.append_response_items(
        "provider-a",
        vec![json!({"type":"reasoning","encrypted_content":"opaque"})],
    );
    manager
        .normalize_for_selection("provider-a", None, true)
        .unwrap();
    let committed = manager.checkpoint(&[]);
    let encoded = serde_json::to_vec(&committed).unwrap();
    assert!(std::ptr::eq(
        committed.messages.read(0).unwrap().content.as_blocks(),
        manager
            .model_messages()
            .read(0)
            .unwrap()
            .content
            .as_blocks()
    ));
    manager.append_user("steer");
    manager
        .normalize_for_selection("provider-b", None, false)
        .unwrap();
    assert_eq!(serde_json::to_vec(&committed).unwrap(), encoded);
    assert!(
        committed
            .messages
            .read(0)
            .unwrap()
            .content
            .contains_images()
    );
    assert!(!manager.contains_images());
    assert_eq!(manager.model_messages().len(), 2);
    assert_eq!(
        manager.model_messages().read(1).unwrap().content.as_text(),
        Some("steer")
    );
    // Newly appended content still requires normalization on an unchanged model.
    manager.append_user(MessageContent::blocks(vec![ContentBlock::image(
        "image/png",
        "new",
    )]));
    assert!(
        manager
            .normalize_for_selection("provider-b", None, false)
            .unwrap()
    );
    assert_eq!(manager.model_messages().len(), 2);
}

#[test]
fn responses_are_stored_item_first_and_provider_private_items_are_trimmed_on_switch() {
    let mut manager = ContextManager::new(SessionContext {
        messages: vec![
            ContextMessage::system("system"),
            ContextMessage::user("question"),
        ]
        .into(),
        ..SessionContext::default()
    });
    manager.append_response_items(
        "provider-a",
        vec![
            json!({"type":"reasoning", "summary":[{"type":"summary_text", "text":"think"}], "encrypted_content":"opaque"}),
            json!({"type":"web_search_call", "id":"search-1", "status":"completed"}),
            json!({"type":"message", "role":"assistant", "content":[{"type":"output_text", "text":"answer"}]}),
            json!({"type":"function_call", "call_id":"call-1", "name":"terminal", "arguments":"{\"command\":\"pwd\"}"}),
        ],
    );
    manager.append_tool(ToolResultRecord {
        tool_call_id: "call-1".to_string(),
        tool_name: "terminal".to_string(),
        output: json!({"status":"completed", "output":"cwd"}),
        model: String::new(),
        model_context: Vec::new(),
    });

    let response_items = manager
        .model_messages()
        .iter()
        .map(Result::unwrap)
        .filter_map(|message| message.response_item_value().cloned())
        .collect::<Vec<_>>();
    assert_eq!(response_items.len(), 4);
    assert_eq!(
        manager
            .model_messages()
            .iter()
            .map(Result::unwrap)
            .filter(|message| message.is_provider_owned())
            .count(),
        2
    );
    assert!(
        manager
            .normalize_for_selection("provider-a", None, true)
            .unwrap()
    );
    assert!(
        !manager
            .normalize_for_selection("provider-a", None, true)
            .unwrap()
    );
    assert!(
        manager
            .normalize_for_selection("provider-b", None, true)
            .unwrap()
    );

    let kinds = manager
        .model_messages()
        .iter()
        .map(Result::unwrap)
        .filter_map(|message| message.response_item_value().cloned())
        .filter_map(|item| {
            item.get("type")
                .and_then(serde_json::Value::as_str)
                .map(str::to_owned)
        })
        .collect::<Vec<_>>();
    assert_eq!(kinds, ["message", "function_call"]);
    assert!(
        manager
            .model_messages()
            .iter()
            .map(Result::unwrap)
            .any(|message| {
                message.role == MessageRole::Tool
                    && message.tool_call_id.as_deref() == Some("call-1")
            })
    );
    assert_eq!(manager.context().provider.as_deref(), Some("provider-b"));
}

#[test]
fn selection_normalization_permanently_removes_unsupported_images() {
    let mut manager = ContextManager::new(SessionContext {
        messages: vec![
            ContextMessage::system("system"),
            ContextMessage::user(MessageContent::blocks(vec![
                ContentBlock::text("inspect"),
                ContentBlock::image("image/png", "aGVsbG8="),
            ])),
        ]
        .into(),
        ..SessionContext::default()
    });

    assert!(
        manager
            .normalize_for_selection("provider-a", None, false)
            .unwrap()
    );
    assert!(!manager.contains_images());
    assert_eq!(
        manager.model_messages().read(1).unwrap().content.as_text(),
        Some("inspect")
    );
    assert!(
        !manager
            .normalize_for_selection("provider-a", None, true)
            .unwrap()
    );
    assert!(!manager.contains_images());
}

#[test]
fn usage_estimates_the_complete_context_without_provider_token_fields() {
    let root = tempfile::tempdir().unwrap();
    let builder = SystemPromptBuilder::new(minimal_profile(root.path()), root.path());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    let tools = vec![json!({"type":"function","function":{"name":"terminal"}})];

    let initial = manager.refresh_usage(&tools);
    manager.append_user("hello world");
    let with_user = manager.refresh_usage(&tools);
    assert_eq!(
        with_user,
        estimate_context_tokens(manager.model_messages(), &tools)
    );
    manager.record_model_success("second-model", None);

    assert!(initial > 0);
    assert!(with_user > initial);
    assert_eq!(manager.context().usage.current_tokens, with_user);
    assert_eq!(
        manager.context().usage.last_model.as_deref(),
        Some("second-model")
    );
    assert!(!manager.compaction_due(with_user + 1, &tools));
    assert!(manager.compaction_due(with_user, &tools));

    let usage = serde_json::to_value(&manager.context().usage).unwrap();
    assert!(usage.get("input_tokens").is_none());
    assert!(usage.get("output_tokens").is_none());
    assert!(usage.get("total_tokens").is_none());
}

#[test]
fn reported_usage_survives_checkpoints_and_only_estimates_new_context() {
    let mut manager = ContextManager::new(SessionContext {
        messages: vec![
            ContextMessage::system("system"),
            ContextMessage::user("question"),
        ]
        .into(),
        ..SessionContext::default()
    });
    let tools = vec![json!({"type":"function","function":{"name":"terminal"}})];
    manager
        .normalize_for_selection("deepseek", None, true)
        .unwrap();
    manager.append_response_items(
        "deepseek",
        vec![json!({
            "type":"message", "role":"assistant",
            "content":[{"type":"output_text","text":"OK"}]
        })],
    );
    manager.record_model_success("deepseek/deepseek-flash", Some("high".into()));
    manager.record_model_usage(67, &tools);

    assert_eq!(manager.refresh_usage(&tools), 67);
    assert_eq!(manager.checkpoint(&tools).usage.current_tokens, 67);
    assert!(!manager.compaction_due(68, &tools));
    assert!(manager.compaction_due(67, &tools));
    let snapshot = serde_json::to_value(manager.checkpoint(&tools)).unwrap();
    let restored = serde_json::from_value(snapshot).unwrap();
    let mut manager = ContextManager::new(restored);
    assert_eq!(
        manager.context().usage.last_model.as_deref(),
        Some("deepseek/deepseek-flash")
    );
    assert_eq!(
        manager.context().usage.last_reasoning.as_deref(),
        Some("high")
    );
    assert!(
        !manager
            .normalize_for_selection("deepseek", None, true)
            .unwrap()
    );
    assert_eq!(manager.refresh_usage(&tools), 67);

    let baseline = estimate_context_tokens(manager.model_messages(), &tools);
    manager.append_user("follow up question");
    let expected = 67 + estimate_context_tokens(manager.model_messages(), &tools) - baseline;
    assert_eq!(manager.refresh_usage(&tools), expected);
    assert_eq!(manager.checkpoint(&tools).usage.current_tokens, expected);

    manager.append_assistant("another answer", Vec::new());
    manager.record_model_usage(101, &tools);
    assert_eq!(manager.checkpoint(&tools).usage.current_tokens, 101);

    assert!(
        manager
            .normalize_for_selection("openai", None, true)
            .unwrap()
    );
    assert_eq!(
        manager.refresh_usage(&tools),
        estimate_context_tokens(manager.model_messages(), &tools)
    );
    assert_eq!(manager.context().usage.total_tokens, None);
}

#[test]
fn successful_model_selection_replaces_both_model_and_reasoning() {
    let mut manager = ContextManager::new(SessionContext::default());
    manager.record_model_success("deepseek/deepseek-flash", Some("high".into()));
    manager.record_model_success("astra", Some("medium".into()));
    assert_eq!(manager.context().usage.last_model.as_deref(), Some("astra"));
    assert_eq!(
        manager.context().usage.last_reasoning.as_deref(),
        Some("medium")
    );

    manager.record_model_success("default-model", None);
    assert_eq!(
        manager.context().usage.last_model.as_deref(),
        Some("default-model")
    );
    assert_eq!(manager.context().usage.last_reasoning, None);
}

#[test]
fn missing_reported_usage_falls_back_to_the_complete_context_estimate() {
    let mut manager = ContextManager::new(SessionContext::default());
    manager.append_user("question");
    manager.append_assistant("answer", Vec::new());
    manager.record_model_usage(67, &[]);
    manager.append_user("follow up");
    manager.append_assistant("next answer", Vec::new());
    manager.record_model_usage(0, &[]);
    assert_eq!(manager.context().usage.total_tokens, None);
    assert_eq!(
        manager.checkpoint(&[]).usage.current_tokens,
        estimate_context_tokens(manager.model_messages(), &[])
    );
}

#[test]
fn hosted_tool_request_keeps_context_calibration_while_recording_last_request_usage() {
    let mut manager = ContextManager::new(SessionContext {
        messages: vec![
            ContextMessage::system("system"),
            ContextMessage::user("question"),
        ]
        .into(),
        ..SessionContext::default()
    });
    let tools = vec![json!({"type":"function","function":{"name":"terminal"}})];
    manager.append_assistant("first answer", Vec::new());
    manager.record_last_request_usage(
        dwo_context::LastRequestUsage {
            input_tokens: 140_000,
            cached_tokens: 120_000,
            output_tokens: 1_000,
            duration_ms: 12_000,
        },
        141_000,
        false,
        &tools,
    );
    assert_eq!(manager.refresh_usage(&tools), 141_000);
    let baseline = estimate_context_tokens(manager.model_messages(), &tools);

    // No-op orphan repair must not wipe the calibrated provider baseline.
    assert!(manager.close_orphan_tool_calls("check").unwrap().is_empty());
    assert_eq!(manager.context().usage.total_tokens, Some(141_000));
    assert_eq!(manager.refresh_usage(&tools), 141_000);

    manager.append_user("search the web for details");
    manager.append_response_items(
        "deepseek",
        vec![
            json!({"type":"web_search_call", "id":"ws-1", "kind":"deep_search", "status":"completed"}),
            json!({"type":"message", "role":"assistant", "content":[{"type":"output_text", "text":"summary"}]}),
        ],
    );
    let hosted_usage = dwo_context::LastRequestUsage {
        input_tokens: 981_001,
        cached_tokens: 971_264,
        output_tokens: 6_913,
        duration_ms: 48_000,
    };
    manager.record_last_request_usage(hosted_usage, 987_914, true, &tools);

    let expected = 141_000 + estimate_context_tokens(manager.model_messages(), &tools) - baseline;
    assert_eq!(manager.context().usage.total_tokens, Some(141_000));
    assert_eq!(manager.context().usage.current_tokens, expected);
    assert_eq!(manager.context().usage.last_request, Some(hosted_usage));
    assert!(expected < 431_200);
}

#[test]
fn unchanged_system_prompt_replacement_keeps_provider_usage_calibration() {
    let root = tempfile::tempdir().unwrap();
    let profile = root.path().join("profile");
    let cwd = root.path().join("cwd");
    std::fs::create_dir_all(&cwd).unwrap();
    write(&profile.join(".agents/SYSTEM.md"), "system v1");
    let builder = SystemPromptBuilder::new(profile.clone(), cwd);
    let mut manager = ContextManager::initialize(&builder).unwrap();
    manager.append_user("hello");
    manager.record_model_usage(50_000, &[]);

    manager.replace_system_prompt(builder.rebuild().unwrap());
    assert_eq!(manager.context().usage.total_tokens, Some(50_000));
    assert_eq!(manager.refresh_usage(&[]), 50_000);

    write(&profile.join(".agents/SYSTEM.md"), "system v2");
    manager.replace_system_prompt(builder.rebuild().unwrap());
    assert_eq!(manager.context().usage.total_tokens, None);
    assert_eq!(
        manager.refresh_usage(&[]),
        estimate_context_tokens(manager.model_messages(), &[])
    );
}

#[test]
fn prompt_uses_and_watches_only_profile_and_initial_cwd_agents_files() {
    let root = tempfile::tempdir().unwrap();
    let profile = root.path().join("profile");
    let cwd = root.path().join("workspace").join("project");
    std::fs::create_dir_all(&cwd).unwrap();
    write(&profile.join(".agents/SYSTEM.md"), "Profile system prompt");
    write(&profile.join(".agents/AGENTS.md"), "resource rule v1");
    write(&cwd.join("AGENTS.md"), "cwd rule v1");
    write(&root.path().join("workspace/AGENTS.md"), "parent ignored");
    write(
        &profile.join(".agents/skills/demo/SKILL.md"),
        "---\nname: demo\ndescription: Demo skill\n---\nInstructions",
    );

    let builder = SystemPromptBuilder::new(profile.clone(), cwd.clone());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    let prompt = manager.system_prompt();
    assert!(prompt.contains("Profile system prompt"));
    assert!(prompt.contains("resource rule v1"));
    assert!(prompt.contains("cwd rule v1"));
    assert!(!prompt.contains("parent ignored"));
    assert!(prompt.contains("Demo skill"));
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 0);

    write(&profile.join(".agents/AGENTS.md"), "resource rule v2");
    std::fs::remove_file(cwd.join("AGENTS.md")).unwrap();
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 1);
    let watcher = manager.model_messages().last().unwrap().unwrap();
    assert_eq!(watcher.kind, MessageKind::EnvWatcher);
    assert!(watcher.content.contains("resource rule v2"));
    assert!(!watcher.content.contains("cwd rule v1"));
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 0);
}

#[test]
fn prompt_discovers_project_agents_rules_and_skills() {
    let root = tempfile::tempdir().unwrap();
    let profile = root.path().join("profile");
    let cwd = root.path().join("workspace").join("project");
    std::fs::create_dir_all(&cwd).unwrap();
    write(&profile.join(".agents/SYSTEM.md"), "Profile system prompt");
    write(&profile.join(".agents/AGENTS.md"), "resource rule");
    write(
        &profile.join(".agents/skills/global-tool/SKILL.md"),
        "---\nname: global-tool\ndescription: Global tool\n---\nGlobal instructions",
    );
    write(
        &profile.join(".agents/skills/shared/SKILL.md"),
        "---\nname: shared\ndescription: Profile shared skill\n---\nProfile version",
    );
    write(&cwd.join("AGENTS.md"), "cwd rule");
    write(&cwd.join(".agents/AGENTS.md"), "project rule v1");
    write(
        &cwd.join(".agents/skills/local-tool/SKILL.md"),
        "---\nname: local-tool\ndescription: Local tool\n---\nLocal instructions",
    );
    write(
        &cwd.join(".agents/skills/shared/SKILL.md"),
        "---\nname: shared\ndescription: Project shared skill\n---\nProject version",
    );

    let builder = SystemPromptBuilder::new(profile.clone(), cwd.clone());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    let prompt = manager.system_prompt();
    assert!(prompt.contains("resource rule"));
    assert!(prompt.contains("cwd rule"));
    assert!(prompt.contains("project rule v1"));
    assert!(prompt.contains("Global tool"));
    assert!(prompt.contains("Local tool"));
    assert!(prompt.contains("Project shared skill"));
    assert!(!prompt.contains("Profile shared skill"));
    let expected_fragment = std::path::Path::new(".agents")
        .join("skills")
        .join("local-tool")
        .join("SKILL.md");
    assert!(prompt.contains(&expected_fragment.to_string_lossy().to_string()));

    std::fs::remove_file(cwd.join(".agents/AGENTS.md")).unwrap();
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 1);
    let watcher = manager.model_messages().last().unwrap().unwrap();
    assert_eq!(watcher.kind, MessageKind::EnvWatcher);
    assert!(!watcher.content.contains("project rule v1"));

    write(
        &cwd.join(".agents/skills/extra/SKILL.md"),
        "---\nname: extra\ndescription: Extra skill\n---\nExtra instructions",
    );
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 1);
    let watcher = manager.model_messages().last().unwrap().unwrap();
    assert_eq!(watcher.kind, MessageKind::EnvWatcher);
    assert!(watcher.content.contains("Extra skill"));
}

#[test]
fn prompt_discovers_external_skill_dirs_and_applies_project_priority() {
    let root = tempfile::tempdir().unwrap();
    let profile = root.path().join("profile");
    let cwd = root.path().join("workspace").join("project");
    let external = root.path().join("shared-skills");
    std::fs::create_dir_all(&cwd).unwrap();
    write(&profile.join(".agents/SYSTEM.md"), "Profile system prompt");
    write(
        &profile.join(".agents/skills/builtin/SKILL.md"),
        "---\nname: builtin\ndescription: Builtin skill\n---\nBuiltin instructions",
    );
    write(
        &profile.join(".agents/skills/shared/SKILL.md"),
        "---\nname: shared\ndescription: Profile shared skill\n---\nProfile version",
    );
    write(
        &external.join("external-tool/SKILL.md"),
        "---\nname: external-tool\ndescription: External tool\n---\nExternal instructions",
    );
    write(
        &external.join("shared/SKILL.md"),
        "---\nname: shared\ndescription: External shared skill\n---\nExternal version",
    );

    let dirs = std::sync::Arc::new(std::sync::RwLock::new(vec![external.clone()]));
    let builder = SystemPromptBuilder::new(profile.clone(), cwd.clone())
        .with_external_skill_dirs(dirs.clone());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    let prompt = manager.system_prompt();
    assert!(prompt.contains("Builtin skill"));
    assert!(prompt.contains("External tool"));
    assert!(prompt.contains("External shared skill"));
    assert!(!prompt.contains("Profile shared skill"));

    // 项目级同名 skill 覆盖 external 目录
    write(
        &cwd.join(".agents/skills/shared/SKILL.md"),
        "---\nname: shared\ndescription: Project shared skill\n---\nProject version",
    );
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 1);
    let watcher = manager.model_messages().last().unwrap().unwrap();
    assert_eq!(watcher.kind, MessageKind::EnvWatcher);
    assert!(watcher.content.contains("Project shared skill"));
    assert!(!watcher.content.contains("External shared skill"));

    // 热更新：Arc 内容变化（模拟 service.apply_profile）
    *dirs.write().unwrap() = vec![];
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 1);
    let watcher = manager.model_messages().last().unwrap().unwrap();
    assert_eq!(watcher.kind, MessageKind::EnvWatcher);
    assert!(watcher.content.contains("Builtin skill"));
    assert!(watcher.content.contains("Project shared skill"));
    assert!(!watcher.content.contains("External tool"));
}

#[test]
fn prompt_renders_command_guidance_in_separate_xml_blocks() {
    let root = tempfile::tempdir().unwrap();
    let builder = SystemPromptBuilder::new(minimal_profile(root.path()), root.path())
        .with_tool_prompt("tool guidance")
        .with_subsession_prompt("subsession guidance")
        .with_schedule_prompt("schedule guidance")
        .with_channel_prompt("channel guidance");
    let manager = ContextManager::initialize(&builder).unwrap();
    let prompt = manager.system_prompt();

    assert!(prompt.contains("<tools>\ntool guidance\n</tools>"));
    assert!(prompt.contains("<subsession>\nsubsession guidance\n</subsession>"));
    assert!(prompt.contains("<schedule>\nschedule guidance\n</schedule>"));
    assert!(prompt.contains("<channels>\nchannel guidance\n</channels>"));
}

#[test]
fn content_blocks_round_trip_through_context_storage() {
    let value = json!([
        {"type":"text", "text":"inspect"},
        {"type":"image", "mimeType":"image/png", "data":"iVBORw0KGgo=", "uri":"file:///shot.png"},
        {"type":"audio", "mimeType":"audio/wav", "data":"UklGRg=="},
        {"type":"resource", "resource":{"uri":"file:///main.rs", "mimeType":"text/rust", "text":"fn main() {}"}},
        {"type":"resource_link", "uri":"file:///guide.pdf", "name":"guide.pdf", "mimeType":"application/pdf", "size":42}
    ]);
    let content: MessageContent = serde_json::from_value(value.clone()).unwrap();

    assert_eq!(serde_json::to_value(content).unwrap(), value);
}

#[test]
fn tool_batch_places_image_context_after_every_tool_result() {
    let root = tempfile::tempdir().unwrap();
    let builder = SystemPromptBuilder::new(minimal_profile(root.path()), root.path());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    manager.append_tool_batch(vec![
        ToolResultRecord {
            tool_call_id: "text-call".to_string(),
            tool_name: "read_file".to_string(),
            output: json!({"content":"hello", "start_line":1, "end_line":1}),
            model: String::new(),
            model_context: Vec::new(),
        },
        ToolResultRecord {
            tool_call_id: "image-call".to_string(),
            tool_name: "read_file".to_string(),
            output: json!({"status":"completed"}),
            model: String::new(),
            model_context: vec![MessageContent::blocks(vec![ContentBlock::image(
                "image/png",
                "aGVsbG8=",
            )])],
        },
    ]);

    let messages = manager.model_messages().materialize().unwrap();
    let tail = &messages[messages.len() - 3..];
    assert_eq!(tail[0].role, MessageRole::Tool);
    assert_eq!(tail[1].role, MessageRole::Tool);
    assert_eq!(tail[2].role, MessageRole::User);
    assert!(tail[2].content.contains_images());
}

#[test]
fn compaction_quotes_inline_xml_in_history_and_cleans_retained_assistant_text() {
    let root = tempfile::tempdir().unwrap();
    let builder = SystemPromptBuilder::new(minimal_profile(root.path()), root.path());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    let user_question = "inspect <tool_call>literal user text</tool_call>";
    let old_xml = r#"<tool_call>{"name":"read_file","arguments":{"path":"a&b.rs"}}</tool_call>"#;
    let dsml_xml = r#"<｜｜DSML｜｜ calls><｜｜DSML｜｜ invoke name="read_file"></｜｜DSML｜｜ invoke></｜｜DSML｜｜ calls>"#;
    manager.append_user(user_question);
    manager.append_assistant_with_reasoning(
        format!(
            "checking {old_xml}\n{dsml_xml}\n{}",
            "old details ".repeat(100)
        ),
        Some("keep this reasoning in summary input".to_string()),
        vec![json!({
            "id":"call-1",
            "name":"terminal",
            "arguments":{"action":"run","command":"rg TODO"}
        })],
    );
    manager.append_tool(ToolResultRecord {
        tool_call_id: "call-1".to_string(),
        tool_name: "terminal".to_string(),
        output: json!({"output":"src/main.rs:1:TODO"}),
        model: String::new(),
        model_context: Vec::new(),
    });
    manager.append_user("continue");
    let bare_json = r#"{"type":"function_call","name":"read_file","arguments":{"path":"json.rs"}}"#;
    let native_xml = "<function_call name=\"read_file\">native.rs</function_call>";
    let native_text = format!("done\n{native_xml}\n{bare_json}\n<calls>keep</calls>");
    manager.append_response_items("test", vec![
        json!({"type":"message","role":"assistant","content":[{"type":"output_text","text":bare_json}]}),
        json!({"type":"message","role":"assistant","content":[{"type":"output_text","text":native_text}]}),
    ]);

    let planner = CompactionPlanner::new(400, 5_000);
    let plan = planner.build(manager.context()).unwrap();
    let historical_assistant = plan
        .view
        .messages
        .iter()
        .map(Result::unwrap)
        .find(|message| !message.tool_calls.is_empty())
        .unwrap();
    let historical_result = plan
        .view
        .messages
        .iter()
        .map(Result::unwrap)
        .find(|message| message.role == MessageRole::Tool)
        .unwrap();

    assert_eq!(
        historical_assistant.reasoning.as_deref(),
        Some("keep this reasoning in summary input")
    );
    assert_eq!(
        historical_assistant.tool_calls[0]["arguments"]["command"],
        "rg TODO"
    );
    let historical_text = historical_assistant.content.as_text().unwrap();
    assert!(historical_text.starts_with("checking"));
    assert!(historical_text.contains("<historical_tool_call>&lt;tool_call&gt;"));
    assert!(historical_text.contains("a&amp;b.rs"));
    assert!(!historical_text.contains(old_xml));
    assert!(historical_text.contains("<historical_tool_call>&lt;｜｜DSML｜｜ calls&gt;"));
    assert!(!historical_text.contains(dsml_xml));
    assert!(historical_result.content.contains("src/main.rs:1:TODO"));
    assert_eq!(plan.view.messages.read(0).unwrap().content, user_question);
    assert!(
        manager
            .model_messages()
            .read(2)
            .unwrap()
            .content
            .contains(old_xml)
    );
    assert_eq!(plan.reserved_messages.len(), 2);
    assert_eq!(plan.reserved_messages[0].content, "continue");
    let native = plan.reserved_messages[1].response_item_value().unwrap();
    let retained = native["content"][0]["text"].as_str().unwrap();
    assert!(retained.starts_with("done"));
    assert!(retained.contains("<historical_tool_call>&lt;function_call"));
    assert!(retained.contains("native.rs"));
    assert!(retained.ends_with("<calls>keep</calls>"));
    assert!(!retained.contains(native_xml));
    assert!(!retained.contains("json.rs"));
    manager
        .apply_compaction(plan, "summary", &builder, &[])
        .unwrap();
    assert!(
        !planner
            .build(manager.context())
            .unwrap()
            .needs_replacement()
    );
}

#[test]
fn prompt_discovers_and_watches_workspace_rules() {
    let root = tempfile::tempdir().unwrap();
    let profile = root.path().join("profile");
    let cwd = root.path().join("workspace");
    let workspace_rules = cwd.join("AGENTS.md");
    std::fs::create_dir_all(&cwd).unwrap();
    write(&profile.join(".agents/SYSTEM.md"), "Profile system prompt");
    write(&workspace_rules, "workspace rule v1");

    let builder = SystemPromptBuilder::new(profile, cwd.clone());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    let prompt = manager.system_prompt();
    assert!(prompt.contains("workspace rule v1"));
    assert!(prompt.contains("AGENTS.md"));
    let canonical_cwd = std::fs::canonicalize(&cwd).unwrap();
    assert!(prompt.contains(&canonical_cwd.to_string_lossy().to_string()));

    write(&workspace_rules, "workspace rule v2");
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 1);
    let watcher = manager.model_messages().last().unwrap().unwrap();
    assert_eq!(watcher.kind, MessageKind::EnvWatcher);
    assert!(watcher.content.contains("workspace rule v2"));
    assert!(
        watcher
            .content
            .contains(canonical_cwd.to_string_lossy().as_ref())
    );
}

#[test]
fn prompt_filters_disabled_managed_and_external_skills_without_moving_files() {
    let root = tempfile::tempdir().unwrap();
    let profile = root.path().join("profile");
    let cwd = root.path().join("workspace");
    let single_external = root.path().join("solo-skill");
    let multi_external = root.path().join("shared-skills");
    std::fs::create_dir_all(&cwd).unwrap();
    write(&profile.join(".agents/SYSTEM.md"), "Profile system prompt");
    write(
        &profile.join(".agents/skills/builtin/SKILL.md"),
        "---\nname: builtin\ndescription: Managed skill\n---\nbody",
    );
    write(
        &single_external.join("SKILL.md"),
        "---\nname: solo\ndescription: Single referenced skill dir\n---\nbody",
    );
    write(
        &multi_external.join("pack-a/SKILL.md"),
        "---\nname: pack-a\ndescription: Multi dir skill A\n---\nbody",
    );

    let external_dirs = std::sync::Arc::new(std::sync::RwLock::new(vec![
        single_external.clone(),
        multi_external.clone(),
    ]));
    let disabled = std::sync::Arc::new(std::sync::RwLock::new(std::collections::HashSet::new()));
    let builder = SystemPromptBuilder::new(profile.clone(), cwd)
        .with_external_skill_dirs(external_dirs)
        .with_disabled_skills(disabled.clone());

    let mut manager = ContextManager::initialize(&builder).unwrap();
    let initial = manager.system_prompt();
    assert!(initial.contains("name=\"builtin\""));
    assert!(initial.contains("name=\"solo\""));
    assert!(initial.contains("name=\"pack-a\""));

    // Disable one managed skill and one external skill purely via config filter.
    *disabled.write().unwrap() = std::collections::HashSet::from([
        dwo_context::managed_skill_id("builtin"),
        dwo_context::external_skill_id(&single_external),
    ]);
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 1);
    let watcher = manager.model_messages().last().unwrap().unwrap();
    assert_eq!(watcher.kind, MessageKind::EnvWatcher);
    let remaining: Vec<String> = builder
        .scan_skills()
        .unwrap()
        .into_iter()
        .map(|s| s.name)
        .collect();
    assert_eq!(remaining, vec!["pack-a".to_string()]);
    // Neither file was moved on disk.
    assert!(profile.join(".agents/skills/builtin/SKILL.md").is_file());
    assert!(single_external.join("SKILL.md").is_file());
}

#[test]
fn reserve_tool_filter_can_replace_context_without_a_summary_call() {
    let root = tempfile::tempdir().unwrap();
    let builder = SystemPromptBuilder::new(minimal_profile(root.path()), root.path());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    manager.append_user("inspect");
    manager.append_assistant(
        "",
        vec![json!({
            "id":"call-1",
            "name":"file_edit",
            "arguments":{"patch":"*** Begin Patch\n*** Add File: x\n+x\n*** End Patch"}
        })],
    );
    manager.append_tool(ToolResultRecord {
        tool_call_id: "call-1".to_string(),
        tool_name: "file_edit".to_string(),
        output: json!({"status":"completed", "changes":[{"path":"x", "kind":"add"}]}),
        model: String::new(),
        model_context: Vec::new(),
    });

    let plan = CompactionPlanner::new(10_000, 5_000)
        .build(manager.context())
        .unwrap();
    assert!(!plan.has_compactable_history());
    assert!(plan.needs_replacement());
    assert!(
        plan.reserved_messages[1].tool_calls[0]["arguments"]["patch"]
            .as_str()
            .unwrap()
            .contains("file patch omitted")
    );

    manager.apply_compaction(plan, "", &builder, &[]).unwrap();
    assert!(manager.context().usage.current_tokens > 0);
}

#[test]
fn compaction_projection_preserves_images_only_for_image_capable_models() {
    let root = tempfile::tempdir().unwrap();
    let builder = SystemPromptBuilder::new(minimal_profile(root.path()), root.path());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    for index in 1..=2 {
        manager.append_user(MessageContent::blocks(vec![
            ContentBlock::text(format!("user {index}")),
            ContentBlock::image("image/png", format!("image-{index}")),
        ]));
        manager.append_assistant(format!("answer {index}"), Vec::new());
    }

    let normal = CompactionPlanner::new(100, 5_000)
        .build(manager.context())
        .unwrap();
    assert!(
        normal
            .view
            .messages
            .iter()
            .map(Result::unwrap)
            .any(|message| {
                message
                    .content
                    .as_blocks()
                    .iter()
                    .any(|block| matches!(block, ContentBlock::Image { .. }))
            })
    );
    assert!(normal.reserved_messages.iter().any(|message| {
        message
            .content
            .as_blocks()
            .iter()
            .any(|block| matches!(block, ContentBlock::Image { .. }))
    }));

    let image_projection = normal.clone().project_for_image_input(true).unwrap();
    assert!(
        image_projection
            .view
            .messages
            .iter()
            .map(Result::unwrap)
            .any(|message| {
                message
                    .content
                    .as_blocks()
                    .iter()
                    .any(|block| matches!(block, ContentBlock::Image { .. }))
            })
    );
    assert!(image_projection.reserved_messages.iter().any(|message| {
        message
            .content
            .as_blocks()
            .iter()
            .any(|block| matches!(block, ContentBlock::Image { .. }))
    }));

    let text_projection = normal.project_for_image_input(false).unwrap();
    let projected_images = text_projection
        .view
        .messages
        .iter()
        .map(Result::unwrap)
        .chain(text_projection.front_user_messages.iter().cloned())
        .chain(text_projection.reserved_messages.iter().cloned())
        .flat_map(|message| message.content.clone().into_blocks())
        .filter(|block| matches!(block, ContentBlock::Image { .. }))
        .count();
    assert_eq!(projected_images, 0);

    manager
        .apply_compaction(text_projection, "text-only summary", &builder, &[])
        .unwrap();
    assert!(!manager.contains_images());
    assert!(manager.context().usage.current_tokens > 0);
}

#[test]
fn compaction_rebuild_absorbs_current_rules_and_reestimates_usage() {
    let root = tempfile::tempdir().unwrap();
    let profile = root.path().join("profile");
    let cwd = root.path().join("cwd");
    std::fs::create_dir_all(&cwd).unwrap();
    write(&profile.join(".agents/SYSTEM.md"), "system v1");
    write(&cwd.join("AGENTS.md"), "cwd rules v1");
    let builder = SystemPromptBuilder::new(profile.clone(), cwd.clone());
    let mut manager = ContextManager::initialize(&builder).unwrap();
    manager.append_user("hello");
    manager.record_model_usage(99_999, &[]);

    write(&profile.join(".agents/SYSTEM.md"), "system v2");
    write(&cwd.join("AGENTS.md"), "cwd rules v2");
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 2);
    let plan = CompactionPlanner::new(1, 5_000)
        .build(manager.context())
        .unwrap();
    manager
        .apply_compaction(plan, "summary", &builder, &[])
        .unwrap();

    assert!(manager.system_prompt().contains("system v2"));
    assert!(manager.system_prompt().contains("cwd rules v2"));
    assert!(!manager.system_prompt().contains("cwd rules v1"));
    assert!(manager.context().usage.current_tokens > 0);
    assert_eq!(manager.context().usage.total_tokens, None);
    assert_eq!(
        manager.context().usage.current_tokens,
        estimate_context_tokens(manager.model_messages(), &[])
    );
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 0);
}

#[test]
fn interrupted_tool_call_gets_a_failed_result_before_retry() {
    let mut manager = ContextManager::new(SessionContext {
        messages: vec![
            ContextMessage::system("system"),
            ContextMessage::user("run the command"),
            ContextMessage::assistant(
                "",
                vec![json!({
                    "id": "call-1",
                    "type": "function",
                    "function": {"name": "terminal", "arguments": "{}"}
                })],
            ),
        ]
        .into(),
        ..SessionContext::default()
    });

    let repaired = manager
        .close_orphan_tool_calls("daemon stopped while the tool was running")
        .unwrap();
    assert_eq!(repaired, ["call-1"]);
    let messages = manager.model_messages();
    assert_eq!(messages.len(), 4);
    let result = messages.read(3).unwrap();
    assert_eq!(result.role, MessageRole::Tool);
    assert_eq!(result.tool_call_id.as_deref(), Some("call-1"));
    assert!(
        result
            .content
            .as_text()
            .unwrap()
            .contains("daemon stopped while the tool was running")
    );
    assert!(
        manager
            .close_orphan_tool_calls("already repaired")
            .unwrap()
            .is_empty()
    );
}

#[test]
fn orphan_response_function_call_is_closed_before_the_next_user_message() {
    let mut manager = ContextManager::new(SessionContext::default());
    manager.append_response_items(
        "provider",
        vec![json!({
            "type": "function_call",
            "call_id": "call-2",
            "name": "terminal",
            "arguments": "{}"
        })],
    );
    manager.append_user("next prompt");

    let repaired = manager.close_orphan_tool_calls("daemon restarted").unwrap();
    assert_eq!(repaired, ["call-2"]);
    let messages = manager.model_messages();
    assert_eq!(messages.len(), 3);
    assert_eq!(messages.read(1).unwrap().role, MessageRole::Tool);
    assert_eq!(
        messages.read(1).unwrap().tool_call_id.as_deref(),
        Some("call-2")
    );
    assert_eq!(
        messages.read(2).unwrap().content.as_text(),
        Some("next prompt")
    );
}

#[test]
fn tool_result_after_interleaved_user_message_is_moved_next_to_its_call() {
    let mut manager = ContextManager::new(SessionContext::default());
    manager.append_user("run the command");
    manager.append_assistant(
        "",
        vec![json!({
            "id": "call-1",
            "type": "function",
            "function": {"name": "terminal", "arguments": "{}"}
        })],
    );
    // A prompt can arrive from another channel while the tool is still
    // running. The tool result is appended afterwards, but providers that
    // enforce the Responses tool protocol require it directly after the call.
    manager.append_user("what is happening?");
    manager.append_tool(ToolResultRecord {
        tool_call_id: "call-1".to_string(),
        tool_name: "terminal".to_string(),
        output: json!({"status": "completed", "output": "ok"}),
        model: String::new(),
        model_context: Vec::new(),
    });
    let repaired = manager
        .close_orphan_tool_calls("tool result was interleaved")
        .unwrap();
    assert!(repaired.is_empty());

    let messages = manager.model_messages();
    assert_eq!(messages.len(), 4);
    assert_eq!(messages.read(0).unwrap().role, MessageRole::User);
    assert_eq!(messages.read(1).unwrap().role, MessageRole::Assistant);
    let result = messages.read(2).unwrap();
    assert_eq!(result.role, MessageRole::Tool);
    assert_eq!(result.tool_call_id.as_deref(), Some("call-1"));
    assert_eq!(
        messages.read(3).unwrap().content.as_text(),
        Some("what is happening?")
    );
}

fn parallel_response_items() -> Vec<serde_json::Value> {
    vec![
        json!({
            "type": "reasoning",
            "content": [{"type": "reasoning_text", "text": "Read both files."}]
        }),
        json!({
            "type": "message",
            "role": "assistant",
            "content": [{"type": "output_text", "text": "Reading both files."}]
        }),
        json!({"type": "function_call", "call_id": "call-a", "name": "read_file", "arguments": "{}"}),
        json!({"type": "function_call", "call_id": "call-b", "name": "read_file", "arguments": "{}"}),
    ]
}

fn file_result(id: &str) -> ToolResultRecord {
    ToolResultRecord {
        tool_call_id: id.to_string(),
        tool_name: "read_file".to_string(),
        output: json!({"status": "completed", "output": id}),
        model: String::new(),
        model_context: Vec::new(),
    }
}

#[test]
fn parallel_response_calls_and_results_keep_their_original_order_before_user_messages() {
    let mut manager = ContextManager::new(SessionContext::default());
    let items = parallel_response_items();
    manager.append_response_items("provider", items.clone());
    manager.append_user("first update");
    // Completion order can differ from call order. Keep that order too.
    manager.append_tool(file_result("call-b"));
    manager.append_user("second update");
    manager.append_tool(file_result("call-a"));

    assert!(
        manager
            .close_orphan_tool_calls("interrupted")
            .unwrap()
            .is_empty()
    );
    let messages = manager.model_messages().materialize().unwrap();
    assert_eq!(messages.len(), 8);
    for (message, item) in messages.iter().zip(&items) {
        assert_eq!(message.response_item_value(), Some(item));
    }
    assert_eq!(messages[4].tool_call_id.as_deref(), Some("call-b"));
    assert_eq!(messages[5].tool_call_id.as_deref(), Some("call-a"));
    assert_eq!(messages[6].content.as_text(), Some("first update"));
    assert_eq!(messages[7].content.as_text(), Some("second update"));

    assert!(manager.close_orphan_tool_calls("again").unwrap().is_empty());
    assert_eq!(manager.model_messages().materialize().unwrap(), messages);
}

#[test]
fn parallel_response_batch_keeps_existing_results_before_missing_result_and_user() {
    let mut manager = ContextManager::new(SessionContext::default());
    let items = parallel_response_items();
    manager.append_response_items("provider", items.clone());
    manager.append_user("continue after restart");
    manager.append_tool(file_result("call-b"));

    assert_eq!(
        manager.close_orphan_tool_calls("daemon restarted").unwrap(),
        ["call-a"]
    );
    let messages = manager.model_messages().materialize().unwrap();
    assert_eq!(messages.len(), 7);
    for (message, item) in messages.iter().zip(&items) {
        assert_eq!(message.response_item_value(), Some(item));
    }
    assert_eq!(messages[4].tool_call_id.as_deref(), Some("call-b"));
    assert_eq!(messages[5].tool_call_id.as_deref(), Some("call-a"));
    assert!(
        messages[5]
            .content
            .as_text()
            .unwrap()
            .contains("daemon restarted")
    );
    assert_eq!(
        messages[6].content.as_text(),
        Some("continue after restart")
    );
}

#[test]
fn interleaved_native_calls_are_not_assumed_to_share_a_response() {
    let mut manager = ContextManager::new(SessionContext::default());
    let items = parallel_response_items();
    manager.append_response_items("provider", items[..3].to_vec());
    manager.append_tool(file_result("call-a"));
    manager.append_response_items("provider", items[3..].to_vec());
    manager.append_tool(file_result("call-b"));
    manager.append_user("continue");
    let original = manager.model_messages().materialize().unwrap();

    assert!(
        manager
            .close_orphan_tool_calls("interrupted")
            .unwrap()
            .is_empty()
    );
    assert_eq!(manager.model_messages().materialize().unwrap(), original);
}

#[test]
fn adopting_a_compaction_keeps_messages_appended_after_the_snapshot() {
    let mut live = ContextManager::new(SessionContext::default());
    live.append_user("one");
    live.append_assistant("two", Vec::new());
    let snapshot = live.snapshot_entries();
    assert!(live.keeps_prefix(&snapshot));

    live.append_user("three");
    assert!(live.keeps_prefix(&snapshot));
    assert_eq!(live.model_messages().len(), 3);
    let tail = live.model_messages().entries().last().unwrap().clone();

    let mut compacted = ContextManager::new(SessionContext::default());
    compacted.append_summary("summary");
    assert!(live.adopt_compaction(compacted, &snapshot, &[]));

    // The summary replaces the snapshot, and the newer user turn survives
    // verbatim instead of being re-created.
    assert_eq!(live.model_messages().len(), 2);
    let adopted = live.model_messages().entries().last().unwrap();
    assert!(std::sync::Arc::ptr_eq(
        &adopted.descriptor,
        &tail.descriptor
    ));
}

#[test]
fn a_rewritten_prefix_rejects_a_stale_compaction() {
    let mut live = ContextManager::new(SessionContext::default());
    live.append_user(MessageContent::blocks(vec![
        ContentBlock::text("look"),
        ContentBlock::image("image/png", "aGVsbG8="),
    ]));
    let snapshot = live.snapshot_entries();

    // Dropping the image rewrites that entry for a text-only provider.
    live.normalize_for_selection("provider-a", None, false)
        .unwrap();
    assert!(!live.keeps_prefix(&snapshot));

    let before = live.model_messages().len();
    let mut compacted = ContextManager::new(SessionContext::default());
    compacted.append_summary("summary");
    assert!(!live.adopt_compaction(compacted, &snapshot, &[]));
    assert_eq!(live.model_messages().len(), before);
}

#[test]
fn separate_reasoning_steps_keep_their_own_tool_results() {
    let mut manager = ContextManager::new(SessionContext::default());
    manager.append_response_items("provider", parallel_response_items());
    manager.append_tool(file_result("call-b"));
    manager.append_tool(file_result("call-a"));
    let first_batch = manager.model_messages().materialize().unwrap();
    manager.append_response_items("provider", vec![
        json!({"type": "reasoning", "content": [{"type": "reasoning_text", "text": "Read one more file."}]}),
        json!({"type": "function_call", "call_id": "call-c", "name": "read_file", "arguments": "{}"}),
    ]);
    manager.append_user("an update");
    manager.append_tool(file_result("call-c"));

    assert!(
        manager
            .close_orphan_tool_calls("interrupted")
            .unwrap()
            .is_empty()
    );
    let messages = manager.model_messages().materialize().unwrap();
    assert_eq!(&messages[..6], first_batch.as_slice());
    assert_eq!(
        messages[6].response_item_value().unwrap()["type"],
        "reasoning"
    );
    assert_eq!(
        messages[7].response_item_value().unwrap()["call_id"],
        "call-c"
    );
    assert_eq!(messages[8].tool_call_id.as_deref(), Some("call-c"));
    assert_eq!(messages[9].content.as_text(), Some("an update"));
}

#[test]
fn consecutive_native_tool_steps_without_reasoning_keep_their_results() {
    for names in [["read_file", "read_file"], ["todo", "terminal"]] {
        let mut manager = ContextManager::new(SessionContext::default());
        for (id, name) in ["call-a", "call-b"].into_iter().zip(names) {
            manager.append_response_items(
                "provider",
                vec![json!({
                    "type": "function_call", "call_id": id, "name": name, "arguments": "{}"
                })],
            );
            manager.append_tool(ToolResultRecord {
                tool_name: name.to_string(),
                ..file_result(id)
            });
        }
        let original = manager.model_messages().materialize().unwrap();

        for _ in 0..2 {
            assert!(
                manager
                    .close_orphan_tool_calls("interrupted")
                    .unwrap()
                    .is_empty()
            );
            assert_eq!(manager.model_messages().materialize().unwrap(), original);
        }
    }
}

#[test]
fn native_parallel_batch_stays_separate_from_next_bare_tool_step() {
    let mut manager = ContextManager::new(SessionContext::default());
    manager.append_response_items("provider", parallel_response_items());
    manager.append_tool(file_result("call-b"));
    manager.append_tool(file_result("call-a"));
    let first_batch = manager.model_messages().materialize().unwrap();
    manager.append_response_items(
        "provider",
        vec![json!({
            "type": "function_call", "call_id": "call-c", "name": "terminal", "arguments": "{}"
        })],
    );
    manager.append_user("continue after restart");

    assert_eq!(
        manager.close_orphan_tool_calls("interrupted").unwrap(),
        ["call-c"]
    );
    let messages = manager.model_messages().materialize().unwrap();
    assert_eq!(&messages[..first_batch.len()], first_batch.as_slice());
    assert_eq!(
        messages[6].response_item_value().unwrap()["call_id"],
        "call-c"
    );
    assert_eq!(messages[7].tool_call_id.as_deref(), Some("call-c"));
    assert_eq!(
        messages[8].content.as_text(),
        Some("continue after restart")
    );
    assert!(manager.close_orphan_tool_calls("again").unwrap().is_empty());
    assert_eq!(manager.model_messages().materialize().unwrap(), messages);
}

#[test]
fn assistant_message_with_multiple_calls_keeps_result_arrival_order() {
    let mut manager = ContextManager::new(SessionContext::default());
    manager.append_assistant("Reading both files.", vec![
        json!({"id": "call-a", "type": "function", "function": {"name": "read_file", "arguments": "{}"}}),
        json!({"id": "call-b", "type": "function", "function": {"name": "read_file", "arguments": "{}"}}),
    ]);
    let assistant = manager.model_messages().read(0).unwrap();
    manager.append_user("an update");
    manager.append_tool(file_result("call-b"));
    manager.append_tool(file_result("call-a"));

    assert!(
        manager
            .close_orphan_tool_calls("interrupted")
            .unwrap()
            .is_empty()
    );
    let messages = manager.model_messages().materialize().unwrap();
    assert_eq!(messages.len(), 4);
    assert_eq!(messages[0], assistant);
    assert_eq!(messages[1].tool_call_id.as_deref(), Some("call-b"));
    assert_eq!(messages[2].tool_call_id.as_deref(), Some("call-a"));
    assert_eq!(messages[3].content.as_text(), Some("an update"));
}

#[test]
fn separate_assistant_messages_with_calls_keep_their_own_results() {
    let mut manager = ContextManager::new(SessionContext::default());
    for id in ["call-a", "call-b"] {
        manager.append_assistant(
            "Reading a file.",
            vec![json!({"id": id, "type": "function", "function": {"name": "read_file", "arguments": "{}"}})],
        );
        manager.append_tool(file_result(id));
    }
    let original = manager.model_messages().materialize().unwrap();

    assert!(
        manager
            .close_orphan_tool_calls("interrupted")
            .unwrap()
            .is_empty()
    );
    assert_eq!(manager.model_messages().materialize().unwrap(), original);
}

#[test]
fn env_watcher_emits_active_siblings_on_rising_and_falling_edges_only() {
    use dwo_context::ActiveSibling;
    use std::sync::{Arc, Mutex};

    let root = tempfile::tempdir().unwrap();
    let profile = root.path().join("profile");
    let cwd = root.path().join("cwd");
    std::fs::create_dir_all(&cwd).unwrap();
    write(&profile.join(".agents/SYSTEM.md"), "Test agent");

    let live: Arc<Mutex<Vec<ActiveSibling>>> = Arc::new(Mutex::new(Vec::new()));
    let provider_live = live.clone();
    let builder = SystemPromptBuilder::new(profile, cwd)
        .with_active_siblings_provider(Arc::new(move |_| provider_live.lock().unwrap().clone()));
    let mut manager = ContextManager::initialize(&builder).unwrap();

    // Idle silence: no siblings -> 0 injections.
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 0);

    // Rising edge: sibling starts turn -> 1 injection.
    *live.lock().unwrap() = vec![ActiveSibling {
        session_id: "session-b".to_string(),
        title: "Backend refactor".to_string(),
    }];
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 1);
    let messages = manager.model_messages().materialize().unwrap();
    let last = messages.last().unwrap().content.as_text().unwrap();
    assert!(last.contains("session-b: Backend refactor"));

    // Steady state while sibling keeps running -> 0 injections.
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 0);

    // Falling edge: sibling turn finishes -> 1 injection.
    live.lock().unwrap().clear();
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 1);
    let messages = manager.model_messages().materialize().unwrap();
    let last = messages.last().unwrap().content.as_text().unwrap();
    assert!(last.contains("none are currently running"));

    // Back to idle silence -> 0 injections.
    assert_eq!(manager.refresh_environment(&builder).unwrap(), 0);
}
