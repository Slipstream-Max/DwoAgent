use std::path::{Path, PathBuf};
use std::process::{Command as ProcessCommand, Stdio};
use std::time::Duration;

use anyhow::{Context, Result, bail};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use clap::{Parser, Subcommand, ValueEnum};
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use dwo_acp as acp;
use dwo_client as ipc;
use dwo_platform::{autostart, current_exe_resolved, daemon_startup_log};
use dwo_protocol::SessionMode;
use dwo_protocol::schedule::{
    ScheduleEntry, ScheduleEntryStatus, ScheduleRun, ScheduleStatus, ScheduleTarget, ScheduleWhen,
};
use dwo_protocol::{ChannelBindingProgress, ChannelKind};

mod commands;
#[cfg(any(target_os = "macos", test))]
mod desktop_macos;
mod init;
mod onboard;
mod output;
mod paths;
mod render;
use commands::*;

#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum)]
enum CliAcpProtocol {
    V1,
    V2,
}

impl From<CliAcpProtocol> for acp::AcpProtocol {
    fn from(value: CliAcpProtocol) -> Self {
        match value {
            CliAcpProtocol::V1 => Self::V1,
            CliAcpProtocol::V2 => Self::V2,
        }
    }
}

#[derive(Parser)]
#[command(name = "dwo", version, about = "dwoagent host and control CLI")]
struct Cli {
    /// Profile directory. Defaults to DWO_PROFILE, then the per-user profile.
    #[arg(long, global = true)]
    path: Option<PathBuf>,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Create or repair the profile and optionally register autostart.
    Init {
        /// Register the launcher to start with the user session.
        #[arg(long)]
        autostart: bool,
        #[arg(long)]
        json: bool,
    },
    /// Prepare an installed macOS desktop app, or remove its background service.
    #[cfg(target_os = "macos")]
    DesktopSetup {
        #[arg(long)]
        uninstall: bool,
    },
    /// Inspect or finish first-run desktop onboarding.
    Onboard {
        #[command(subcommand)]
        command: OnboardCommand,
    },
    /// Run the daemon in the foreground.
    Serve,
    Daemon {
        #[command(subcommand)]
        command: DaemonCommand,
    },
    /// Serve the Agent Client Protocol to an editor over stdio (connects to local or remote daemon).
    Acp {
        #[arg(long, value_enum, default_value_t = CliAcpProtocol::V2)]
        protocol: CliAcpProtocol,
        /// Remote daemon WebSocket URL (ws:// or wss://). Falls back to DWO_REMOTE_URL.
        #[arg(long)]
        remote: Option<String>,
        /// Bearer token for `--remote`. Falls back to DWO_REMOTE_TOKEN.
        #[arg(long)]
        token: Option<String>,
        /// Optional SHA-256 certificate pin (64 hex chars) for self-signed LAN TLS. Falls back to DWO_REMOTE_LAN_PIN.
        #[arg(long)]
        lan_pin: Option<String>,
    },
    Websocket {
        #[command(subcommand)]
        command: WebsocketCommand,
    },
    Channel {
        #[command(subcommand)]
        command: ChannelCommand,
    },
    Skill {
        #[command(subcommand)]
        command: SkillCommand,
    },
    /// Inspect, toggle, trust, and open lifecycle hooks.
    Hook {
        #[command(subcommand)]
        command: HookCommand,
    },
    Provider {
        #[command(subcommand)]
        command: ProviderCommand,
    },
    Project {
        #[command(subcommand)]
        command: ProjectCommand,
    },
    Session {
        #[command(subcommand)]
        command: SessionCommand,
    },
    Schedule {
        #[command(subcommand)]
        command: ScheduleCommand,
    },
    ConfigShow,
}

#[derive(Subcommand)]
enum OnboardCommand {
    /// Show whether first-run onboarding is complete.
    Status {
        #[arg(long)]
        json: bool,
    },
    /// Mark onboarding complete.
    Complete {
        #[arg(long)]
        json: bool,
    },
    /// Mark onboarding skipped.
    Skip {
        #[arg(long)]
        json: bool,
    },
}

