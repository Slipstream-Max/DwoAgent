use super::*;
use crate::adapters::telegram::TgUpdate;

#[tokio::test]
async fn abandoned_feishu_binding_expires_without_a_poll_and_cancels_its_connection() {
    struct DropAbortTask(tokio::task::JoinHandle<()>);
    impl Drop for DropAbortTask {
        fn drop(&mut self) {
            self.0.abort();
        }
    }

    let bindings = Arc::new(PendingBindStore::new());
    let (closed, wait_closed) = tokio::sync::oneshot::channel::<()>();
    let task = tokio::spawn(async move {
        let _closed = closed;
        std::future::pending::<()>().await
    });
    let deadline = Instant::now() + Duration::from_millis(10);
    bindings
        .insert_with_timeout("binding".into(), DropAbortTask(task), deadline, false)
        .await;
    assert!(
        tokio::time::timeout(Duration::from_secs(1), wait_closed)
            .await
            .unwrap()
            .is_err()
    );
    assert!(bindings.is_empty().await);
}

#[test]
fn output_mode_accepts_last_and_immediate_but_not_replay_mode() {
    let default = parse_channel_config(
        ChannelKind::Qq,
        serde_saphyr::from_str("enabled: true\nreplayTurns: 1\n").unwrap(),
    )
    .expect("outputMode stays optional");
    assert_eq!(default.output_mode, OutputMode::Last);

    let immediate = parse_channel_config(
        ChannelKind::Qq,
        serde_saphyr::from_str("enabled: true\nreplayTurns: 1\noutputMode: immediate\n").unwrap(),
    )
    .expect("immediate is a valid output mode");
    assert_eq!(immediate.output_mode, OutputMode::Immediate);

    let old = parse_channel_config(
        ChannelKind::Qq,
        serde_saphyr::from_str("enabled: true\nreplayTurns: 1\nreplayMode: full\n").unwrap(),
    );
    assert!(old.is_err(), "replayMode must not be accepted");
}

#[tokio::test]
async fn profile_settings_are_validated_before_channel_state_is_loaded() {
    let profile = serde_saphyr::from_str::<serde_json::Value>(
        r#"
enabled: true
replayTurns: 5
"#,
    )
    .unwrap();
    let channels = BTreeMap::from([(ChannelKind::Weixin.as_str().to_string(), profile)]);
    let root = tempfile::tempdir().unwrap();
    let manager = ChannelManager::new(root.path(), &channels).await.unwrap();

    let summary = manager.list().await.unwrap();
    assert_eq!(summary.len(), ChannelKind::ALL.len());
    let weixin = summary
        .iter()
        .find(|channel| channel.name == ChannelKind::Weixin.as_str())
        .unwrap();
    assert!(!weixin.enabled);
    assert!(!weixin.connected);
    assert_eq!(manager.config(ChannelKind::Weixin).replay_turns, 5);
}

#[tokio::test]
async fn channels_are_listed_even_when_unconfigured() {
    let root = tempfile::tempdir().unwrap();
    let channels = BTreeMap::new();
    let manager = ChannelManager::new(root.path(), &channels).await.unwrap();

    let summaries = manager.list().await.unwrap();
    assert_eq!(summaries.len(), ChannelKind::ALL.len());
    for summary in &summaries {
        assert!(!summary.enabled, "{} 未配置时不该是启用态", summary.name);
        assert!(!summary.connected);
        assert!(summary.accounts.is_empty());
    }

    // 默认配置（首次启用 / 改设置时写回 profile 的那份）。
    let feishu = dwo_channel_api::default_channel_config(ChannelKind::Feishu.as_str());
    assert!(feishu.get("platform").is_none(), "平台字段已经删了");
    assert!(feishu.get("appIdEnv").is_none(), "凭据字段不进配置");

    // 未配置的渠道也能直接进绑定流程：按默认配置来（telegram 缺 token 先报
    // 「is not set」，而不是「not configured」）。
    let error = manager.load_telegram_token().await.unwrap_err();
    assert!(format!("{error:#}").contains("is not set"), "{error:#}");
}

