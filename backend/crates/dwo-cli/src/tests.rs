use super::*;

#[test]
fn install_template_parses_as_valid_profile() {
    dwo_agent_service::AgentProfileConfig::from_yaml(DEFAULT_PROFILE).unwrap();
}

#[test]
fn parses_init_and_autostart_commands_with_profile_paths() {
    let init = Cli::try_parse_from([
        "dwo",
        "init",
        "--path",
        r"C:\Users\Example User\.dwoagent\profile",
        "--json",
    ])
    .unwrap();
    assert_eq!(
        init.path.as_deref(),
        Some(Path::new(r"C:\Users\Example User\.dwoagent\profile"))
    );
    assert!(matches!(init.command, Command::Init { json: true, .. }));
    let onboard =
        Cli::try_parse_from(["dwo", "onboard", "complete", "--path", "profile", "--json"]).unwrap();
    assert!(matches!(
        onboard.command,
        Command::Onboard {
            command: OnboardCommand::Complete { json: true }
        }
    ));
    assert!(Cli::try_parse_from(["dwo", "install"]).is_err());
    assert!(Cli::try_parse_from(["dwo", "uninstall"]).is_err());

    // 自带的 pwsh runtime 已经退休（`dwo init --ensure` 一起没了），
    // 所以 `dwo runtime ...` 应当解析失败，而不是悄悄变成别的子命令。
    assert!(
        Cli::try_parse_from([
            "dwo",
            "runtime",
            "ensure",
            "--path",
            "profile",
            "--pwsh",
            "PowerShell.zip",
            "--json",
        ])
        .is_err()
    );
    assert!(
        Cli::try_parse_from(["dwo", "init", "--ensure", "--json"]).is_err(),
        "`--ensure` 已经随 runtime 一起退休"
    );

    let autostart = Cli::try_parse_from([
        "dwo",
        "daemon",
        "autostart",
        "enable",
        "--path",
        "profile",
        "--launcher",
        "dwo-launcher.exe",
        "--force",
    ])
    .unwrap();
    assert!(matches!(
        autostart.command,
        Command::Daemon {
            command: DaemonCommand::Autostart { .. }
        }
    ));
}

#[test]
fn parses_session_list_paging_and_scopes() {
    // 分页 + fork / sub 过滤都能解析。
    Cli::try_parse_from([
        "dwo", "session", "list", "--num", "5", "--page", "3", "--forked",
    ])
    .unwrap();
    Cli::try_parse_from(["dwo", "session", "list", "--sub"]).unwrap();
    Cli::try_parse_from(["dwo", "session", "list", "--all", "--archived", "--json"]).unwrap();

    // `--all` 跟 `--sub` / `--forked` 互斥。
    assert!(Cli::try_parse_from(["dwo", "session", "list", "--all", "--forked"]).is_err());
    assert!(Cli::try_parse_from(["dwo", "session", "list", "--all", "--sub"]).is_err());
}

#[test]
fn parses_acp_protocol_version() {
    let default = Cli::try_parse_from(["dwo", "acp"]).unwrap();
    assert!(matches!(
        default.command,
        Command::Acp {
            protocol: CliAcpProtocol::V2,
            remote: None,
            token: None,
            lan_pin: None,
        }
    ));

    let v1 = Cli::try_parse_from(["dwo", "acp", "--protocol", "v1"]).unwrap();
    assert!(matches!(
        v1.command,
        Command::Acp {
            protocol: CliAcpProtocol::V1,
            remote: None,
            token: None,
            lan_pin: None,
        }
    ));

    let remote = Cli::try_parse_from([
        "dwo",
        "acp",
        "--protocol",
        "v2",
        "--remote",
        "wss://host.example/",
        "--token",
        "secret",
        "--lan-pin",
        "abcd",
    ])
    .unwrap();
    assert!(matches!(
        remote.command,
        Command::Acp {
            protocol: CliAcpProtocol::V2,
            remote: Some(_),
            token: Some(_),
            lan_pin: Some(_),
        }
    ));
}

