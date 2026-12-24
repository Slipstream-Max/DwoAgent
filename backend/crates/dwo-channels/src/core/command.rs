use anyhow::{Context, Result, bail};

use crate::{ChannelKind, ChannelLanguage};

#[derive(Debug)]
pub enum ChannelCommand {
    Help,
    Name {
        text: String,
    },
    List {
        scope: Option<String>,
        page: Option<usize>,
    },
    New {
        project: Option<String>,
        section: Option<String>,
    },
    Fork {
        turn: Option<u32>,
    },
    Use {
        session: Option<String>,
        number: Option<usize>,
    },
    Status,
    Watch {
        count: Option<usize>,
    },
    Cancel,
    Compact,
    Resume,
    Model {
        name: Option<String>,
    },
    Think {
        level: Option<String>,
    },
    Skill,
    Policy {
        mode: Option<String>,
    },
    Allow {
        id: Option<String>,
    },
    Deny {
        id: Option<String>,
    },
}

struct CommandMeta {
    name: &'static str,
    usage: &'static str,
    about: &'static str,
}

const COMMANDS: &[CommandMeta] = &[
    CommandMeta {
        name: "help",
        usage: "/help",
        about: "Display this command list.",
    },
    CommandMeta {
        name: "name",
        usage: "/name <NAME>",
        about: "Set this channel account's display name: /name <name>.",
    },
    CommandMeta {
        name: "list",
        usage: "/list [PROJECT_OR_PAGE] [PAGE]",
        about: "List every Inbox or project session (sub-sessions included, archived excluded), with optional page number.",
    },
    CommandMeta {
        name: "new",
        usage: "/new [PROJECT] [SECTION]",
        about: "Create and select a session.",
    },
    CommandMeta {
        name: "fork",
        usage: "/fork [TURN]",
        about: "Branch the selected session, optionally after a 1-based turn.",
    },
    CommandMeta {
        name: "use",
        usage: "/use [SESSION] [NUMBER]",
        about: "Select by number or short ID and replay recent turns; bare /use lists sessions.",
    },
    CommandMeta {
        name: "status",
        usage: "/status",
        about: "Show the selected session state.",
    },
    CommandMeta {
        name: "watch",
        usage: "/watch [COUNT]",
        about: "Show recent reasoning and replies since the last prompt.",
    },
    CommandMeta {
        name: "cancel",
        usage: "/cancel",
        about: "Cancel the active turn.",
    },
    CommandMeta {
        name: "compact",
        usage: "/compact",
        about: "Compact the selected session context.",
    },
    CommandMeta {
        name: "resume",
        usage: "/resume",
        about: "Continue the selected session when it is idle.",
    },
    CommandMeta {
        name: "model",
        usage: "/model [NAME]",
        about: "List available models or change the selected session model.",
    },
    CommandMeta {
        name: "think",
        usage: "/think [LEVEL|off]",
        about: "List supported reasoning efforts or change the current effort.",
    },
    CommandMeta {
        name: "skill",
        usage: "/skill",
        about: "List skills; use /skill <name> [prompt] to run one.",
    },
    CommandMeta {
        name: "policy",
        usage: "/policy [full_access|confirm]",
        about: "Show or change the tool permission policy.",
    },
    CommandMeta {
        name: "allow",
        usage: "/allow [SESSION|ID]",
        about: "Allow the current or specified permission request.",
    },
    CommandMeta {
        name: "deny",
        usage: "/deny [SESSION|ID]",
        about: "Deny the current or specified permission request.",
    },
];

fn usage_error(cmd: &str, detail: impl std::fmt::Display) -> anyhow::Error {
    let usage = COMMANDS
        .iter()
        .find(|m| m.name == cmd)
        .map(|m| m.usage)
        .unwrap_or("/help");
    anyhow::anyhow!("{detail}\n\nUsage: {usage}")
}

fn ensure_no_args(cmd: &str, args: &[String]) -> Result<()> {
    if let Some(extra) = args.first() {
        return Err(usage_error(cmd, format!("unexpected argument '{extra}'")));
    }
    Ok(())
}

