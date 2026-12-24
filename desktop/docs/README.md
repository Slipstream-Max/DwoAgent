# 桌面端文档

本目录记录 `desktop/`（Flutter 客户端）的界面架构、交互规范、原生适配与安全策略。

| 文档 | 内容 |
| --- | --- |
| [桌面工作区与核心功能](workspace-and-features.md) | 壳层布局、项目看板、Chrome 标签与 2×2 分屏、规划任务甘特图、频道、Skills、Onboarding 与设置 |
| [聊天渲染与资源预算](chat-and-performance.md) | ACP v2 回放与实时流、流式 Markdown / LaTeX / Mermaid / SVG、编辑重绕与分支、上下文预算与内存控制 |
| [生成 UI 视图与数据](openui.md) | Markdown 混排、自由窗、查询与回传、会话状态同步和 Flutter 兼容清单 |
| [连接、启动与生命周期](devices-and-connections.md) | Local-first 启动预热、原生毛玻璃、多设备切换、远程 WebSocket、本机自启/电源策略与安全存储 |
| [桌面系统通知](notifications.md) | Windows / macOS / Linux 原生系统通知、重放抑制、去重与防双响机制 |
| [关于、更新检查与诊断](about.md) | 版本识别、手动/定时元数据更新检查、安装统计与本地 `daemon.failed` 结构化诊断 |
| [dwo_rpc 包说明](../packages/dwo_rpc/README.md) | 本地命名管道 / Unix Socket 与 WebSocket 双工协议包及自测 |