#[test]
fn parses_channel_commands() {
    let list = Cli::try_parse_from(["dwo", "channel", "list", "--channel", "feishu", "--enabled"])
        .unwrap();
    assert!(matches!(
        list.command,
        Command::Channel {
            command: ChannelCommand::List {
                channel: Some(ChannelArg::Feishu),
                enabled: true,
                disabled: false,
            }
        }
    ));
    assert!(Cli::try_parse_from(["dwo", "channel", "list", "--enabled", "--disabled"]).is_err());

    let status = Cli::try_parse_from(["dwo", "channel", "status", "79d35835"]).unwrap();
    assert!(matches!(
        status.command,
        Command::Channel {
            command: ChannelCommand::Status { ref target }
        } if target == "79d35835"
    ));

    let bind = Cli::try_parse_from(["dwo", "channel", "bind", "--channel", "qq"]).unwrap();
    assert!(matches!(
        bind.command,
        Command::Channel {
            command: ChannelCommand::Bind {
                channel: ChannelArg::Qq,
                token_stdin: false
            }
        }
    ));

    let unbind = Cli::try_parse_from([
        "dwo",
        "channel",
        "unbind",
        "00000000-0000-4000-8000-000000000001",
    ])
    .unwrap();
    assert!(matches!(
        unbind.command,
        Command::Channel {
            command: ChannelCommand::Unbind { ref account }
        } if account == "00000000-0000-4000-8000-000000000001"
    ));

    let enable = Cli::try_parse_from(["dwo", "channel", "enable", "79d35835"]).unwrap();
    assert!(matches!(
        enable.command,
        Command::Channel {
            command: ChannelCommand::Enable { ref account }
        } if account == "79d35835"
    ));

    let disable = Cli::try_parse_from(["dwo", "channel", "disable", "79d35835"]).unwrap();
    assert!(matches!(
        disable.command,
        Command::Channel {
            command: ChannelCommand::Disable { ref account }
        } if account == "79d35835"
    ));

    let set = Cli::try_parse_from([
        "dwo",
        "channel",
        "set",
        "79d35835",
        "--name",
        "工作号",
        "--notify",
        "true",
        "--streaming",
        "true",
        "--replay-turns",
        "3",
    ])
    .unwrap();
    assert!(matches!(
        set.command,
        Command::Channel {
            command: ChannelCommand::Set {
                ref target,
                name: Some(ref name),
                notify: Some(true),
                streaming: Some(true),
                replay_turns: Some(3),
                output_mode: None,
            }
        } if target == "79d35835" && name == "工作号"
    ));

    // 默认不传 --account，由服务端按会话来源自动路由。
    let send = Cli::try_parse_from(["dwo", "channel", "send", "--text", "done"]).unwrap();
    assert!(matches!(
        send.command,
        Command::Channel {
            command: ChannelCommand::Send {
                account: None,
                text: Some(ref text),
                file: None,
            }
        } if text == "done"
    ));

    let send_file =
        Cli::try_parse_from(["dwo", "channel", "send", "--file", "report.pdf"]).unwrap();
    assert!(matches!(
        send_file.command,
        Command::Channel {
            command: ChannelCommand::Send {
                account: None,
                text: None,
                file: Some(ref path),
            }
        } if path == &PathBuf::from("report.pdf")
    ));

    // 文字和文件必须二选一，且不再接受 --channel。
    assert!(Cli::try_parse_from(["dwo", "channel", "send", "--text", "x", "--file", "y"]).is_err());
    assert!(Cli::try_parse_from(["dwo", "channel", "send"]).is_err());
    assert!(
        Cli::try_parse_from(["dwo", "channel", "send", "--channel", "qq", "--text", "x"]).is_err()
    );

    let send_account = Cli::try_parse_from([
        "dwo",
        "channel",
        "send",
        "--account",
        "00000000-0000-4000-8000-000000000001",
        "--text",
        "hello",
    ])
    .unwrap();
    assert!(matches!(
        send_account.command,
        Command::Channel {
            command: ChannelCommand::Send {
                account: Some(ref id),
                text: Some(ref text),
                file: None,
            }
        } if id == "00000000-0000-4000-8000-000000000001" && text == "hello"
    ));
}

#[test]
fn parses_websocket_commands() {
    let enable = Cli::try_parse_from(["dwo", "websocket", "enable"]).unwrap();
    assert!(matches!(
        enable.command,
        Command::Websocket {
            command: WebsocketCommand::Enable
        }
    ));

    Cli::try_parse_from(["dwo", "websocket", "disable"]).unwrap();
    Cli::try_parse_from(["dwo", "websocket", "status"]).unwrap();
}

