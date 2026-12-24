import 'package:flutter/material.dart';

/// Dwo 语义色板。
///
/// 这是整个工程里**唯一**允许出现具体色值（hex）的地方。
/// 取值来源：`design file/frontend.pen` 的 `variables`（`$x` / `$light-x`
/// 成对存在）以及设计稿里直接硬编码的颜色（见
/// `docs/design/login-connection-spec.md` §2.2）。
///
/// 组件一律通过 `context.dwo` 取色，不写死 hex。
@immutable
class DwoColors extends ThemeExtension<DwoColors> {
  const DwoColors({
    required this.brightness,
    required this.surface,
    required this.chrome,
    required this.glassFill,
    required this.glassThumb,
    required this.selectedShadow,
    required this.glassTrack,
    required this.glassBorder,
    required this.glassInset,
    required this.panel,
    required this.dialog,
    required this.menu,
    required this.menuBorder,
    required this.menuHover,
    required this.textPrimary,
    required this.textSecondary,
    required this.textDisabled,
    required this.border,
    required this.borderSoft,
    required this.divider,
    required this.hover,
    required this.selected,
    required this.boardCard,
    required this.boardNavSelected,
    required this.accent,
    required this.onAccent,
    required this.splitAccent,
    required this.warning,
    required this.danger,
    required this.dangerAction,
    required this.chromeButtonFill,
    required this.chromeButtonBorder,
    required this.tileFill,
    required this.addTileFill,
    required this.rowFill,
    required this.inputFill,
    required this.composerFill,
    required this.composerActionIdle,
    required this.composerActionIdleForeground,
    required this.composerActionActive,
    required this.todoFill,
    required this.todoBorder,
    required this.userBubbleFill,
    required this.floatingShadow,
    required this.scrim,
    required this.badgeDefaultFill,
    required this.badgeDefaultForeground,
    required this.statusOk,
    required this.statusPillFill,
    required this.switchTrackOff,
    required this.switchTrackOn,
    required this.switchThumb,
    required this.switchTrackOffSmall,
    required this.chatToolText,
    required this.chatCodeSurface,
    required this.chatFrameBorder,
    required this.chatDiffDelSurface,
    required this.chatDiffAddSurface,
    required this.chatDiffDelText,
    required this.chatDiffAddText,
    required this.chatThinkBar,
    required this.chatSearchMatch,
    required this.chatSearchActiveMatch,
  });

  final Brightness brightness;

  // ── 面 ────────────────────────────────────────────────────────────────

  /// 工作区底色（`$surface` / `$light-surface`）：亮色 `#fcfcfe`。
  ///
  /// 选中的 Tab、底部状态条用的也是它（Tab 直接铺 `surface`、状态条本身
  /// 透明），所以这一处改完，整片白底是同一个色。
  final Color surface;

  /// 壳层底色（`$chrome` / `$light-chrome`）。
  final Color chrome;

  // ── 玻璃面（主应用壳层：搜索框、Tab、分段控件）────────────────────────

  /// 玻璃面填充（`$glass-fill` / `$light-glass-fill`）：搜索框。
  final Color glassFill;

  /// 玻璃"拇指"（`$glass-thumb` / `$light-glass-thumb`）：选中的 Tab、选中的分段。
  final Color glassThumb;

  /// 选中行 / 选中胶囊的投影：暗色是紧贴形状的一圈，亮色更淡更散 ——
  /// 亮底上直接用暗色那套会显成一条灰边（`#0000003d` 那档尤其明显）。
  ///
  /// offset 只留 1px：给到 2 的时候上面被吃掉、下面多一截，左右又只有 blur 那点
  /// 散射，看着就是「上下重、左右几乎没有」。所以亮色这条往下压到 (0, 1)，
  /// 颜色提一点补回侧面。
  final BoxShadow selectedShadow;

  /// 玻璃轨道（`$glass-track` / `$light-glass-track`）：分段控件的槽。
  final Color glassTrack;