#[derive(Subcommand)]
enum AutostartCommand {
    Enable {
        #[arg(long)]
        launcher: Option<PathBuf>,
        #[arg(long)]
        force: bool,
    },
    Disable,
    Status {
        #[arg(long)]
        json: bool,
    },
}

#[derive(Subcommand)]
enum DaemonCommand {
    Start,
    Stop,
    Status {
        #[arg(long)]
        json: bool,
    },
    /// Manage the launcher that starts the daemon with the user session.
    Autostart {
        #[command(subcommand)]
        command: AutostartCommand,
    },
}

#[derive(Subcommand)]
enum SessionCommand {
    /// 列会话。agent 默认只列自己和自己的子会话；人默认列全部。
    List {
        /// 列出全部（含所有项目和未分类）。
        #[arg(long)]
        all: bool,
        /// 只列 root 及其子会话（子会话缩进跟在父会话后面）。
        #[arg(long, conflicts_with = "all")]
        sub: bool,
        #[arg(long)]
        archived: bool,
        /// 每页条数。
        #[arg(long, default_value_t = 20)]
        num: usize,
        /// 页码，从 1 开始。
        #[arg(long, default_value_t = 1)]
        page: usize,
        /// 只列 fork 出来的会话。
        #[arg(long, conflicts_with = "all")]
        forked: bool,
        /// 原样输出分页对象。
        #[arg(long)]
        json: bool,
    },
    /// 会话详情。
    Status {
        /// 省略时使用 DWO_SESSION_ID（agent 终端内可用）。
        id: Option<String>,
        #[arg(long)]
        json: bool,
    },
    /// 重新驱动上一次未完成的回合（等价于向该会话发送 /resume）。
    Resume {
        id: String,
    },
    /// 取消当前回合。
    Cancel {
        /// 省略时使用 DWO_SESSION_ID（agent 终端内可用）。
        id: Option<String>,
    },
    /// 批准待确认的工具调用。
    Approve {
        /// 省略时使用 DWO_SESSION_ID（agent 终端内可用）。
        id: Option<String>,
        /// 指定 permission id；省略时取该会话当前的 pending 权限请求。
        #[arg(long)]
        permission: Option<String>,
        #[arg(long)]
        reason: Option<String>,
    },
    /// 拒绝待确认的工具调用。
    Deny {
        /// 省略时使用 DWO_SESSION_ID（agent 终端内可用）。
        id: Option<String>,
        #[arg(long)]
        permission: Option<String>,
        #[arg(long)]
        reason: Option<String>,
    },
    /// 看会话最近的内容事件（只含 reasoning 与正文，跳过工具调用）。
    Watch {
        /// 省略时使用 DWO_SESSION_ID（agent 终端内可用）。
        id: Option<String>,
        /// 从第几条开始（0 起，含）。
        #[arg(long)]
        start: Option<usize>,
        /// 到第几条结束（不含）。
        #[arg(long)]
        end: Option<usize>,
        /// 只取最后 N 条。
        #[arg(long)]
        last: Option<usize>,
        #[arg(long)]
        json: bool,
    },
    /// Fork a session after a turn. Omit TURN to fork after the newest turn.
    Fork {
        /// Source session; omitted uses DWO_SESSION_ID.
        id: Option<String>,
        /// Branch after this 1-based turn. Defaults to the newest turn.
        #[arg(long, value_name = "N", conflicts_with = "turn_id")]
        turn: Option<u32>,
        /// Branch after the turn with this ID.
        #[arg(long, value_name = "TURN_ID")]
        turn_id: Option<String>,
    },
    /// Send a prompt to a session.
    ///
    /// An agent's `--to` prompt carries its session id in front of the text, and
    /// the target tags the bubble with the sender's title and Ask/Answer.
    /// Reply with another ordinary prompt; local final answers are not forwarded.
    /// A turn ending without a reply produces an explicit system status.
    ///
    /// Prefer `--prompt-file` for multi-line text: when `dwo` resolves to a
    /// `.cmd` shim, `cmd.exe` ends the command line at the first line break and
    /// silently drops the rest of the message together with every flag after it.
    Prompt {
        /// Prompt text. Omit when passing `--prompt-file`.
        message: Option<String>,
        /// Read the prompt text from a UTF-8 `.txt` or `.md` file (max 1 MiB).
        #[arg(long, value_name = "PATH", conflicts_with = "message")]
        prompt_file: Option<PathBuf>,
        #[arg(long)]
        title: Option<String>,
        #[arg(long)]
        cwd: Option<PathBuf>,
        #[arg(long, conflicts_with_all = ["cwd", "to", "from"])]
        project: Option<String>,
        #[arg(long, requires = "project")]
        section: Option<String>,
        #[arg(long)]
        policy: Option<String>,
        #[arg(long)]
        model: Option<String>,
        #[arg(long)]
        reasoning: Option<String>,
        /// 持续执行模式，独立于模型推理强度。
        #[arg(long, num_args = 0..=1, require_equals = true, default_missing_value = "on", value_name = "on|off", value_parser = clap::builder::BoolishValueParser::new())]
        persistent: Option<bool>,
        #[arg(long, conflicts_with = "from")]
        to: Option<String>,
        #[arg(long, conflicts_with = "to")]
        from: Option<String>,
        /// 跑完立刻删掉这条会话。
        #[arg(long, conflicts_with = "to")]
        once: bool,
    },
    /// 改会话配置。agent 只能改自己，且不能改 policy。
    Set {
        /// 省略时使用 DWO_SESSION_ID（agent 终端内可用）。
        id: Option<String>,
        #[arg(long)]
        title: Option<String>,
        #[arg(long)]
        policy: Option<String>,
        #[arg(long)]
        model: Option<String>,
        #[arg(long)]
        reasoning: Option<String>,
        /// 持续执行模式，独立于模型推理强度。
        #[arg(long, value_name = "on|off", value_parser = clap::builder::BoolishValueParser::new())]
        persistent: Option<bool>,
        /// 让模型按会话的第一条用户消息重新生成标题。
        #[arg(long)]
        regenerate_title: bool,
    },
    Archive {
        id: String,
    },
    Unarchive {
        id: String,
    },
    Delete {
        id: String,
    },
}