#[tokio::test]
async fn channel_enabled_is_derived_from_per_account_enabled_and_supports_prefix_lookup() {
    let root = tempfile::tempdir().unwrap();
    let manager = ChannelManager::new(root.path(), &BTreeMap::new())
        .await
        .unwrap();

    assert!(!manager.summary(ChannelKind::Weixin).await.unwrap().enabled);

    let first = manager
        .save_weixin(WeixinSecret {
            bot_token: "token-1".into(),
            base_url: "https://example.test".into(),
            ilink_bot_id: "bot-1".into(),
            bound_user_id: "user-1".into(),
        })
        .await
        .unwrap();
    let second = manager
        .save_weixin(WeixinSecret {
            bot_token: "token-2".into(),
            base_url: "https://example.test".into(),
            ilink_bot_id: "bot-2".into(),
            bound_user_id: "user-2".into(),
        })
        .await
        .unwrap();

    let summary = manager.summary(ChannelKind::Weixin).await.unwrap();
    assert!(summary.enabled);
    assert!(summary.accounts.iter().all(|a| a.enabled));

    manager
        .set_enabled(ChannelKind::Weixin, &first, false)
        .await
        .unwrap();
    let summary = manager.summary(ChannelKind::Weixin).await.unwrap();
    assert!(
        summary.enabled,
        "channel stays active while another account is enabled"
    );
    assert!(
        !summary
            .accounts
            .iter()
            .find(|a| a.id == first)
            .unwrap()
            .enabled
    );

    manager
        .set_enabled(ChannelKind::Weixin, &second, false)
        .await
        .unwrap();
    assert!(
        !manager.summary(ChannelKind::Weixin).await.unwrap().enabled,
        "channel becomes inactive once all accounts are disabled"
    );

    let (kind, found) = manager.find_account(&first[..8]).await.unwrap();
    assert_eq!(kind, ChannelKind::Weixin);
    assert_eq!(found.id, first);
}

#[tokio::test]
async fn telegram_token_lives_in_the_channel_secret_not_the_profile() {
    let root = tempfile::tempdir().unwrap();
    let profile = serde_saphyr::from_str::<serde_json::Value>(
        r#"
enabled: false
replayTurns: 5
tgProxy: null
"#,
    )
    .unwrap();
    let channels = BTreeMap::from([(ChannelKind::Telegram.as_str().to_string(), profile)]);
    // token 不在 profile 里：配置里没有它的任何字段，照样能启动。
    let manager = ChannelManager::new(root.path(), &channels).await.unwrap();

    let missing = manager.load_telegram_token().await.unwrap_err();
    assert!(
        format!("{missing:#}").contains("is not set"),
        "向导靠这个标记分流回第 1 步"
    );

    manager.save_telegram_token("123:abc").await.unwrap();
    assert_eq!(manager.load_telegram_token().await.unwrap(), "123:abc");
    let store = manager.store(ChannelKind::Telegram);
    assert_eq!(
        store.path(),
        root.path().join("secrets/channels/pending/telegram.secret")
    );
    let stored = tokio::fs::read(store.path()).await.unwrap();
    assert!(!stored.windows(7).any(|window| window == b"123:abc"));
    assert!(store.load_envelope().await.unwrap().secret_yaml.is_some());
    assert!(!root.path().join("secrets/channels/telegram").exists());

    // 解绑 / 移除会连凭据一起清掉（对齐微信 / QQ：重绑重新填）。
    manager.store(ChannelKind::Telegram).remove().await.unwrap();
    assert!(manager.load_telegram_token().await.is_err());
}

#[tokio::test]
async fn unknown_weixin_setting_is_rejected() {
    let profile = serde_saphyr::from_str::<serde_json::Value>(
        r#"
enabled: true
replayTurns: 5
flushIntervalMs: 10
"#,
    )
    .unwrap();
    let channels = BTreeMap::from([(ChannelKind::Weixin.as_str().to_string(), profile)]);
    let root = tempfile::tempdir().unwrap();
    let error = ChannelManager::new(root.path(), &channels)
        .await
        .err()
        .expect("unknown setting should fail");

    assert!(format!("{error:#}").contains("flushIntervalMs"));
}

#[tokio::test]
async fn replay_turns_cannot_exceed_weixin_message_budget() {
    let profile = serde_saphyr::from_str::<serde_json::Value>(
        r#"
enabled: true
replayTurns: 11
"#,
    )
    .unwrap();
    let channels = BTreeMap::from([(ChannelKind::Weixin.as_str().to_string(), profile)]);
    let root = tempfile::tempdir().unwrap();
    let error = ChannelManager::new(root.path(), &channels)
        .await
        .err()
        .expect("replay limit should fail validation");

    assert!(format!("{error:#}").contains("replayTurns must be at most 10"));
}

