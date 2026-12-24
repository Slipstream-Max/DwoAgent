import 'package:flutter/widgets.dart';

/// 界面统一使用 HarmonyOS Sans SC。会话里只有终端使用等宽字体。
abstract final class DwoFonts {
  /// `$font-ui`：正文。全站统一 HarmonyOS Sans SC。
  static const ui = 'HarmonyOS Sans SC';

  /// `$font-cjk`，所有中文文案。
  static const cjk = 'HarmonyOS Sans SC';

  /// `$font-brand`，只给两处 DwoAgent 字样用。
  static const brand = 'HarmonyOS Sans SC';

  /// `$font-mono`：终端等宽字体。
  static const mono = 'Fira Code';

  /// 等宽缺字时兜到正文。
  static const monoFallback = <String>['HarmonyOS Sans SC'];
}

/// 设计稿排版标尺。
///
/// 这里只定义字号/字重/字距，**不带颜色**；颜色在使用处从 `context.dwo` 取。
/// 语义同构的样式共享同一底层 `TextStyle` 常量，避免重复维护。
abstract final class DwoText {
  // ══ 基础标尺 ═════════════════════════════════════════════════════════════

  /// 登录页 `DwoAgent`：50 / w600。
  static const brand = TextStyle(
    fontFamily: DwoFonts.brand,
    fontSize: 50,
    fontWeight: FontWeight.w600,
    height: 1,
  );