  /// 玻璃描边（`$glass-border` / `$light-glass-border`）。
  final Color glassBorder;

  /// 玻璃“内嵌”面（`$glass-inset` / `$light-glass-inset`）。
  ///
  /// 渠道卡 / 技能行那颗 40×40 的图标块用它 —— 意思都是「比卡片再凹一档」
  /// （暗色压黑、亮色提白）。开关的关闭态轨道另立 [switchTrackOffSmall]：
  /// 那个两种主题里都得看得见，不能压黑。
  final Color glassInset;

  /// 连接设置 / 设置页的卡片面板（`#ffffffd9` / `#0b1220d9`）。
  final Color panel;

  /// 对话框底（`#ffffff` / `#0d1622`）。
  final Color dialog;

  /// 浮层菜单底（`#fffffff7` / `#141d28f7`）。
  final Color menu;

  /// 浮层菜单描边（`$menu-border` / `$light-menu-border`）。
  final Color menuBorder;

  /// 浮层菜单 hover（`$menu-hover` / `$light-menu-hover`）。
  final Color menuHover;

  // ── 文字 ──────────────────────────────────────────────────────────────

  final Color textPrimary;
  final Color textSecondary;
  final Color textDisabled;

  // ── 描边与交互态 ──────────────────────────────────────────────────────

  /// 常规描边（`$border` / `$light-border`）。
  final Color border;

  /// 弱描边（`$border-soft` / `$light-border-soft`），卡片与列表行默认用它。
  final Color borderSoft;

  /// 列表行之间的分隔线。
  final Color divider;

  final Color hover;
  final Color selected;

  // ── 项目看板页专属（`Project Board ebpEV`）─────────────────────────────

  /// 看板里会话卡片的底：`#2b3644` / `#f7f8fa`。
  ///
  /// 卡片是**实底**、不是 `$glass-fill`：它落在带色的分区列上（列底是分区色
  /// 12% 的半透明），再叠一层半透明会跟列底糊在一起，卡片的边界就看不出来了。
  final Color boardCard;

  /// 看板页内导航（`看板 / 会话 / 规则 / 规划任务`）**选中**那一颗的底。
  ///
  /// 暗色就是 `$selected`（`#ad4a5e79`）；亮色稿子给的是 `#f4f5f7` ——
  /// 比 `selected` 那颗 `#ffffffc2` 重一档。亮色下 `$selected` 铺在近白的
  /// `$surface` 上几乎看不出形状，导航那排又是**没有轨道的裸胶囊**
  /// （不像侧栏那条分段控件有 `$glass-track` 兜底），选中态只能靠这个底色。
  final Color boardNavSelected;

  // ── 主色与状态色 ──────────────────────────────────────────────────────

  final Color accent;
  final Color onAccent;

  /// 分屏的编辑态强调色（Tab 外圈 / 吸附预览）。
  ///
  /// 现在直接用普通选中态的蓝色，不再另起一套紫色。
  final Color splitAccent;
  final Color warning;
  final Color danger;

  /// 危险动作（“删除”菜单项 / 按钮图标）。
  /// 注意：它和 `$danger` 不是同一个值（`#e5484d` / `#ff6b6b` vs `#a43e3e` / `#e18383`）。
  final Color dangerAction;

  // ── 登录页 / 连接设置专属 ─────────────────────────────────────────────

  /// 圆角小按钮（主题切换、设置、关闭）的底：`#ffffffb3` / `#0b1220b3`。
  final Color chromeButtonFill;
  final Color chromeButtonBorder;

  /// 主机卡片底：`#ffffff` / `$chrome`。
  final Color tileFill;

  /// “添加远程连接”卡片底：`#ffffffb3` / `#141d28b3`。
  final Color addTileFill;

  /// 列表行底 / 次级按钮底：`#1d3a5c0f` / `#ffffff12`。
  final Color rowFill;