#[tokio::test]
async fn channel_state_and_secret_share_one_encrypted_file() {
    let profile = serde_saphyr::from_str::<serde_json::Value>(
        r#"
enabled: true
replayTurns: 3
"#,
    )
    .unwrap();
    let channels = BTreeMap::from([(ChannelKind::Weixin.as_str().to_string(), profile)]);
    let root = tempfile::tempdir().unwrap();
    let manager = ChannelManager::new(root.path(), &channels).await.unwrap();
    let state = WeixinChannelState {
        selected_session_id: Some("session-test".to_string()),
        deferred: Vec::new(),
        adapter: WeixinTransportState {
            sync_buf: Some("cursor".to_string()),
            context_tokens: HashMap::from([("user".to_string(), "token".to_string())]),
            context_token_sends: HashMap::from([("user".to_string(), 7)]),
        },
    };

    let id = manager
        .save_weixin(WeixinSecret {
            bot_token: "secret-token".into(),
            base_url: "https://example.test".into(),
            ilink_bot_id: "bot".into(),
            bound_user_id: "user".into(),
        })
        .await
        .unwrap();
    manager
        .save_state(ChannelKind::Weixin, &id, &state)
        .await
        .unwrap();

    let store = manager.account_store(ChannelKind::Weixin, &id).unwrap();
    let envelope = store.load_envelope().await.unwrap();
    let runtime: WeixinChannelState =
        serde_saphyr::from_str(&envelope.runtime_yaml.unwrap()).unwrap();
    assert_eq!(runtime.selected_session_id, state.selected_session_id);
    assert_eq!(runtime.adapter.sync_buf.as_deref(), Some("cursor"));
    assert_eq!(runtime.adapter.context_tokens.get("user").unwrap(), "token");
    assert_eq!(runtime.adapter.context_token_sends.get("user"), Some(&7));
    assert!(!manager.root.join("state.json").exists());

    // Legacy Weixin runtime YAML without `contextTokenSends` must still deserialize cleanly.
    let legacy_runtime: WeixinChannelState = serde_saphyr::from_str(
        "selectedSessionId: session-legacy\nsyncBuf: old-cursor\ncontextTokens:\n  user: old-token\n",
    )
    .unwrap();
    assert_eq!(
        legacy_runtime.adapter.sync_buf.as_deref(),
        Some("old-cursor")
    );
    assert_eq!(
        legacy_runtime
            .adapter
            .context_tokens
            .get("user")
            .map(String::as_str),
        Some("old-token")
    );
    assert!(legacy_runtime.adapter.context_token_sends.is_empty());
    let serialized_empty = serde_saphyr::to_string(&legacy_runtime).unwrap();
    assert!(!serialized_empty.contains("contextTokenSends"));

    let envelope = store.load_envelope().await.unwrap();
    let runtime: WeixinChannelState =
        serde_saphyr::from_str(&envelope.runtime_yaml.unwrap()).unwrap();
    assert_eq!(runtime.adapter.sync_buf.as_deref(), Some("cursor"));
    let secret: WeixinSecret = serde_saphyr::from_str(&envelope.secret_yaml.unwrap()).unwrap();
    assert_eq!(secret.bot_token, "secret-token");
    let bytes = tokio::fs::read(store.path()).await.unwrap();
    assert!(!bytes.windows(12).any(|window| window == b"secret-token"));
    assert_eq!(
        store.path(),
        root.path()
            .join("secrets/channels/weixin")
            .join(format!("{id}.secret"))
    );
    manager.remove(ChannelKind::Weixin).await.unwrap();
    assert!(!store.path().exists());
}

