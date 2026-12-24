use crate::*;

pub(crate) async fn run_project(command: ProjectCommand) -> Result<()> {
    match command {
        ProjectCommand::List => {
            let value = ipc::request("project.list", json!({})).await?;
            render::write_value(&value)
        }
        ProjectCommand::Status { project } => {
            let id = resolve_project_id(&project).await?;
            let value = ipc::request("project.get", json!({"projectId": id})).await?;
            render::write_value(&value)
        }
        ProjectCommand::Create {
            project,
            section,
            cwd,
        } => match (project, section) {
            (Some(project), None) => {
                let pwd = match cwd {
                    Some(cwd) => cwd,
                    None => std::env::current_dir()?,
                };
                let value =
                    ipc::request("project.add", json!({"name": project, "pwd": pwd})).await?;
                render::write_value(&value)
            }
            (Some(project), Some(section)) => {
                let project_id = resolve_project_id(&project).await?;
                let value = ipc::request(
                    "project.section.add",
                    json!({"projectId": project_id, "name": section}),
                )
                .await?;
                render::write_value(&value)
            }
            (None, Some(_)) => bail!("--section requires --project <project>"),
            (None, None) => bail!("specify --project <name> (and optionally --section <name>)"),
        },
        ProjectCommand::Update {
            name,
            project,
            section,
            cwd,
        } => match (project, section) {
            (Some(project), None) => {
                let project_id = resolve_project_id(&project).await?;
                let value = ipc::request(
                    "project.set",
                    json!({"projectId": project_id, "name": name, "pwd": cwd}),
                )
                .await?;
                render::write_value(&value)
            }
            (None, Some(section)) => {
                let project_id = project_of_section(&section).await?;
                let value = ipc::request(
                    "project.section.set",
                    json!({"projectId": project_id, "sectionId": section, "name": name}),
                )
                .await?;
                render::write_value(&value)
            }
            (None, None) => bail!("specify --project <id> or --section <id>"),
            (Some(_), Some(_)) => bail!("--project and --section cannot be combined"),
        },
        ProjectCommand::Archive { project } => {
            let id = resolve_project_id(&project).await?;
            let value = ipc::request("project.del", json!({"projectId": id})).await?;
            render::write_value(&value)
        }
    }
}

/// 找到某个 section 所属的 project id。
pub(crate) async fn project_of_section(section_id: &str) -> Result<String> {
    let value = ipc::request("project.list", json!({})).await?;
    let projects: Vec<Value> = serde_json::from_value(value)?;
    for project in projects {
        let Some(id) = project["id"].as_str() else {
            continue;
        };
        let hit = project["sections"].as_array().is_some_and(|sections| {
            sections
                .iter()
                .any(|s| s["id"].as_str() == Some(section_id))
        });
        if hit {
            return Ok(id.to_string());
        }
    }
    bail!("unknown section: {section_id}")
}

pub(crate) async fn permission(
    session_id: String,
    endpoint_id: String,
    request_id: String,
    allowed: bool,
    reason: Option<String>,
) -> Result<()> {
    ipc::request(
        "session.respond",
        json!({
            "kind": "permission",
            "sessionId": session_id,
            "endpointId": endpoint_id,
            "requestId": request_id,
            "allowed": allowed,
            "reason": reason,
        }),
    )
    .await?;
    output::line(format_args!("Permission resolved"))?;
    Ok(())
}

