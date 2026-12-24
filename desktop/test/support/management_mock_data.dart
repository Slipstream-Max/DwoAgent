import 'dart:io';
import 'dart:ui';

import 'package:dwo_desktop/features/channels/model/channel_models.dart';
import 'package:dwo_desktop/features/tasks/model/task_models.dart';
import 'package:dwo_desktop/features/tasks/model/task_schedule.dart';
import 'package:dwo_desktop/features/tools/model/tools_models.dart';

/// 测试 fixture 中的项目选项；生产选项来自 `project.list`。
const taskProjects = <TaskProject>[
  TaskProject(
    id: 'dwoagent',
    name: 'dwoagent',
    sections: ['站会记录', '周报', '测试回归'],
    sectionColors: {
      '站会记录': Color(0xFFB18CFF),
      '周报': Color(0xFFE0B062),
      '测试回归': Color(0xFF80B3FF),
    },
  ),
  TaskProject(
    id: 'work',
    name: 'Work',
    sections: ['依赖维护'],
    sectionColors: {'依赖维护': Color(0xFF6FD3A3)},
  ),
];

/// 模型选择器的目录 fixture（形状 = `model.available` 的 `models`）。
const taskModelCatalog = <Map<String, Object?>>[
  {
    'id': 'gpt-5.2-codex',
    'name': 'GPT 5.2 Codex',
    'provider': 'openai',
    'reasoning': [
      {'id': 'low', 'name': 'Low'},
      {'id': 'medium', 'name': 'Medium'},
      {'id': 'high', 'name': 'High'},
    ],
  },
  {
    'id': 'gpt-5.1',
    'name': 'GPT 5.1',
    'provider': 'openai',
    'reasoning': [
      {'id': 'minimal', 'name': 'Minimal'},
      {'id': 'medium', 'name': 'Medium'},
    ],
  },
  {
    'id': 'claude-opus-4.1',
    'name': 'Claude Opus 4.1',
    'provider': 'anthropic',
    'reasoning': [
      {'id': 'low', 'name': 'Low'},
      {'id': 'high', 'name': 'High'},
    ],
  },
];

/// 测试 fixture：会话选择器里的几条对话（按最后活动倒序）。
final taskSessionsMock = <TaskSession>[
  TaskSession(
    id: 'session-c0ffee01',
    title: '周报生成',
    updatedAt: DateTime(2026, 9, 10, 9, 40),
    running: true,
  ),
  TaskSession(
    id: 'session-c0ffee02',
    title: '每日站会摘要',
    updatedAt: DateTime(2026, 9, 9, 18, 5),
  ),
  TaskSession(
    id: 'session-c0ffee03',
    title: '依赖升级检查',
    updatedAt: DateTime(2026, 9, 8, 10, 30),
  ),
  TaskSession(
    id: 'session-c0ffee04',
    title: '',
    updatedAt: DateTime(2026, 9, 5, 14),
  ),
];

/// 基准时刻：mock 里所有「今天 / 明天」都按这个算。
///
/// 生产界面使用本机时间（见 [tasksNow]），不会使用这个固定时刻。
final taskMockNow = DateTime(2026, 9, 10, 10);

/// 四条任务的 mock（稿子 `Tasks IvmHA` 上那四张卡）。
///
/// 每条的计划都写成**合法的五段 cron**（编辑器那几行拼出来就是这个），
/// 暂停的那条 `nextRunAt` 是 null —— 跟后端 `schedule.pause` 之后
/// `next_run_at` 变 null 一致。
final taskJobsMock = <TaskJob>[
  TaskJob(
    name: '每日站会摘要',
    projectId: 'dwoagent',
    project: 'dwoagent',
    section: '站会记录',
    prompt:
        '汇总昨天所有会话的进展，输出站会摘要：已完成 / 进行中 / 阻塞项，'
        '并同步到项目概览；有阻塞项时 @ 相关负责人。',
    schedule: const TaskSchedule(cron: '0 9 * * *', timezone: 'Asia/Shanghai'),
    sessionMode: TaskSessionMode.newEveryTime,
    policy: TaskPolicy.confirm,
    enabled: true,
    nextRunAt: DateTime(2026, 9, 11, 9),
    lastRun: TaskRunStatus.completed,
  ),
  TaskJob(
    name: '周报生成',
    projectId: 'dwoagent',
    project: 'dwoagent',
    section: '周报',
    prompt:
        '生成本周项目周报：汇总合并的 PR、修复的 issue 与下周计划，'
        '附上需要关注的风险、阻塞项和负责人。',
    schedule: const TaskSchedule(cron: '0 18 * * 5', timezone: 'Asia/Shanghai'),
    sessionMode: TaskSessionMode.newEveryTime,
    policy: TaskPolicy.confirm,
    enabled: true,
    nextRunAt: DateTime(2026, 9, 11, 18),
    lastRun: TaskRunStatus.running,
  ),
  TaskJob(
    name: '依赖升级检查',
    projectId: 'work',
    project: 'Work',
    section: '依赖维护',
    prompt:
        '检查 Cargo.lock 中可升级的依赖，列出影响面与升级建议；'
        '标注破坏性变更并附上 release notes 链接。',
    schedule: const TaskSchedule(
      cron: '0 */6 * * *',
      timezone: 'Asia/Shanghai',
    ),
    sessionMode: TaskSessionMode.newOnce,
    policy: TaskPolicy.confirm,
    enabled: false,
    lastRun: TaskRunStatus.cancelled,
  ),
  TaskJob(
    name: '测试回归',
    projectId: 'dwoagent',
    project: 'dwoagent',
    section: '测试回归',
    prompt:
        '运行 cargo test --workspace，汇总失败用例并归档日志；'
        '对失败用例给出复现命令与疑似原因。',
    schedule: const TaskSchedule(
      cron: '*/30 * * * *',
      timezone: 'Asia/Shanghai',
    ),
    sessionMode: TaskSessionMode.newEveryTime,
    policy: TaskPolicy.confirm,
    enabled: true,
    nextRunAt: DateTime(2026, 9, 10, 15),
    lastRun: TaskRunStatus.failed,
  ),
];