#[tokio::test]
async fn telegram_account_keeps_credentials_and_session_in_one_encrypted_file() {
    let profile = serde_saphyr::from_str::<serde_json::Value>(
        r#"
enabled: true
replayTurns: 4
tgProxy: http://127.0.0.1:7890
"#,
    )
    .unwrap();
    let channels = BTreeMap::from([(ChannelKind::Telegram.as_str().to_string(), profile)]);
    let root = tempfile::tempdir().unwrap();
    let manager = ChannelManager::new(root.path(), &channels).await.unwrap();

    let summary = manager.list().await.unwrap();
    let telegram = summary
        .iter()
        .find(|channel| channel.name == ChannelKind::Telegram.as_str())
        .unwrap();
    assert!(!telegram.connected);
    assert!(telegram.accounts.is_empty());

    let state: ChannelState = ChannelState {
        selected_session_id: Some("session-test".to_string()),
        ..Default::default()
    };
    // 临时凭据不能算作已绑定账号。
    manager.save_telegram_token("123:abc").await.unwrap();
    let pending_summary = manager.summary(ChannelKind::Telegram).await.unwrap();
    assert!(!pending_summary.connected);
    assert!(!pending_summary.enabled);
    // 绑定确认：token 与四个身份字段合成一份完整 secret。
    let id = manager
        .save_telegram(TelegramSecret {
            bot_token: Some("123:abc".to_string()),
            bot_id: 7,
            bot_username: "dwo_test_bot".to_string(),
            bound_user_id: 12345,
            bound_chat_id: 12345,
        })
        .await
        .unwrap();
    assert!(
        manager
            .summary(ChannelKind::Telegram)
            .await
            .unwrap()
            .enabled
    );
    manager
        .save_state(ChannelKind::Telegram, &id, &state)
        .await
        .unwrap();
    let store = manager.account_store(ChannelKind::Telegram, &id).unwrap();
    let loaded: ChannelState = store.load_runtime().await.unwrap();
    assert_eq!(loaded.selected_session_id, state.selected_session_id);
    let secret_source = serde_saphyr::to_string(&store.load_envelope().await.unwrap()).unwrap();
    assert!(secret_source.contains("boundUserId: 12345"));
    assert!(secret_source.contains("botToken"));
    assert!(secret_source.contains("123:abc"));
    assert!(secret_source.contains("selectedSessionId: session-test"));
    let bytes = tokio::fs::read(store.path()).await.unwrap();
    assert!(!bytes.windows(7).any(|window| window == b"123:abc"));
    assert!(root.path().join("secrets/channels/telegram").is_dir());
    let summary = manager.list().await.unwrap();
    let telegram = summary
        .iter()
        .find(|channel| channel.name == ChannelKind::Telegram.as_str())
        .unwrap();
    assert_eq!(telegram.accounts[0].user_id, "12345");
    assert!(telegram.connected, "token 和绑定都在加密的渠道文件里");
    manager.remove(ChannelKind::Telegram).await.unwrap();
    assert!(manager.load_telegram_token().await.is_err());
}

#[tokio::test]
async fn telegram_rejects_an_empty_proxy_value() {
    let profile = serde_saphyr::from_str::<serde_json::Value>(
        r#"
enabled: true
replayTurns: 4
tgProxy: ""
"#,
    )
    .unwrap();
    let channels = BTreeMap::from([(ChannelKind::Telegram.as_str().to_string(), profile)]);
    let root = tempfile::tempdir().unwrap();
    let error = ChannelManager::new(root.path(), &channels)
        .await
        .err()
        .expect("empty Telegram proxy should fail");

    assert!(format!("{error:#}").contains("tgProxy"));
}

#[tokio::test]
async fn feishu_credentials_live_in_the_secret() {
    let root = tempfile::tempdir().unwrap();
    let channels = BTreeMap::new();
    let manager = ChannelManager::new(root.path(), &channels).await.unwrap();

    let missing = manager.load_feishu_credentials().await.unwrap_err();
    assert!(
        format!("{missing:#}").contains("are not set"),
        "向导靠这个标记分流回第 2 步"
    );

    // 向导第 2 步：凭据写进飞书的 DPAPI 文件。
    manager
        .save_feishu_credentials("cli_test", "secret_test")
        .await
        .unwrap();
    let secret: FeishuSecret = manager
        .store(ChannelKind::Feishu)
        .load_secret()
        .await
        .unwrap();
    assert_eq!(secret.app_id.as_deref(), Some("cli_test"));
    assert!(secret.credentials().is_some());
    assert!(!secret.is_bound());

    // 重存覆盖旧值（重新走一遍向导第 2 步）。
    manager
        .save_feishu_credentials("cli_next", "secret_next")
        .await
        .unwrap();
    assert_eq!(
        manager.load_feishu_credentials().await.unwrap().0,
        "cli_next"
    );
}