  /// 输入框底：`#1d3a5c0a` / `#ffffff12`。
  final Color inputFill;

  /// 输入条（聊天底部那条 `Dwo Anything`）的实底：亮色纯白 `#ffffff`，
  /// 暗色是玻璃轨道压在工作区底上的不透明实底 `#242931`。
  final Color composerFill;

  /// 输入条右下角那颗圆形动作键的底：草稿空着 / 上传没就绪时是
  /// [composerActionActive]（`#3566EF`）的淡色版 [composerActionIdle]，
  /// 图标用同色但更深的 [composerActionIdleForeground]；能发送 / 停止 / 继续时
  /// 换成实心 [composerActionActive]，图标用 [onAccent]（白）。
  final Color composerActionIdle;
  final Color composerActionIdleForeground;
  final Color composerActionActive;

  /// Todo / 状态 / 子 Agent 那块浮块的实底：亮色 `#ececec`，暗色同
  /// [composerFill]。它浮在对话上，底必须不透，否则底下的字会透上来。
  final Color todoFill;

  /// 浮块那圈 1px 描边（只画上 / 左 / 右三边，底边贴着输入条不画）：
  /// 亮色 `#e1e1e1`，暗色一层很淡的白。
  final Color todoBorder;

  final Color userBubbleFill;

  /// 浮在对话上的那几块的投影：输入条 + Todo / 状态 / 子 Agent 浮块。
  ///
  /// 参数跟 [selectedShadow]（侧栏选中行 / 选中胶囊）保持一致：贴边一圈很紧、
  /// 几乎没有扩散。这样输入条、浮块和"选中的一行"是同一套语言，整屏更安静；
  /// 对比过 blur 18 / offset (0,5) 的"浮起来"版本，用户最终选了这个。
  ///
  /// 颜色比 [selectedShadow] 重一档（亮色 18%、暗色 40%）：几何完全不动，
  /// 只是让贴边那圈更实一点，输入条和浮块的层次清楚些。
  ///
  /// 想要更"浮"的时候把亮色那组换成 blur 18、offset (0,5)、spread -2、
  /// 颜色 `0x1C203047` 即可（暗色 0x73000000 同几何）。
  final BoxShadow floatingShadow;

  /// 对话框背后的遮罩。
  final Color scrim;

  /// “默认”徽章：底 `#2f7ee61f` / `#5ea0ff26`，前景为主色。
  final Color badgeDefaultFill;
  final Color badgeDefaultForeground;

  /// 在线状态点、状态胶囊与绑定完成的打勾（两个主题同值）。
  final Color statusOk;
  final Color statusPillFill;

  final Color switchTrackOff;
  final Color switchTrackOn;
  final Color switchThumb;

  /// 小开关（32×18）关闭态的轨道（渠道卡行尾 / 技能行尾那两颗）。
  final Color switchTrackOffSmall;

  // ── 会话对话（`Session Chat JEYDx8` / `Chat States GVnqjL`）────────────

  /// 过程组里的次要文字：摘要行、工具名（`思考` / `读取` / `编辑`）、路径、
  /// 终端的 `$` 与命令行。
  ///
  /// 稿子里这几十处硬编码的是 `#8d9aab`（暗）/ `#56667a`（亮），**比
  /// `$text-2` 暗一档**（`textSecondary` 是 `#9eacbd` / `#647387`），
  /// 所以另立一个 token，不要拿 `textSecondary` 顶。
  final Color chatToolText;

  /// 代码块底：终端框和 diff 框共用（`#1a222d` / `#f7f9fb`）。
  final Color chatCodeSurface;