/// 跑过的那些次 —— 按时间倒序（后端 `schedule.history` 也是倒序）。
///
/// 稿子上那 8 条（列表页 `执行历史`）就在前 8 条里；`每日站会摘要` 一共 12 次，
/// 所以详情页那份显示 4 条之后还剩 8 条（`加载更多（8）`）。
final taskRunsMock = <TaskRun>[
  TaskRun(
    job: '每日站会摘要',
    index: 12,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 10, 9),
    duration: const Duration(milliseconds: 12400),
    sessionId: 'session-c0ffee02',
  ),
  TaskRun(
    job: '测试回归',
    index: 3,
    status: TaskRunStatus.failed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 10, 8, 30),
    duration: const Duration(milliseconds: 46100),
  ),
  TaskRun(
    job: '周报生成',
    index: 3,
    status: TaskRunStatus.running,
    scheduled: false,
    startedAt: DateTime(2026, 9, 10, 8, 12),
  ),
  TaskRun(
    job: '依赖升级检查',
    index: 4,
    status: TaskRunStatus.cancelled,
    scheduled: true,
    startedAt: DateTime(2026, 9, 9, 10, 30),
    duration: const Duration(milliseconds: 3200),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 11,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 9, 9),
    duration: const Duration(milliseconds: 9800),
  ),
  TaskRun(
    job: '测试回归',
    index: 2,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 8, 8, 30),
    duration: const Duration(milliseconds: 51200),
  ),
  TaskRun(
    job: '周报生成',
    index: 2,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 4, 18),
    duration: const Duration(milliseconds: 22500),
  ),
  TaskRun(
    job: '依赖升级检查',
    index: 3,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 3, 10, 30),
    duration: const Duration(milliseconds: 4100),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 10,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 8, 9),
    duration: const Duration(milliseconds: 10600),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 9,
    status: TaskRunStatus.completed,
    scheduled: false,
    startedAt: DateTime(2026, 9, 7, 15, 20),
    duration: const Duration(milliseconds: 7100),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 8,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 6, 9),
    duration: const Duration(milliseconds: 8900),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 7,
    status: TaskRunStatus.failed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 5, 9),
    duration: const Duration(milliseconds: 61800),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 6,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 4, 9),
    duration: const Duration(milliseconds: 11300),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 5,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 3, 9),
    duration: const Duration(milliseconds: 9400),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 4,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 2, 9),
    duration: const Duration(milliseconds: 10200),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 3,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 1, 9),
    duration: const Duration(milliseconds: 8700),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 2,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 8, 31, 9),
    duration: const Duration(milliseconds: 12100),
  ),
  TaskRun(
    job: '每日站会摘要',
    index: 1,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 8, 30, 9),
    duration: const Duration(milliseconds: 10800),
  ),
  TaskRun(
    job: '测试回归',
    index: 1,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 8, 8),
    duration: const Duration(milliseconds: 48900),
  ),
  TaskRun(
    job: '周报生成',
    index: 1,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 8, 28, 18),
    duration: const Duration(milliseconds: 20300),
  ),
  TaskRun(
    job: '依赖升级检查',
    index: 2,
    status: TaskRunStatus.completed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 3, 4, 30),
    duration: const Duration(milliseconds: 3800),
  ),
  TaskRun(
    job: '依赖升级检查',
    index: 1,
    status: TaskRunStatus.failed,
    scheduled: true,
    startedAt: DateTime(2026, 9, 2, 22, 30),
    duration: const Duration(milliseconds: 12000),
  ),
];