#[test]
fn parses_provider_and_skill_management_commands() {
    let list = Cli::try_parse_from(["dwo", "provider", "list"]).unwrap();
    assert!(matches!(
        list.command,
        Command::Provider {
            command: ProviderCommand::List
        }
    ));

    let set = Cli::try_parse_from([
        "dwo",
        "provider",
        "set",
        "my-gateway",
        "--name",
        "My Gateway",
        "--url",
        "https://gateway.example/v1",
        "--model",
        "GPT 6 Astra=openai/gpt-6-astra",
    ])
    .unwrap();
    assert!(matches!(
        set.command,
        Command::Provider {
            command: ProviderCommand::Set {
                provider: ref id,
                name: Some(ref name),
                ref models,
                ..
            }
        } if id == "my-gateway"
            && name == "My Gateway"
            && models == &["GPT 6 Astra=openai/gpt-6-astra"]
    ));

    let set_default = Cli::try_parse_from([
        "dwo",
        "provider",
        "default",
        "deepseek/deepseek-v4-pro",
        "--reasoning",
        "high",
    ])
    .unwrap();
    assert!(matches!(
        set_default.command,
        Command::Provider {
            command: ProviderCommand::Default {
                model: Some(ref model),
                reasoning: Some(ref reasoning),
                ..
            }
        } if model == "deepseek/deepseek-v4-pro" && reasoning == "high"
    ));

    let set_subagent =
        Cli::try_parse_from(["dwo", "provider", "default", "--subagent", "gateway/flash"]).unwrap();
    assert!(matches!(
        set_subagent.command,
        Command::Provider {
            command: ProviderCommand::Default {
                model: None,
                subagent: Some(ref subagent),
                ..
            }
        } if subagent == "gateway/flash"
    ));
    assert!(Cli::try_parse_from(["dwo", "provider", "set", "--model", "legacy/model"]).is_err());

    let discover = Cli::try_parse_from([
        "dwo",
        "provider",
        "discover",
        "my-gateway",
        "--url",
        "https://gateway.example/v1",
        "--api-key-env",
        "GW_KEY",
        "--apply",
        "--model",
        "ds-v4-pro",
        "--json",
    ])
    .unwrap();
    assert!(matches!(
        discover.command,
        Command::Provider {
            command: ProviderCommand::Discover {
                provider: ref id,
                url: Some(ref url),
                api_key_env: Some(ref env),
                apply: true,
                ref models,
                json: true,
                ..
            }
        } if id == "my-gateway"
            && url == "https://gateway.example/v1"
            && env == "GW_KEY"
            && models == &["ds-v4-pro"]
    ));

    let custom_models =
        provider_models_value(vec!["DS/ds-v4=deepseek/deepseek-v4-pro".to_string()]).unwrap();
    assert_eq!(custom_models["DS"]["modelId"], "ds-v4");
    assert_eq!(custom_models["DS"]["profile"], "deepseek/deepseek-v4-pro");

    let official_models =
        provider_models_value(vec!["DS=deepseek/deepseek-v4-pro".to_string()]).unwrap();
    assert_eq!(official_models["DS"]["modelId"], "deepseek-v4-pro");
    assert_eq!(official_models["DS"]["profile"], "deepseek/deepseek-v4-pro");

    let add = Cli::try_parse_from([
        "dwo",
        "skill",
        "add",
        "C:/skills/release-notes",
        "--name",
        "release-notes",
    ])
    .unwrap();
    assert!(matches!(
        add.command,
        Command::Skill {
            command: SkillCommand::Add { ref source, name: Some(ref name), reference: false }
        } if source == &PathBuf::from("C:/skills/release-notes") && name == "release-notes"
    ));

    let add_ref = Cli::try_parse_from(["dwo", "skill", "add", "C:/skills", "--reference"]).unwrap();
    assert!(matches!(
        add_ref.command,
        Command::Skill {
            command: SkillCommand::Add { ref source, name: None, reference: true }
        } if source == &PathBuf::from("C:/skills")
    ));

    let hook_list = Cli::try_parse_from(["dwo", "hook", "list", "--json"]).unwrap();
    assert!(matches!(
        hook_list.command,
        Command::Hook {
            command: HookCommand::List {
                cwd: None,
                json: true
            }
        }
    ));
    let hook_trust =
        Cli::try_parse_from(["dwo", "hook", "trust", "C:/repo/.agents/hooks.json"]).unwrap();
    assert!(matches!(
        hook_trust.command,
        Command::Hook {
            command: HookCommand::Trust { revoke: false, .. }
        }
    ));

    let remove = Cli::try_parse_from(["dwo", "skill", "remove", "release-notes"]).unwrap();
    assert!(matches!(
        remove.command,
        Command::Skill {
            command: SkillCommand::Remove { ref name }
        } if name == "release-notes"
    ));

    // 旧的复数命令不再存在。
    assert!(Cli::try_parse_from(["dwo", "skills", "list"]).is_err());
    assert!(Cli::try_parse_from(["dwo", "model", "list"]).is_err());
}

#[test]
fn reads_single_file_and_directory_skill_sources() {
    let root = tempfile::tempdir().unwrap();
    let file = root.path().join("release-notes.md");
    std::fs::write(&file, "Write release notes.").unwrap();
    let file_import = read_skill_import(&file, None).unwrap();
    assert_eq!(file_import.name, "release-notes");
    assert_eq!(file_import.files.len(), 1);
    assert_eq!(file_import.files[0].path, "SKILL.md");

    let directory = root.path().join("deploy");
    std::fs::create_dir_all(directory.join("references")).unwrap();
    std::fs::write(directory.join("SKILL.md"), "Deploy safely.").unwrap();
    std::fs::write(directory.join("references/example.txt"), "example").unwrap();
    let directory_import = read_skill_import(&directory, None).unwrap();
    assert_eq!(directory_import.name, "deploy");
    assert_eq!(
        directory_import
            .files
            .iter()
            .map(|file| file.path.as_str())
            .collect::<Vec<_>>(),
        ["SKILL.md", "references/example.txt"]
    );
}