pub(crate) async fn run_channel(command: ChannelCommand) -> Result<()> {
    match command {
        ChannelCommand::List {
            channel,
            enabled,
            disabled,
        } => {
            let value = ipc::request("channel.list", json!({})).await?;
            let filter_channel = channel.map(ChannelArg::kind).map(ChannelKind::as_str);
            let mut accounts = Vec::new();
            for item in value.as_array().into_iter().flatten() {
                let Some(name) = item["name"].as_str() else {
                    continue;
                };
                if let Some(expected) = filter_channel
                    && name != expected
                {
                    continue;
                }
                for account in item["accounts"].as_array().into_iter().flatten() {
                    let is_enabled = account["enabled"].as_bool().unwrap_or(true);
                    if (enabled && !is_enabled) || (disabled && is_enabled) {
                        continue;
                    }
                    let mut entry = account.clone();
                    if let Some(obj) = entry.as_object_mut() {
                        obj.insert("channel".to_string(), json!(name));
                    }
                    accounts.push(entry);
                }
            }
            render::write_value(&Value::Array(accounts))?;
        }
        ChannelCommand::Status { target } => {
            let params = if let Some(kind) = ChannelKind::parse(target.trim()) {
                json!({"channel": kind.as_str()})
            } else {
                json!({"accountId": target.trim()})
            };
            let value = ipc::request("channel.get", params).await?;
            render::write_value(&value)?;
        }
        ChannelCommand::Bind {
            channel,
            token_stdin,
        } => {
            let kind = channel.kind();
            anyhow::ensure!(
                !token_stdin || kind == ChannelKind::Discord,
                "--token-stdin is only supported for Discord"
            );
            if token_stdin {
                let mut token = String::new();
                std::io::stdin()
                    .read_line(&mut token)
                    .context("read Discord Bot Token from stdin")?;
                ipc::request(
                    "channel.set",
                    json!({"channel": "discord", "credentials": {"token": token.trim()}}),
                )
                .await?;
            }
            match kind {
                ChannelKind::Weixin => bind_weixin().await?,
                ChannelKind::Telegram => bind_telegram().await?,
                ChannelKind::Feishu => bind_feishu().await?,
                ChannelKind::Qq | ChannelKind::Discord | ChannelKind::Wecom => {
                    bind_platform(kind).await?
                }
            }
        }
        ChannelCommand::Unbind { account } => {
            let value = ipc::request("channel.account.del", json!({"accountId": account})).await?;
            render::write_value(&value)?;
        }
        ChannelCommand::Enable { account } => {
            let value = ipc::request(
                "channel.account.set",
                json!({"accountId": account, "enabled": true}),
            )
            .await?;
            render::write_value(&value)?;
        }
        ChannelCommand::Disable { account } => {
            let value = ipc::request(
                "channel.account.set",
                json!({"accountId": account, "enabled": false}),
            )
            .await?;
            render::write_value(&value)?;
        }
        ChannelCommand::Set {
            target,
            name,
            notify,
            streaming,
            replay_turns,
            output_mode,
        } => {
            let has_account_opts = name.is_some() || notify.is_some();
            let has_channel_opts =
                streaming.is_some() || replay_turns.is_some() || output_mode.is_some();
            anyhow::ensure!(
                has_account_opts || has_channel_opts,
                "specify at least one of --name, --notify, --streaming, --replay-turns, or --output-mode"
            );
            let mut config_patch = serde_json::Map::new();
            if let Some(streaming) = streaming {
                config_patch.insert("streaming".to_string(), json!(streaming));
            }
            if let Some(replay_turns) = replay_turns {
                config_patch.insert("replayTurns".to_string(), json!(replay_turns));
            }
            if let Some(output_mode) = output_mode {
                config_patch.insert("outputMode".to_string(), json!(output_mode));
            }
            if let Some(kind) = ChannelKind::parse(target.trim()) {
                anyhow::ensure!(
                    !has_account_opts,
                    "--name and --notify apply to a specific account; pass <account_id> instead of '{}'",
                    kind.as_str()
                );
                let value = ipc::request(
                    "channel.set",
                    json!({"channel": kind.as_str(), "config": Value::Object(config_patch)}),
                )
                .await?;
                render::write_value(&value)?;
            } else {
                let target = target.trim();
                let mut channel_name = None;
                if has_account_opts {
                    let mut params = serde_json::Map::new();
                    params.insert("accountId".to_string(), json!(target));
                    if let Some(name) = name {
                        params.insert("name".to_string(), json!(name));
                    }
                    if let Some(notify) = notify {
                        params.insert("notify".to_string(), json!(notify));
                    }
                    let updated =
                        ipc::request("channel.account.set", Value::Object(params)).await?;
                    channel_name = updated["channel"].as_str().map(str::to_string);
                }
                if has_channel_opts {
                    let channel = match channel_name {
                        Some(name) => name,
                        None => {
                            let info =
                                ipc::request("channel.get", json!({"accountId": target})).await?;
                            info["channel"]
                                .as_str()
                                .context("daemon omitted channel for account")?
                                .to_string()
                        }
                    };
                    ipc::request(
                        "channel.set",
                        json!({"channel": channel, "config": Value::Object(config_patch)}),
                    )
                    .await?;
                }
                let value = ipc::request("channel.get", json!({"accountId": target})).await?;
                render::write_value(&value)?;
            }
        }
        ChannelCommand::Send {
            account,
            text,
            file,
        } => {
            let mut params = serde_json::Map::new();
            if let Some(account) = account {
                params.insert("accountId".to_string(), json!(account));
            }
            match (text, file) {
                (Some(text), None) => {
                    params.insert("text".to_string(), json!(text));
                }
                (None, Some(path)) => {
                    params.insert("path".to_string(), json!(path));
                }
                _ => bail!("pass exactly one of --text or --file"),
            }
            let value = ipc::request("channel.send", Value::Object(params)).await?;
            render::write_value(&value)?;
        }
    }
    Ok(())
}