  /// 页面标题（连接设置 26 / w700，设计稿字距 -0.87）。
  static const pageTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 26,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.87,
    height: 1.2,
  );

  /// 对话框标题：17 / w600。
  static const dialogTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 17,
    fontWeight: FontWeight.w600,
  );

  /// 面板小节标题（“远程连接”）：13 / w600。
  static const sectionTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 13,
    fontWeight: FontWeight.w600,
  );

  /// 表单 Label：13 / w600。
  static const fieldLabel = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 13,
    fontWeight: FontWeight.w600,
  );

  /// 卡片标题：16 / w600。
  static const tileTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 16,
    fontWeight: FontWeight.w600,
  );

  /// 列表行标题：15 / w600。
  static const rowTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
    fontWeight: FontWeight.w600,
  );

  /// 15 / normal（搜索占位、行标签、行值）。
  static const _size15 = TextStyle(fontFamily: DwoFonts.cjk, fontSize: 15);

  /// 15 / w500（列表主标题、技能名、任务执行名）。
  static const _size15Medium = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
    fontWeight: FontWeight.w500,
  );

  /// 14 / normal（输入框值、工具摘要、搜索框占位）。
  static const _size14 = TextStyle(fontFamily: DwoFonts.cjk, fontSize: 14);

  /// 14 / w500（次级按钮、页签、计数、筛子）。
  static const _size14Medium = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 14,
    fontWeight: FontWeight.w500,
  );

  /// 13.5 / w500（状态、分区计数、列尾按钮）。
  static const _size135Medium = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 13.5,
    fontWeight: FontWeight.w500,
  );

  /// 正文（输入框值 / 行文字）：13.5。
  static const body = TextStyle(fontFamily: DwoFonts.cjk, fontSize: 13.5);

  /// 小正文：13。
  static const bodySmall = TextStyle(fontFamily: DwoFonts.cjk, fontSize: 13);

  /// 按钮文字（次级 w500）：13 / w500。
  static const button = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 13,
    fontWeight: FontWeight.w500,
  );

  /// 按钮文字（主按钮 w600）：13 / w600。
  static const buttonStrong = sectionTitle;

  /// 提示文字（Token 说明）：11.5。
  static const hint = TextStyle(fontFamily: DwoFonts.cjk, fontSize: 11.5);

  /// 徽章文字：11.5 / w600。
  static const badge = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 11.5,
    fontWeight: FontWeight.w600,
  );

  /// 卡片描述（地址）与列表行地址：12 / 11。
  static const mono = TextStyle(fontFamily: DwoFonts.cjk, fontSize: 12);

  static const monoSmall = TextStyle(fontFamily: DwoFonts.cjk, fontSize: 11);

  /// 输入框里的地址：12.5。
  static const monoInput = TextStyle(fontFamily: DwoFonts.cjk, fontSize: 12.5);

  /// 输入框里的 token（掩码）：11.5。
  static const monoToken = hint;

  // ══ 主应用壳层 ═══════════════════════════════════════════════════════════

  /// 侧栏品牌 `DwoAgent`：22 / w600 / lineHeight 1。
  static const shellBrand = TextStyle(
    fontFamily: DwoFonts.brand,
    fontSize: 22,
    fontWeight: FontWeight.w600,
    height: 1,
  );

  /// 壳层行文字（导航项 / 会话行 / 状态栏按钮）：15 / w500 / 字距 -0.5。
  static const shellRow = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    letterSpacing: -0.5,
  );

  /// Tab 标题：15 / w500 / 字距 -0.48。
  static const shellTab = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    letterSpacing: -0.48,
  );

  /// 搜索框提示「搜索」：15 / normal。
  static const shellSearchHint = _size15;

  // ── Spotlight 搜索面板 ───────────────────────────────────────────────

  /// 搜索输入：17 / normal / 字距 -0.3。
  static const shellSpotlightInput = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 17,
    letterSpacing: -0.3,
  );

  /// 分组标题：12 / w600 / 字距 0.2。
  static const shellSpotlightGroup = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.2,
  );

  /// 结果标题：15 / w500 / 字距 -0.4。
  static const shellSpotlightItem = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    letterSpacing: -0.4,
  );

  /// 结果说明 / 路径：12.5 / normal / 字距 -0.1。
  static const shellSpotlightMeta = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 12.5,
    letterSpacing: -0.1,
  );

  /// 分区里的会话行标题：与聊天正文完全同档（15 / Regular / 无字距）。
  ///
  /// 不写 w500：字体只带 400 / 600 两档，声明 500 会回退到 600，同一字号下
  /// 侧栏看起来会比聊天正文更粗更大。这里统一成正文的 400。
  static const shellSessionTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
  );

  /// 分区名（`进行中`）：15 / w600 / 字距 -0.48。
  static const shellSectionName = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.48,
  );

  /// 分区行尾的计数（`3`）：13 / normal / 字距 -0.45。
  static const shellSectionCount = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 13,
    letterSpacing: -0.45,
  );

  /// 弹层项标题：15 / w500 / 字距 -0.35。
  static const shellMenuItem = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    letterSpacing: -0.35,
  );

  /// 弹层项说明：13 / normal。
  static const shellMenuDesc = bodySmall;

  /// 菜单行的附加 meta：13 / normal / 字距 -0.4。
  static const shellMenuMeta = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 13,
    letterSpacing: -0.4,
  );

  /// 模型列表里的 provider 名：13 / w500。
  static const shellMenuSection = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 13,
    fontWeight: FontWeight.w500,
  );

  /// 空态大字：30 / w500 / lineHeight 1.25。
  static const shellPrompt = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 30,
    fontWeight: FontWeight.w500,
    height: 1.25,
  );

  /// Composer 提示（`Dwo Anything`）：15 / normal / 字距 -0.53 / lineHeight 1.78。
  static const shellComposerHint = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 15,
    letterSpacing: -0.53,
    height: 1.78,
  );

  /// 输入条上附件那条文件的名字（13）和大小（12）。
  static const shellAttachName = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 13,
    letterSpacing: -0.2,
  );
  static const shellAttachSize = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 12,
    letterSpacing: -0.2,
  );

  /// 工作区小标题与文件变更计数。
  static const shellWorkCaption = bodySmall;

  /// 侧栏分组标题：15 / w500 / 字距 -0.2。
  static const shellSectionHeader = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    letterSpacing: -0.2,
  );

  // ── 对话框与技能添加 ──────────────────────────────────────────────────

  static const shellSectionDialogLabel = button;
  static const shellSectionDialogButton = _size14Medium;
  static const shellSectionDialogInput = _size14;

  static const toolsAddDropTitle = _size135Medium;
  static const toolsAddDropHint = monoInput;
  static const toolsAddFolderName = button;
  static const toolsAddFolderPath = hint;
  static const toolsAddFolderError = mono;

  // ══ 会话对话 ═════════════════════════════════════════════════════════════

  /// 助手正文：15 / lineHeight 1.6。
  static const shellChatBody = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
    height: 1.6,
  );

  /// 用户气泡里的文字：15 / lineHeight 1.5。
  static const shellChatBubble = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
    height: 1.5,
  );

  /// 过程组摘要 / 工具名 / 路径：15，与会话正文同一档。
  static const shellChatTool = _size15;

  /// 折叠的工作过程摘要：与会话正文一致。
  static const shellChatToolSummary = _size15;
  static const shellChatPath = _size15;

  /// 终端的命令与输出共用等宽字体。
  static const shellChatTerminal = TextStyle(
    fontFamily: DwoFonts.mono,
    fontFamilyFallback: DwoFonts.monoFallback,
    fontSize: 13,
    height: 1.62,
  );

  /// 终端退出状态和耗时。
  static const shellChatTerminalFoot = TextStyle(
    fontFamily: DwoFonts.mono,
    fontFamilyFallback: DwoFonts.monoFallback,
    fontSize: 13,
  );

  /// 文件预览、差异和 Markdown 代码。
  static const shellChatCode = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 13,
    height: 1.62,
  );

  /// 思考全文：15 / lineHeight 1.6。
  static const shellChatThink = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
    height: 1.6,
  );

  /// 会话辅助文字，包括轨迹时间、轮次、状态和消息数。
  static const shellChatFoot = bodySmall;

  // ══ 工作区页面：工具 / 频道 / 任务 ════════════════════════════════════════

  /// 页标题 `Tools`：28 / w700 / 字距 -0.93。
  static const pageTitleLarge = TextStyle(
    fontFamily: DwoFonts.ui,
    fontSize: 28,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.93,
  );

  /// 详情页标题（技能名 / 路径）：26 / w700 / lineHeight 1.2。
  static const detailTitleMono = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 26,
    fontWeight: FontWeight.w700,
    height: 1.2,
  );

  static const sectionHead = rowTitle;
  static const sectionCount = _size14Medium;
  static const toolsRowName = _size15Medium;
  static const toolsRowDesc = bodySmall;
  static const toolsSearchHint = _size14;
  static const buttonSmall = _size14Medium;
  static const rowLabel = _size15;
  static const rowValue = _size15;
  static const rowValueMono = _size15;
  static const settingsRowTitle = _size15Medium;
  static const settingsChipLabel = button;

  /// 内容块（`SKILL.md` 全文）：mono 13.5 / lineHeight 1.7。
  static const toolsCode = TextStyle(
    fontFamily: DwoFonts.mono,
    fontFamilyFallback: DwoFonts.monoFallback,
    fontSize: 13.5,
    height: 1.7,
  );

  // ── 频道 / 任务页 ────────────────────────────────────────────────────────

  /// 详情 / 编辑器页的页标题：26 / w700 / 行高 1.3。
  static const detailTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 26,
    fontWeight: FontWeight.w700,
    height: 1.3,
  );

  /// 频道名：17 / w600 / 行高 1.4。
  static const channelName = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 17,
    fontWeight: FontWeight.w600,
    height: 1.4,
  );

  /// `绑定` 胶囊里的字：12.5 / w500 / 行高 1。
  static const channelBind = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 12.5,
    fontWeight: FontWeight.w500,
    height: 1,
  );

  /// 任务名：16.5 / w600 / 行高 1.35。
  static const taskName = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 16.5,
    fontWeight: FontWeight.w600,
    height: 1.35,
  );

  static const taskMeta = bodySmall;

  /// 任务指令：13 / normal / 行高 1.55。
  static const taskPrompt = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 13,
    height: 1.55,
  );

  static const scheduleChip = button;
  static const runStatus = _size135Medium;
  static const runJob = _size15Medium;
  static const runSource = bodySmall;
  static const runTime = body;

  /// `执行历史` 小节标题：16 / w700。
  static const historyTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 16,
    fontWeight: FontWeight.w700,
  );

  static const filterLabel = _size14Medium;
  static const dayLabel = button;

  /// 绑定对话框里的绑定码（`DWO-7F3K`）：22 / w600。
  static const bindCode = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 22,
    fontWeight: FontWeight.w600,
  );

  // ══ 项目看板页 ═══════════════════════════════════════════════════════════

  static const boardNavLabel = _size14Medium;
  static const boardNavLabelActive = rowTitle;

  /// 分区（列）标题：15 / w600。
  static const boardColumnTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 15,
    fontWeight: FontWeight.w600,
  );

  static const boardColumnCount = _size135Medium;

  /// 会话卡片标题：14.5 / w500 / 行高 1.45。
  static const boardCardTitle = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 14.5,
    fontWeight: FontWeight.w500,
    height: 1.45,
  );

  static const boardNewSession = _size135Medium;

  /// 会话视图搜索框占位：14.5 / normal。
  static const boardSearchHint = TextStyle(
    fontFamily: DwoFonts.cjk,
    fontSize: 14.5,
  );

  static const boardFilterLabel = _size14Medium;
  static const boardRowTitle = _size15Medium;
  static const boardRowDesc = bodySmall;
  static const boardStatusLabel = _size135Medium;
  static const sectionSettingsLabel = button;
}