fn optional_single_arg(cmd: &str, args: &[String]) -> Result<Option<String>> {
    match args {
        [] => Ok(None),
        [one] => Ok(Some(one.clone())),
        [_, extra, ..] => Err(usage_error(cmd, format!("unexpected argument '{extra}'"))),
    }
}

pub fn parse_command(input: &str) -> Result<ChannelCommand> {
    // Display names are free-text bodies, not shell arguments.
    let input = input.trim_start();
    let end = input.find(char::is_whitespace).unwrap_or(input.len());
    let head = input[..end].strip_prefix('/').unwrap_or(&input[..end]);
    if head.split('@').next() == Some("name") {
        let text = input[end..].trim();
        anyhow::ensure!(!text.is_empty(), "Usage: /name <name>");
        return Ok(ChannelCommand::Name {
            text: text.to_string(),
        });
    }
    let tokens = split_command_line(input)?;
    let first = tokens.first().context("command is required")?;
    let normalized = first.strip_prefix('/').unwrap_or(first.as_str());
    let name = normalized
        .split_once('@')
        .map(|(cmd, _)| cmd)
        .unwrap_or(normalized);
    let args = &tokens[1..];
    match name {
        "help" => {
            ensure_no_args("help", args)?;
            Ok(ChannelCommand::Help)
        }
        "status" => {
            ensure_no_args("status", args)?;
            Ok(ChannelCommand::Status)
        }
        "cancel" => {
            ensure_no_args("cancel", args)?;
            Ok(ChannelCommand::Cancel)
        }
        "compact" => {
            ensure_no_args("compact", args)?;
            Ok(ChannelCommand::Compact)
        }
        "resume" => {
            ensure_no_args("resume", args)?;
            Ok(ChannelCommand::Resume)
        }
        "skill" => {
            ensure_no_args("skill", args)?;
            Ok(ChannelCommand::Skill)
        }
        "list" => match args {
            [] => Ok(ChannelCommand::List {
                scope: None,
                page: None,
            }),
            [scope] => Ok(ChannelCommand::List {
                scope: Some(scope.clone()),
                page: None,
            }),
            [scope, page] => {
                let page = page
                    .parse::<usize>()
                    .map_err(|_| usage_error("list", format!("invalid page number '{page}'")))?;
                Ok(ChannelCommand::List {
                    scope: Some(scope.clone()),
                    page: Some(page),
                })
            }
            [_, _, extra, ..] => Err(usage_error(
                "list",
                format!("unexpected argument '{extra}'"),
            )),
        },
        "new" => match args {
            [] => Ok(ChannelCommand::New {
                project: None,
                section: None,
            }),
            [project] => Ok(ChannelCommand::New {
                project: Some(project.clone()),
                section: None,
            }),
            [project, section] => Ok(ChannelCommand::New {
                project: Some(project.clone()),
                section: Some(section.clone()),
            }),
            [_, _, extra, ..] => Err(usage_error("new", format!("unexpected argument '{extra}'"))),
        },
        "fork" => {
            let turn = optional_single_arg("fork", args)?
                .map(|raw| {
                    raw.parse::<u32>()
                        .map_err(|_| usage_error("fork", format!("invalid turn number '{raw}'")))
                })
                .transpose()?;
            Ok(ChannelCommand::Fork { turn })
        }
        "use" => match args {
            [] => Ok(ChannelCommand::Use {
                session: None,
                number: None,
            }),
            [session] => Ok(ChannelCommand::Use {
                session: Some(session.clone()),
                number: None,
            }),
            [session, number] => {
                let number = number.parse::<usize>().map_err(|_| {
                    usage_error("use", format!("invalid session number '{number}'"))
                })?;
                Ok(ChannelCommand::Use {
                    session: Some(session.clone()),
                    number: Some(number),
                })
            }
            [_, _, extra, ..] => Err(usage_error("use", format!("unexpected argument '{extra}'"))),
        },
        "watch" => {
            let count = optional_single_arg("watch", args)?
                .map(|raw| {
                    raw.parse::<usize>()
                        .map_err(|_| usage_error("watch", format!("invalid count '{raw}'")))
                })
                .transpose()?;
            Ok(ChannelCommand::Watch { count })
        }
        "model" => Ok(ChannelCommand::Model {
            name: optional_single_arg("model", args)?,
        }),
        "think" => Ok(ChannelCommand::Think {
            level: optional_single_arg("think", args)?,
        }),
        "policy" => Ok(ChannelCommand::Policy {
            mode: optional_single_arg("policy", args)?,
        }),
        "allow" => Ok(ChannelCommand::Allow {
            id: optional_single_arg("allow", args)?,
        }),
        "deny" => Ok(ChannelCommand::Deny {
            id: optional_single_arg("deny", args)?,
        }),
        other => bail!("unrecognized command '/{other}'\n\nUsage: /help"),
    }
}