pub(crate) async fn run_websocket(command: WebsocketCommand) -> Result<()> {
    let (method, params) = match command {
        WebsocketCommand::Status => ("websocket.get", json!({})),
        WebsocketCommand::Enable => ("websocket.set", json!({"enabled": true})),
        WebsocketCommand::Disable => ("websocket.set", json!({"enabled": false})),
    };
    let value = ipc::request(method, params).await?;
    if matches!(command, WebsocketCommand::Status) {
        render::write_websocket_status(&value)?;
    } else {
        render::write_value(&value)?;
    }
    Ok(())
}

pub(crate) async fn bind_weixin() -> Result<()> {
    let start = ipc::request("channel.bind.begin", json!({"channel": "weixin"})).await?;
    let binding_id = start["binding_id"]
        .as_str()
        .context("daemon omitted binding_id")?;
    let qrcode = start["qrcode"].as_str().context("daemon omitted qrcode")?;
    output::line(format_args!("Scan this QR code with Weixin:\n"))?;
    let rendered_qr = qr2term::generate_qr_string(qrcode).unwrap_or_else(|_| qrcode.to_string());
    output::line(format_args!("{rendered_qr}"))?;
    let mut verify_code: Option<String> = None;
    loop {
        tokio::time::sleep(dwo_protocol::BIND_POLL_INTERVAL).await;
        let progress = ipc::request(
            "channel.bind.poll",
            json!({"channel": "weixin", "bindingId": binding_id, "verifyCode": verify_code.take()}),
        )
        .await?;
        let progress: ChannelBindingProgress = serde_json::from_value(progress)?;
        match progress {
            ChannelBindingProgress::Waiting => {}
            ChannelBindingProgress::Scanned => {
                output::line(format_args!("Scanned; confirm on your phone"))?;
            }
            ChannelBindingProgress::Confirmed { channel } => {
                output::line(format_args!("Channel {} connected", channel.name))?;
                break;
            }
            ChannelBindingProgress::NeedVerifyCode => {
                output::line(format_args!(
                    "Enter the verification code shown on your phone:"
                ))?;
                let mut code = String::new();
                std::io::stdin().read_line(&mut code)?;
                verify_code = Some(code.trim().to_string());
            }
            ChannelBindingProgress::Expired => bail!("QR code expired"),
            ChannelBindingProgress::Failed { message } => bail!(message),
        }
    }
    Ok(())
}

pub(crate) async fn bind_telegram() -> Result<()> {
    let start = ipc::request("channel.bind.begin", json!({"channel": "telegram"})).await?;
    let binding_id = start["binding_id"]
        .as_str()
        .context("daemon omitted binding_id")?;
    let code = start["code"].as_str().context("daemon omitted bind code")?;
    let bot_username = start["bot_username"]
        .as_str()
        .context("daemon omitted bot_username")?;
    output::line(format_args!(
        "Open @{bot_username} in Telegram and send this private message:\n"
    ))?;
    output::line(format_args!("/bind {code}\n"))?;
    output::line(format_args!("Waiting for Telegram binding confirmation..."))?;
    loop {
        tokio::time::sleep(dwo_protocol::BIND_POLL_INTERVAL).await;
        let progress = ipc::request(
            "channel.bind.poll",
            json!({"channel": "telegram", "bindingId": binding_id}),
        )
        .await?;
        match serde_json::from_value::<ChannelBindingProgress>(progress)? {
            ChannelBindingProgress::Waiting
            | ChannelBindingProgress::Scanned
            | ChannelBindingProgress::NeedVerifyCode => {}
            ChannelBindingProgress::Confirmed { channel } => {
                output::line(format_args!("Channel {} connected", channel.name))?;
                break;
            }
            ChannelBindingProgress::Expired => bail!("Telegram binding code expired"),
            ChannelBindingProgress::Failed { message } => bail!(message),
        }
    }
    Ok(())
}