async fn bind_test_account(
    manager: &ChannelManager,
    channel: ChannelKind,
    number: u64,
) -> Result<String> {
    match channel {
        ChannelKind::Discord | ChannelKind::Wecom => {
            manager
                .save_socket(
                    channel,
                    &SocketSecret {
                        bot_id: format!("bot-{number}"),
                        credential: format!("secret-{number}"),
                        user_id: format!("user-{number}"),
                        chat_id: format!("chat-{number}"),
                    },
                )
                .await
        }
        ChannelKind::Weixin => {
            manager
                .save_weixin(WeixinSecret {
                    bot_token: format!("secret-{number}"),
                    base_url: "https://example.test".into(),
                    ilink_bot_id: format!("bot-{number}"),
                    bound_user_id: format!("private-user-{number}"),
                })
                .await
        }
        ChannelKind::Telegram => {
            manager
                .save_telegram(TelegramSecret {
                    bot_token: Some(format!("{number}:secret")),
                    bot_id: number,
                    bot_username: format!("bot_{number}"),
                    bound_user_id: 12345,
                    bound_chat_id: 12345,
                })
                .await
        }
        ChannelKind::Feishu => {
            manager
                .save_feishu(FeishuSecret {
                    app_id: Some(format!("app-{number}")),
                    app_secret: Some(format!("secret-{number}")),
                    bound_open_id: format!("private-user-{number}"),
                    bound_chat_id: format!("chat-{number}"),
                })
                .await
        }
        ChannelKind::Qq => {
            manager
                .save_qq(QqSecret {
                    app_id: format!("app-{number}"),
                    app_secret: format!("secret-{number}"),
                    bound_user_openid: format!("private-user-{number}"),
                })
                .await
        }
    }
}

#[tokio::test]
async fn multiple_accounts_persist_independent_or_shared_sessions_and_unbind_individually() {
    for channel in ChannelKind::ALL {
        let root = tempfile::tempdir().unwrap();
        let config = BTreeMap::from([(
            channel.as_str().into(),
            dwo_channel_api::default_channel_config(channel.as_str()),
        )]);
        let manager = ChannelManager::new(root.path(), &config).await.unwrap();
        let first = bind_test_account(&manager, channel, 1).await.unwrap();
        let second = bind_test_account(&manager, channel, 2).await.unwrap();
        assert_ne!(first, second);
        for id in [&first, &second] {
            let uuid = Uuid::parse_str(id).unwrap();
            assert_eq!(uuid.get_version(), Some(uuid::Version::Random));
            let path = manager.account_store(channel, id).unwrap().path();
            assert_eq!(
                path.parent().unwrap(),
                root.path().join("secrets/channels").join(channel.as_str())
            );
            assert!(
                !path
                    .file_name()
                    .unwrap()
                    .to_str()
                    .unwrap()
                    .contains("private-user")
            );
        }
        let state = |id: &str| WeixinChannelState {
            selected_session_id: Some(id.into()),
            ..Default::default()
        };
        manager
            .save_state(channel, &first, &state("session-first"))
            .await
            .unwrap();
        manager
            .save_state(channel, &second, &state("session-second"))
            .await
            .unwrap();
        let first_path = manager.account_store(channel, &first).unwrap().path();
        let first_bytes = tokio::fs::read(&first_path).await.unwrap();
        assert!(!first_bytes.windows(6).any(|window| window == b"secret"));
        manager
            .save_state(channel, &second, &state("session-first"))
            .await
            .unwrap();
        assert_eq!(first_bytes, tokio::fs::read(&first_path).await.unwrap());
        assert!(
            bind_test_account(&manager, channel, 1).await.is_err(),
            "duplicate bot must be rejected"
        );
        assert!(
            manager.bound_target(channel, None).await.is_err(),
            "outbound delivery must not choose an arbitrary account"
        );
        let (resolved, _) = manager.bound_target(channel, Some(&second)).await.unwrap();
        assert_eq!(resolved, second);
        assert!(manager.account_store(channel, "../../escape").is_err());

        let restarted = ChannelManager::new(root.path(), &config).await.unwrap();
        let summary = restarted.summary(channel).await.unwrap();
        assert_eq!(summary.accounts.len(), 2);
        assert!(
            summary
                .accounts
                .iter()
                .all(|account| account.selected_session_id.as_deref() == Some("session-first"))
        );
        assert!(restarted.remove_account(channel, &first).await.unwrap());
        assert!(
            manager
                .save_state(channel, &first, &state("session-stale"))
                .await
                .is_err()
        );
        assert!(
            !first_path.exists(),
            "late state writes must not resurrect an unbound account"
        );
        let summary = restarted.summary(channel).await.unwrap();
        assert_eq!(summary.accounts.len(), 1);
        assert_eq!(summary.accounts[0].id, second);
        assert_eq!(
            summary.accounts[0].selected_session_id.as_deref(),
            Some("session-first")
        );
        let rebound = bind_test_account(&restarted, channel, 1).await.unwrap();
        assert_ne!(rebound, first, "a new binding must receive a new random ID");
    }
}