pub fn render_command_help() -> String {
    render_command_help_for(ChannelLanguage::Zh)
}

pub fn render_command_help_for(language: ChannelLanguage) -> String {
    match language {
        ChannelLanguage::Zh => "DwoAgent 命令帮助\n\n直接发送文字、图片或文件，即可开始对话。\n\n📂 话题\n/list — 列出最近活动话题\n/use 序号或ID — 切换话题\n/new — 新建话题并切换过去\n\n🤖 模型\n/model — 查看或切换模型\n/think — 查看或切换思维强度\n\n⚡ 执行\n/cancel — 取消当前执行\n/resume — 继续未正常结束的话题\n/compact — 压缩当前话题上下文\n\n🧩 技能与权限\n/skill — 查看技能\n/skill 名称 需求 — 使用指定技能\n/policy — 查看或设置权限模式\n/allow — 允许当前工具请求\n/deny — 拒绝当前工具请求\n\n随时发送 /help 查看本帮助。".to_string(),
        ChannelLanguage::En => "DwoAgent command help\n\nSend text, images, or files to start a conversation.\n\n📂 Sessions\n/list — List recently active sessions\n/use NUMBER_OR_ID — Switch sessions\n/new — Create and select a session\n\n🤖 Model\n/model — View or change the model\n/think — View or change reasoning effort\n\n⚡ Execution\n/cancel — Cancel the active turn\n/resume — Resume a session that did not finish normally\n/compact — Compact the current session context\n\n🧩 Skills & permissions\n/skill — List skills\n/skill NAME PROMPT — Run a skill\n/policy — View or change the permission policy\n/allow — Allow the current tool request\n/deny — Deny the current tool request\n\nSend /help at any time to see this help.".to_string(),
    }
}

pub fn channel_connected_message(kind: ChannelKind, language: ChannelLanguage) -> String {
    let label = match (language, kind) {
        (ChannelLanguage::Zh, ChannelKind::Weixin) => "微信",
        (ChannelLanguage::Zh, ChannelKind::Wecom) => "企业微信",
        (ChannelLanguage::Zh, ChannelKind::Feishu) => "飞书",
        (_, ChannelKind::Weixin) => "WeChat",
        (_, ChannelKind::Wecom) => "WeCom",
        (_, ChannelKind::Qq) => "QQ",
        (_, ChannelKind::Telegram) => "Telegram",
        (_, ChannelKind::Feishu) => "Feishu",
        (_, ChannelKind::Discord) => "Discord",
    };
    match language {
        ChannelLanguage::Zh => format!("✅ {label}已成功接入 DwoAgent"),
        ChannelLanguage::En => format!("✅ {label} is now connected to DwoAgent"),
    }
}

pub fn command_descriptions() -> Vec<(String, String)> {
    command_descriptions_for(ChannelLanguage::En)
}