#[test]
fn schedule_time_and_target_rules() {
    let now = chrono::DateTime::parse_from_rfc3339("2026-11-14T00:00:00Z")
        .unwrap()
        .with_timezone(&chrono::Utc);
    for (input, seconds) in [("1s", 1), ("30m", 1800), ("2h", 7200), ("1d", 86400)] {
        assert!(
            matches!(parse_schedule_when(Some(input),None,None,"UTC",now).unwrap(),ScheduleWhen::Once{at} if (at-now).num_seconds()==seconds)
        );
    }
    for input in ["0s", "-2h", "1w", "1.2h", "999999999999999d"] {
        assert!(parse_schedule_when(Some(input), None, None, "UTC", now).is_err());
    }
    let offset =
        parse_schedule_when(None, Some("2026-11-20T09:00:00+08:00"), None, "UTC", now).unwrap();
    let fixed = parse_schedule_when(None, Some("2026-11-20 09:00"), None, "+08:00", now).unwrap();
    assert_eq!(offset, fixed);
    assert!(
        parse_schedule_when(None, Some("2026-11-20 09:00"), None, "Asia/Shanghai", now).is_err()
    );
    assert!(parse_schedule_when(None, Some("2026-11-13 09:00"), None, "UTC", now).is_err());
    assert!(parse_schedule_when(None, None, Some("0 0 9 * * *"), "UTC", now).is_err());
    assert!(schedule_target(None, None, None).is_err());
    assert!(schedule_target(Some("self"), None, None).is_err());
    assert!(
        matches!(schedule_target(None,Some("session-caller"),None).unwrap(),ScheduleTarget::Session{session_id} if session_id=="session-caller")
    );
    let base = ["dwo", "schedule", "add", "test", "--prompt", "hello"];
    assert!(Cli::try_parse_from(base).is_err());
    assert!(Cli::try_parse_from(base.into_iter().chain(["--in", "30m"])).is_ok());
    assert!(
        Cli::try_parse_from(
            base.into_iter()
                .chain(["--in", "30m", "--at", "2026-11-20 09:00"])
        )
        .is_err()
    );
    assert!(
        Cli::try_parse_from(base.into_iter().chain([
            "--at",
            "2026-11-20 09:00",
            "--cron",
            "0 9 * * *"
        ]))
        .is_err()
    );
    assert!(
        Cli::try_parse_from(
            base.into_iter()
                .chain(["--in", "30m", "--cron", "0 9 * * *"])
        )
        .is_err()
    );
    assert!(Cli::try_parse_from(["dwo", "schedule", "remove", "test"]).is_err());
    assert!(Cli::try_parse_from(["dwo", "schedule", "enable", "test"]).is_err());
    assert!(Cli::try_parse_from(["dwo", "schedule", "history", "test", "--limit", "10"]).is_ok());
}