pub(crate) async fn bind_feishu() -> Result<()> {
    let start = ipc::request("channel.bind.begin", json!({"channel": "feishu"})).await?;
    let binding_id = start["binding_id"]
        .as_str()
        .context("daemon omitted binding_id")?;
    let code = start["code"].as_str().context("daemon omitted bind code")?;
    output::line(format_args!(
        "Open the application bot in Feishu and send this private message:\n"
    ))?;
    output::line(format_args!("/bind {code}\n"))?;
    output::line(format_args!("Waiting for Feishu binding confirmation..."))?;
    loop {
        tokio::time::sleep(dwo_protocol::BIND_POLL_INTERVAL).await;
        let progress = ipc::request(
            "channel.bind.poll",
            json!({"channel": "feishu", "bindingId": binding_id}),
        )
        .await?;
        match serde_json::from_value::<ChannelBindingProgress>(progress)? {
            ChannelBindingProgress::Waiting
            | ChannelBindingProgress::Scanned
            | ChannelBindingProgress::NeedVerifyCode => {}
            ChannelBindingProgress::Confirmed { channel } => {
                output::line(format_args!("Channel {} connected", channel.name))?;
                break;
            }
            ChannelBindingProgress::Expired => bail!("Feishu binding code expired"),
            ChannelBindingProgress::Failed { message } => bail!(message),
        }
    }
    Ok(())
}

pub(crate) async fn bind_platform(kind: ChannelKind) -> Result<()> {
    let name = kind.display_name();
    let start = ipc::request("channel.bind.begin", json!({"channel": kind.as_str()})).await?;
    let binding_id = start["binding_id"]
        .as_str()
        .context("daemon omitted binding_id")?;
    if matches!(kind, ChannelKind::Qq | ChannelKind::Wecom) {
        let qrcode = start["qrcode"].as_str().context("daemon omitted qrcode")?;
        output::line(format_args!("Scan this QR code with {name}:\n"))?;
        let rendered_qr =
            qr2term::generate_qr_string(qrcode).unwrap_or_else(|_| qrcode.to_string());
        output::line(format_args!("{rendered_qr}"))?;
    }
    if matches!(kind, ChannelKind::Discord | ChannelKind::Wecom) {
        let code = start["code"]
            .as_str()
            .context("daemon omitted pairing code")?;
        let bot = start["bot_username"]
            .as_str()
            .unwrap_or("the robot you just authorized");
        output::line(format_args!(
            "Send `/bind {code}` in a private chat with {bot} in {name}."
        ))?;
    }
    output::line(format_args!("Waiting for {name} binding confirmation..."))?;
    loop {
        tokio::time::sleep(dwo_protocol::BIND_POLL_INTERVAL).await;
        let progress = ipc::request(
            "channel.bind.poll",
            json!({"channel": kind.as_str(), "bindingId": binding_id}),
        )
        .await?;
        match serde_json::from_value::<ChannelBindingProgress>(progress)? {
            ChannelBindingProgress::Waiting | ChannelBindingProgress::Scanned => {}
            ChannelBindingProgress::Confirmed { channel } => {
                output::line(format_args!("Channel {} connected", channel.name))?;
                break;
            }
            ChannelBindingProgress::Expired => bail!("{name} pairing expired"),
            ChannelBindingProgress::Failed { message } => bail!(message),
            ChannelBindingProgress::NeedVerifyCode => {
                bail!("unexpected {name} verification request")
            }
        }
    }
    Ok(())
}