#[tokio::test]
async fn account_names_survive_runtime_updates_and_restart_without_affecting_other_accounts() {
    for channel in ChannelKind::ALL {
        let root = tempfile::tempdir().unwrap();
        let manager = ChannelManager::new(root.path(), &BTreeMap::new())
            .await
            .unwrap();
        let first = bind_test_account(&manager, channel, 1).await.unwrap();
        let second = bind_test_account(&manager, channel, 2).await.unwrap();
        let second_path = manager.account_store(channel, &second).unwrap().path();
        let second_before = tokio::fs::read(&second_path).await.unwrap();
        let state = WeixinChannelState {
            selected_session_id: Some("session-shared".into()),
            ..Default::default()
        };
        let (saved, renamed) = tokio::join!(
            manager.save_state(channel, &first, &state),
            manager.rename_account(channel, &first, "  我的工作号  "),
        );
        saved.unwrap();
        renamed.unwrap();
        assert_eq!(second_before, tokio::fs::read(&second_path).await.unwrap());
        for invalid in ["x".repeat(65), "line\nbreak".into(), "bad\0name".into()] {
            assert!(
                manager
                    .rename_account(channel, &first, &invalid)
                    .await
                    .is_err()
            );
        }
        let restarted = ChannelManager::new(root.path(), &BTreeMap::new())
            .await
            .unwrap();
        let summary = restarted.summary(channel).await.unwrap();
        let account = summary
            .accounts
            .iter()
            .find(|account| account.id == first)
            .unwrap();
        assert_eq!(account.display_name.as_deref(), Some("我的工作号"));
        assert_eq!(
            account.selected_session_id.as_deref(),
            Some("session-shared")
        );
        assert!(
            summary
                .accounts
                .iter()
                .find(|account| account.id == second)
                .unwrap()
                .display_name
                .is_none()
        );
        let path = manager.account_store(channel, &first).unwrap().path();
        if cfg!(windows) {
            let bytes = tokio::fs::read(&path).await.unwrap();
            assert!(
                !bytes
                    .windows("我的工作号".len())
                    .any(|part| part == "我的工作号".as_bytes())
            );
        }
        restarted
            .rename_account(channel, &first, "  ")
            .await
            .unwrap();
        assert!(
            restarted
                .summary(channel)
                .await
                .unwrap()
                .accounts
                .iter()
                .find(|account| account.id == first)
                .unwrap()
                .display_name
                .is_none()
        );
        restarted.remove_account(channel, &first).await.unwrap();
        assert!(
            manager
                .rename_account(channel, &first, "stale")
                .await
                .is_err()
        );
        assert!(
            !path.exists(),
            "rename must not resurrect an unbound account"
        );
    }
}

#[tokio::test]
async fn account_notify_defaults_off_and_survives_restart() {
    for channel in ChannelKind::ALL {
        let root = tempfile::tempdir().unwrap();
        let manager = ChannelManager::new(root.path(), &BTreeMap::new())
            .await
            .unwrap();
        let account_id = bind_test_account(&manager, channel, 1).await.unwrap();
        let summary = manager.summary(channel).await.unwrap();
        assert!(!summary.accounts[0].notify, "新账号默认不推送");

        manager
            .set_notify(channel, &account_id, true)
            .await
            .unwrap();
        let restarted = ChannelManager::new(root.path(), &BTreeMap::new())
            .await
            .unwrap();
        assert!(restarted.summary(channel).await.unwrap().accounts[0].notify);

        restarted
            .set_notify(channel, &account_id, false)
            .await
            .unwrap();
        assert!(!manager.summary(channel).await.unwrap().accounts[0].notify);
        assert!(
            restarted
                .set_notify(channel, "../../escape", true)
                .await
                .is_err()
        );
    }
}