  /// 语法只改变前景色，选区和会话搜索各自绘制底色。
  Color get codeKeyword => brightness == Brightness.dark
      ? const Color(0xFFC5A5FF)
      : const Color(0xFF7841B5);
  Color get codeFunction => brightness == Brightness.dark
      ? const Color(0xFF82C1FF)
      : const Color(0xFF175DAD);
  Color get codeString => brightness == Brightness.dark
      ? const Color(0xFF91D6AB)
      : const Color(0xFF167046);
  Color get codeLiteral => brightness == Brightness.dark
      ? const Color(0xFFFFBD81)
      : const Color(0xFF9F4A12);
  Color get codeType => brightness == Brightness.dark
      ? const Color(0xFF69D2D6)
      : const Color(0xFF086B78);
  Color get codeVariable => brightness == Brightness.dark
      ? const Color(0xFFF69DB4)
      : const Color(0xFFA3375D);

  /// 终端框 / 「本轮修改」卡那圈描边：亮色 `#dfe5eb`（跟「读取图片」那张卡
  /// 同一种画法，只是颜色按稿子指定），暗色一层很淡的白。
  final Color chatFrameBorder;

  /// diff 里被删掉那一行的底（`#3b2529` / `#fbecec`）。
  final Color chatDiffDelSurface;

  /// diff 里新增那一行的底（`#1e3529` / `#e9f5ee`）。
  final Color chatDiffAddSurface;

  /// diff 行首那个 `-`（`#e18383` / `#c05252`）。
  final Color chatDiffDelText;

  /// diff 行首那个 `+`（`#5fbd8f` / `#2f9e68`）—— 终端跑完那个「完成」
  /// 圆点也用它。
  final Color chatDiffAddText;

  /// 思考全文左边那条竖线（`#3c4856` / `#dbe2ec`）。
  final Color chatThinkBar;

  /// 会话内搜索普通命中高亮底色（半透明暖琥珀，避免盖住 `SelectionArea` 选区）。
  final Color chatSearchMatch;

  /// 会话内搜索当前聚焦命中高亮底色（更醒目的暖橙半透明，翻页时一眼锁定）。
  final Color chatSearchActiveMatch;

  static const light = DwoColors(
    brightness: Brightness.light,
    surface: Color(0xFFFAFCFF),
    chrome: Color(0xFFE9F4FF),
    glassFill: Color(0xFFFFFFFF),
    glassThumb: Color(0xE0FFFFFF),
    selectedShadow: BoxShadow(
      color: Color(0x17102036),
      blurRadius: 4,
      offset: Offset(0, 1),
    ),
    glassTrack: Color(0x141D3A5C),
    glassBorder: Color(0xC2FFFFFF),
    glassInset: Color(0xFFF7F9FC),
    panel: Color(0xD9FFFFFF),
    dialog: Color(0xFFFFFFFF),
    menu: Color(0xF7FFFFFF),
    menuBorder: Color(0xFFD1D5DB),
    menuHover: Color(0xFFF4F5F7),
    textPrimary: Color(0xFF203047),
    textSecondary: Color(0xFF647387),
    textDisabled: Color(0x66203047),
    border: Color(0x2E4D6989),
    borderSoft: Color(0x244D6989),
    divider: Color(0x244D6989),
    hover: Color(0x7AFFFFFF),
    selected: Color(0xC2FFFFFF),
    boardCard: Color(0xFFFFFFFF),
    boardNavSelected: Color(0xFFF4F5F7),
    accent: Color(0xFF416FAF),
    onAccent: Color(0xFFFFFFFF),
    splitAccent: Color(0xFF416FAF),
    warning: Color(0xFF9B641E),
    danger: Color(0xFFA43E3E),
    dangerAction: Color(0xFFE5484D),
    chromeButtonFill: Color(0xB3FFFFFF),
    chromeButtonBorder: Color(0x244D6989),
    tileFill: Color(0xFFFFFFFF),
    addTileFill: Color(0xB3FFFFFF),
    rowFill: Color(0x0F1D3A5C),
    inputFill: Color(0x0A1D3A5C),
    composerFill: Color(0xFFFFFFFF),
    // 空态是 #3566EF 的淡色版，箭头用同一个蓝，不再另起一套冰蓝。
    composerActionIdle: Color(0xFFD7E0FC),
    composerActionIdleForeground: Color(0xFF3566EF),
    composerActionActive: Color(0xFF3566EF),
    todoFill: Color(0xFFECECEC),
    todoBorder: Color(0xFFE1E1E1),
    userBubbleFill: Color(0xFFE8F0F8),
    floatingShadow: BoxShadow(
      color: Color(0x2E102036),
      blurRadius: 4,
      offset: Offset(0, 1),
    ),
    scrim: Color(0x33000000),
    badgeDefaultFill: Color(0x1F2F7EE6),
    badgeDefaultForeground: Color(0xFF416FAF),
    statusOk: Color(0xFF15803D),
    statusPillFill: Color(0x1F16A34A),
    switchTrackOff: Color(0x261D3A5C),
    switchTrackOn: Color(0xFF416FAF),
    switchThumb: Color(0xFFFFFFFF),
    // 指示灯开在浅色卡片上：18% 的墨色，关掉时也看得见（白色那档这里是隐形的）。
    switchTrackOffSmall: Color(0x2E1D3A5C),
    chatToolText: Color(0xFF56667A),
    chatCodeSurface: Color(0xFFF7F9FB),
    chatFrameBorder: Color(0xFFDFE5EB),
    chatDiffDelSurface: Color(0xFFFBECEC),
    chatDiffAddSurface: Color(0xFFE9F5EE),
    chatDiffDelText: Color(0xFFC05252),
    chatDiffAddText: Color(0xFF2F9E68),
    chatThinkBar: Color(0xFFDBE2EC),
    chatSearchMatch: Color(0x5CF5B937),
    chatSearchActiveMatch: Color(0x94F58A1C),
  );