#[derive(Subcommand)]
enum ProjectCommand {
    List,
    /// 项目详情：名字、id、分区列表。
    Status {
        project: String,
    },
    /// 建项目（--project），或在已有项目下建分区（--section + --project）。
    Create {
        /// 新项目名。
        #[arg(long)]
        project: Option<String>,
        /// 新分区名（需要 --project 指向已有项目）。
        #[arg(long)]
        section: Option<String>,
        #[arg(long)]
        cwd: Option<PathBuf>,
    },
    /// 改名：`update <新名字> --project <id>` 或 `update <新名字> --section <id>`。
    Update {
        name: String,
        #[arg(long, conflicts_with = "section")]
        project: Option<String>,
        #[arg(long, conflicts_with = "project")]
        section: Option<String>,
        #[arg(long, conflicts_with = "section")]
        cwd: Option<PathBuf>,
    },
    Archive {
        project: String,
    },
}

#[derive(Subcommand)]
enum ChannelCommand {
    /// 列出所有已绑定账号，可按渠道或启停状态筛选。
    List {
        #[arg(long, value_enum)]
        channel: Option<ChannelArg>,
        #[arg(long, conflicts_with = "disabled")]
        enabled: bool,
        #[arg(long, conflicts_with = "enabled")]
        disabled: bool,
    },
    /// 查看某个具体账号（account id / 短前缀）或渠道详情。
    Status {
        /// 账号 ID（支持唯一短前缀）或渠道名（weixin/qq/feishu/telegram/discord/wecom）。
        target: String,
    },
    /// 绑定指定渠道的新账号。
    Bind {
        #[arg(long, value_enum)]
        channel: ChannelArg,
        /// Read a Discord Bot Token from stdin instead of a command-line argument.
        #[arg(long)]
        token_stdin: bool,
    },
    /// 解绑指定账号。
    Unbind {
        /// 账号 ID（支持唯一短前缀）。
        account: String,
    },
    /// 启用指定账号。
    Enable {
        /// 账号 ID（支持唯一短前缀）。
        account: String,
    },
    /// 停用指定账号。
    Disable {
        /// 账号 ID（支持唯一短前缀）。
        account: String,
    },
    /// 修改账号或渠道配置（昵称、全动态通知、流式传输、回放轮数、输出模式）。
    Set {
        /// 账号 ID（支持唯一短前缀）或渠道名。
        target: String,
        /// 账号备注昵称（传空串清除）。
        #[arg(long)]
        name: Option<String>,
        /// 是否开启全部动态通知（true / false）。
        #[arg(long)]
        notify: Option<bool>,
        /// 是否开启流式传输（true / false）。
        #[arg(long)]
        streaming: Option<bool>,
        /// 切换会话时回放最近轮数（0..=10）。
        #[arg(long)]
        replay_turns: Option<usize>,
        /// 输出模式（last | immediate）。
        #[arg(long)]
        output_mode: Option<String>,
    },
    /// 发送文本或文件；省略 --account 时自动发给当前会话的来源账号（或唯一启用账号）。
    Send {
        /// 目标账号 ID（支持唯一短前缀）；省略时按当前会话来源自动路由。
        #[arg(long)]
        account: Option<String>,
        #[arg(long, conflicts_with = "file", required_unless_present = "file")]
        text: Option<String>,
        #[arg(long, conflicts_with = "text", required_unless_present = "text")]
        file: Option<PathBuf>,
    },
}

