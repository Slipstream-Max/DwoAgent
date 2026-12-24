use super::*;
use dwo_agent_service::{EndpointId, SessionListQuery};
use dwo_context::MessageContent;

pub(crate) fn write_test_profile(root: &Path) -> PathBuf {
    std::fs::create_dir_all(root.join(".agents")).unwrap();
    std::fs::create_dir_all(root.join("config/models")).unwrap();
    std::fs::create_dir_all(root.join("config/providers")).unwrap();
    std::fs::write(root.join(".agents/SYSTEM.md"), "You are a test agent.").unwrap();
    std::fs::write(
        root.join("config/models/model-catalog.yaml"),
        r#"schemaVersion: 2
sourceUrl: https://models.dev/api.json
updatedAt: "2026-12-09T00:00:00Z"
modelCount: 5
models:
  deepseek/deepseek-v4-pro:
    modelName: DeepSeek V4 Pro
    contextWindowTokens: 1000000
    maxOutputTokens: 65536
    reasoning:
      efforts: [off, low, medium, high, max]
      default: medium
    capabilities:
      image: true
  deepseek/deepseek-flash:
    modelName: DeepSeek Flash
    contextWindowTokens: 1000000
    maxOutputTokens: 65536
    reasoning:
      efforts: [off, low, medium, high, max]
      default: medium
    capabilities:
      image: true
  alibaba/qwen3.8-max:
    modelName: Qwen 3.8 Max
    contextWindowTokens: 1000000
    maxOutputTokens: 65536
    reasoning:
      efforts: [off, low, medium, high]
      default: medium
    capabilities:
      image: true
  openai/gpt-5.6-terra:
    modelName: GPT-5.6 Terra
    contextWindowTokens: 1048576
    maxOutputTokens: 128000
    reasoning:
      efforts: [low, medium, high]
      default: medium
      summary: auto
    capabilities:
      image: true
  anthropic/claude-opus-4-8:
    modelName: Claude Opus 4.8
    contextWindowTokens: 1000000
    maxOutputTokens: 128000
    reasoning:
      efforts: [off, low, medium, high, max]
      default: medium
    capabilities:
      image: true
"#,
    )
    .unwrap();
    std::fs::write(
        root.join("config/providers/provider-catalog.yaml"),
        r#"schemaVersion: 1
updatedAt: "2026-12-09T00:00:00Z"
providers:
  deepseek:
    displayName: DeepSeek
    baseUrl: https://api.deepseek.com
    apiKeyEnv: DEEPSEEK_API_KEY
    hostedTools: [deepseek_web_search, deepseek_read_url]
    imageFileUrl: https://api.deepseek.com/files
    models:
      DeepSeek V4 Pro:
        modelId: deepseek-v4-pro
        profile: deepseek/deepseek-v4-pro
      DeepSeek Flash:
        modelId: deepseek-flash
        profile: deepseek/deepseek-flash
  openai:
    displayName: OpenAI
    baseUrl: https://api.openai.com/v1
    apiKeyEnv: OPENAI_API_KEY
    hostedTools: [web_search]
    promptCacheKey: session
    models:
      - openai/gpt-5.6-terra
  anthropic:
    displayName: Anthropic
    baseUrl: https://api.anthropic.com/v1
    apiKeyEnv: ANTHROPIC_API_KEY
    models:
      - anthropic/claude-opus-4-8
  qwen:
    displayName: 通义千问
    baseUrl: https://dashscope.aliyuncs.com/compatible-mode/v1
    apiKeyEnv: DASHSCOPE_API_KEY
    hostedTools: [web_search, web_extractor]
    models:
      - alibaba/qwen3.8-max
"#,
    )
    .unwrap();
    std::fs::write(
        root.join("config/providers/provider-extra.yaml"),
        r#"providers:
  deepseek:
    displayName: DeepSeek
    baseUrl: https://api.deepseek.com
    enabled: true
    hostedTools: [deepseek_web_search, deepseek_read_url]
    imageFileUrl: https://api.deepseek.com/files
    models:
      DeepSeek V4 Pro:
        modelId: deepseek-v4-pro
        profile: deepseek/deepseek-v4-pro
      DeepSeek Flash:
        modelId: deepseek-flash
        profile: deepseek/deepseek-flash
"#,
    )
    .unwrap();
    let config = root.join("profile.yaml");
    std::fs::write(
        &config,
        r#"policyMode: confirm
model:
  default:
    model: deepseek/deepseek-v4-pro
"#,
    )
    .unwrap();
    config
}