  static const dark = DwoColors(
    brightness: Brightness.dark,
    surface: Color(0xFF11171F),
    chrome: Color(0xFF141D28),
    glassFill: Color(0x14FFFFFF),
    glassThumb: Color(0xE03E4E62),
    selectedShadow: BoxShadow(
      color: Color(0x3D000000),
      blurRadius: 2,
      offset: Offset(0, 1),
    ),
    glassTrack: Color(0x14FFFFFF),
    glassBorder: Color(0x1CFFFFFF),
    glassInset: Color(0x38000000),
    panel: Color(0xD90B1220),
    dialog: Color(0xFF0D1622),
    menu: Color(0xF7141D28),
    menuBorder: Color(0x24FFFFFF),
    menuHover: Color(0x14FFFFFF),
    textPrimary: Color(0xFFEDF5FF),
    textSecondary: Color(0xFF9EACBD),
    textDisabled: Color(0x66EDF5FF),
    border: Color(0x1CFFFFFF),
    borderSoft: Color(0x12FFFFFF),
    divider: Color(0x12FFFFFF),
    hover: Color(0x12FFFFFF),
    selected: Color(0xAD4A5E79),
    boardCard: Color(0xFF2B3644),
    boardNavSelected: Color(0xAD4A5E79),
    accent: Color(0xFF80B3FF),
    onAccent: Color(0xFF0A1628),
    splitAccent: Color(0xFF80B3FF),
    warning: Color(0xFFD7A566),
    danger: Color(0xFFE18383),
    dangerAction: Color(0xFFFF6B6B),
    chromeButtonFill: Color(0xB30B1220),
    chromeButtonBorder: Color(0x1CFFFFFF),
    tileFill: Color(0xFF141D28),
    addTileFill: Color(0xB3141D28),
    rowFill: Color(0x12FFFFFF),
    inputFill: Color(0x12FFFFFF),
    composerFill: Color(0xFF242931),
    composerActionIdle: Color(0xFF2A3B60),
    composerActionIdleForeground: Color(0xFFA6B8FF),
    composerActionActive: Color(0xFF3566EF),
    todoFill: Color(0xFF242931),
    todoBorder: Color(0x24FFFFFF),
    userBubbleFill: Color(0x14FFFFFF),
    floatingShadow: BoxShadow(
      color: Color(0x66000000),
      blurRadius: 2,
      offset: Offset(0, 1),
    ),
    scrim: Color(0x52000000),
    badgeDefaultFill: Color(0x265EA0FF),
    badgeDefaultForeground: Color(0xFF80B3FF),
    statusOk: Color(0xFF16A34A),
    statusPillFill: Color(0x1F16A34A),
    switchTrackOff: Color(0x2EFFFFFF),
    switchTrackOn: Color(0xFF80B3FF),
    switchThumb: Color(0xFFFFFFFF),
    switchTrackOffSmall: Color(0x2EFFFFFF),
    chatToolText: Color(0xFF8D9AAB),
    chatCodeSurface: Color(0xFF1A222D),
    chatFrameBorder: Color(0x1FFFFFFF),
    chatDiffDelSurface: Color(0xFF3B2529),
    chatDiffAddSurface: Color(0xFF1E3529),
    chatDiffDelText: Color(0xFFE18383),
    chatDiffAddText: Color(0xFF5FBD8F),
    chatThinkBar: Color(0xFF3C4856),
    chatSearchMatch: Color(0x4DD7A566),
    chatSearchActiveMatch: Color(0x99EB9230),
  );