#[derive(Clone, Copy, ValueEnum)]
enum ChannelArg {
    Weixin,
    Qq,
    Telegram,
    Feishu,
    Discord,
    Wecom,
}

impl ChannelArg {
    fn kind(self) -> ChannelKind {
        match self {
            ChannelArg::Weixin => ChannelKind::Weixin,
            ChannelArg::Qq => ChannelKind::Qq,
            ChannelArg::Telegram => ChannelKind::Telegram,
            ChannelArg::Feishu => ChannelKind::Feishu,
            ChannelArg::Discord => ChannelKind::Discord,
            ChannelArg::Wecom => ChannelKind::Wecom,
        }
    }
}

#[derive(Subcommand)]
enum WebsocketCommand {
    Enable,
    Disable,
    Status,
}

#[derive(Subcommand)]
enum ProviderCommand {
    /// List providers and their models.
    List,
    /// Show one provider without exposing its secret.
    Show {
        provider: String,
        #[arg(long)]
        json: bool,
    },
    /// Create or update one provider. `--model` replaces the model list.
    Set {
        /// Provider id, e.g. `my-gateway`.
        provider: String,
        /// Display name.
        #[arg(long)]
        name: Option<String>,
        /// Base URL.
        #[arg(long, alias = "base-url")]
        url: Option<String>,
        /// Read the API key from stdin and store it with DPAPI.
        #[arg(long = "api-key-stdin", conflicts_with = "api_key_env")]
        api_key_stdin: bool,
        /// Read the API key from an environment variable.
        #[arg(long = "api-key-env")]
        api_key_env: Option<String>,
        /// `DISPLAY[/REQUEST_MODEL_ID]=FAMILY/FAMILY_MODEL_ID`; may be repeated.
        #[arg(long = "model", value_name = "DISPLAY[/REQUEST]=FAMILY/MODEL")]
        models: Vec<String>,
        /// Set the default model atomically with this provider update.
        #[arg(long)]
        default: Option<String>,
        /// Reasoning effort for `--default`.
        #[arg(long = "default-reasoning")]
        default_reasoning: Option<String>,
        /// Set the subagent model atomically with this provider update.
        #[arg(long)]
        subagent: Option<String>,
    },
    /// Set the default model or the default subagent model.
    Default {
        /// Default model (`provider/requestModelId`).
        model: Option<String>,
        /// Default model reasoning effort.
        #[arg(long)]
        reasoning: Option<String>,
        /// Subagent model (`provider/requestModelId`).
        #[arg(long)]
        subagent: Option<String>,
        /// Subagent reasoning effort.
        #[arg(long = "subagent-reasoning")]
        subagent_reasoning: Option<String>,
    },
    /// Store a provider API key from stdin using DPAPI.
    SetKey { provider: String },
    /// Remove a provider's stored API key.
    ClearKey { provider: String },
    /// Remove a provider and its secret.
    Remove { provider: String },
    /// Apply a declarative provider spec file.
    Apply {
        #[arg(short, long)]
        file: PathBuf,
    },
    /// Export a provider spec (without its secret).
    Export {
        provider: String,
        #[arg(short, long)]
        output: Option<PathBuf>,
    },
    /// Discover LLM models from a provider's `/models` endpoint.
    Discover {
        /// Provider id (existing or new, e.g. `my-gateway`).
        provider: String,
        /// Override base URL (required for an unconfigured custom provider).
        #[arg(long, alias = "base-url")]
        url: Option<String>,
        /// Read the API key from stdin for discovery (and `--apply` if set).
        #[arg(long = "api-key-stdin", conflicts_with = "api_key_env")]
        api_key_stdin: bool,
        /// Read the API key from an environment variable.
        #[arg(long = "api-key-env")]
        api_key_env: Option<String>,
        /// Import discovered models into the provider configuration.
        #[arg(long)]
        apply: bool,
        /// Restrict `--apply` to specific discovered model IDs (may be repeated).
        #[arg(long = "model", value_name = "MODEL_ID")]
        models: Vec<String>,
        /// Print raw JSON output.
        #[arg(long)]
        json: bool,
    },
    /// Inspect or update the disk-backed `config/models/model-catalog.yaml` database.
    Catalog {
        #[command(subcommand)]
        command: CatalogCommand,
    },
}