#[test]
fn parses_schedule_commands() {
    let run = Cli::try_parse_from(["dwo", "schedule", "run", "daily-report"]).unwrap();
    assert!(matches!(
        run.command,
        Command::Schedule {
            command: ScheduleCommand::Run {
                ref job,
                json: false,
                ..
            }
        } if job == "daily-report"
    ));

    let add = Cli::try_parse_from([
        "dwo",
        "schedule",
        "add",
        "daily-report",
        "--cron",
        "0 9 * * *",
        "--prompt",
        "summarize",
        "--to",
        "new",
    ])
    .unwrap();
    assert!(matches!(
        add.command,
        Command::Schedule {
            command: ScheduleCommand::Add {
                ref name,
                to: Some(_),
                ..
            }
        } if name == "daily-report"
    ));

    let add_full = Cli::try_parse_from([
        "dwo",
        "schedule",
        "add",
        "每日站会摘要",
        "--cron",
        "0 9 * * 1,3,5",
        "--prompt",
        "summarize",
        "--model",
        "deepseek/deepseek-flash",
        "--reasoning",
        "high",
        "--project",
        "dwo_desktop",
        "--section",
        "站会记录",
    ])
    .unwrap();
    assert!(matches!(
        add_full.command,
        Command::Schedule {
            command: ScheduleCommand::Add {
                ref name,
                ref model,
                ref reasoning,
                ref section,
                ref project,
                ..
            }
        } if name == "每日站会摘要"
            && model.as_deref() == Some("deepseek/deepseek-flash")
            && reasoning.as_deref() == Some("high")
            && section.as_deref() == Some("站会记录")
            && project.as_deref() == Some("dwo_desktop")
    ));

    let remove = Cli::try_parse_from(["dwo", "schedule", "delete", "daily-report"]).unwrap();
    assert!(matches!(
        remove.command,
        Command::Schedule {
            command: ScheduleCommand::Delete {
                ref job,
                all: false,
                yes: false,
                ..
            }
        } if job.as_deref() == Some("daily-report")
    ));
    // Schedule uses explicit pause/resume/delete commands.
    assert!(Cli::try_parse_from(["dwo", "schedule", "delete", "daily-report"]).is_ok());
    let global_list = Cli::try_parse_from(["dwo", "schedule", "list", "--global"]).unwrap();
    assert!(matches!(
        global_list.command,
        Command::Schedule {
            command: ScheduleCommand::List {
                all: false,
                global: true,
                ..
            }
        }
    ));

    let list_all = Cli::try_parse_from(["dwo", "schedule", "list", "--all"]).unwrap();
    assert!(matches!(
        list_all.command,
        Command::Schedule {
            command: ScheduleCommand::List {
                all: true,
                json: false,
                ..
            }
        }
    ));
    assert!(Cli::try_parse_from(["dwo", "schedule", "list", "--all", "--project", "p"]).is_err());
    assert!(Cli::try_parse_from(["dwo", "schedule", "list", "--all", "--global"]).is_err());

    let enable_all = Cli::try_parse_from(["dwo", "schedule", "resume", "--all"]).unwrap();
    assert!(matches!(
        enable_all.command,
        Command::Schedule {
            command: ScheduleCommand::Resume {
                job: None,
                all: true,
                ..
            }
        }
    ));
    assert!(Cli::try_parse_from(["dwo", "schedule", "resume"]).is_err());
    assert!(Cli::try_parse_from(["dwo", "schedule", "resume", "daily-report", "--all"]).is_err());

    let status = Cli::try_parse_from(["dwo", "session", "status", "session-1"]).unwrap();
    assert!(matches!(
        status.command,
        Command::Session {
            command: SessionCommand::Status { ref id, json: false }
        } if id.as_deref() == Some("session-1")
    ));
    assert!(Cli::try_parse_from(["dwo", "session", "status"]).is_ok());
}

#[test]
fn parses_prompt_file() {
    let from_file = Cli::try_parse_from([
        "dwo",
        "session",
        "prompt",
        "--prompt-file",
        "notes.md",
        "--to",
        "session-1",
    ])
    .unwrap();
    assert!(matches!(
        from_file.command,
        Command::Session {
            command: SessionCommand::Prompt {
                message: None,
                prompt_file: Some(ref path),
                to: Some(ref id),
                ..
            }
        } if path.to_str() == Some("notes.md") && id == "session-1"
    ));

    // MESSAGE 与 --prompt-file 互斥，必须显式报错而不是猜。
    assert!(
        Cli::try_parse_from([
            "dwo",
            "session",
            "prompt",
            "inline text",
            "--prompt-file",
            "notes.md",
        ])
        .is_err()
    );
}

#[test]
fn parses_session_persistent_without_consuming_prompt_text() {
    for (options, expected) in [
        (vec![], None),
        (vec!["--persistent"], Some(true)),
        (vec!["--persistent=off"], Some(false)),
    ] {
        let args = ["dwo", "session", "prompt"]
            .into_iter()
            .chain(options)
            .chain(["inspect"]);
        let cli = Cli::try_parse_from(args).unwrap();
        assert!(matches!(cli.command, Command::Session {
            command: SessionCommand::Prompt { persistent, message, .. }
        } if persistent == expected && message.as_deref() == Some("inspect")));
    }
    for (value, expected) in [("on", true), ("off", false)] {
        let cli =
            Cli::try_parse_from(["dwo", "session", "set", "id", "--persistent", value]).unwrap();
        assert!(matches!(cli.command, Command::Session {
            command: SessionCommand::Set { persistent: Some(on), .. }
        } if on == expected));
    }
    for value in ["", "sometimes"] {
        assert!(
            Cli::try_parse_from(["dwo", "session", "set", "id", "--persistent", value]).is_err()
        );
    }
}