  @override
  DwoColors copyWith({
    Brightness? brightness,
    Color? surface,
    Color? chrome,
    Color? glassFill,
    Color? glassThumb,
    BoxShadow? selectedShadow,
    Color? glassTrack,
    Color? glassBorder,
    Color? glassInset,
    Color? panel,
    Color? dialog,
    Color? menu,
    Color? menuBorder,
    Color? menuHover,
    Color? textPrimary,
    Color? textSecondary,
    Color? textDisabled,
    Color? border,
    Color? borderSoft,
    Color? divider,
    Color? hover,
    Color? selected,
    Color? boardCard,
    Color? boardNavSelected,
    Color? accent,
    Color? onAccent,
    Color? splitAccent,
    Color? warning,
    Color? danger,
    Color? dangerAction,
    Color? chromeButtonFill,
    Color? chromeButtonBorder,
    Color? tileFill,
    Color? addTileFill,
    Color? rowFill,
    Color? inputFill,
    Color? composerFill,
    Color? composerActionIdle,
    Color? composerActionIdleForeground,
    Color? composerActionActive,
    Color? todoFill,
    Color? todoBorder,
    Color? userBubbleFill,
    BoxShadow? floatingShadow,
    Color? scrim,
    Color? badgeDefaultFill,
    Color? badgeDefaultForeground,
    Color? statusOk,
    Color? statusPillFill,
    Color? switchTrackOff,
    Color? switchTrackOn,
    Color? switchThumb,
    Color? switchTrackOffSmall,
    Color? chatToolText,
    Color? chatCodeSurface,
    Color? chatFrameBorder,
    Color? chatDiffDelSurface,
    Color? chatDiffAddSurface,
    Color? chatDiffDelText,
    Color? chatDiffAddText,
    Color? chatThinkBar,
    Color? chatSearchMatch,
    Color? chatSearchActiveMatch,
  }) => DwoColors(
    brightness: brightness ?? this.brightness,
    surface: surface ?? this.surface,
    chrome: chrome ?? this.chrome,
    glassFill: glassFill ?? this.glassFill,
    glassThumb: glassThumb ?? this.glassThumb,
    selectedShadow: selectedShadow ?? this.selectedShadow,
    glassTrack: glassTrack ?? this.glassTrack,
    glassBorder: glassBorder ?? this.glassBorder,
    glassInset: glassInset ?? this.glassInset,
    panel: panel ?? this.panel,
    dialog: dialog ?? this.dialog,
    menu: menu ?? this.menu,
    menuBorder: menuBorder ?? this.menuBorder,
    menuHover: menuHover ?? this.menuHover,
    textPrimary: textPrimary ?? this.textPrimary,
    textSecondary: textSecondary ?? this.textSecondary,
    textDisabled: textDisabled ?? this.textDisabled,
    border: border ?? this.border,
    borderSoft: borderSoft ?? this.borderSoft,
    divider: divider ?? this.divider,
    hover: hover ?? this.hover,
    selected: selected ?? this.selected,
    boardCard: boardCard ?? this.boardCard,
    boardNavSelected: boardNavSelected ?? this.boardNavSelected,
    accent: accent ?? this.accent,
    onAccent: onAccent ?? this.onAccent,
    splitAccent: splitAccent ?? this.splitAccent,
    warning: warning ?? this.warning,
    danger: danger ?? this.danger,
    dangerAction: dangerAction ?? this.dangerAction,
    chromeButtonFill: chromeButtonFill ?? this.chromeButtonFill,
    chromeButtonBorder: chromeButtonBorder ?? this.chromeButtonBorder,
    tileFill: tileFill ?? this.tileFill,
    addTileFill: addTileFill ?? this.addTileFill,
    rowFill: rowFill ?? this.rowFill,
    inputFill: inputFill ?? this.inputFill,
    composerFill: composerFill ?? this.composerFill,
    composerActionIdle: composerActionIdle ?? this.composerActionIdle,
    composerActionIdleForeground:
        composerActionIdleForeground ?? this.composerActionIdleForeground,
    composerActionActive: composerActionActive ?? this.composerActionActive,
    todoFill: todoFill ?? this.todoFill,
    todoBorder: todoBorder ?? this.todoBorder,
    userBubbleFill: userBubbleFill ?? this.userBubbleFill,
    floatingShadow: floatingShadow ?? this.floatingShadow,
    scrim: scrim ?? this.scrim,
    badgeDefaultFill: badgeDefaultFill ?? this.badgeDefaultFill,
    badgeDefaultForeground:
        badgeDefaultForeground ?? this.badgeDefaultForeground,
    statusOk: statusOk ?? this.statusOk,
    statusPillFill: statusPillFill ?? this.statusPillFill,
    switchTrackOff: switchTrackOff ?? this.switchTrackOff,
    switchTrackOn: switchTrackOn ?? this.switchTrackOn,
    switchThumb: switchThumb ?? this.switchThumb,
    switchTrackOffSmall: switchTrackOffSmall ?? this.switchTrackOffSmall,
    chatToolText: chatToolText ?? this.chatToolText,
    chatCodeSurface: chatCodeSurface ?? this.chatCodeSurface,
    chatFrameBorder: chatFrameBorder ?? this.chatFrameBorder,
    chatDiffDelSurface: chatDiffDelSurface ?? this.chatDiffDelSurface,
    chatDiffAddSurface: chatDiffAddSurface ?? this.chatDiffAddSurface,
    chatDiffDelText: chatDiffDelText ?? this.chatDiffDelText,
    chatDiffAddText: chatDiffAddText ?? this.chatDiffAddText,
    chatThinkBar: chatThinkBar ?? this.chatThinkBar,
    chatSearchMatch: chatSearchMatch ?? this.chatSearchMatch,
    chatSearchActiveMatch: chatSearchActiveMatch ?? this.chatSearchActiveMatch,
  );