/// profile root 下的技能目录（`~` = 用户主目录）。
const toolsSkillsRoot = '~/.dwoagent/profile/resource/skills';

/// 测试用 `SKILL.md` 骨架；生产安装读取用户所选目录并通过 `skill.install` 发送。
String toolsStarterContent(String name) =>
    '''
---
name: $name
description:
---

# $name

''';

/// fixture 的安装位置：装在真实用户主目录下的 profile（daemon 的 canonical 形态），
/// 详情页展示时主目录会被缩成 `~`。
final String _fixtureHome =
    Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'] ?? '';

String _fixtureSkillPath(String directory) =>
    '\\\\?\\$_fixtureHome\\.dwoagent\\profile\\resource\\skills\\$directory\\SKILL.md';

/// 测试 fixture 中的已装技能示例（生产列表以 daemon 快照为准）。
///
/// 顺序照后端的排序（`SkillSnapshot` 先按 `name`、再按 `path`）。每条的内容是
/// 缩写的 `SKILL.md` 开头几段 —— 详情页那块要的就是这个形态。
///
/// fixture 默认全开、都算 profile root 下装好的（`managed`）；生产启停必须
/// 由 daemon 确认。
final toolsSkills = <ToolsSkill>[
  ToolsSkill(
    name: 'codex-session',
    path: _fixtureSkillPath('codex-session'),
    managed: true,
    description: '委托 Codex CLI 异步执行任务',
    content: '''
---
name: codex-session
description: Run and manage asynchronous Codex CLI sessions
---

# Codex Session

用随包的 PowerShell 脚本把 Codex CLI 包成**非阻塞**的一次调用。
- 起会话：`-Action start -Cwd <path> -Prompt <text>`
- 收结果：`-Action watch -Session <id>`
''',
  ),
  ToolsSkill(
    name: 'create-plotly-html',
    path: _fixtureSkillPath('create-plotly-html'),
    managed: true,
    description: '把数据画成能直接打开的 Plotly 网页',
    content: '''
---
name: create-plotly-html
description: Create standalone interactive Plotly HTML visualizations
---

# Create Plotly HTML

先选**最小够用**的图型，别一上来就堆多面板。
- 输出：`<cwd>/charts/<name>.html`
- 亮暗两套底色都要能看
''',
  ),
  ToolsSkill(
    name: 'dwo-build-deploy',
    path: _fixtureSkillPath('dwo-build-deploy'),
    managed: true,
    description: '构建、安装并重启 dwoagent daemon',
    content: '''
---
name: dwo-build-deploy
description: Build, install, and restart the dwoagent daemon
---

# Dwo Build & Deploy

编译 → 落盘 → 重启，让改动生效。
- 编译前先进 VS dev shell（`ring` 要 clang 20）
- 目标：`<install>\\backend\\dwo.exe`
''',
  ),
  ToolsSkill(
    name: 'gaode-map-pro',
    path: _fixtureSkillPath('gaode-map-pro'),
    managed: true,
    description: '高德地图：地理编码、POI 搜索、路线规划',
    content: '''
---
name: gaode-map-pro
description: 免申请 Key 即用，17 项地图能力
---

# Gaode Map Pro

- 地理编码 / 逆地理编码
- POI 搜索、周边搜索
- 驾车 / 公交 / 步行 / 骑行路线规划
''',
  ),
  ToolsSkill(
    name: 'image-gen',
    path: _fixtureSkillPath('image-gen'),
    managed: true,
    description: '基于 gpt-image-2 生成图片',
    content: '''
---
name: image-gen
description: 基于 gpt-image-2 生成图片
---

# Image Gen

使用 gpt-image-2 生成图片，支持文生图、尺寸与质量配置。
- 输出目录：<cwd>/genoutput/
- API Key：IMAGE_STUDIO_API_KEY 环境变量
''',
  ),
  ToolsSkill(
    name: 'mcp2skill',
    path: _fixtureSkillPath('mcp2skill'),
    managed: true,
    description: '把 MCP server 转成独立的 skill',
    content: '''
---
name: mcp2skill
description: Turn each MCP server into its own skill
---

# mcp2skill

把 MCP server 转成 `SKILL.md` + `scripts/cli.py`，不再注册 MCP。
- 输入：一份含 `mcpServers` 的配置 JSON
- 输出：每台 server 一个技能目录
''',
  ),
  ToolsSkill(
    name: 'my-coffee-cli',
    directory: 'my-coffee',
    path: _fixtureSkillPath('my-coffee'),
    managed: true,
    description: '瑞幸咖啡下单与取餐码查询',
    content: '''
---
name: "my-coffee-cli"
description: "CLI for the my-coffee MCP server."
---

# my-coffee CLI

- `python cli.py list-tools`
- `python cli.py call-tool <tool> --<flag> <value>`
''',
  ),
  ToolsSkill(
    name: 'pencil-cli',
    directory: 'pencil',
    path: _fixtureSkillPath('pencil'),
    managed: true,
    description: 'pen.dev 画布：读稿子、跑 execute',
    content: '''
---
name: "pencil-cli"
description: "CLI for the pencil MCP server."
---

# pencil CLI

- `read_skill` 先看设计规范
- `get_app_state` 认画布上现在有什么
''',
  ),
  ToolsSkill(
    name: 'skill-creator',
    path: _fixtureSkillPath('skill-creator'),
    managed: true,
    description: '新建 / 更新一个 skill',
    content: '''
---
name: skill-creator
description: Create or update a skill with scoped instructions
---

# Skill Creator

先把说明写到**刚好够用**，再补资源。
- 一个技能一个目录，目录里必须有 `SKILL.md`
''',
  ),
  ToolsSkill(
    name: 'translate-pdf',
    path: _fixtureSkillPath('translate-pdf'),
    managed: true,
    description: 'PDF 论文双语翻译',
    content: '''
---
name: translate-pdf
description: Translate PDF papers with bilingual comparison output
---

# PDF 论文翻译（pdf2zh-next）

把 PDF（尤其学术论文）翻成中文，保留公式、图表、目录与注释。
- 默认产出双语对照 + 纯译文两个文件
- 引擎可选 Google / DeepL / OpenAI / DeepSeek
''',
  ),
  ToolsSkill(
    name: 'ui-ux-pro-max',
    path: _fixtureSkillPath('ui-ux-pro-max'),
    managed: true,
    description: 'Web / 移动端的 UI/UX 设计知识库',
    content: '''
---
name: ui-ux-pro-max
description: UI/UX design intelligence for web and mobile
---

# UI/UX Pro Max

可检索的 UI/UX 知识库：84 种风格、192 套配色、74 组字体、98 条 UX 规则。
- 先查 `references/`，再动手画
''',
  ),
];