#[test]
fn parses_subsession_commands() {
    let once = Cli::try_parse_from(["dwo", "session", "prompt", "inspect once", "--once"]).unwrap();
    assert!(matches!(
        once.command,
        Command::Session {
            command: SessionCommand::Prompt {
                once: true,
                to: None,
                from: None,
                ..
            }
        }
    ));

    // `keep` 不再存在：`--once` 跑完自动删，其余会话长存。
    assert!(Cli::try_parse_from(["dwo", "session", "keep", "session-child"]).is_err());

    let set = Cli::try_parse_from([
        "dwo",
        "session",
        "set",
        "session-child",
        "--title",
        "renamed",
        "--policy",
        "confirm",
        "--model",
        "deepseek/deepseek-v4-flash",
        "--reasoning",
        "low",
    ])
    .unwrap();
    assert!(matches!(
        set.command,
        Command::Session {
            command: SessionCommand::Set {
                ref id,
                ref title,
                ref policy,
                ref model,
                ref reasoning,
                ..
            }
        } if id.as_deref() == Some("session-child")
            && title.as_deref() == Some("renamed")
            && policy.as_deref() == Some("confirm")
            && model.as_deref() == Some("deepseek/deepseek-v4-flash")
            && reasoning.as_deref() == Some("low")
    ));
    assert!(Cli::try_parse_from(["dwo", "session", "set", "--title", "renamed"]).is_ok());

    let prompt = Cli::try_parse_from([
        "dwo",
        "session",
        "prompt",
        "inspect the failure",
        "--title",
        "inspector",
        "--policy",
        "confirm",
        "--model",
        "fast",
        "--reasoning",
        "high",
    ])
    .unwrap();
    assert!(matches!(
        prompt.command,
        Command::Session {
            command: SessionCommand::Prompt {
                ref message,
                ref title,
                ref policy,
                ref model,
                ref reasoning,
                to: None,
                ..
            }
        } if message.as_deref() == Some("inspect the failure")
            && title.as_deref() == Some("inspector")
            && policy.as_deref() == Some("confirm")
            && model.as_deref() == Some("fast")
            && reasoning.as_deref() == Some("high")
    ));

    let project_prompt = Cli::try_parse_from([
        "dwo",
        "session",
        "prompt",
        "work here",
        "--project",
        "project-1",
        "--section",
        "section-1",
    ])
    .unwrap();
    assert!(matches!(
        project_prompt.command,
        Command::Session {
            command: SessionCommand::Prompt {
                project: Some(ref project),
                section: Some(ref section),
                cwd: None,
                ..
            }
        } if project == "project-1" && section == "section-1"
    ));
    assert!(
        Cli::try_parse_from([
            "dwo",
            "session",
            "prompt",
            "invalid",
            "--project",
            "project-1",
            "--cwd",
            ".",
        ])
        .is_err()
    );

    let fork = Cli::try_parse_from(["dwo", "session", "fork", "--turn", "2"]).unwrap();
    assert!(matches!(
        fork.command,
        Command::Session {
            command: SessionCommand::Fork {
                id: None,
                turn: Some(2),
                turn_id: None,
            }
        }
    ));
    assert!(
        Cli::try_parse_from([
            "dwo",
            "session",
            "fork",
            "--turn",
            "2",
            "--turn-id",
            "turn-1",
        ])
        .is_err()
    );

    let fork = Cli::try_parse_from([
        "dwo",
        "session",
        "prompt",
        "try another approach",
        "--from",
        "session-child",
    ])
    .unwrap();
    assert!(matches!(
        fork.command,
        Command::Session {
            command: SessionCommand::Prompt {
                from: Some(ref id),
                to: None,
                once: false,
                ..
            }
        } if id == "session-child"
    ));
    assert!(
        Cli::try_parse_from([
            "dwo",
            "session",
            "prompt",
            "invalid",
            "--from",
            "session-a",
            "--to",
            "session-b",
        ])
        .is_err()
    );
    assert!(Cli::try_parse_from(["dwo", "config-show"]).is_ok());
}

#[test]
fn parses_project_commands() {
    let project = Cli::try_parse_from([
        "dwo",
        "project",
        "create",
        "--project",
        "DwoAgent",
        "--cwd",
        "C:/repo",
    ])
    .unwrap();
    assert!(matches!(
        project.command,
        Command::Project {
            command: ProjectCommand::Create {
                project: Some(ref name),
                section: None,
                ..
            }
        } if name == "DwoAgent"
    ));

    let section = Cli::try_parse_from([
        "dwo",
        "project",
        "create",
        "--project",
        "DwoAgent",
        "--section",
        "Planning",
    ])
    .unwrap();
    assert!(matches!(
        section.command,
        Command::Project {
            command: ProjectCommand::Create {
                project: Some(_),
                section: Some(ref name),
                ..
            }
        } if name == "Planning"
    ));

    let rename = Cli::try_parse_from([
        "dwo",
        "project",
        "update",
        "Renamed",
        "--project",
        "project-1",
    ])
    .unwrap();
    assert!(matches!(
        rename.command,
        Command::Project {
            command: ProjectCommand::Update {
                ref name,
                project: Some(ref id),
                ..
            }
        } if name == "Renamed" && id == "project-1"
    ));

    let relocate = Cli::try_parse_from([
        "dwo",
        "project",
        "update",
        "Renamed",
        "--project",
        "project-1",
        "--cwd",
        "C:/repo",
    ])
    .unwrap();
    assert!(matches!(
        relocate.command,
        Command::Project {
            command: ProjectCommand::Update {
                cwd: Some(ref pwd),
                ..
            }
        } if pwd == std::path::Path::new("C:/repo")
    ));
    assert!(
        Cli::try_parse_from([
            "dwo",
            "project",
            "update",
            "Renamed",
            "--section",
            "section-1",
            "--cwd",
            "C:/repo",
        ])
        .is_err()
    );
}