#[tokio::test]
async fn prompt_entry_points_share_lifecycle_but_still_wait_for_exclusive_changes() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let id = host
        .create_session(HostSessionOptions::default())
        .await
        .unwrap();
    let missing = SessionId::new();
    let shared = host.sessions.lifecycle.read().await;
    // Fail validation after acquiring the prompt guard, without contacting a
    // provider. Both ingress paths must coexist with another prompt's guard.
    let management = host.handle_method(
        "session.prompt",
        json!({
            "sessionId":id,"endpointId":"","message":"test"
        }),
    );
    assert!(
        tokio::time::timeout(std::time::Duration::from_secs(1), management)
            .await
            .expect("management prompt must not take an exclusive guard")
            .is_err()
    );
    assert!(
        tokio::time::timeout(
            std::time::Duration::from_secs(1),
            host.prompt_session(&missing, EndpointId::new(), MessageContent::text("test"),)
        )
        .await
        .expect("channel prompt must not take an exclusive guard")
        .is_err()
    );
    drop(shared);
    let exclusive = host.sessions.lifecycle.write().await;
    let mut prompt =
        Box::pin(host.prompt_session(&missing, EndpointId::new(), MessageContent::text("test")));
    assert!(
        tokio::time::timeout(std::time::Duration::from_millis(20), &mut prompt)
            .await
            .is_err()
    );
    drop(exclusive);
    assert!(
        tokio::time::timeout(std::time::Duration::from_secs(1), prompt)
            .await
            .unwrap()
            .is_err()
    );
    host.shutdown().await;
}