#[derive(Subcommand)]
enum CatalogCommand {
    /// Show metadata for the active `config/models/model-catalog.yaml`.
    Status {
        #[arg(long)]
        json: bool,
    },
    /// Download and rebuild `config/models/model-catalog.yaml` from `models.dev/api.json` (or a mirror/file).
    Update {
        /// Override source URL (defaults to `https://models.dev/api.json`).
        #[arg(long)]
        url: Option<String>,
        /// Skip `If-None-Match` conditional checks and force re-download.
        #[arg(long)]
        force: bool,
        /// Build offline from a local `api.json` or `model-catalog.yaml` file (bypasses daemon).
        #[arg(long = "from-file", value_name = "PATH")]
        from_file: Option<PathBuf>,
        /// Write output directly to this file path (bypasses daemon; useful for updating bundled snapshots).
        #[arg(long, value_name = "PATH")]
        output: Option<PathBuf>,
        #[arg(long)]
        json: bool,
    },
}

#[derive(Subcommand)]
enum SkillCommand {
    /// List installed and external skills.
    List,
    /// Add one Markdown file or a directory containing SKILL.md (or reference a directory with --reference).
    Add {
        source: PathBuf,
        /// Destination skill name. Defaults to the source filename or directory name.
        #[arg(long)]
        name: Option<String>,
        /// Reference the path in place without copying into the profile directory.
        #[arg(long)]
        reference: bool,
    },
    /// Enable a managed or external skill by id or name.
    Enable { id: String },
    /// Disable a managed or external skill by id or name.
    Disable { id: String },
    /// Remove an installed skill.
    Remove { name: String },
    /// Remove a referenced external skill directory.
    RefRemove { path: String },
}