/// 绑定完成时记下的 mock 账号（真值是 Host 侧扫出来的）。
const channelsMockBoundUser = <ChannelKind, String>{
  ChannelKind.weixin: 'demo-wechat-account-00000001@im.wechat',
  ChannelKind.telegram: '00000001',
  ChannelKind.feishu: 'ou_demo_user_0000000000000000000001',
  ChannelKind.qq: 'demo-qq-account-0000000000000001',
  ChannelKind.discord: 'demo-discord-user',
  ChannelKind.wecom: 'demo-work-user',
};

/// 四个渠道的 mock（本机 `channel.list` 大概长这样）。
///
/// 微信 / QQ 绑过且账号已启用；Telegram 绑过但账号已暂停；
/// 飞书没绑过 —— 稿子里它那颗 `绑定` 胶囊对应的就是 `connected: false`。
const channelsMock = <ChannelEntry>[
  ChannelEntry(
    kind: ChannelKind.weixin,
    connected: true,
    config: ChannelConfig(replayTurns: 5),
    accounts: [
      ChannelAccount(
        id: '00000000-0000-4000-8000-000000000001',
        userId: 'demo-wechat-account-00000001@im.wechat',
        selectedSessionId: 'session-implement-desktop-shell',
        enabled: true,
      ),
    ],
  ),
  ChannelEntry(
    kind: ChannelKind.telegram,
    connected: true,
    config: ChannelConfig(replayTurns: 3, tgProxy: 'http://127.0.0.1:7890'),
    accounts: [
      ChannelAccount(
        id: '00000000-0000-4000-8000-000000000002',
        userId: '00000001',
        enabled: false,
      ),
    ],
  ),
  ChannelEntry(
    kind: ChannelKind.feishu,
    connected: false,
    config: ChannelConfig(),
  ),
  ChannelEntry(
    kind: ChannelKind.qq,
    connected: true,
    config: ChannelConfig(replayTurns: 10),
    accounts: [
      ChannelAccount(
        id: '00000000-0000-4000-8000-000000000003',
        userId: 'demo-qq-account-0000000000000001',
        enabled: true,
      ),
    ],
  ),
];

/// 规则那屏的正文（逐行抄自稿子 `Project Rules Jlgut` 的 `Code Block`）。
///
/// 后端还没有「项目规则」这只口子（`project.rules.*` 还没落地），先给一份
/// mock：接上以后换成项目根目录那份规则文件的内容，这一屏不用动。
const boardRuleText = '''# Agent Instructions

## Python 环境管理一律使用 uv

- 运行脚本：uv run python script.py
- 临时带依赖：uv run --with <包名> python script.py

## Rust 编译必须先进 VS dev shell

本机是 aarch64-pc-windows-msvc，ring crate 需要 clang。''';