#[tokio::test]
async fn filesystem_notification_reloads_profile_without_polling() {
    let root = tempfile::tempdir().unwrap();
    let config = write_test_profile(root.path());
    let host = Host::build(&config, dwo_channel_api::noop_factory())
        .await
        .unwrap();
    let (_, mut events) = host.subscribe_events(None, 10, None).await;
    let original = std::fs::read_to_string(&config).unwrap();
    std::fs::write(
        &config,
        original.replace("policyMode: confirm", "policyMode: full_access"),
    )
    .unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if events.recv().await.unwrap().event == "config.changed" {
                break;
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(
        host.profile.read().config.policy_mode,
        SessionMode::FullAccess
    );
    host.shutdown().await;
}

#[tokio::test]
async fn model_option_reload_notifies_existing_session_subscribers() {
    let root = tempfile::tempdir().unwrap();
    let config = write_test_profile(root.path());
    let host = Host::build(&config, dwo_channel_api::noop_factory())
        .await
        .unwrap();
    let id = host
        .create_session(HostSessionOptions::default())
        .await
        .unwrap();
    let mut events = host.watch_session(&id).await.unwrap().events;
    let original = std::fs::read_to_string(&config).unwrap();
    let original = if original.ends_with('\n') {
        original
    } else {
        format!("{original}\n")
    };
    // 供应商统一写在 `config/providers/provider-extra.yaml` 里。
    let provider_path = root.path().join("config/providers/provider-extra.yaml");
    std::fs::write(
        &provider_path,
        r#"providers:
  deepseek:
    displayName: DeepSeek
    baseUrl: https://api.deepseek.com
    enabled: true
    models:
      Renamed Pro:
        modelId: deepseek-v4-pro
        profile: deepseek/deepseek-v4-pro
        reasoning:
          efforts: [low, high]
          default: low
"#,
    )
    .unwrap();
    host.reload_profile_if_changed().await.unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            let event = events.recv().await.unwrap();
            if matches!(
                event.payload,
                dwo_agent_service::SessionEventPayload::ConfigChanged { .. }
            ) {
                break;
            }
        }
    })
    .await
    .unwrap();
    let options = host.session_options(&id).await.unwrap();
    let renamed = options
        .models
        .iter()
        .find(|model| model.name == "Renamed Pro")
        .expect("renamed model is listed");
    assert_eq!(renamed.default_reasoning, "low");
    assert_eq!(renamed.reasoning.len(), 2);
    assert_eq!(options.config.model, "deepseek/deepseek-v4-pro");

    // A policy-only edit must not push unchanged model/reasoning options.
    std::fs::write(
        &config,
        original.replace("policyMode: confirm", "policyMode: full_access"),
    )
    .unwrap();
    host.reload_profile_if_changed().await.unwrap();
    assert!(
        tokio::time::timeout(std::time::Duration::from_millis(100), events.recv())
            .await
            .is_err()
    );
    // Changes limited to reasoning or the request ID must also trigger a push.
    let provider_text = std::fs::read_to_string(&provider_path).unwrap();
    for updated in [
        provider_text.replace("[low, high]", "[low, high, max]"),
        provider_text.replace("default: low", "default: high"),
        provider_text.replace("modelId: deepseek-v4-pro", "modelId: replacement"),
    ] {
        if updated.contains("modelId: replacement") {
            std::fs::write(
                &config,
                original
                    .replace(
                        "model: deepseek/deepseek-v4-pro",
                        "model: deepseek/replacement",
                    )
                    .replace("policyMode: confirm", "policyMode: full_access"),
            )
            .unwrap();
        }
        std::fs::write(&provider_path, &updated).unwrap();
        host.reload_profile_if_changed().await.unwrap();
        let event = tokio::time::timeout(std::time::Duration::from_secs(5), events.recv())
            .await
            .unwrap()
            .unwrap();
        assert!(matches!(
            event.payload,
            dwo_agent_service::SessionEventPayload::ConfigChanged { .. }
        ));
    }
    host.shutdown().await;
}

#[tokio::test]
async fn transport_request_ids_deduplicate_side_effects() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let first = host
        .handle_request(
            "client-a",
            "retry-1",
            "session.add",
            json!({"title": "one"}),
        )
        .await
        .unwrap();
    let second = host
        .handle_request(
            "client-a",
            "retry-1",
            "session.add",
            json!({"title": "one"}),
        )
        .await
        .unwrap();
    assert_eq!(first["sessionId"], second["sessionId"]);
    assert_eq!(
        host.service
            .list(SessionListQuery::new(None, None))
            .await
            .unwrap()
            .sessions
            .len(),
        1
    );

    let different_client = host
        .handle_request(
            "client-b",
            "retry-1",
            "session.add",
            json!({"title": "two"}),
        )
        .await
        .unwrap();
    assert_ne!(first["sessionId"], different_client["sessionId"]);

    let reused = host
        .handle_request(
            "client-a",
            "retry-1",
            "session.add",
            json!({"title": "different"}),
        )
        .await;
    assert!(reused.is_err());
    assert_eq!(
        host.service
            .list(SessionListQuery::new(None, None))
            .await
            .unwrap()
            .sessions
            .len(),
        2
    );
    host.shutdown().await;
}

#[tokio::test]
async fn transport_request_cache_stays_bounded_under_client_load() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        for index in 0..2048 {
            host.handle_request(
                "load-client",
                &format!("request-{index}"),
                "daemon.stop",
                json!({}),
            )
            .await
            .unwrap();
        }
    })
    .await
    .expect("request cache load took more than five seconds");

    assert_eq!(
        host.request_cache.lock().await.len(),
        super::REQUEST_CACHE_MAX_ENTRIES
    );
    host.shutdown().await;
}