#[test]
fn session_id_falls_back_to_the_agent_terminal_environment() {
    assert_eq!(
        resolve_session_id_with(None, Some("  session-from-env  ".to_string())).unwrap(),
        "session-from-env"
    );
    assert_eq!(
        resolve_session_id_with(Some("explicit".to_string()), Some("env".to_string())).unwrap(),
        "explicit"
    );
    assert!(resolve_session_id_with(None, Some("  ".to_string())).is_err());
    assert!(resolve_session_id_with(None, None).is_err());
}

#[test]
fn schedule_job_scope_is_resolved_by_unique_name() {
    let (project, work) = pick_schedule_job_scope(
        "job",
        vec![("Project".to_string(), Some("project-1".to_string()))],
    )
    .unwrap();
    assert_eq!(project.as_deref(), Some("project-1"));
    assert!(!work);

    let (project, work) =
        pick_schedule_job_scope("job", vec![("global".to_string(), None)]).unwrap();
    assert!(project.is_none());
    assert!(work);

    assert!(pick_schedule_job_scope("job", Vec::new()).is_err());
    let error = pick_schedule_job_scope(
        "job",
        vec![
            ("A".to_string(), Some("a".to_string())),
            ("B".to_string(), Some("b".to_string())),
        ],
    )
    .unwrap_err();
    assert!(
        error
            .to_string()
            .contains("multiple schedule jobs named job")
    );
}

#[test]
fn daemon_startup_log_lives_next_to_the_structured_logs() {
    let profile = Path::new("/tmp/profile");
    assert_eq!(
        daemon_startup_log(profile),
        profile.join("logs").join(dwo_platform::DAEMON_LOG_FILE)
    );
}

#[test]
fn log_tail_keeps_only_the_end_of_the_file() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("daemon.log");
    std::fs::write(&path, "one\ntwo\nthree\n").unwrap();
    assert_eq!(log_tail(&path, 1024), "one\ntwo\nthree");
    assert!(log_tail(&directory.path().join("missing.log"), 1024).is_empty());

    std::fs::write(&path, format!("{}\nlast line\n", "x".repeat(256))).unwrap();
    assert_eq!(log_tail(&path, 32), "last line");
}

#[test]
fn startup_failure_points_at_the_log_and_its_tail() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("daemon.log");
    std::fs::write(&path, "booting\nfatal: profile is broken\n").unwrap();
    let message = daemon_exited_before_ready("exit status: 1", &path);
    assert!(message.contains("exit status: 1"), "{message}");
    assert!(message.contains(&path.display().to_string()), "{message}");
    assert!(message.contains("fatal: profile is broken"), "{message}");
}

#[test]
fn daemon_status_must_belong_to_the_requested_profile() {
    let directory = tempfile::tempdir().unwrap();
    let profile = directory.path().join("profile");
    std::fs::create_dir_all(&profile).unwrap();
    let canonical = std::fs::canonicalize(&profile).unwrap();

    assert!(daemon_serves_profile(
        &json!({"profileRoot": canonical.to_string_lossy()}),
        &profile
    ));
    assert!(!daemon_serves_profile(
        &json!({"profileRoot": directory.path().join("other").to_string_lossy()}),
        &profile
    ));
    // Daemons that do not report a profile are not rejected.
    assert!(daemon_serves_profile(&json!({"healthy": true}), &profile));

    let error = ensure_daemon_serves_profile(
        &json!({"profileRoot": directory.path().join("other").to_string_lossy()}),
        &profile,
    )
    .unwrap_err();
    assert!(error.to_string().contains("different profile"), "{error}");
}

#[tokio::test]
async fn stopping_waits_for_the_instance_lock_to_be_released() {
    let polls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let counter = polls.clone();
    wait_for_lock_release(
        || counter.fetch_add(1, std::sync::atomic::Ordering::SeqCst) < 2,
        Duration::from_secs(5),
    )
    .await
    .unwrap();
    // Two polls still see the lock, the third one reports it released.
    assert_eq!(polls.load(std::sync::atomic::Ordering::SeqCst), 3);
}