  @override
  DwoColors lerp(ThemeExtension<DwoColors>? other, double t) {
    if (other is! DwoColors) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return DwoColors(
      brightness: t < 0.5 ? brightness : other.brightness,
      surface: mix(surface, other.surface),
      chrome: mix(chrome, other.chrome),
      glassFill: mix(glassFill, other.glassFill),
      glassThumb: mix(glassThumb, other.glassThumb),
      selectedShadow: BoxShadow.lerp(selectedShadow, other.selectedShadow, t)!,
      glassTrack: mix(glassTrack, other.glassTrack),
      glassBorder: mix(glassBorder, other.glassBorder),
      glassInset: mix(glassInset, other.glassInset),
      panel: mix(panel, other.panel),
      dialog: mix(dialog, other.dialog),
      menu: mix(menu, other.menu),
      menuBorder: mix(menuBorder, other.menuBorder),
      menuHover: mix(menuHover, other.menuHover),
      textPrimary: mix(textPrimary, other.textPrimary),
      textSecondary: mix(textSecondary, other.textSecondary),
      textDisabled: mix(textDisabled, other.textDisabled),
      border: mix(border, other.border),
      borderSoft: mix(borderSoft, other.borderSoft),
      divider: mix(divider, other.divider),
      hover: mix(hover, other.hover),
      selected: mix(selected, other.selected),
      boardCard: mix(boardCard, other.boardCard),
      boardNavSelected: mix(boardNavSelected, other.boardNavSelected),
      accent: mix(accent, other.accent),
      onAccent: mix(onAccent, other.onAccent),
      splitAccent: mix(splitAccent, other.splitAccent),
      warning: mix(warning, other.warning),
      danger: mix(danger, other.danger),
      dangerAction: mix(dangerAction, other.dangerAction),
      chromeButtonFill: mix(chromeButtonFill, other.chromeButtonFill),
      chromeButtonBorder: mix(chromeButtonBorder, other.chromeButtonBorder),
      tileFill: mix(tileFill, other.tileFill),
      addTileFill: mix(addTileFill, other.addTileFill),
      rowFill: mix(rowFill, other.rowFill),
      inputFill: mix(inputFill, other.inputFill),
      composerFill: mix(composerFill, other.composerFill),
      composerActionIdle: mix(composerActionIdle, other.composerActionIdle),
      composerActionIdleForeground: mix(
        composerActionIdleForeground,
        other.composerActionIdleForeground,
      ),
      composerActionActive: mix(
        composerActionActive,
        other.composerActionActive,
      ),
      todoFill: mix(todoFill, other.todoFill),
      todoBorder: mix(todoBorder, other.todoBorder),
      userBubbleFill: mix(userBubbleFill, other.userBubbleFill),
      floatingShadow: BoxShadow.lerp(floatingShadow, other.floatingShadow, t)!,
      scrim: mix(scrim, other.scrim),
      badgeDefaultFill: mix(badgeDefaultFill, other.badgeDefaultFill),
      badgeDefaultForeground: mix(
        badgeDefaultForeground,
        other.badgeDefaultForeground,
      ),
      statusOk: mix(statusOk, other.statusOk),
      statusPillFill: mix(statusPillFill, other.statusPillFill),
      switchTrackOff: mix(switchTrackOff, other.switchTrackOff),
      switchTrackOn: mix(switchTrackOn, other.switchTrackOn),
      switchThumb: mix(switchThumb, other.switchThumb),
      switchTrackOffSmall: mix(switchTrackOffSmall, other.switchTrackOffSmall),
      chatToolText: mix(chatToolText, other.chatToolText),
      chatCodeSurface: mix(chatCodeSurface, other.chatCodeSurface),
      chatFrameBorder: mix(chatFrameBorder, other.chatFrameBorder),
      chatDiffDelSurface: mix(chatDiffDelSurface, other.chatDiffDelSurface),
      chatDiffAddSurface: mix(chatDiffAddSurface, other.chatDiffAddSurface),
      chatDiffDelText: mix(chatDiffDelText, other.chatDiffDelText),
      chatDiffAddText: mix(chatDiffAddText, other.chatDiffAddText),
      chatThinkBar: mix(chatThinkBar, other.chatThinkBar),
      chatSearchMatch: mix(chatSearchMatch, other.chatSearchMatch),
      chatSearchActiveMatch: mix(
        chatSearchActiveMatch,
        other.chatSearchActiveMatch,
      ),
    );
  }
}