#[tokio::test]
async fn shutdown_request_defers_cancellation_until_its_reply_can_be_sent() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let shutdown = host.shutdown_token();

    let result = host.handle_method("daemon.stop", json!({})).await.unwrap();

    assert_eq!(result, json!({"stopping": true}));
    assert!(!shutdown.is_cancelled());
    tokio::time::timeout(std::time::Duration::from_secs(1), shutdown.cancelled())
        .await
        .expect("shutdown should proceed after the response grace period");
    host.shutdown().await;
}

#[tokio::test]
async fn runtime_state_files_stay_locked_while_the_host_runs() {
    let root = tempfile::tempdir().unwrap();
    // Guards are keyed by the host's canonical paths, not the tempdir spelling.
    let profile_root = std::fs::canonicalize(root.path()).unwrap();
    let workspace = profile_root.join("locked-workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    let host = Host::build(
        &write_test_profile(&profile_root),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let locked =
        dwo_platform::file_guard::capability() == dwo_platform::file_guard::Capability::DenyWrite;

    let session_id = host
        .create_session(HostSessionOptions {
            title: Some("locked".to_string()),
            ..HostSessionOptions::default()
        })
        .await
        .unwrap();
    let session_file = profile_root.join("database/dwo.sqlite3");
    assert!(session_file.is_file());
    assert!(!dwo_platform::file_guard::is_protected(&session_file));

    host.handle_method(
        "session.set",
        json!({"sessionId": session_id, "title": "renamed"}),
    )
    .await
    .unwrap();
    assert_eq!(
        host.service
            .snapshot(&session_id)
            .await
            .unwrap()
            .record
            .info
            .title,
        "renamed"
    );

    let project = host
        .handle_method("project.add", json!({"pwd": workspace}))
        .await
        .unwrap();
    let project_id = project["id"].as_str().unwrap().to_string();
    let db = rusqlite::Connection::open(&session_file).unwrap();
    assert_eq!(
        db.query_row(
            "SELECT COUNT(*) FROM projects WHERE id=?1",
            [&project_id],
            |row| row.get::<_, i64>(0),
        )
        .unwrap(),
        1
    );
    drop(db);
    host.handle_method(
        "project.set",
        json!({"projectId": project_id, "name": "renamed project"}),
    )
    .await
    .unwrap();

    host.handle_method("websocket.token.get", json!({}))
        .await
        .unwrap();
    let secret = profile_root.join("secrets/websocket.secret");
    assert!(secret.is_file());
    if locked {
        assert!(dwo_platform::file_guard::is_protected(&secret));
    }
    let channel_secret = profile_root.join("secrets/channels/test.secret");
    let protected = dwo_platform::secret::protect(b"test channel secret").unwrap();
    dwo_platform::atomic_file::write_private(&channel_secret, protected)
        .await
        .unwrap();
    if locked {
        assert!(dwo_platform::file_guard::is_protected(&channel_secret));
        assert!(std::fs::write(&channel_secret, b"overwrite").is_err());
    }
    host.handle_method("websocket.token.reset", json!({}))
        .await
        .unwrap();

    host.handle_method(
        "session.set",
        json!({"sessionId": session_id, "archived": true}),
    )
    .await
    .unwrap();
    // Unarchiving restores the repository flag; deletion still requires archive.
    host.handle_method(
        "session.set",
        json!({"sessionId": session_id, "archived": false}),
    )
    .await
    .unwrap();
    assert!(session_file.exists());
    assert!(host.delete_session(&session_id).await.is_err());
    host.handle_method(
        "session.set",
        json!({"sessionId": session_id, "archived": true}),
    )
    .await
    .unwrap();
    host.delete_session(&session_id).await.unwrap();
    assert!(
        session_file.exists(),
        "deleting a session keeps the shared database"
    );

    host.shutdown().await;
    drop(host);

    let host = Host::build(
        profile_root.join("profile.yaml"),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let id = host.create_session(Default::default()).await.unwrap();
    host.handle_method(
        "session.set",
        json!({"sessionId": id, "title": "after restart"}),
    )
    .await
    .unwrap();
    assert_eq!(
        host.service.status(&id).await.unwrap().record.info.title,
        "after restart"
    );
    assert!(!dwo_platform::file_guard::is_protected(&session_file));
    host.shutdown().await;
}

#[tokio::test]
async fn missing_external_workspace_is_tolerated_in_list_and_repaired_on_load() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let cwd = root.path().join("vanishing-workdir");
    std::fs::create_dir_all(&cwd).unwrap();
    let id = host
        .create_session(HostSessionOptions {
            cwd: Some(cwd.clone()),
            ..HostSessionOptions::default()
        })
        .await
        .unwrap();
    host.service.unload(&id).await.unwrap();
    std::fs::remove_dir_all(&cwd).unwrap();

    // A stale workspace path must not break listings.
    let page = host
        .service
        .list(SessionListQuery::new(None, None))
        .await
        .unwrap();
    assert!(page.sessions.iter().any(|item| item.session_id == id));

    // Loading the session repairs it onto a freshly created managed workspace.
    host.service.load(&id).await.unwrap();
    let snapshot = host.service.snapshot(&id).await.unwrap();
    assert!(matches!(
        snapshot.record.info.workspace,
        SessionWorkspace::Managed
    ));
    assert!(snapshot.record.info.cwd.is_dir());
    host.shutdown().await;
}

#[tokio::test]
async fn project_folder_loss_relocates_the_project_and_rebinds_sessions() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let project_pwd = root.path().join("project-root");
    std::fs::create_dir_all(&project_pwd).unwrap();
    let project = host
        .handle_method(
            "project.add",
            json!({"name": "Relocated", "pwd": &project_pwd}),
        )
        .await
        .unwrap();
    let project_id = project["id"].as_str().unwrap().to_string();
    let first = host
        .handle_method(
            "session.add",
            json!({
                "title": "first",
                "cwd": null,
                "projectId": project_id,
                "sectionId": null,
            }),
        )
        .await
        .unwrap();
    let first_id = SessionId::parse(first["sessionId"].as_str().unwrap().to_string())
        .map_err(anyhow::Error::msg)
        .unwrap();
    let second = host
        .handle_method(
            "session.add",
            json!({
                "title": "second",
                "cwd": null,
                "projectId": project_id,
                "sectionId": null,
            }),
        )
        .await
        .unwrap();
    let second_id = SessionId::parse(second["sessionId"].as_str().unwrap().to_string())
        .map_err(anyhow::Error::msg)
        .unwrap();
    let expected_project_dir = std::fs::canonicalize(&project_pwd).unwrap();
    assert_eq!(
        host.service
            .snapshot(&first_id)
            .await
            .unwrap()
            .record
            .info
            .cwd,
        expected_project_dir
    );

    // The project folder disappears; opening one session relocates the project.
    host.service.unload(&first_id).await.unwrap();
    host.service.unload(&second_id).await.unwrap();
    std::fs::remove_dir_all(&project_pwd).unwrap();
    host.service.load(&first_id).await.unwrap();

    let workspace =
        std::fs::canonicalize(root.path().join("runtime/workspaces").join(&project_id)).unwrap();
    assert!(workspace.is_dir());
    assert_eq!(
        host.service
            .snapshot(&first_id)
            .await
            .unwrap()
            .record
            .info
            .cwd,
        workspace
    );
    assert_eq!(
        host.service
            .snapshot(&second_id)
            .await
            .unwrap()
            .record
            .info
            .cwd,
        workspace
    );
    let project = host
        .handle_method("project.get", json!({"projectId": project_id}))
        .await
        .unwrap();
    assert_eq!(PathBuf::from(project["pwd"].as_str().unwrap()), workspace);
    host.shutdown().await;
}