#[tokio::test]
async fn stopping_reports_a_lock_that_never_clears() {
    let error = wait_for_lock_release(|| true, Duration::from_millis(50))
        .await
        .unwrap_err();
    assert!(
        error.to_string().contains("did not stop within 50ms"),
        "{error}"
    );
}

#[cfg(unix)]
#[test]
fn detached_daemon_runs_in_its_own_session() {
    let mut command = ProcessCommand::new("sh");
    command
        .arg("-c")
        .arg("sleep 30")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    detach_from_controlling_terminal(&mut command);
    let mut child = command.spawn().unwrap();
    let pid = child.id() as libc::pid_t;

    // The parent can observe the child before `pre_exec` runs, so wait for
    // `setsid` instead of assuming that it already happened.
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    loop {
        // SAFETY: getsid only inspects kernel process metadata.
        let session = unsafe { libc::getsid(pid) };
        if session == pid {
            break;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "the daemon never created its own session (getsid={session})"
        );
        std::thread::sleep(Duration::from_millis(10));
    }
    // SAFETY: getpgid and getsid only inspect kernel process metadata.
    let group = unsafe { libc::getpgid(pid) };
    assert_eq!(group, pid, "setsid must also create a new process group");
    assert_ne!(
        unsafe { libc::getsid(0) },
        pid,
        "the daemon must not stay in the caller's session"
    );

    // The child leads its own session, so this reaps `sleep` as well.
    // SAFETY: SIGKILL to the process group led by the child just spawned.
    unsafe { libc::kill(-pid, libc::SIGKILL) };
    let _ = child.wait();
}

#[test]
fn prepend_dir_to_path_deduplicates_and_falls_back_when_empty() {
    let dir = Path::new("/opt/dwo/backend");
    let inherited =
        std::env::join_paths([Path::new("/usr/bin"), dir, Path::new("/usr/local/bin")]).unwrap();
    let merged = prepend_dir_to_path(dir, Some(inherited.as_os_str())).unwrap();
    let entries: Vec<PathBuf> = std::env::split_paths(&merged).collect();
    assert_eq!(
        entries,
        vec![
            PathBuf::from("/opt/dwo/backend"),
            PathBuf::from("/usr/bin"),
            PathBuf::from("/usr/local/bin"),
        ]
    );

    let fallback = prepend_dir_to_path(dir, None).unwrap();
    let fallback_entries: Vec<PathBuf> = std::env::split_paths(&fallback).collect();
    assert_eq!(
        fallback_entries,
        vec![
            PathBuf::from("/opt/dwo/backend"),
            PathBuf::from("/usr/local/bin"),
            PathBuf::from("/usr/bin"),
            PathBuf::from("/bin"),
        ]
    );
}

#[test]
fn watch_entries_extracts_content_blocks_and_renders_timestamp_and_reasoning() {
    let view = json!({
        "transcript": [
            {
                "recorded_at_ms": 1_700_000_000_000u64,
                "payload": {
                    "kind": "user_prompt_submitted",
                    "content": [
                        {"type": "text", "text": "first line"},
                        {"type": "image", "mimeType": "image/png", "data": "AA=="},
                        {"type": "text", "text": "second line"}
                    ]
                }
            },
            {
                "recorded_at_ms": 1_700_000_005_000u64,
                "payload": {
                    "kind": "assistant_completed",
                    "content": "final answer",
                    "reasoning": "step-by-step thought"
                }
            },
            {
                "recorded_at_ms": 1_700_000_009_000u64,
                "payload": {
                    "kind": "assistant_interrupted",
                    "content": "partial",
                    "reasoning": "partial thought",
                    "error_kind": "cancelled"
                }
            }
        ]
    });

    let entries = watch_entries(&view);
    assert_eq!(entries.len(), 3);
    assert_eq!(entries[0]["kind"], "user");
    assert_eq!(entries[0]["at"], 1_700_000_000_000u64);
    assert_eq!(entries[0]["text"], "first line\nsecond line");

    let user_text = render_watch_entry(&entries[0]);
    assert!(user_text.starts_with("[user] 2023-11-14T22:13:20"));
    assert!(user_text.contains("first line\nsecond line"));

    let assistant_text = render_watch_entry(&entries[1]);
    assert!(assistant_text.starts_with("[assistant] 2023-11-14T22:13:25"));
    assert!(assistant_text.contains("[reasoning]\nstep-by-step thought\n"));
    assert!(assistant_text.contains("final answer\n"));

    let interrupted_text = render_watch_entry(&entries[2]);
    assert!(interrupted_text.starts_with("[interrupted] 2023-11-14T22:13:29"));
    assert!(interrupted_text.contains("[reasoning]\npartial thought\n"));
    assert!(interrupted_text.contains("partial\n"));
    assert!(interrupted_text.contains("[error] cancelled\n"));
}
