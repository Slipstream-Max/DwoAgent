# 赤铎桌面端 · DwoAgent Desktop

手机与桌面共用 Flutter 客户端。首次连接、电脑授权和跨端联调步骤见[手机连接与远程终端](docs/mobile.md)。

DwoAgent 的跨平台 Flutter 桌面工作台（支持 **Windows x64/ARM64**、**macOS Apple Silicon** 与 **Linux x64**）。通过 `packages/dwo_rpc` 提供的单一双工通道（本机走每用户隔离的 IPC，远程走带 Token 鉴权的 WebSocket）同时承载 Management RPC v4 与 ACP v2 实时聊天。

> 桌面端是独立常驻守护进程 `dwo` 的客户端与控制台。关闭或退出客户端窗口不会取消后端正在执行的任务；如需连带退出本机后端，可在「设置 → 设备与连接 → 本机」中点击「完全退出」。

## 核心功能

- **本地语音输入**。桌面、迷你窗和手机共用输入框。点击麦克风可按需下载 X-ASR 480 ms。进入「设置 → 本地语音输入」可安装、删除或[导入已下载的模型](packages/dwo_speech/README.md#离线安装)。麦克风只在开始听写时请求权限。输入框左侧回形针提供附件和斜杠命令，键盘直接输入 `/` 仍可使用。

- **项目、看板与收件箱工作区**：侧栏集中展示工具、规划任务、频道、未读收件箱、置顶会话、项目分组会话与无归属会话；支持为每个项目打开独立看板（看板分栏 / 会话列表 / `AGENTS.md` 规则编辑器 / 快捷跳转规划任务）与 Spotlight 全局检索。
- **多标签与 2×2 分屏并行**：Chrome 风格标签页可自由切换或拖入工作区形成左右双分、左二右一、左一右二或 2×2 四分屏；每个窗格拥有独立会话上下文、输入条、Todo 条与状态栏。
- **富媒体流式对话**：基于 ACP v2 接收与回放正文、推理思考、终端流式字节输出、多文件 Git Diff、子会话 A2A Relay 胶囊与 [生成 UI 看板、图表和表单](docs/openui.md)；内建 512 字符分段流式 Markdown、容错 LaTeX 数学公式、Mermaid 图表与 SVG 源码/预览卡片（支持拖拽平移与滚轮缩放）。
- **编辑重绕、分支与输入预测**：支持就地编辑历史用户消息并重绕后续上下文（`session.prompt.edit`）、按单条消息分支出新会话（`session.add` 带 `fromSessionId`），以及开启可选的下一句幽灵文本输入预测（Tab 采纳）。
- **上下文预算与内存控制**：状态栏上下文环与浮层展示已用 Token、后台预压缩区间、硬压缩线与输出预留；聊天记录采用视口锚定与按轮次预算裁剪（可见最多 25 轮、后台最多 5 轮、共享预算 8 MiB），全局图片解码缓存上限 64 MiB。
- **规划任务列表与甘特图**：以项目分组管理一次性与周期 Cron 任务，可在列表视图（含执行历史）与 3 天/周时间轴甘特图之间切换，支持立即运行、暂停/恢复与编辑。
- **六大消息渠道 & Skills**：图形化绑定与管理微信、QQ、飞书、Telegram、Discord、企业微信多账号（支持账号备注、流式回复、输出模式、代理与跨会话主动推送）；可视化浏览、搜索、启用/停用或拖拽安装本地 Skills。
- **原生视觉与首次引导**：Windows 11（Acrylic）/ Windows 10（BlurBehind）与 macOS 原生毛玻璃（Linux 使用不透明云图底），启动前完成主题/字号与资源预热避免闪烁；全新安装提供两步式 Onboarding 引导（模型预设 + 消息频道）。
- **本地生命周期与隐私诊断**：支持简体中文/英文与浅色/深色/跟随系统主题；可在本机开启后端开机自启与电源“永不关闭”策略；
  「关于」页的更新检查使用持久化随机安装 ID 去重统计，崩溃报告仅在用户开启并确认后发送。

## 目录结构

~~~text
desktop/
|- lib/
|  |- app.dart / main.dart        应用启动、clamped 字体与窗口预热
|  |- app_shell/                  毛玻璃、图片缓存上限 (64 MiB)、启动窗与 Linux 窗口框
|  |- daemon/                     守护进程连接与仓储封装
|  |- design/                     Design Tokens（颜色、字号、间距）与公共组件库
|  |- features/
|  |  |- board/                   项目看板、会话表与 AGENTS.md 规则编辑器
|  |  |- channels/                6 个消息渠道网格、详情弹窗与多账号控制
|  |  |- connection/              本地/远程连接配置、安全存储与重连门控
|  |  |- notifications/           桌面系统通知与提示音调度
|  |  |- onboarding/              首次启动两步引导流
|  |  |- settings/                常规、提示词与规则、供应商与模型、设备与连接、归档、关于
|  |  |- shell/                   主壳层、侧栏、标签页、2×2 分屏、富媒体聊天、输入条与状态栏
|  |  |- tasks/                   规划任务列表、甘特图与新建/编辑弹窗
|  |  |- theme/                   亮/暗/跟随系统主题管理
|  |  `- tools/                   已安装 Skills 管理与拖拽安装
|  |- l10n/                       简体中文 / English 本地化表
|  |- protocol/acp/               ACP v2 客户端、事件归约、终端文本与 Diff 解析
|  `- storage/                    本机路径解析、配置持久化与系统安全存储
|- packages/
|  |- dwo_rpc/                    纯 Dart 管理 RPC v4 与 ACP v2 复用连接包
|  |- dwo_speech/                 本机麦克风采集、模型管理与离线听写
|  `- flutter_secure_storage_windows/   Windows ARM64 FFI 安全存储实现
|- assets/                        品牌 SVG、渠道图标、云图背景与内嵌字体
|- test/                          单元测试、集成测试与 Golden 视觉基线
`- docs/                          桌面端设计、协议与专项说明文档
~~~

## 开发、测试与构建

> 运行与构建桌面端前，需已安装匹配的 Flutter SDK（pubspec 指定 Dart SDK `^3.13.0-236.0.dev`）及对应平台的 C/C++ 工具链。

~~~bash
cd desktop
flutter pub get
flutter analyze
flutter test
~~~

运行 `dwo_rpc` 独立测试（不依赖真实 daemon）：

~~~bash
cd desktop/packages/dwo_rpc
dart analyze
dart run test/dwo_rpc_test.dart
dart run test/session_pagination_test.dart
dart run test/websocket_transport_test.dart
dart run test/request_deadline_test.dart
dart run test/local_connection_test.dart --mock
dart run test/endpoint_parity_test.dart
~~~

本地调试启动（连接本机已运行或随安装包启动的 daemon）：

~~~bash
flutter run -d windows   # 或 macos / linux
~~~

预编译版本见 [DwoAgent Releases](https://github.com/Slipstream-Max/DwoRelease/releases/latest)。

## 文档导航

完整文档目录见 [docs/README.md](docs/README.md)。

[Apache-2.0](../LICENSE) · [项目署名](../NOTICE) · [第三方声明](../THIRD_PARTY_NOTICES.md)