#[tokio::test]
async fn project_pwd_change_rebinds_all_sessions() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let first_dir = root.path().join("project-one");
    let second_dir = root.path().join("project-two");
    std::fs::create_dir_all(&first_dir).unwrap();
    std::fs::create_dir_all(&second_dir).unwrap();
    let project = host
        .handle_method("project.add", json!({"name": "Moving", "pwd": &first_dir}))
        .await
        .unwrap();
    let project_id = project["id"].as_str().unwrap().to_string();
    let session = host
        .handle_method(
            "session.add",
            json!({
                "title": "mover",
                "cwd": null,
                "projectId": project_id,
                "sectionId": null,
            }),
        )
        .await
        .unwrap();
    let session_id = SessionId::parse(session["sessionId"].as_str().unwrap().to_string())
        .map_err(anyhow::Error::msg)
        .unwrap();
    let before = std::fs::canonicalize(&first_dir).unwrap();
    assert_eq!(
        host.service
            .snapshot(&session_id)
            .await
            .unwrap()
            .record
            .info
            .cwd,
        before
    );

    host.handle_method(
        "project.set",
        json!({"projectId": project_id, "name": null, "pwd": &second_dir}),
    )
    .await
    .unwrap();

    let after = std::fs::canonicalize(&second_dir).unwrap();
    assert_eq!(
        host.service
            .snapshot(&session_id)
            .await
            .unwrap()
            .record
            .info
            .cwd,
        after
    );
    let project = host
        .handle_method("project.get", json!({"projectId": project_id}))
        .await
        .unwrap();
    assert_eq!(PathBuf::from(project["pwd"].as_str().unwrap()), after);
    host.shutdown().await;
}