pub fn command_descriptions_for(language: ChannelLanguage) -> Vec<(String, String)> {
    if language == ChannelLanguage::En {
        return COMMANDS
            .iter()
            .map(|cmd| (cmd.name.to_string(), cmd.about.to_string()))
            .collect();
    }
    [
        ("help", "查看命令帮助。"),
        ("name", "设置当前渠道账号备注。"),
        ("list", "列出最近活动话题。"),
        ("new", "新建话题并切换过去。"),
        ("fork", "分叉当前话题。"),
        ("use", "按序号或 ID 切换话题。"),
        ("status", "查看当前话题状态。"),
        ("watch", "查看最近思考与回复。"),
        ("cancel", "取消当前执行。"),
        ("compact", "压缩当前话题上下文。"),
        ("resume", "继续未正常结束的话题。"),
        ("model", "查看或切换模型。"),
        ("think", "查看或切换思维强度。"),
        ("skill", "查看或使用技能。"),
        ("policy", "查看或设置权限模式。"),
        ("allow", "允许当前或指定工具请求。"),
        ("deny", "拒绝当前或指定工具请求。"),
    ]
    .into_iter()
    .map(|(name, about)| (name.to_string(), about.to_string()))
    .collect()
}

fn split_command_line(input: &str) -> Result<Vec<String>> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    let mut quote = None;
    let mut started = false;
    for character in input.chars() {
        if let Some(expected) = quote {
            if character == expected {
                quote = None;
            } else {
                current.push(character);
            }
            started = true;
            continue;
        }
        match character {
            '\'' | '"' => {
                quote = Some(character);
                started = true;
            }
            character if character.is_whitespace() => {
                if started {
                    tokens.push(std::mem::take(&mut current));
                    started = false;
                }
            }
            _ => {
                current.push(character);
                started = true;
            }
        }
    }
    if quote.is_some() {
        bail!("unterminated quote in command");
    }
    if started {
        tokens.push(current);
    }
    Ok(tokens)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn account_names_preserve_spaces_and_quotes_and_support_bot_suffixes() {
        for command in [
            "/name 我的工作号",
            "/name@my_bot My work account",
            "/name don't strip \"quotes\"",
        ] {
            let expected = command.split_once(' ').unwrap().1;
            assert!(
                matches!(parse_command(command).unwrap(), ChannelCommand::Name { text } if text == expected)
            );
        }
        assert!(parse_command("/name  ").is_err());
        assert!(parse_command("/names work").is_err());
        assert!(
            command_descriptions()
                .iter()
                .any(|(name, _)| name == "name")
        );
    }

    #[test]
    fn retired_answer_is_not_a_channel_command() {
        assert!(parse_command("/answer 1a").is_err());
        assert!(parse_command("/answer@dwoagent_bot").is_err());
        assert!(
            !command_descriptions()
                .iter()
                .any(|(name, _)| name == "answer")
        );
    }

    #[test]
    fn new_accepts_project_and_section_names() {
        assert!(
            matches!(parse_command(r#"/new "My project" "Development""#).unwrap(),
            ChannelCommand::New { project: Some(p), section: Some(s) } if p == "My project" && s == "Development")
        );
        assert!(matches!(
            parse_command("/new").unwrap(),
            ChannelCommand::New {
                project: None,
                section: None
            }
        ));
        assert!(parse_command("/new a b c").is_err());
    }

    #[test]
    fn command_help_is_grouped_localized_and_separate_from_binding_success() {
        let help = render_command_help_for(ChannelLanguage::Zh);
        assert!(help.starts_with("DwoAgent 命令帮助\n\n"));
        assert!(!help.contains("已成功接入"));
        assert!(help.contains("📂 话题"));
        assert!(help.contains("/list — 列出最近活动话题"));
        assert!(help.contains("/think — 查看或切换思维强度"));
        assert!(help.contains("/allow — 允许当前工具请求"));
        assert!(help.contains("/deny — 拒绝当前工具请求"));
        let english = render_command_help_for(ChannelLanguage::En);
        assert!(english.starts_with("DwoAgent command help\n\n"));
        assert!(english.contains("/new — Create and select a session"));
        assert!(!english.contains("已成功接入"));
        assert_eq!(
            channel_connected_message(ChannelKind::Weixin, ChannelLanguage::Zh),
            "✅ 微信已成功接入 DwoAgent"
        );
        assert!(!help.contains("/reasoning"));
        assert!(!help.contains("/del"));
    }

    #[test]
    fn command_parse_errors_use_slash_command_usage() {
        let error = parse_command("/model a b").unwrap_err().to_string();
        assert!(error.contains("Usage: /model [NAME]"), "{error}");
    }

    #[test]
    fn telegram_bot_suffix_is_ignored() {
        assert!(matches!(
            parse_command("/status@dwoagent_bot").unwrap(),
            ChannelCommand::Status
        ));
    }

    #[test]
    fn fork_command_accepts_an_optional_turn() {
        assert!(matches!(
            parse_command("/fork").unwrap(),
            ChannelCommand::Fork { turn: None }
        ));
        assert!(matches!(
            parse_command("/fork 2").unwrap(),
            ChannelCommand::Fork { turn: Some(2) }
        ));
        assert!(parse_command("/fork now").is_err());
    }

    #[test]
    fn watch_accepts_an_optional_block_count() {
        assert!(matches!(
            parse_command("/watch").unwrap(),
            ChannelCommand::Watch { count: None }
        ));
        assert!(matches!(
            parse_command("/watch 5").unwrap(),
            ChannelCommand::Watch { count: Some(5) }
        ));
        assert!(parse_command("/watch five").is_err());
    }

    #[test]
    fn permission_commands_default_to_the_current_request() {
        assert!(matches!(
            parse_command("/allow").unwrap(),
            ChannelCommand::Allow { id: None }
        ));
        assert!(matches!(
            parse_command("/deny request-7").unwrap(),
            ChannelCommand::Deny {
                id: Some(ref id)
            } if id == "request-7"
        ));
        assert!(matches!(
            parse_command("/allow abc12345").unwrap(),
            ChannelCommand::Allow {
                id: Some(ref id)
            } if id == "abc12345"
        ));
    }

    #[test]
    fn session_commands_accept_short_references() {
        assert!(matches!(
            parse_command("/use 2").unwrap(),
            ChannelCommand::Use { session: Some(session), number: None } if session == "2"
        ));
        assert!(matches!(
            parse_command("/use abc12345").unwrap(),
            ChannelCommand::Use { session: Some(session), number: None } if session == "abc12345"
        ));
        assert!(matches!(
            parse_command("/use").unwrap(),
            ChannelCommand::Use {
                session: None,
                number: None
            }
        ));
        assert!(parse_command("/del abc12345").is_err());
        assert!(parse_command("/archive abc12345").is_err());
    }

    #[test]
    fn channel_scopes_and_optional_settings_parse() {
        assert!(matches!(
            parse_command("/model").unwrap(),
            ChannelCommand::Model { name: None }
        ));
        assert!(matches!(
            parse_command("/think").unwrap(),
            ChannelCommand::Think { level: None }
        ));
        assert!(matches!(
            parse_command("/think high").unwrap(),
            ChannelCommand::Think { level: Some(level) } if level == "high"
        ));
        assert!(matches!(
            parse_command("/skill").unwrap(),
            ChannelCommand::Skill
        ));
        assert!(
            matches!(parse_command("/list 2").unwrap(), ChannelCommand::List { scope: Some(s), page: None } if s == "2")
        );
        assert!(
            matches!(parse_command(r#"/list "My project" 3"#).unwrap(), ChannelCommand::List { scope: Some(s), page: Some(3) } if s == "My project")
        );
        assert!(
            matches!(parse_command(r#"/use "My project" 21"#).unwrap(), ChannelCommand::Use { session: Some(session), number: Some(21) } if session == "My project")
        );
        assert!(!render_command_help().contains("/plan"));
    }

    #[test]
    fn platform_command_menu_lists_channel_commands() {
        assert!(command_descriptions().contains(&(
            "new".to_string(),
            "Create and select a session.".to_string()
        )));
        assert!(command_descriptions().contains(&(
            "skill".to_string(),
            "List skills; use /skill <name> [prompt] to run one.".to_string()
        )));
        assert!(command_descriptions().contains(&(
            "think".to_string(),
            "List supported reasoning efforts or change the current effort.".to_string()
        )));
        assert!(command_descriptions().contains(&(
            "watch".to_string(),
            "Show recent reasoning and replies since the last prompt.".to_string()
        )));
    }
}
