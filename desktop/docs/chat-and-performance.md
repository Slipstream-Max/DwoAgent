# 聊天渲染与资源预算

桌面端的聊天核心围绕 ACP v2（`protocol/acp/`）与 `ChatRuntimeController` 构建，保证长会话流畅滚动、断线重连不丢消息以及内存受控。

## ACP v2 状态归约与回放

- **步骤稳定排序（`stepId` / `beforeStep`）**：依据 `_meta.dwo.stepId` 将同一模型调用步的思考过程、正文回答与工具调用归并排序，不依赖网络事件到达顺序；正在运行中插入的 steer 消息依据 `beforeStep` 精确插回对应步骤之前。
- **工具卡片与实时流**：
  - 终端工具（`terminal`）：`terminal_output_chunk` 按 base64 原始字节流顺序解码拼接并响应重连替换快照（`terminal_views`），避免重复追加或裁剪处乱码。
  - 文件编辑（`file_edit`）：在卡片中按文件逐一渲染增删行统计与彩色 Git Diff（支持折叠与一键复制）。
  - 规划进度与问卷：Todo 工具实时驱动输入条上方的折叠进度条；生成 UI 表单可以内嵌填写或在自由窗放大，提交后回到原会话。旧会话遗留的问卷仍支持回答与跳过。
  - 子会话与 A2A Relay：收到来自其他会话的消息时，根据 `_meta.dwo.relay` 在气泡上方绘制「来源会话标题 + 提问/回答」胶囊，点击可直接跳转到来源会话；`session_activity` 与工具卡关联展示子 Agent 派生与通信关系。
  - 系统通知（`_dwo_system_notification`）：压缩进度、模型重试、A2A 状态等均按 `messageId` 原地更新状态行并做本地化渲染。
- **编辑重绕与消息分支**：
  - 每条历史用户消息支持**编辑重绕**（调用 `session.prompt.edit`，删掉其后回合时弹窗确认重绕）与**分支创建**（调用 `session.add` 带 `fromSessionId` + `messageId`，在当前位置之前重建完整上下文生成新分支）。
  - 启用「会话预测」时，回合正常完成后调用只读 `session.prompt.suggest`，在输入条尾部渲染幽灵提示文本，按 `Tab` 键直接采纳。

## 富媒体渲染管线

`ChatMarkdown`（`lib/features/shell/widget/chat_markdown.dart`）针对高频流式吐字做了专门优化：

- **增量分块渲染**：在流式输出期间按顶层空行与 `512` 字符块切分（尾部保留 `192` 字符缓冲），已稳定的上文块直接缓存 Widget，避免每次流式 delta 导致整段长文重解析与重排（包含跨段落数学块/引用定义时自动退回整篇解析确保语法正确）。
- **定制 LaTeX 语法（`chat_markdown_latex.dart`）**：替换上游紧约束匹配，支持单行/多行 `$$...$$`、`\[...\]` 及行内 `$...$`、`\( ... \)`；中文标点、括号或加粗标记紧邻闭合 `$` 仍可正确识别，公式内部禁止裸 `$` 防止跨段吞并，同时避免 `$300 到 $400` 类货币文本误触发。
- **交互式 Mermaid 图表卡片（`chat_markdown_mermaid.dart`）**：支持 ```` ```mermaid ```` 围栏实时解析并缓存最近 32 条可渲染状态；卡片提供固定 420px 视口与自适应居中，支持鼠标拖拽平移、滚轮缩放、复制源码与 3x 像素比导出 PNG。
- **SVG 与图片画布（`chat_svg_card.dart` / `chat_zoom_canvas.dart`）**：```` ```svg ```` 代码块默认代码态（可一键切预览），行内 `![](*.svg)` 默认预览态（可切源码），与位图卡片共用 `ChatZoomCanvas` 拖拽缩放画布。

## 附件上传与远程传输

输入条将粘贴、拖入或挑选的图片/文件以内联占位符（`WidgetSpan`）形式嵌入正文编辑流：

- **本机直连**：直接读取或归一化图片（WebP），并通过路径/资源引用交给本机 daemon。
- **远程连接（`RemoteAttachmentUploader`）**：突破单帧大小限制，大于内联阈值的文件通过 Management RPC 分片流式上传（单文件上限 **50 MiB**，默认每片 **512 KiB**，`attachment.begin` → `attachment.chunk` → `attachment.finish` / `attachment.abort`），全程不将整文件编码为单一 base64 字符串，取消附件时立即中止远端临时文件。

## 内存与历史窗口预算

为防止长会话或高频切页导致桌面端内存持续上涨，运行时在多个层面对缓存做了硬性预算控制：

1. **节流合帧（16 ms）**：流式事件按约 60fps 窗口合并，每个会话同一窗口只向 UI 推送最新快照。
2. **懒加载与视口预取**：打开会话仅通过 `session.turn.list(turns: 0)` 获取目录索引与 Spine 并由 ACP 回放最近 3 轮；滚动列表时按当前视口动态触发 `session.turn.list(aroundTurnId: ..., radius: 0)` 按需水合单轮详情。
3. **LRU 历史裁剪（`ChatHistoryBudget`）**：
   - 可见窗格（含分屏窗格）最多保留 **25 轮**，优先钉住当前视口内轮次；
   - 后台标签页最多保留 **5 轮**且单会话预算 **1 MiB**；
   - 全部已缓存历史共享 **8 MiB** 总估算权重预算（超限时先清理后台会话，再清理可见会话的屏外旧轮次）。
4. **活跃运行态与图片缓存上限**：空闲未显示会话的 ACP 详情仅保留最近 4 个，关闭标签即发送 `session/close` 释放前端订阅；全局 `ImageCache` 硬性限制在 **64 MiB**（`dwoImageCacheMaxBytes`），避免大量高清截图或本地图片长期占用显存/内存。