#[tokio::test]
async fn cwd_sessions_attach_to_an_existing_project_at_the_same_path() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let project_pwd = root.path().join("project");
    std::fs::create_dir_all(&project_pwd).unwrap();
    let project = host
        .handle_method(
            "project.add",
            json!({"name": "Existing", "pwd": &project_pwd}),
        )
        .await
        .unwrap();
    let project_id = project["id"].as_str().unwrap().to_string();

    let session_id = host
        .create_session(HostSessionOptions {
            cwd: Some(project_pwd.clone()),
            adopt_project: true,
            ..HostSessionOptions::default()
        })
        .await
        .unwrap();
    let (located, assignment) = host
        .projects
        .locate_session(session_id.as_str())
        .expect("cwd session should belong to the matching project");
    assert_eq!(located.id, project_id);
    assert_eq!(assignment.section_id, located.default_section_id);
    host.shutdown().await;
}

#[tokio::test]
async fn creating_a_project_adopts_existing_cwd_sessions() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let project_pwd = root.path().join("project");
    std::fs::create_dir_all(&project_pwd).unwrap();
    let session_id = host
        .create_session(HostSessionOptions {
            cwd: Some(project_pwd.clone()),
            ..HostSessionOptions::default()
        })
        .await
        .unwrap();
    assert!(
        host.projects.locate_session(session_id.as_str()).is_none(),
        "cwd session should start unassigned"
    );

    let project = host
        .handle_method(
            "project.add",
            json!({"name": "Adopted", "pwd": &project_pwd}),
        )
        .await
        .unwrap();
    let project_id = project["id"].as_str().unwrap().to_string();
    let (located, assignment) = host
        .projects
        .locate_session(session_id.as_str())
        .expect("existing cwd session should be adopted");
    assert_eq!(located.id, project_id);
    assert_eq!(assignment.section_id, located.default_section_id);
    host.shutdown().await;
}