#[derive(Subcommand)]
enum HookCommand {
    /// List global and optional workspace hooks.
    List {
        /// Optional workspace directory to inspect `<cwd>/.agents/hooks.json`.
        #[arg(long)]
        cwd: Option<PathBuf>,
        #[arg(long)]
        json: bool,
    },
    /// Enable a hook by its stable id.
    Enable { id: String },
    /// Disable a hook by its stable id.
    Disable { id: String },
    /// Trust (or revoke trust for) a workspace hooks.json file by SHA-256 hash.
    Trust {
        path: PathBuf,
        /// Revoke trust instead of granting it.
        #[arg(long)]
        revoke: bool,
    },
    /// Open hooks.json in the default system editor (creates a template if missing).
    Open {
        /// Optional path to a specific hooks.json; defaults to global `<profile>/.agents/hooks.json`.
        path: Option<PathBuf>,
    },
}

#[derive(Subcommand)]
#[allow(clippy::large_enum_variant)] // Parsed once at startup; ergonomics beat size here.
enum ScheduleCommand {
    List {
        #[arg(long)]
        json: bool,
        /// 跨所有 scope 列出（global + 每个项目）。
        #[arg(long, conflicts_with_all = ["project", "global"])]
        all: bool,
        /// 只看这个项目。
        #[arg(long, conflicts_with = "global")]
        project: Option<String>,
        /// 只看未分类任务。
        #[arg(long, conflicts_with = "project")]
        global: bool,
    },
    Status {
        job: String,
        #[arg(long)]
        json: bool,
        #[arg(long, conflicts_with = "global")]
        project: Option<String>,
        #[arg(long, conflicts_with = "project")]
        global: bool,
    },
    /// 新增任务。NAME 是任务名。
    Add {
        name: String,
        #[arg(long, required_unless_present_any=["at", "cron"], conflicts_with_all=["at", "cron"])]
        r#in: Option<String>,
        #[arg(long, required_unless_present_any=["in", "cron"], conflicts_with_all=["in", "cron"])]
        at: Option<String>,
        #[arg(long, required_unless_present_any=["in", "at"], conflicts_with_all=["in", "at"])]
        cron: Option<String>,
        #[arg(long, default_value = "local")]
        timezone: String,
        #[arg(long)]
        prompt: String,
        /// self / session ID / new（新建后复用）/ new-each（每次新建）。
        #[arg(long)]
        to: Option<String>,
        #[arg(long)]
        session_title: Option<String>,
        #[arg(long)]
        policy: Option<String>,
        /// 新建会话落在哪个项目（省略则是未分类，除非 --global 也没给）。
        #[arg(long, conflicts_with = "global")]
        project: Option<String>,
        /// 新建会话落在未分类。
        #[arg(long, conflicts_with = "project")]
        global: bool,
        /// 分区名（也认分区 id；需要配合 --project 使用）。
        #[arg(long)]
        section: Option<String>,
        /// 指定模型（provider/modelId）；省略时跟随 Profile 默认。
        #[arg(long)]
        model: Option<String>,
        /// 推理强度（该模型支持的档位）。
        #[arg(long)]
        reasoning: Option<String>,
        #[arg(long, conflicts_with_all = ["project", "global"])]
        cwd: Option<PathBuf>,
        #[arg(long)]
        disabled: bool,
        #[arg(long)]
        json: bool,
    },
    Resume {
        job: Option<String>,
        #[arg(long, conflicts_with = "job", required_unless_present = "job")]
        all: bool,
        #[arg(long, conflicts_with = "global")]
        project: Option<String>,
        #[arg(long, conflicts_with = "project")]
        global: bool,
    },
    Pause {
        job: Option<String>,
        #[arg(long, conflicts_with = "job", required_unless_present = "job")]
        all: bool,
        #[arg(long, conflicts_with = "global")]
        project: Option<String>,
        #[arg(long, conflicts_with = "project")]
        global: bool,
    },
    /// 删除条目与历史；已经跑出来的话题不受影响。
    Delete {
        job: Option<String>,
        #[arg(long, conflicts_with = "job", required_unless_present = "job")]
        all: bool,
        #[arg(long)]
        yes: bool,
        #[arg(long, conflicts_with = "global")]
        project: Option<String>,
        #[arg(long, conflicts_with = "project")]
        global: bool,
    },
    Run {
        job: String,
        #[arg(long)]
        json: bool,
        #[arg(long, conflicts_with = "global")]
        project: Option<String>,
        #[arg(long, conflicts_with = "project")]
        global: bool,
    },
    History {
        job: String,
        #[arg(long, default_value_t = 50)]
        limit: usize,
        #[arg(long)]
        json: bool,
        #[arg(long, conflicts_with = "global")]
        project: Option<String>,
        #[arg(long, conflicts_with = "project")]
        global: bool,
    },
}