#[tokio::test]
async fn concurrent_duplicate_bindings_create_only_one_account() {
    let root = tempfile::tempdir().unwrap();
    let manager = ChannelManager::new(root.path(), &BTreeMap::new())
        .await
        .unwrap();
    let (first, second) = tokio::join!(
        bind_test_account(&manager, ChannelKind::Telegram, 1),
        bind_test_account(&manager, ChannelKind::Telegram, 1),
    );
    assert_ne!(first.is_ok(), second.is_ok());
    assert_eq!(
        manager
            .account_ids(ChannelKind::Telegram)
            .await
            .unwrap()
            .len(),
        1
    );
}

#[tokio::test]
async fn completing_an_old_draft_does_not_delete_new_credentials_or_modify_existing_accounts() {
    let root = tempfile::tempdir().unwrap();
    let manager = ChannelManager::new(root.path(), &BTreeMap::new())
        .await
        .unwrap();
    let id = bind_test_account(&manager, ChannelKind::Telegram, 1)
        .await
        .unwrap();
    let path = manager
        .account_store(ChannelKind::Telegram, &id)
        .unwrap()
        .path();
    let before = tokio::fs::read(&path).await.unwrap();
    manager.save_telegram_token("2:old-draft").await.unwrap();
    let old: TelegramSecret = manager
        .store(ChannelKind::Telegram)
        .load_secret()
        .await
        .unwrap();
    manager.save_telegram_token("3:new-draft").await.unwrap();
    manager
        .store(ChannelKind::Telegram)
        .remove_if_secret(&old)
        .await
        .unwrap();
    assert_eq!(manager.load_telegram_token().await.unwrap(), "3:new-draft");
    assert_eq!(before, tokio::fs::read(path).await.unwrap());
    assert_eq!(
        manager
            .summary(ChannelKind::Telegram)
            .await
            .unwrap()
            .accounts
            .len(),
        1
    );
}

#[test]
fn telegram_binding_accepts_only_the_exact_private_command() {
    let update: TgUpdate = serde_json::from_value(serde_json::json!({
        "update_id": 7,
        "message": {
            "message_id": 9,
            "date": 1569518342,
            "chat": {
                "id": 12345,
                "type": "private",
                "first_name": "User",
                "username": "test_user"
            },
            "from": {
                "id": 12345,
                "is_bot": false,
                "first_name": "User",
                "username": "test_user",
                "language_code": "en"
            },
            "text": "/bind@dwo_bot A1B2C3D4",
            "link_preview_options": {"is_disabled": true}
        }
    }))
    .unwrap();
    let message = update
        .message
        .as_ref()
        .expect("expected Telegram message update");
    assert_eq!(message.text.as_deref(), Some("/bind@dwo_bot A1B2C3D4"));

    assert_eq!(
        crate::adapters::telegram::telegram_bind_identity(&update, "A1B2C3D4"),
        Some((12345, 12345))
    );
    assert_eq!(
        crate::adapters::telegram::telegram_bind_identity(&update, "WRONG"),
        None
    );
}

#[test]
fn deferred_outbox_keeps_the_newest_ten_messages() {
    let mut queue = Vec::new();
    for index in 0..(MAX_DEFERRED_MESSAGES + 2) {
        enqueue_deferred(&mut queue, &format!("m{index}"));
    }

    assert_eq!(queue.len(), MAX_DEFERRED_MESSAGES);
    assert_eq!(queue.first().map(String::as_str), Some("m2"));
    assert_eq!(queue.last().map(String::as_str), Some("m11"));
}

#[test]
fn deferred_outbox_keeps_one_oversized_message() {
    let mut queue = Vec::new();
    enqueue_deferred(&mut queue, &"字".repeat(MAX_DEFERRED_CHARS * 2));

    assert_eq!(queue.len(), 1);
}