#[tokio::test]
async fn failed_project_repair_keeps_the_link_and_retries_on_the_next_load() {
    let root = tempfile::tempdir().unwrap();
    let host = Host::build(
        &write_test_profile(root.path()),
        dwo_channel_api::noop_factory(),
    )
    .await
    .unwrap();
    let project_pwd = root.path().join("retrying-project");
    std::fs::create_dir_all(&project_pwd).unwrap();
    let project = host
        .handle_method(
            "project.add",
            json!({"name": "Retrying", "pwd": &project_pwd}),
        )
        .await
        .unwrap();
    let project_id = project["id"].as_str().unwrap().to_string();
    let session = host
        .handle_method(
            "session.add",
            json!({
                "title": "retrier",
                "cwd": null,
                "projectId": project_id,
                "sectionId": null,
            }),
        )
        .await
        .unwrap();
    let session_id = SessionId::parse(session["sessionId"].as_str().unwrap().to_string())
        .map_err(anyhow::Error::msg)
        .unwrap();
    let expected_project_dir = std::fs::canonicalize(&project_pwd).unwrap();

    // Block the would-be project workspace with a regular file so the repair fails.
    host.service.unload(&session_id).await.unwrap();
    std::fs::remove_dir_all(&project_pwd).unwrap();
    let blocked = root.path().join("runtime/workspaces").join(&project_id);
    std::fs::create_dir_all(blocked.parent().unwrap()).unwrap();
    std::fs::write(&blocked, "blocked").unwrap();

    // The load still succeeds, served from a managed directory, and the record keeps
    // pointing at the project so the next load retries.
    host.service.load(&session_id).await.unwrap();
    let snapshot = host.service.snapshot(&session_id).await.unwrap();
    assert!(matches!(
        snapshot.record.info.workspace,
        SessionWorkspace::External { .. }
    ));
    let managed = std::fs::canonicalize(
        root.path()
            .join("runtime/workspaces")
            .join(session_id.as_str()),
    )
    .unwrap();
    assert_eq!(snapshot.record.info.cwd, managed);
    let project = host
        .handle_method("project.get", json!({"projectId": project_id}))
        .await
        .unwrap();
    assert_eq!(
        PathBuf::from(project["pwd"].as_str().unwrap()),
        expected_project_dir
    );

    // Unblock and reload: the retry goes through and re-points the project and session.
    std::fs::remove_file(&blocked).unwrap();
    host.service.unload(&session_id).await.unwrap();
    host.service.load(&session_id).await.unwrap();
    let workspace =
        std::fs::canonicalize(root.path().join("runtime/workspaces").join(&project_id)).unwrap();
    let snapshot = host.service.snapshot(&session_id).await.unwrap();
    assert_eq!(snapshot.record.info.cwd, workspace);
    let project = host
        .handle_method("project.get", json!({"projectId": project_id}))
        .await
        .unwrap();
    assert_eq!(PathBuf::from(project["pwd"].as_str().unwrap()), workspace);
    host.shutdown().await;
}

#[tokio::test]
async fn host_build_migrates_legacy_data_sqlite_into_database_dir() {
    let root = tempfile::tempdir().unwrap();
    let config = write_test_profile(root.path());
    std::fs::create_dir_all(root.path().join("data")).unwrap();
    let legacy_db = root.path().join("data/dwo.sqlite3");
    let session_id = dwo_agent_service::SessionId::new();
    {
        let repo = dwo_agent_service::SqliteSessionRepository::new_at(&legacy_db)
            .await
            .unwrap();
        let record = dwo_agent_service::SessionRecord::new(
            session_id.clone(),
            "Migrated session".into(),
            dwo_agent_service::SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            dwo_tools::SessionMode::Confirm,
            dwo_agent_service::SessionLlmSettings::default(),
        );
        repo.save(&record).await.unwrap();
    }
    assert!(legacy_db.is_file());

    let host = Host::build(&config, dwo_channel_api::noop_factory())
        .await
        .unwrap();
    assert!(root.path().join("database/dwo.sqlite3").is_file());
    assert!(!legacy_db.exists());
    assert!(!root.path().join("data").exists());
    let snapshot = host.service.snapshot(&session_id).await.unwrap();
    assert_eq!(snapshot.record.info.title, "Migrated session");
    host.shutdown().await;
}