pub async fn run<S, Fut>(serve: S) -> Result<()>
where
    S: FnOnce(PathBuf) -> Fut,
    Fut: std::future::Future<Output = Result<()>>,
{
    let cli = Cli::parse();
    let profile_root = paths::resolve_profile_root(cli.path)?;
    let config_path = paths::config_path(&profile_root);
    match cli.command {
        Command::Init { autostart, json } => {
            init::initialize(&profile_root, json)?;
            if autostart {
                let launcher = autostart::default_launcher_path()?;
                autostart::enable(&profile_root, &launcher, false, ipc::InstanceLock::held())?;
            }
        }
        #[cfg(target_os = "macos")]
        Command::DesktopSetup { uninstall } => {
            desktop_macos::run(&profile_root, uninstall).await?;
        }
        Command::Onboard { command } => match command {
            OnboardCommand::Status { json } => onboard::status(&profile_root, json)?,
            OnboardCommand::Complete { json } => onboard::finish(&profile_root, false, json)?,
            OnboardCommand::Skip { json } => onboard::finish(&profile_root, true, json)?,
        },
        Command::Serve => {
            init::ensure_initialized(&profile_root)?;
            serve(config_path).await?;
        }
        Command::Daemon { command } => match command {
            DaemonCommand::Start => {
                init::ensure_initialized(&profile_root)?;
                daemon_start(&config_path).await?;
            }
            DaemonCommand::Stop => {
                // The daemon may close the named pipe before its reply is read.
                // The lock-loss wait below is the source of truth for success.
                let _ = ipc::request("daemon.stop", json!({})).await;
                output::line(format_args!("Stopping dwoagent daemon"))?;
                wait_for_daemon_exit().await?;
                output::line(format_args!(
                    "dwoagent daemon stopped, runtime files unlocked"
                ))?;
            }
            DaemonCommand::Status { json } => {
                let status = ipc::request("daemon.get", json!({})).await?;
                if json {
                    output::line(format_args!("{}", serde_json::to_string_pretty(&status)?))?;
                } else {
                    render::write_daemon_status(&status)?;
                }
            }
            DaemonCommand::Autostart { command } => match command {
                AutostartCommand::Enable { launcher, force } => {
                    let launcher = launcher.unwrap_or(autostart::default_launcher_path()?);
                    autostart::enable(&profile_root, &launcher, force, ipc::InstanceLock::held())?;
                }
                AutostartCommand::Disable => autostart::disable()?,
                AutostartCommand::Status { json } => {
                    let status = autostart::status(&profile_root)?;
                    if json {
                        output::line(format_args!("{}", status.json))?;
                    } else {
                        output::line(format_args!("{}", status.summary))?;
                    }
                }
            },
        },
        Command::Session { command } => run_session(command).await?,
        Command::Project { command } => run_project(command).await?,
        Command::ConfigShow => {
            let value = ipc::request("config.get", json!({})).await?;
            render::write_value(&value)?;
        }
        Command::Channel { command } => run_channel(command).await?,
        Command::Websocket { command } => run_websocket(command).await?,
        Command::Provider { command } => run_provider(command, &config_path).await?,
        Command::Skill { command } => run_skill(command).await?,
        Command::Hook { command } => run_hook(command).await?,
        Command::Schedule { command } => run_schedule(command).await?,
        Command::Acp {
            protocol,
            remote,
            token,
            lan_pin,
        } => {
            let remote = remote.or_else(|| {
                std::env::var("DWO_REMOTE_URL")
                    .ok()
                    .filter(|v| !v.is_empty())
            });
            let token = token.or_else(|| {
                std::env::var("DWO_REMOTE_TOKEN")
                    .ok()
                    .filter(|v| !v.is_empty())
            });
            let lan_pin = lan_pin.or_else(|| {
                std::env::var("DWO_REMOTE_LAN_PIN")
                    .ok()
                    .filter(|v| !v.is_empty())
            });
            let target = if let Some(url) = remote {
                let token = token.ok_or_else(|| {
                    anyhow::anyhow!("--token (or DWO_REMOTE_TOKEN) is required when using --remote")
                })?;
                dwo_client::DwoTarget::Remote(dwo_client::RemoteConfig {
                    url,
                    token,
                    lan_pin,
                })
            } else {
                dwo_client::DwoTarget::Local { endpoint: None }
            };
            acp::run(protocol.into(), target).await?
        }
    }
    Ok(())
}

/// Set profile variables before the process creates async worker threads.
/// The terminal tools read these values when building subprocess environments.
pub fn prepare_environment() -> Result<()> {
    let arguments = std::env::args_os().skip(1).collect::<Vec<_>>();
    if !arguments.iter().any(|argument| argument == "serve") {
        return Ok(());
    }
    let explicit = arguments
        .windows(2)
        .find(|pair| pair[0] == "--path")
        .map(|pair| PathBuf::from(&pair[1]));
    let profile_root = paths::resolve_profile_root(explicit)?;
    #[cfg(target_os = "macos")]
    let service_path = desktop_macos::service_path()?;
    #[cfg(target_os = "linux")]
    let service_path = linux_service_path()?;
    // Called by dwo-agent::main before Tokio or any worker threads exist.
    unsafe {
        std::env::set_var("DWO_PROFILE", &profile_root);
        #[cfg(any(target_os = "macos", target_os = "linux"))]
        if let Some(path) = service_path {
            std::env::set_var("PATH", path);
        }
    }
    Ok(())
}

#[cfg(any(target_os = "linux", test))]
fn prepend_dir_to_path(
    dir: &Path,
    inherited: Option<&std::ffi::OsStr>,
) -> Result<std::ffi::OsString> {
    let mut dirs = vec![dir.to_path_buf()];
    let mut has_inherited = false;
    if let Some(existing) = inherited {
        for entry in std::env::split_paths(existing) {
            if entry.as_os_str().is_empty() {
                continue;
            }
            has_inherited = true;
            dirs.push(entry);
        }
    }
    if !has_inherited {
        dirs.extend(["/usr/local/bin", "/usr/bin", "/bin"].map(PathBuf::from));
    }
    let mut seen = std::collections::HashSet::new();
    dirs.retain(|candidate| seen.insert(candidate.clone()));
    Ok(std::env::join_paths(dirs)?)
}

#[cfg(target_os = "linux")]
fn linux_service_path() -> Result<Option<std::ffi::OsString>> {
    let exe = current_exe_resolved()?;
    let Some(dir) = exe.parent() else {
        return Ok(None);
    };
    if !dir.is_absolute() || !dir.join("dwo").is_file() {
        return Ok(None);
    }
    let inherited = std::env::var_os("PATH");
    Ok(Some(prepend_dir_to_path(dir, inherited.as_deref())?))
}

const DEFAULT_PROFILE: &str = include_str!("../../dwo-agent-service/profile.full.yaml");

#[cfg(test)]
mod tests;
