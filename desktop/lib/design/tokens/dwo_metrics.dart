import 'package:flutter/widgets.dart';

/// 设计稿尺寸常量。
///
/// 全部来自 `design file/frontend.pen`：登录页、连接设置页、卡片菜单、两个对话框。
/// 组件里不要写字面量尺寸，统一从这里取。
abstract final class DwoMetrics {
  // ── 玻璃页（登录页 / 连接设置页）──────────────────────────────────────

  /// 设计稿根帧尺寸（无边框圆角窗口的内容区）。
  static const page = Size(1192, 755);
  static const pageRadius = 16.0;

  /// 无边框窗口的**外框**尺寸。
  static const windowOuterSize = Size(1200, 760);

  /// Windows 11 顶层窗口的圆角；Linux 自绘对应轮廓（逻辑像素）。
  /// 原生点击区域同步使用 linux/runner/window_frame.cc 的 kCornerRadius。
  static const linuxWindowCornerRadius = 8.0;

  /// 窗口最小尺寸：**高度**恒定用它的 705（玻璃页按 755 高设计）；
  /// **宽度**不写死 —— `main()` 里按屏幕算（屏宽 ÷ 3，能缩到 1/3），这里
  /// 的值只是取不到屏幕尺寸时的兜底（普通 1440 屏的 1/3）。
  static const windowOuterMinSize = Size(480, 705);

  /// 「屏宽 ÷ 3」的下限：比这更窄，壳层就真的摆不下了（侧栏最小 200 +
  /// 工作区的最小可用宽度）。
  static const windowOuterMinWidthFloor = 460.0;

  // ── 玻璃小按钮（主题切换 / 设置 / 关闭）───────────────────────────────

  static const chromeButtonSize = 32.0;
  static const chromeButtonRadius = 8.0;
  static const chromeButtonIcon = 18.0;
  static const dialogCloseButtonSize = 26.0;
  static const dialogCloseButtonRadius = 7.0;
  static const dialogCloseIcon = 15.0;

  /// 窗口控制按钮（最小化 / 最大化 / 关闭）。
  ///
  /// 规格取自设计稿 `Settings Light` 的 `Window Controls`：每个 42×40、图标 14×14。
  static const windowControlWidth = 42.0;
  static const windowControlHeight = 40.0;
  static const windowControlIcon = 14.0;

  // ── 主机卡片 ──────────────────────────────────────────────────────────

  static const tileWidth = 224.0;
  static const tileHeight = 136.0;
  static const tileRadius = 14.0;
  static const tilePadding = 16.0;
  static const tileStatusHeight = 18.0;
  static const tileMoreButtonRadius = 6.0;

  // ── 列表行（连接设置）─────────────────────────────────────────────────

  static const rowHeight = 56.0;
  static const rowRadius = 10.0;
  static const rowPadding = EdgeInsets.symmetric(horizontal: 14);
  static const rowGap = 14.0;
  static const rowMoreButtonSize = 28.0;

  // ── 面板 ──────────────────────────────────────────────────────────────

  // ── 按钮 ──────────────────────────────────────────────────────────────

  /// 主/次按钮：对话框里高 36、圆角 9；“添加连接”高 30、圆角 8。
  static const buttonHeight = 36.0;
  static const buttonRadius = 9.0;
  static const buttonPadding = 14.0;
  static const buttonIconGap = 6.0;
  static const buttonIcon = 14.0;

  static const buttonCompactHeight = 30.0;
  static const buttonCompactRadius = 8.0;
  static const buttonCompactPadding = 12.0;

  /// 小节头那几颗（`添加技能` / `编辑` / `重新扫描`）：高 32 / 圆角 8 /
  /// 内边距 `[0,12]` / gap 6 / 图标 16（文字 14/w500，见 `DwoText.toolsAction`）。
  static const buttonSmallHeight = 32.0;
  static const buttonSmallRadius = 8.0;
  static const buttonSmallPadding = 12.0;
  static const buttonSmallGap = 6.0;
  static const buttonSmallIcon = 16.0;

  // ── 表单 ──────────────────────────────────────────────────────────────

  static const fieldGap = 7.0;
  static const fieldHeight = 40.0;
  static const fieldRadius = 9.0;
  static const fieldPadding = EdgeInsets.symmetric(horizontal: 12);

  // ── 对话框 ────────────────────────────────────────────────────────────

  static const dialogWidth = 480.0;
  static const dialogRadius = 16.0;
  static const dialogPadding = 24.0;
  static const dialogGap = 14.0;
  static const dialogHeadHeight = 28.0;
  static const dialogFooterHeight = 36.0;
  static const dialogFooterGap = 10.0;

  // ── 开关 ──────────────────────────────────────────────────────────────

  static const switchWidth = 42.0;
  static const switchHeight = 24.0;
  static const switchThumb = 18.0;
  static const switchInset = 3.0;

  /// 行里那颗**小开关**（工具页技能行 / 技能详情页头）：32×18、滑块 14、内缩 2。
  /// 关闭态的轨道是 `$glass-inset`（见 `DwoColors.glassInset`）—— 不是
  /// [switchTrackOff] 那档。
  static const switchSmallWidth = 32.0;
  static const switchSmallHeight = 18.0;
  static const switchSmallThumb = 14.0;
  static const switchSmallInset = 2.0;

  // ── 徽章 / 状态点 ─────────────────────────────────────────────────────

  static const statusPillHeight = 28.0;
  static const statusPillGap = 6.0;
  static const statusPillPadding = EdgeInsets.symmetric(horizontal: 11);
  static const statusDot = 8.0;

  // ── 浮层提示（toast）──────────────────────────────────────────────────

  /// 轻量提示：绝对定位，**不参与页面布局**，所以不会顶动卡片。
  static const toastHeight = 40.0;
  static const toastRadius = 10.0;
  static const toastMaxWidth = 520.0;
  static const toastPadding = EdgeInsets.symmetric(horizontal: 14);
  static const toastIcon = 14.0;

  /// 距窗口底部的距离：让开 Corner Bar（32 + 20）再多留一点。
  static const toastBottomOffset = 68.0;

  // ── 浮层菜单 ──────────────────────────────────────────────────────────

  static const menuWidth = 176.0;
  static const menuItemRadius = 8.0;

  /// 文本选择菜单（复制 / 粘贴 / 全选…）与选区 / 指针之间留 6。
  static const selectionMenuGap = 6.0;

  // ══ 主应用壳层（`01 Project h0VvKj` / `Session Chat JEYDx8`）══════════════

  /// 壳层窗口根帧尺寸（与登录页同尺寸，但不再套 `DwoGlassWindow`）。
  static const shellSize = Size(1192, 755);

  /// 外沿与分屏之间共用同一层玻璃，两个相邻窗格只留一条缝。
  static double shellFrameInset(double dpr) => snapToPixel(3, dpr);

  /// 按当前显示器的缩放比例对齐到物理像素，返回值仍是逻辑像素。
  static double snapToPixel(double value, double dpr) =>
      (value * dpr).roundToDouble() / dpr;

  static const shellFrameCorner = Radius.circular(6);

  /// 侧栏宽 252；Titlebar / Status Bar 高 40 / 44。
  static const shellSidebarWidth = 252.0;

  /// 拖拽调宽的范围。设计稿没画这个交互，范围是自己定的：窄到 200 还能看清
  /// 会话名，宽到 420 够看长标题。
  static const shellSidebarMinWidth = 200.0;
  static const shellSidebarMaxWidth = 420.0;

  /// 拖拽把手：8 宽的热区跨在侧栏右缘上，不出视觉（只换指针形状）。
  static const shellSidebarHandleWidth = 8.0;

  /// 侧栏收起 / 展开的过渡时长。
  static const shellSidebarAnimDuration = Duration(milliseconds: 180);

  static const shellTitlebarHeight = 40.0;
  static const shellStatusBarHeight = 44.0;
  static const shellFooterHeight = 44.0;

  /// 侧栏与外框之间的统一横向内边距。
  static const shellGutter = 8.0;

  // ── 窄窗（窗口能缩到屏宽 1/3）的退让 ────────────────────────────────
  //
  // 窗口最小宽度由屏幕宽度算出（见 `main()`）；这几个常量负责「缩到 1/3
  // 也不破版」：空态大字折行、输入条留边、状态栏按档退让。

  /// 输入条两侧的留白：正常宽度下 768 的条居中、用不着它；窗口窄到 784
  /// 以下时靠它给条留一圈边，聊天列 / Todo 条也跟着它对齐。
  static const shellComposerSideInset = shellGutter;

  /// hero 大字折行时两行之间的间距（见 `NewSessionBody` 的 `Wrap`）。
  static const shellPromptRunGap = 12.0;

  /// 状态栏的退让档位（见 `ShellStatusBar`）：先收策略 / 上下文的文案，
  /// 最后连附件和上下文也收掉。数值按各控件的保守宽度定，
  /// 正常宽度（工作区 ≥ 620）什么都不收。
  static const shellStatusCompactMinWidth = 400.0;
  static const shellStatusTinyMinWidth = 320.0;

  // ── Titlebar ──────────────────────────────────────────────────────────

  /// Search Area：宽度**跟着侧栏走**（两边永远对齐），默认 252，padding [0,8]。
  static const shellSearchAreaPadding = EdgeInsets.symmetric(horizontal: 8);
  static const shellSearchAreaGap = 5.0;

  /// macOS 窗口非全屏态下左上原生红绿灯额外占用的横向安全区（与
  /// `shellSearchAreaPadding.left` 8 相加为 80，红绿灯右缘在 68，留出 12px 呼吸）。
  static const macTrafficLightsWidth = 72.0;

  /// 侧栏收起后这块只剩「展开侧栏」那颗按钮（设计稿 `05 Collapsed` 的
  /// `Sidebar Toggle Area`：44×40 = padding 8 + 按钮 28 + padding 8）。
  static const shellSidebarToggleAreaWidth = 44.0;

  /// 完全收起时的宽度：右边那 8px 收成 4，剩下 6px 让给 Tab 的左脚。
  ///
  /// `│8│按钮 28│4│← 反角 6 →│Tab`：按钮到 Tab 本体 10（左边 8），
  /// 反角是从 Tab 下沿翻出来的那只脚，不占"距离"。
  static const shellSidebarToggleCollapsedWidth =
      shellGutter + shellSmallButton + (shellGutter - shellTabFoot - 2);

  /// 收起进度 [progress]（0 = 展开 / 1 = 收起）下这块的宽度：44 → 36。
  static double shellSidebarToggleWidth(double progress) =>
      shellSidebarToggleAreaWidth -
      (shellSidebarToggleAreaWidth - shellSidebarToggleCollapsedWidth) *
          progress;

  static const shellSearchIcon = 18.0;

  /// 「收起侧栏」与 Tab 上那些 28×28 / 圆角 8 的小按钮。
  static const shellSmallButton = 28.0;
  static const shellSmallButtonRadius = 8.0;
  static const shellSmallButtonIcon = 16.0;

  /// Tabs：高 40、顶部 4 / 右 8；Tab 36 高，顶部圆角 8，底部带反向脚。
  ///
  /// 左边不留固定空白：第一条 Tab 贴边时直接坐在内容区左沿上（见
  /// [shellTabPeelSpan]），拉开以后才用反角 + 内容区圆角把这条缝铺满。
  ///
  /// 宽度跟着可用空间摊：1–2 条时最多 220，很多条时收到 120，再多了横向滚。
  static const shellTabBarGap = 5.0;
  static const shellTabMenuWidth = 20.0;
  static const shellTabBarPadding = EdgeInsets.fromLTRB(0, 0, 8, 0);
  static const shellTabBarTop = 4.0;
  static const shellTabMinWidth = 120.0;
  static const shellTabMaxWidth = 220.0;
  static const shellTabStandardWidth = 170.0;
  static const shellTabHeight = 36.0;

  // 工作区标签的底色四边等距，点击区域仍占满标题栏高度。
  static const _workspaceTabMargin = 3.0;
  static const workspaceTabInset = EdgeInsets.all(_workspaceTabMargin);
  static const workspaceTabHeight =
      shellTitlebarHeight - _workspaceTabMargin * 2;

  static const shellTabRadius = 8.0;

  /// Tab 底边向外翻的“脚”：底边比顶边宽 2×这个值，接在内容区顶边上。
  static const shellTabFoot = 6.0;

  /// 「贴边 → 完全脱开」要拉开的距离 = 内容区左上圆角 + Tab 反角。
  ///
  /// 拖开 `d`（≤ 20）像素时，内容区圆角吃 `shellSurfaceCorner/20·d`、反角吃
  /// `shellTabFoot/20·d`，两者之和恒等于 `d`：两段弧正好把这条缝铺满，
  /// 接缝处相切，不会像现在这样两段弧叠在同一个 14px 里压出 S 形。
  static const shellTabPeelSpan = shellSurfaceCorner + shellTabFoot;
  static const shellTabGap = 6.0;
  static const shellTabPadding = EdgeInsets.fromLTRB(6, 0, 8, 0);
  static const shellTabIcon = 16.0;
  static const shellTabClose = 24.0;
  static const shellTabCloseIcon = 14.0;

  // ── 分屏 ──────────────────────────────────────────────────────────────

  /// 分屏窗格之间的拖拽热区宽度（视觉分割线居中在这条热区里）。
  static const shellSplitHandle = 8.0;

  /// 分割线静止时的粗细（0 = 不画，鼠标压上来才浮出）/ 悬停时的粗细。
  static const shellSplitLine = 0.0;
  static const shellSplitLineHover = 3.0;

  /// 分屏窗格的圆角与窗格标题条高度。

  /// 分屏悬浮预览卡片的宽度。
  static const shellSplitPreviewWidth = 248.0;

  /// 左右 / 上下分割线允许拖到的极限（避免把窗格拖没）。
  static const shellSplitMinRatio = 0.16;
  static const shellSplitMaxRatio = 0.84;

  /// Tab 条左右两端的渐隐宽度（`DwoScrollFade`）：标签多到要横向滚动时，
  /// 被裁掉的那半条在这么宽的一段里溶掉，而不是贴着边硬切。
  static const shellTabBarEdgeFade = 28.0;

  // ── 侧栏 ──────────────────────────────────────────────────────────────

  /// Nav：gap = [shellListGap]、padding [4,8,12,8]；每项高 [shellRowHeight] /
  /// 圆角 10 / padding [0,8]。
  static const shellNavGap = shellListGap;
  static const shellNavPadding = EdgeInsets.fromLTRB(8, 4, 8, 12);

  /// 行（导航项、项目 / 分区 / 会话行、状态栏按钮）通用：高 30 / 圆角 10 /
  /// 行间 4 / padding [0,8]。侧栏里能点的行全走这一档 —— 导航和列表行同高，
  /// 别再拆出「导航 34 / 会话 30」那种例外。
  static const shellRowHeight = 30.0;
  static const shellRowRadius = 10.0;
  static const shellRowPadding = EdgeInsets.symmetric(horizontal: 8);

  /// 行的图标槽（`Lead Slot` / `Sec Chevron` / `Dot Slot`）。
  static const shellLeadSlot = 24.0;
  static const shellRowIcon = 16.0;

  /// 会话 / inbox 切换：渐隐渐显 180ms（不再整页横滑）。
  static const shellScopeFadeDuration = Duration(milliseconds: 180);

  /// Inbox 入口（固定在 项目 / 会话 列表上方）：跟组头同高 28；
  /// 和列表留 4（列表顶 padding 8 → 12，跟组间距一致）。
  static const shellInboxEntryGap = 4.0;
  static const shellInboxCountSize = 22.0;
  static const shellInboxCountFontSize = 11.5;

  /// 选中段里文案两侧的内边距。未选中段没动、还是 24（`4 + 图标 16 + 4`，走
  /// `shellLeadSlot`）；选中段原来也按 4 算，文案离胶囊边框只剩 4px、看着贴在
  /// 边上，这里给到 8。
  static const shellSegmentItemPadding = 8.0;
  static const shellSegmentItemHeight = 26.0;
  static const shellSegmentItemRadius = 8.0;
  static const shellSegmentItemGap = 5.0;

  /// 行内那种 **24×24** 的小按钮（圆角 8、图标 16）：inbox 入口 / 项目标题行
  /// 的动作、分区行尾的 `+` —— 比通用的 `shellSmallButton` 28 小一圈。
  static const shellRowButton = 24.0;

  static const shellSecDot = 10.0;

  /// 分区 / 会话子树 / 项目收起-展开的过渡时长（`AnimatedSize` + `easeOutCubic`）。
  static const shellSectionAnimDuration = Duration(milliseconds: 160);

  /// 分区里的会话行：稿子是 `padding [0,8,0,37]` —— 左边缩进 37，
  /// 一眼看出它挂在这个分区下面。
  static const shellSessionIndent = 32.0;

  /// Session List：clip、gap 4、padding [8,8,16,8]。
  static const shellListGap = 4.0;

  /// Session List 上下两端的渐隐宽度（`DwoScrollFade`）：滚出视口的内容在这么宽的
  /// 一段里溶掉，而不是贴着视口边被硬切一刀。28 略小于一个行位（行 30 + 间距 4），
  /// 一行之内就收干净，不会把第二行也啃掉半截。
  static const shellListEdgeFade = 28.0;

  /// 手机页面的列表两端渐隐宽度（`DwoScrollFade`）：手机行位在 38–44 之间、
  /// 视口也更小，26 能在一个行位里收干净；侧栏、各设置页和子页共用这一个值。
  static const mobileListEdgeFade = 26.0;

  /// Session List 顶部的留白：分组标题（`项目` / `会话`）吸顶时也保留这一段，
  /// 标题不会贴着导航 / 窗口边。
  static const shellListTopInset = 8.0;

  /// Session List 的内边距（只留纵向）。横向缩进交给 [shellListRowInset]、
  /// 由**每一行自己**留 —— 这样列表那圈 `ClipRect` 的盒子比行宽，
  /// 选中行的外阴影才有地方散。
  static const shellListPadding = EdgeInsets.fromLTRB(
    0,
    shellListTopInset,
    0,
    16,
  );

  /// Inbox 列表里一行的高度：**两行**（会话名 + 完成时间），比普通的会话行高一大截
  /// —— 一行的话看着还是「一条会话」，不像收件箱里的一封信。
  static const shellInboxRowHeight = 46.0;

  /// 侧栏里每一行（项目 / 分区 / 会话）的横向缩进。列表的 `ClipRect` 和
  /// `_CollapseBox` 的 `ClipRect` 都必须比行宽出这么多，否则选中行的外阴影
  /// 会在左右边缘被齐平切掉。
  static const shellListRowInset = 8.0;

  /// 运行中会话右侧的 spinner（14×14）。
  static const shellSpinner = 20.0;

  /// 未读圆点（7×7）。
  static const shellUnreadDot = 7.0;

  /// 转圈（`loader-circle`）一圈的时长：0.9s 一圈看着不慌不忙。
  static const spinnerTurn = Duration(milliseconds: 900);

  /// 选中行 / 选中胶囊的阴影值见 `DwoColors.selectedShadow` —— 亮暗各一套
  /// （暗色是 `#0000003d` / (0,1) / blur 2，亮色更淡更散）。
  ///
  /// 注意要用 `DwoOuterShadow` 画（只画在形状外侧）—— 选中态的填色是半透的，
  /// 普通 `BoxShadow` 会透上来把整块压灰。

  // ── Work Surface ──────────────────────────────────────────────────────

  /// 左上圆角半径：`shellSurfaceRadius` 和拖拽把手那条高亮线的起点共用它。
  static const shellSurfaceCorner = 14.0;

  static const shellPromptPadding = EdgeInsets.symmetric(horizontal: 24);

  /// 大字之间靠 padding-left 12 拉开。
  static const shellPromptWordGap = 12.0;

  /// 大字下面的虚线：1.5 高，实/虚各 2.5%。
  static const shellPromptRuleHeight = 1.5;

  /// 大字的虚线标尺：**固定 5.5px 一个周期**（实 2.75 / 虚 2.75）。
  ///
  /// 早先是按字宽取百分比（实 2.5% / 虚 2.5%），结果「这」这种一个字的词，
  /// 下划线的疏密跟 `dwoagent` 那种长词对不上 —— 密度不该跟词长走。
  /// 5.5 是照项目名那档的观感定死的（设计稿的 2.5% 条纹只在那个宽度下等于它）。
  static const shellPromptRulePeriod = 5.5;

  /// Composer：768 宽、圆角 16、padding [16,8,8,8]。
  ///
  /// 空态只有一行：正文占满剩下的宽度，右边依次是回形针和圆形动作键。
  /// 高度 46（30 的圆钮 + 上下各 8）；
  /// 正文换行、附件再多就继续往下长。
  /// 输入条与会话列共用这一条宽度；比稿子的 768 放宽 5%，会话读起来更舒展。
  static const shellComposerWidth = 806.0;

  /// 空着时的高度（46）。现在**只是下限** —— 正文换行了就往下长。
  static const shellComposerHeight = 46.0;

  /// 46 高时上下各留一段直边，保持圆角矩形，而不是被压成胶囊。
  static const shellComposerRadius = 16.0;

  /// **一条物理像素**的线宽（逻辑像素）。
  static double hairlineOf(BuildContext context) =>
      1 / MediaQuery.devicePixelRatioOf(context);
  static const shellComposerPadding = EdgeInsets.all(8);
  static const shellComposerWrapBottom = 10.0;

  /// 正文和右侧的麦克风、圆形动作键之间的空隙。
  static const shellComposerTextGap = 8.0;
  static const shellComposerActionsGap = 4.0;

  /// 回形针和麦克风共用尺寸。
  static const shellComposerToolSize = 30.0;
  static const shellComposerToolIcon = 17.0;

  /// 右下角那颗圆形动作键（发送 / 停止 / 继续）：30×30、图标 17。
  static const shellComposerActionSize = 30.0;
  static const shellComposerActionIcon = 17.0;

  /// 「继续」那颗用实心播放三角，比箭头稍大一档。
  static const shellComposerResumeIcon = 19.0;

  /// 停止那一态中间的白色圆角方块。
  static const shellComposerStopGlyph = 10.0;
  static const shellComposerStopGlyphRadius = 3.3;

  /// 斜杠命令浮层里一条内置命令的高度：和菜单行同档 32。
  static const shellComposerCommandItemHeight = 32.0;

  /// 内置命令前面那颗小图标。
  static const shellComposerCommandIcon = 15.0;

  /// 斜杠命令浮层整张卡片的宽度：hint 跟在选中行右边，得有稳定的横向空间。
  static const shellComposerCommandPanelWidth = 520.0;

  /// 斜杠命令浮层里命令名那一列的宽度：hint 都从同一根竖线后面开始。
  static const shellComposerCommandNameWidth = 190.0;

  /// 斜杠命令列表最多露出的高度：超了在里面滚。
  static const shellComposerCommandListMaxHeight = 320.0;

  /// 输入条卡片顶上那两段（Todo）：段头 / 行 / 段与行之间那条分隔线。
  /// 整块比输入条**窄** [shellTodoSideInset] × 2、**居中**，底边贴着输入条。
  static const shellTodoSideInset = 24.0;
  static const shellTodoBlockRadius = 12.0;

  /// 对话左边那条信息条：一条消息一根短横。
  ///
  /// 那是条 **52 宽的“泳道”**：条子贴着左边（10×2，当前那根 14×3），鼠标
  /// 凑近（[shellChatRailReach] 以内）时最近那根会往右**伸长接应**，其余的
  /// 按 [shellChatRailWaveSigma] 的高斯包络波动；根与根之间是
  /// [shellChatRailItemPadding]（上下各 7，撑开一点别挤在一起）。
  static const shellChatRailWidth = 52.0;

  /// 整条信息条离工作区左缘往里收这么多 —— 贴着边缘太难看（也会和窗口
  /// 边线搅在一起）。
  static const shellChatRailInset = 36.0;
  static const shellChatRailTickIdle = 10.0;
  static const shellChatRailTickActive = 14.0;

  /// 每根短横自己那格的高度 —— **固定**：高度一变会带着整列一起挪，
  /// 鼠标一凑近就“错位 + 抖”。真正画的横线只有 2~3 高，居中放在格子里。
  static const shellChatRailRowHeight = 8.0;
  static const shellChatRailItemPadding = EdgeInsets.symmetric(vertical: 4);

  /// 鼠标离条子多近开始“接应”（横向距离）。
  static const shellChatRailReach = 96.0;

  /// 接应时最长伸到多少。
  static const shellChatRailStretch = 34.0;

  /// 纵向按距离衰减的半径：指针所在那一格伸得最狠，往上往下依次变短，
  /// 出了这个半径就不动 —— **只跟距离有关，不做时间动画**。
  static const shellChatRailFalloff = 48.0;

  /// 预览卡离条子（最长那一档伸出去的位置）再空这么多，别贴着。
  static const shellChatRailPreviewGap = 10.0;
  static const shellChatRailPreviewPadding = EdgeInsets.fromLTRB(
    12,
    10,
    12,
    10,
  );

  /// 工作区窄于这个宽度时，左缘信息条改「默认收起、鼠标凑近再从左侧滑出」
  /// —— 不然它的刻度会压到对话的字上（= 768 的对话列 + 两边各留信息条整条
  /// 刻度伸长的位置，再加 6 的余量）。
  static const shellChatRailOverlayBelow =
      shellChatColumnWidth +
      (shellChatRailInset + shellChatRailStretch + 6) * 2;

  /// 凑近判定：指针落在条子右缘再往外这么多以内就算「在附近」。
  static const shellChatRailNearbyGap = 24.0;

  /// 收起 / 滑出那一下的时长（滑 + 淡入淡出）。
  static const shellChatRailReveal = Duration(milliseconds: 180);

  /// 条子最多占这么高；再长就**封顶自己滚** —— 不然一列消息一路铺到上下
  /// 两端，从最下面到最上面哪都能点。内部窗口会跟着“当前那条”走。
  static const shellChatRailMaxHeight = 440.0;

  /// 封顶之后，窗口“跟到当前那条”那一下的时长。
  static const shellChatRailFollow = Duration(milliseconds: 160);

  static const shellTodoHeaderPadding = EdgeInsets.fromLTRB(12, 5, 12, 5);
  static const shellTodoRowPadding = EdgeInsets.fromLTRB(12, 7, 12, 7);
  static const shellTodoDivider = 1.0;
  static const shellTodoIcon = 14.0;
  static const shellStatusLabelWidth = 96.0;

  /// 输入框最高长到几行（再多就在里面自己滚 —— 不然一篇长文会把工作区顶没）。
  static const shellComposerMaxLines = 8;

  // ── 输入条上的附件（粘贴 / 插入进来的图片与文件）────────────────────────

  /// 附件那一排：条目之间 8，跟下面正文之间 10。
  static const shellAttachGap = 8.0;

  /// 图片缩略图：56×56 / 圆角 8 / 1px 描边；右上角那颗 18×18 的删除。
  static const shellAttachThumb = 56.0;
  static const shellAttachThumbRadius = 8.0;
  static const shellAttachRemoveSize = 18.0;
  static const shellAttachRemoveIcon = 11.0;

  /// 文件那一条：高 28 / 圆角 8 / padding [0,8] / 图标 14 / 名字最长 220。
  static const shellAttachChipHeight = 28.0;
  static const shellAttachChipRadius = 8.0;
  static const shellAttachChipPadding = EdgeInsets.symmetric(horizontal: 8);
  static const shellAttachChipGap = 6.0;
  static const shellAttachChipIcon = 14.0;
  static const shellAttachChipMaxWidth = 220.0;

  /// 正文里那一格（跟文字、光标排在同一行）：图 46×30、文件那条高 22 —— 比上面那排
  /// 小一号，跟正文行高对得上，不至于把一行字顶成两行。
  static const shellInlineThumbWidth = 46.0;
  static const shellInlineThumbHeight = 30.0;
  static const shellInlineThumbRadius = 6.0;
  static const shellInlineChipHeight = 22.0;
  static const shellInlineChipRadius = 6.0;
  static const shellInlineChipPadding = EdgeInsets.symmetric(horizontal: 6);
  static const shellInlineChipGap = 4.0;
  static const shellInlineChipIcon = 12.0;
  static const shellInlineChipMaxWidth = 180.0;

  /// 鼠标停在附件上浮出来的那张卡：最多 360 宽（长路径两行放得下），图最多 260×180。
  static const shellHoverCardMaxWidth = 360.0;
  static const shellHoverCardPadding = EdgeInsets.symmetric(
    horizontal: 10,
    vertical: 8,
  );
  static const shellHoverCardRadius = 8.0;
  static const shellHoverImageMaxWidth = 260.0;
  static const shellHoverImageMaxHeight = 180.0;

  /// 拖着文件悬在输入条上时那圈提示：里面那句话的内边距 + 圆角。
  static const shellDropHintRadius = 12.0;
  static const shellDropHintPadding = EdgeInsets.symmetric(
    horizontal: 14,
    vertical: 8,
  );

  // ── 会话对话（`Session Chat JEYDx8` / `Chat States GVnqjL`）──────────────

  /// `Chat Body`：消息之间 gap 22，上下留白 [18,42]。
  ///
  /// 左右**不写死** —— 内容列的宽度就是下面那条输入条的宽度（[shellComposerWidth]），
  /// 两块一起居中，所以永远左右对齐。
  ///
  /// 底部留白比稿子（写 4）放开过几轮：它那一轮正好收在内容区里，真滚起来
  /// 最后一条会贴着输入条，得留出一截呼吸（现 42）；底部浮层（Todo）
  /// 另有按实高的动态避让。
  static const shellChatGap = 22.0;
  // Floating plan/agent height is measured separately, leaving only this gap.
  static const shellChatVerticalPadding = EdgeInsets.fromLTRB(0, 18, 0, 42);
  static const shellChatColumnWidth = shellComposerWidth;

  /// 三列轨迹共用的内容宽度，不含两侧的跳转条和工具胶囊。
  static const shellTrajectoryMaxWidth = 1280.0;

  /// 助手那一条消息内部（正文 ↔ 过程组）的间距。
  static const shellChatAssistantGap = 14.0;

  /// 用户气泡：padding [10,14]、圆角 12。
  static const shellChatBubblePadding = EdgeInsets.symmetric(
    vertical: 10,
    horizontal: 14,
  );
  static const shellChatBubbleRadius = 12.0;

  /// 气泡里文字的最大宽度 —— 稿子：短句自适应，长句到 520 才换行
  /// （所以气泡最宽 520 + 14×2 = 548）。
  static const shellChatBubbleMaxWidth = 520.0;

  /// 用户气泡底下那颗「复制消息」占的高度（就是一颗 28 的 plain 图标按钮）。
  ///
  /// 行高估算要把这一截算进去：估少了，未构建的行按估算铺开，滚到那儿会跳。
  static const shellChatBubbleActionHeight = 28.0;

  /// 用户气泡：超过 3 行默认收起为 3 行，底部左下角出「展开全文」。
  static const shellChatBubbleCollapseLines = 3;

  /// 用户气泡收起时底部渐隐遮罩的高度。
  static const shellChatBubbleFadeHeight = 28.0;

  /// 用户气泡展开后内容区的最大高度；超过时在气泡内部滚动。
  static const shellChatBubbleScrollMaxHeight = 220.0;

  /// 用户气泡内部滚动时上下端的渐隐高度。
  static const shellChatBubbleScrollFade = 20.0;

  /// 用户气泡底部「展开全文 / 收起」与正文的间距、那一行的高度。
  static const shellChatBubbleFooterGap = 4.0;
  static const shellChatBubbleFooterHeight = 24.0;

  /// 收起态底部操作行需要的最小宽度（避免极短的显式多行 prompt 挤坏左右两段）。
  static const shellChatBubbleFooterMinWidth = 180.0;

  /// 气泡底下那颗动作按钮的淡入 / 淡出：跟其它 hover 反馈一个档。
  static const shellChatActionFade = Duration(milliseconds: 90);

  /// 过程组：摘要行 ↔ 明细列表、明细之间都按 [shellChatAssistantGap] 排 ——
  /// 和「过程组 ↔ 正文」的段间距同一个节拍，整段对话只有一种纵向节奏；
  /// `工作过程` 抽屉的折叠头 ↔ 内容也用这一档。一行之内（图标 ↔ 文字）6。
  static const shellChatGroupGap = shellChatAssistantGap;

  /// 工具正文 / 卡片内部的小间距：折叠头 ↔ 展开内容、按钮之间等。
  static const shellChatItemGap = 8.0;
  static const shellChatRowGap = 6.0;

  /// 等确认那张卡片（`Confirm` 模式）的内边距。
  static const shellChatApprovalPadding = EdgeInsets.fromLTRB(12, 10, 12, 10);

  /// 摘要行 / 明细行末尾那颗 chevron、运行中的 spinner：13×13。
  static const shellChatIcon = 13.0;

  /// 那颗 chevron 翻个身（收起指右 → 展开指下）的时长：和状态栏药丸一致。
  static const shellChatChevronDuration = Duration(milliseconds: 140);

  /// 聊天详情的抽屉式展开 / 收起：展开稍慢，收起稍快，避免拖沓。
  static const shellChatDrawerDuration = Duration(milliseconds: 220);
  static const shellChatDrawerReverseDuration = Duration(milliseconds: 180);

  /// 终端框与 diff 框：圆角 10；终端**上下 9 挂在框上、左右 12 挂在每个子节点上**
  /// （见 [shellChatTerminalInset]）、内部 gap 8、输出行之间 gap 2。
  static const shellChatCodeRadius = 10.0;
  static const shellChatTerminalPadding = EdgeInsets.symmetric(vertical: 9);

  /// 终端框里**每个子节点自己**的左右 12（命令行 / 分隔线 / 页脚）。
  ///
  /// 不挂在框上：输出那块要铺满整个内宽，滑块才能贴到框的右缘 —— 和 diff 那块
  /// 落在同一个位置（挂框上的话它会再往里缩 12）。
  static const shellChatTerminalInset = EdgeInsets.symmetric(horizontal: 12);
  static const shellChatTerminalGap = 8.0;
  static const shellChatOutputGap = 2.0;

  /// 终端底部那行：完成态 6×6 圆点 / 运行中 12×12 spinner。
  static const shellChatDot = 6.0;
  static const shellChatFootIcon = 12.0;

  /// 用户气泡上方那颗来源胶囊的最大宽度：标题太长就省略，别把气泡撑满。
  static const shellChatUserTagMaxWidth = 240.0;

  /// diff 的每一行：padding [2,10]，行号与代码之间 6（行首不挂 `-`/`+`）。
  static const shellChatDiffRowPadding = EdgeInsets.symmetric(
    vertical: 2,
    horizontal: 10,
  );

  /// 代码块（diff / 终端输出）的**封顶高度**：展开之后高度就固定在这儿，多的
  /// 部分在里面滚、右边那根常显的滑块负责调。
  ///
  /// 稿子那块是 144（6 行），但咱们的行高 24.25 —— 6 行是 145.5，按 144 会
  /// 差一点点开始滚（刚好露一条缝）。取 150 让 6 行整整齐齐放得下，超了才滚。
  static const shellChatCodeHeight = 150.0;

  /// 终端输出滚动视窗上下两端的渐隐宽度：和侧栏 / 标签条同款，
  /// 滚出视口的命令行不硬切。
  static const shellChatCodeEdgeFade = 28.0;

  /// 代码块右边那根滑块：6 宽、圆头，右边再留 6 的空档（不然压着代码）。
  static const shellChatScrollbar = 6.0;

  /// 思考全文左边那条 2 宽的竖线，与正文之间 12。
  static const shellChatThinkBar = 2.0;
  static const shellChatThinkGap = 12.0;

  /// 思考流的**高度上限**：文字没这么多行时，视窗只占文字本身的高度；
  /// 超过这个上限才固定成视窗。新内容直接跟到末尾，避免把整段会话
  /// 和外层滚动区域不断顶长。
  static const shellChatThinkHeight = 156.0;

  /// Keep nearby rows for reversals without retaining several image-heavy screens.
  /// Remote history uses its own bounded viewport and directional prefetch.
  static const shellChatLazyCacheExtent =
      1.0 * int.fromEnvironment('DWO_CHAT_CACHE_EXTENT', defaultValue: 1800);

  /// 输入条那条线往下的**渐隐**（见 `ChatSurface` 的 `_ComposerFade`）：
  /// 从输入条**顶边**（0）慢慢淡到输入条**底边**（[shellChatFadeMidAlpha]）、
  /// 再到对话区底边＝状态栏上沿（[shellChatFadeEndAlpha]）。
  ///
  /// 底下那条缝（输入条底边 → 状态栏上沿）里**字还看得见** —— 那是「慢慢
  /// 隐去」的那一段；要更早化光就把这两个值往大调。
  static const shellChatFadeMidAlpha = 0.45;
  static const shellChatFadeEndAlpha = 0.9;

  /// 会话内浮动查找条（贴近右上角操作栏左侧，外圆角统一复用 [shellPopupRadius] 12，
  /// 内输入框与操作按钮复用 [shellPopupItemRadius] 8，构成 `12 - 4 = 8` 同心圆角）。
  static const shellChatFindWidth = 376.0;
  static const shellChatFindHeight = 40.0;
  static const shellChatFindPadding = 4.0;
  static const shellChatFindInputHeight = 32.0;
  static const shellChatFindOptionSize = 24.0;
  static const shellChatFindOptionRadius = 6.0;
  static const shellChatFindNavSize = 28.0;
  static const shellChatFindTopOffset = 12.0;

  /// 查找条右缘到工作区右缘的距离 = 右边距 12 + 胶囊 42 + 间距 4。
  static const shellChatFindRightOffset = 58.0;

  /// 会话轨迹和活动详情共用 42 × 82 的竖向胶囊。
  static const shellChatCapsuleWidth = 42.0;
  static const shellChatCapsuleRadius = shellChatCapsuleWidth / 2;
  static const shellChatCapsulePadding = 5.0;
  static const shellChatCapsuleButton = 32.0;
  static const shellChatCapsuleButtonIcon = shellRowIcon;
  static const shellChatCapsuleGap = 8.0;
  static const shellChatCapsuleDot = 7.0;

  /// 会话详情 / 活动详情浮层共用同一宽度，避免两个入口尺寸不一致。
  static const shellChatCapsulePopoverWidth = 268.0;

  // ── 状态栏 ────────────────────────────────────────────────────────────

  /// 32 高的状态栏按钮：圆角 8、gap 5、padding [0,8]。
  static const shellPillHeight = 32.0;
  static const shellPillRadius = 8.0;
  static const shellPillGap = 5.0;
  static const shellPillPadding = EdgeInsets.symmetric(horizontal: 8);
  static const shellPillInnerGap = 8.0;
  static const shellStatusIcon = 16.0;
  static const shellChevron = 14.0;

  /// 上下文环 18×18：轨道 `innerRadius .78`，进度描边 2px。
  static const shellRing = 18.0;
  static const shellRingInnerRatio = 0.78;
  static const shellRingStroke = 2.0;

  // ── 浮层 ──────────────────────────────────────────────────────────────

  /// 壳层面板与触发控件之间的净缝。所有锚定浮层（含右键 / `⋯` 菜单）
  /// 统一 4px。
  static const shellPopupGap = 4.0;

  /// 面板与窗口边缘的最小距离。
  static const shellPopupMargin = 8.0;

  /// 弹出 / 收起动画：出现极快（30ms），淡出干脆（90ms）。
  static const shellPopupInDuration = Duration(milliseconds: 30);
  static const shellPopupOutDuration = Duration(milliseconds: 90);

  /// 面板：圆角 12、`$menu-border` 1 内描边。
  /// 阴影只是"垫一下"：#0000001F (0,5,blur14)。稿子原来的 `#0000006b` (0,10,blur36)
  /// 太重了 —— 用户要"只要一点点"。
  static const shellPopupRadius = 12.0;
  static const shellPopupBorderWidth = 1.0;
  static const shellPopupShadow = [
    BoxShadow(color: Color(0x1F000000), offset: Offset(0, 5), blurRadius: 14),
  ];

  /// 项目 / 分区选择弹层（稿子 `Popup · Project Picker` / `Popup · Section Picker`，
  /// 见 `docs/design/pickers-spec.md`）：卡片 300 宽、搜索行 38；行、分组、
  /// 分隔和所有弹层共用同一套 `shellPopup*` token（32 高 / padding 8 / 组 4 /
  /// 分隔 8），色点槽 18。
  static const shellPopupPickerWidth = 300.0;
  static const shellPickerSearchHeight = 38.0;
  static const shellPickerSearchPadding = EdgeInsets.symmetric(horizontal: 16);
  static const shellPickerItemHeight = shellPopupItemHeight;
  static const shellPickerItemPadding = shellPopupItemPadding;
  static const shellPickerSeparatorHeight = shellPopupSeparatorHeight;
  static const shellPickerDotSlot = 18.0;

  /// 分组：padding 5、gap 2。
  static const shellPopupGroupPadding = 5.0;
  static const shellPopupGroupGap = 2.0;

  /// 菜单项：高 32 / 圆角 8 / padding [0,8] / gap 8 / 图标 15。
  static const shellPopupItemHeight = 32.0;
  static const shellPopupItemRadius = 8.0;
  static const shellPopupItemPadding = EdgeInsets.symmetric(horizontal: 8);
  static const shellPopupItemGap = 8.0;
  static const shellPopupItemIcon = 15.0;

  /// 分隔带：高 8，中间一条 1px 线。
  static const shellPopupSeparatorHeight = 8.0;

  // ── Spotlight 搜索面板（侧栏左上角的搜索）────────────────────────────

  /// 卡片宽度与最大高度。面板在窗口上半部居中，结果多了在卡片里滚。
  static const shellSpotlightWidth = 660.0;
  static const shellSpotlightTop = 92.0;
  static const shellSpotlightHeight = 450.0;
  static const shellSpotlightRadius = 16.0;

  /// 系统毛玻璃开启后，侧栏 / Titlebar 那层玻璃面的不透明度。
  static const shellGlassOpacity = 0.45;

  /// Win11 的云图不透明度。
  static const shellGlassBackdropOpacity = 0.30;

  /// macOS 原生 `NSVisualEffectView(.sidebar)` 本身自带磨砂底色，纯色盖面保持
  /// 轻挡（0.16）让背后模糊透出，同时保留品牌蓝云图（0.28）避免亮色发白、并对齐暗色。
  static const shellGlassOpacityMacOS = 0.16;
  static const shellGlassBackdropOpacityMacOS = 0.28;

  /// Win10 BlurBehind 下桌面容易抢字，玻璃面比 Win11 再实一点。
  static const shellGlassOpacityWin10 = 0.82;

  /// Win10 的云图要更明显一些，否则被 BlurBehind 和玻璃色压得看不见。
  static const shellGlassBackdropOpacityWin10 = 0.55;

  /// Linux 在不透明主题底色上混入品牌图片，不依赖桌面透明或模糊。
  static const linuxWindowBackdropOpacity = 0.16;

  /// 搜索行：高 62、左右 18、图标 20、图标到输入框 13。
  static const shellSpotlightSearchHeight = 62.0;
  static const shellSpotlightSearchPadding = EdgeInsets.symmetric(
    horizontal: 18,
  );
  static const shellSpotlightSearchIcon = 20.0;
  static const shellSpotlightSearchGap = 13.0;

  /// 结果列表：左右 8、底 6；分组标题高 28；行高 40 / 圆角 8 / 内边距 10。
  static const shellSpotlightListPadding = EdgeInsets.fromLTRB(8, 0, 8, 6);
  static const shellSpotlightGroupHeight = 28.0;
  static const shellSpotlightGroupPadding = EdgeInsets.symmetric(
    horizontal: 10,
  );
  static const shellSpotlightItemHeight = 40.0;
  static const shellSpotlightItemRadius = 8.0;
  static const shellSpotlightItemPadding = EdgeInsets.symmetric(horizontal: 10);
  static const shellSpotlightItemGap = 10.0;
  static const shellSpotlightItemIcon = 18.0;
  static const shellSpotlightDot = 10.0;
  static const shellSpotlightMetaMaxWidth = 220.0;

  /// 整窗搜索面板的投影：比普通浮层更深、更散。
  static const shellSpotlightShadow = [
    BoxShadow(
      color: Color(0x40000000),
      offset: Offset(0, 18),
      blurRadius: 48,
      spreadRadius: -8,
    ),
  ];

  /// 面板宽度（设计稿：用户菜单 240 / 策略 300 / 模型 240）。
  static const shellPopupUserWidth = 240.0;
  static const shellPopupPolicyWidth = 240.0;

  /// 上下文用量浮层（`Popup · Context`）：跟其余浮层统一 240。
  static const shellPopupContextWidth = 240.0;

  /// 上下文浮层里那条用量条：高 10、两端圆角 5。
  static const shellContextBarHeight = 10.0;

  /// 策略项（两行）高 56，图标 18。
  static const shellPopupPolicyItemHeight = 56.0;
  static const shellPopupPolicyIcon = 18.0;

  /// 两页共用宽度。模型列表固定高 190，推理页按档位和持续执行入口计算高度。
  static const shellModelPanelWidth = 240.0;
  static const shellModelPanelHeight = 190.0;

  /// 模型面板里的搜索行高 38、分隔 1。
  static const shellModelSearchHeight = 38.0;
  static const shellModelSearchPadding = EdgeInsets.symmetric(horizontal: 16);

  /// provider 小节行高 24。
  static const shellModelProviderHeight = 24.0;

  // ── 壳层对话框（稿子 `Popup · New Project` / `Popup · New Section`）─────────
  //
  // 这两张卡片是同一个人前后画的两版，细节并不统一：新建项目是 520 宽、
  // padding 22、按钮圆角 9、按钮文字 13；新建分区是 480 宽、padding [20,22]、
  // 按钮圆角 10、按钮文字 14。**照各自的稿子写**，别把两套合成一套。

  /// 两张对话框共用：圆角 16、页脚高 36 / gap 10 / 按钮内边距 [0,16]、
  /// 输入框高 38 / 内边距 [0,12]。
  static const shellDialogRadius = 16.0;
  static const shellDialogFooterHeight = 36.0;
  static const shellDialogFooterGap = 10.0;
  static const shellDialogButtonPadding = EdgeInsets.symmetric(horizontal: 16);
  static const shellDialogInputHeight = 38.0;
  static const shellDialogInputPadding = EdgeInsets.symmetric(horizontal: 12);

  /// 输入框尾部动作（新建项目「位置」栏的浏览，见 `ShellDialogInputAction`）：
  /// 38 宽（与输入框同高）、图标 16；和正文之间隔着一条 1px 竖线（`$divider`）。
  static const shellDialogInputActionWidth = 38.0;
  static const shellDialogInputActionIcon = 16.0;

  /// 新建项目：520 宽、四边 22、子项间距 14、标题行 26、
  /// 关闭按钮 22×22（圆角 7、图标 15）、字段 = label + 6 + 输入框（圆角 9）。
  static const shellNewProjectWidth = 520.0;
  static const shellNewProjectPadding = 22.0;
  static const shellNewProjectGap = 14.0;
  static const shellNewProjectHeadHeight = 26.0;
  static const shellNewProjectClose = 22.0;
  static const shellNewProjectCloseRadius = 7.0;
  static const shellNewProjectCloseIcon = 15.0;
  static const shellNewProjectFieldGap = 6.0;
  static const shellNewProjectInputRadius = 9.0;
  static const shellNewProjectButtonRadius = 9.0;

  /// 新建分区：480 宽、左右 22 上下 20、子项间距 16、标题行 24、
  /// 关闭图标 18、字段 = label + 8 + 输入框（圆角 10）、
  /// 色板 6 × 34（圆角 9、色点 14、gap 8）、按钮圆角 10。
  static const shellNewSectionWidth = 480.0;
  static const shellNewSectionPadding = EdgeInsets.symmetric(
    horizontal: 22,
    vertical: 20,
  );
  static const shellNewSectionGap = 16.0;
  static const shellNewSectionHeadHeight = 24.0;
  static const shellNewSectionClose = 18.0;
  static const shellNewSectionCloseRadius = 6.0;
  static const shellNewSectionFieldGap = 8.0;
  static const shellNewSectionInputRadius = 10.0;
  static const shellNewSectionSwatch = 34.0;
  static const shellNewSectionSwatchRadius = 9.0;
  static const shellNewSectionSwatchDot = 14.0;
  static const shellNewSectionSwatchGap = 8.0;
  static const shellNewSectionButtonRadius = 10.0;

  /// `Work` 范围的会话列表（稿子 `02 Work`）：`未分类会话` 那行高 28
  /// （padding [0,8]、12/normal/`$text-2`）；行本身是普通行高 30、没有 lead 图标。
  static const shellWorkCaptionHeight = 28.0;

  /// 侧栏分组标题（`项目` / `会话`）吸顶条的总高：顶部留白 + 28 的标题行。
  /// 吸顶组头和列表里的「会话」组头都用它，交接时高度完全一致。
  static const shellGroupHeaderExtent =
      shellListTopInset + shellWorkCaptionHeight;

  // ══ 工作区页面：工具 / 频道 / 任务（`Tools Skills QxWvW`、`Channels SeO3T`、
  //    `Tasks IvmHA` 以及各自的详情页）═══════════════════════════════════════
  //
  // 这三页是同一套骨架：页面留白 → 页头（高 44）→ 小节头（20）+ 12 + 玻璃卡片
  // （圆角 14）；详情页上面还有一行 36 高的面包屑。下面这段是**共用**尺寸，
  // 再往下才是各页专属的（页里用 `── ... ──` 分段）。

  /// 页面留白：稿子根帧 `padding [44, 70]`，里面那列固定 800（940 − 70×2）。
  ///
  /// 稿子把列宽写死、在帧里居中；窗口和侧栏都能拉，这里改成**撑满**可用宽度
  /// —— 宽 940 时两边正好各 70，和稿子一像素不差，拉宽了也不会留一大片空白
  /// 再把内容怼在中间。
  static const pagePadding = EdgeInsets.fromLTRB(70, 44, 70, 44);

  /// 页头 → `Tab Row` 28。
  static const pageHeadGap = 28.0;

  /// `Tab Row`：高 38（＝规划任务页那排页签右边那颗 `taskFilterHeight` 的
  /// 筛选胶囊 —— 那一行的行高就是它撑出来的，两边对齐后 `已安装 N` 和
  /// `全部 / 已启用` 落在同一条线上），左边 `已安装 N`、右边搜索框
  /// 240×38（圆角 10、内边距 `[0,12]`、gap 8、图标 16）。
  static const toolsTabRowHeight = 38.0;
  static const toolsSearchWidth = 240.0;
  static const toolsSearchHeight = 38.0;
  static const toolsSearchRadius = 10.0;
  static const toolsSearchPadding = EdgeInsets.symmetric(horizontal: 12);
  static const toolsSearchGap = 8.0;
  static const toolsSearchIcon = 16.0;

  /// 小节（`Section 已安装` / `Section 基本信息` / `执行历史`）：标题行 20。
  static const sectionHeadHeight = 20.0;

  /// 小节头里标题 / 计数 / 右侧动作之间的间距。
  static const sectionHeadGap = 12.0;

  /// 小节头 → 卡片 12。
  static const cardSectionGap = 12.0;

  /// 卡片（`Section Card`）：圆角 14、`$glass-fill` 底、`$border-soft` 内描边、
  /// **左右**内边距 18（上下不给 —— 行自己 68 / 56 高，卡片正好包住它们）。
  static const cardRadius = 14.0;

  /// 卡片里内容的左右缩进。
  ///
  /// 技能行是**行自己**留这 18（不是卡片留）：行高亮仍覆盖卡片全宽，
  /// 分隔线则与内缩后的内容区域对齐。
  static const cardInset = 18.0;
  static const cardPadding = EdgeInsets.symmetric(horizontal: cardInset);
  static const cardRowPadding = EdgeInsets.symmetric(horizontal: cardInset);

  /// 技能行：高 68、gap 14；图标块 40×40（圆角 10、图标 18）；两行文字 gap 2；
  /// 行尾 gap 10、chevron 18。
  static const toolsRowHeight = 68.0;
  static const toolsRowGap = 14.0;
  static const toolsRowTile = 40.0;
  static const toolsRowTileRadius = 10.0;
  static const toolsRowTileIcon = 18.0;
  static const toolsRowTextGap = 2.0;
  static const toolsRowTrailGap = 10.0;
  static const toolsRowChevron = 18.0;

  static const detailBodyGap = 12.0;

  /// 基本信息卡里的一行：高 56、label 与值之间 gap 16。
  ///
  /// 值那块多一行说明的（频道详情 `绑定会话`）用 [infoRowTallHeight] 的 60。
  static const infoRowHeight = 56.0;
  static const infoRowTallHeight = 60.0;
  static const infoRowGap = 16.0;

  static const toolsCodePadding = EdgeInsets.symmetric(
    vertical: 16,
    horizontal: 18,
  );

  /// 技能 / 频道详情弹窗（列表上浮一层，不再换页）：宽 680 / 640，最高 620。
  /// 左右 22、上下 18；正文段落之间 20。
  static const toolsDetailDialogWidth = 680.0;
  static const toolsDetailDialogMaxHeight = 620.0;
  static const channelDetailDialogWidth = 760.0;
  static const channelDetailDialogMaxHeight = 620.0;
  static const detailDialogInset = 22.0;
  static const detailDialogSectionGap = 20.0;

  /// 小节头右侧那几颗 32 高的动作按钮之间的间距（编辑态的 `取消` / `保存`）。
  static const actionGap = 10.0;

  // ── 添加技能对话框 ────────────────────────────────────────────────────
  //
  // 和 `Popup · New Section` 是同一套尺寸（宽度是 `New Project` 那档 520）：
  // 左右 22 上下 20、子项间距 16、标题行 24、关闭图标 18（裸的）、
  // 页脚按钮圆角 10 / 文字 14。
  //
  // 中间那块在稿子之外换过一版：原来那根「技能地址」输入框改成了**拖拽区**
  // —— 一次能点选 / 拖入好几个目录，见下面那两批 `toolsAddDrop*`。
  static const toolsAddDialogWidth = 520.0;
  static const toolsAddDialogPadding = EdgeInsets.symmetric(
    horizontal: 22,
    vertical: 20,
  );
  static const toolsAddDialogGap = 16.0;
  static const toolsAddDialogHeadHeight = 24.0;
  static const toolsAddDialogClose = 18.0;
  static const toolsAddDialogCloseRadius = 6.0;
  static const toolsAddDialogInputRadius = 10.0;
  static const toolsAddDialogButtonRadius = 10.0;

  /// 拖拽区：476×128、圆角 12、一圈 1.4 的虚线 —— 固定 5 实 / 4 空一个 9 的
  /// 周期（跟 `New Session` 那几条虚线标尺一个路子，密度不随边长变）；
  /// 里面图标块 40（圆角 10、图标 18）→ 10 → 两行文案（行间 4）。
  static const toolsAddDropHeight = 128.0;
  static const toolsAddDropRadius = 12.0;
  static const toolsAddDropBorderWidth = 1.4;
  static const toolsAddDropDash = 5.0;
  static const toolsAddDropDashGap = 4.0;
  static const toolsAddDropTile = 40.0;
  static const toolsAddDropTileRadius = 10.0;
  static const toolsAddDropIcon = 18.0;
  static const toolsAddDropGap = 10.0;
  static const toolsAddDropTextGap = 4.0;

  /// 已选目录那张列表：`$glass-track` 底、圆角 10，最多 4 行高（192）再多了滚；
  /// 行高 48、左右 12，行里图标块 28（圆角 8、图标 15）、与文字之间 10、
  /// 行尾那颗 ✕ 24（圆角 6、图标 14）。
  static const toolsAddDropListRadius = 10.0;
  static const toolsAddDropListMaxHeight = 192.0;
  static const toolsAddDropRowHeight = 48.0;
  static const toolsAddDropRowInset = 12.0;
  static const toolsAddDropRowGap = 10.0;
  static const toolsAddDropRowTile = 28.0;
  static const toolsAddDropRowTileRadius = 8.0;
  static const toolsAddDropRowTileIcon = 15.0;
  static const toolsAddDropRowAction = 24.0;
  static const toolsAddDropRowActionRadius = 6.0;
  static const toolsAddDropRowActionIcon = 14.0;

  // ── 频道页（`Channels SeO3T` / `Channel Detail q8I5E`）──────────────────
  //
  // 页头（就一行标题，高度跟着文字走）→ 32 → 卡片两列，列距 / 行距 16；
  // 卡内是**横排一条**：图标块 40（圆角 10、图标 20）+ 12 + 名字 / 绑定数，
  // 右边开关（或 `绑定` 胶囊）+ chevron；内容块 46 高、上下各 14。
  static const channelSectionGap = 32.0;
  static const channelGridGap = 16.0;
  static const channelTile = 40.0;
  static const channelTileRadius = 10.0;
  static const channelTileIcon = 22.0;
  static const channelCardRowPadding = EdgeInsets.symmetric(
    horizontal: 18,
    vertical: 14,
  );

  /// 卡里那一条的**最小**高度（图标块 40）；绑定数那两行更长时由
  /// `channels_page` 按字号算，不在这里钉死。
  static const channelCardRowHeight = 40.0;
  static const channelCardIconGap = 12.0;
  static const channelCardTextGap = 3.0;

  /// 没连上时那颗 `绑定` 胶囊（稿子 `Bind Pill`）：高 22 / 圆角 6 /
  /// 内边距 `[0,9.25,1.5,10.75]`（文字 12.5，见 `DwoText.channelBind`）。
  static const channelBindHeight = 22.0;
  static const channelBindRadius = 6.0;
  static const channelBindPadding = EdgeInsets.fromLTRB(10.75, 0, 9.25, 1.5);

  /// 详情页 `连接` 那张卡就是通用的两行（[infoRowHeight] / [infoRowTallHeight]）：
  /// label 15、与值之间 16、行间一条 `DwoDivider`。
  ///
  /// 稿子那张 `Row 2` 画的是固定 143 高、label 在上值在下；这里按卡片里的行来做
  /// —— 说明文案短了不留一块空。行里那句说明（`渠道收到的消息会转发到该会话。`）
  /// 13，跟在 label 下面 2。
  static const rowDescGap = 2.0;

  /// 绑定那张卡：二维码 148×148（画在浅底上才扫得动）；发消息那条的口令框
  /// 也按 148 宽（跟 `Time Box` 一个版式）。
  // ── 绑定对话框（`Popup · Bind Weixin` 420 / `Popup · Bind Telegram` 460）──
  //
  // 和 `Popup · Add Skill` 同一套壳：圆角 16、`$menu` 底、左右 22 上下 20、
  // 子项间距 16、标题行 24、关闭 18（都用 `toolsAddDialog*` 那一批）。
  static const bindDialogWidthQr = 420.0;
  static const bindDialogWidthCode = 460.0;

  /// 二维码那块：168×168 / 圆角 12 / `$glass-track` 底 + `$menu-border` 描边。
  static const bindDialogQr = 168.0;
  static const bindDialogQrImage = 156.0;
  static const bindDialogQrGap = 14.0;
  static const bindDialogQrRadius = 12.0;

  /// 绑定完成那格：中间一颗对勾。
  static const bindDialogCheck = 64.0;

  /// `failed` / `expired` 那格：一颗 ✕。
  static const bindDialogDead = 44.0;

  /// 二维码生成中那格：转圈 + 线宽。
  static const bindDialogSpinner = 22.0;

  /// 绑定码那块：高 56 / 圆角 10 / 内边距 `[0,16]` / gap 10；
  /// 码是等宽 22/w600，右边那颗复制图标 16。
  static const bindDialogCodeHeight = 56.0;
  static const bindDialogCodeRadius = 10.0;
  static const bindDialogCodePadding = EdgeInsets.symmetric(horizontal: 16);
  static const bindDialogCodeGap = 10.0;
  static const bindDialogCopy = 16.0;

  /// 状态那行：7×7 的圆点、与文字之间 6。
  static const bindDialogDot = 7.0;
  static const bindDialogStatusGap = 6.0;

  /// 字段 label 与下面那块之间 8。
  static const bindDialogFieldGap = 8.0;

  // ── Telegram 绑定向导（三步版 `Popup · Bind Telegram`）──
  //
  /// 同发码版宽 460；步骤内容一列（间距 12）、底部按钮之间 10、成功那格
  /// 的对勾 32、检查中的小转圈 12（线宽 1.6）。
  static const telegramWizardWidth = 460.0;
  static const telegramWizardStepGap = 12.0;
  static const telegramWizardButtonGap = 10.0;
  static const telegramWizardCheck = 32.0;
  static const telegramWizardSpinner = 12.0;

  /// 步骤内容区**固定高**：步骤 / 检查 / 成功态全流程同宽同高，弹窗不跳。
  /// 忙 / 提示塞在步内底部那格（[telegramWizardStatusSlot]），一直占位。
  static const telegramWizardContentHeight = 256.0;
  static const telegramWizardStatusSlot = 20.0;

  /// 飞书向导的内容区比 Telegram 高一截：第 1 步两个输入框（失败时还多一条
  /// 错误横幅），文案里还要放下开发者后台那段引导。
  static const feishuWizardContentHeight = 356.0;

  // ── 设置页（`04 Settings` / `Settings Full - 常规 … 连接`）──
  //
  /// 内容那一栏 800 宽，四帧都是这个数。
  static const settingsColumnWidth = 800.0;

  /// 页面内边距：稿子 `padding=[44, 70]`（竖 44、横 70）。
  static const settingsPagePadding = EdgeInsets.symmetric(
    horizontal: 70,
    vertical: 44,
  );

  /// 标题下面 28（稿子的 `G0`）、两块之间 12、块标题与卡片之间 12。
  static const settingsTitleGap = 28.0;
  static const settingsCardGap = 12.0;
  static const settingsHeadGap = 12.0;

  /// 卡片：稿子写的是 `padding=[0, 18]`，在 Pencil 里那是 `[竖, 横]` ——
  /// 竖 0、横 18。横向内距由行与分隔线共同使用（[settingsRowInset]）。
  static const settingsCardPadding = EdgeInsets.zero;

  /// 行内左右缩进 18（稿子卡片那 18 的横向内边距）。
  static const settingsRowInset = 18.0;

  /// 行：56（一行字）/ 60（带说明那档），行内间距 16，label 与说明之间 2。
  static const settingsRowHeight = 56.0;
  static const settingsRowTallHeight = 60.0;
  static const settingsRowGap = 16.0;
  static const settingsRowTextGap = 2.0;

  /// `Segmented Control`：轨道 36 / 圆角 12 / 内边距 5 / 格子间距 5；
  /// 选中的那颗 26 高、圆角 8、`$glass-thumb`，没选中的只有一颗 24 宽的图标。
  static const segmentedHeight = 36.0;
  static const segmentedRadius = 12.0;
  static const segmentedPadding = EdgeInsets.all(5);
  static const segmentGap = 5.0;

  /// `Stepper`：`−` / `+` 各 28（圆角 8、图标 14），中间 72 宽放值。
  static const stepperHeight = 36.0;
  static const stepperButton = 28.0;
  static const stepperButtonRadius = 8.0;
  static const stepperIcon = 14.0;
  static const stepperValueWidth = 72.0;

  /// 右上那两颗方形图标钮（恢复默认字号）：32 / 圆角 8 / 图标 16。
  static const settingsIconButton = 32.0;
  static const settingsIconButtonIcon = 16.0;

  /// Provider 那种两行字的行：68 高、行内间距 14。
  static const providerRowHeight = 68.0;
  static const providerRowGap = 14.0;

  /// 设置页里「一行一个名字」的列表行：52 高、只有标题和右侧箭头。
  ///
  /// 供应商 / 模型家族 / 模型都用这一档 —— 比带图标那 68 矮一档，
  /// 一屏能多看三行。
  static const settingsListRowHeight = 52.0;

  /// 详情页里的行：高 56、行内 gap 16。
  static const settingsDetailRowHeight = 56.0;
  static const settingsDetailRowGap = 16.0;

  /// 行尾那个输入框：340×38、圆角 10、左右内边距 12。
  static const settingsDetailInputWidth = 340.0;
  static const settingsDetailInputHeight = 38.0;
  static const settingsDetailInputRadius = 10.0;
  static const settingsDetailInputPadding = 12.0;

  /// 提示词 / 规则那两张文本框：`padding=[16, 18]` → 竖 16、横 18。
  static const settingsTextBoxPadding = EdgeInsets.symmetric(
    horizontal: 18,
    vertical: 16,
  );

  // ── 任务页（`Tasks IvmHA` / `Task Editor aoz2Q` / `Task Detail FvNBs`）──
  //
  // 页头 44 → 28 → 搜索行 44 → 20 → 状态页签 32 → 20 → 卡片两列（列距 / 行距
  // 20）；卡片 padding 22、四块（头 44 / 指令 / 计划行 30 / 脚 28）之间 16；
  // `执行历史` 上面 44，行高 64 / 行间 10，最后那颗 `加载更多` 36 高。
  static const taskHeadGap = 28.0;
  static const taskBlockGap = 20.0;

  /// 筛子（`Filter`）与状态页签（`Tab`）：筛子高 38 / 圆角 10 / 内边距 `[0,14]`；
  /// 页签高 32 / 圆角 8 / 内边距 `[0,12]`，标题与计数之间 6。
  static const taskFilterHeight = 38.0;
  static const taskFilterRadius = 10.0;
  static const taskFilterPadding = EdgeInsets.symmetric(horizontal: 14);
  static const taskFilterGap = 8.0;
  static const taskFilterChevron = 14.0;
  static const taskTabHeight = 32.0;
  static const taskTabRadius = 8.0;
  static const taskTabPadding = EdgeInsets.symmetric(horizontal: 12);
  static const taskTabGap = 6.0;

  /// 时间轴（`甘特`）：左栏 222、头 50、尺 40、任务行 46；
  /// 柱 4×14 / 圆角 1，执行块高 14 / 圆角 2 / 最小宽 10。
  static const taskTimelineRail = 222.0;
  static const taskTimelineHead = 50.0;
  static const taskTimelineRuler = 40.0;
  static const taskTimelineRow = 46.0;
  static const taskTimelinePillar = 4.0;
  static const taskTimelineBar = 14.0;
  static const taskTimelineBlockRadius = 2.0;
  static const taskTimelineMinBlock = 10.0;
  static const taskTimelineToggleHeight = 28.0;
  static const taskTimelineToggleRadius = 7.0;
  static const taskLayoutToggleHeight = 32.0;
  static const taskLayoutToggleRadius = 8.0;

  /// 任务弹窗（新建 / 编辑 / 详情一体）：宽 560、最高 620，头 / 体 / 脚三段。
  static const taskDialogWidth = 560.0;
  static const taskDialogMaxHeight = 620.0;
  static const taskScheduleRowHeight = 30.0;
  static const taskChipRadius = 8.0;
  static const taskChipPadding = EdgeInsets.symmetric(horizontal: 10);
  static const taskChipGap = 8.0;
  static const taskChipIcon = 14.0;

  /// `执行历史`：整块上下留 8；小节头 → 第一行 14；行高 64 / 圆角 12 /
  /// 左右 18；行间 10。
  static const taskHistoryPad = 8.0;
  static const taskHistoryHeadGap = 14.0;
  static const taskRunRowHeight = 64.0;
  static const taskRunRowRadius = 12.0;
  static const taskRunRowPadding = EdgeInsets.symmetric(horizontal: 18);
  static const taskRunRowGap = 10.0;
  static const taskRunIcon = 18.0;
  static const taskRunChevron = 18.0;

  static const taskMoreTopGap = 18.0;

  static const editorBlockGap = 28.0;
  static const editorInputWidth = 340.0;
  static const editorInputHeight = 38.0;
  static const editorInputRadius = 10.0;
  static const editorInputPadding = EdgeInsets.symmetric(horizontal: 12);
  static const editorValueChevron = 15.0;
  static const editorPromptPadding = EdgeInsets.all(20);

  static const editorTimeBoxWidth = 78.0;
  static const editorTimeGap = 10.0;
  static const editorDay = 36.0;
  static const editorDayRadius = 10.0;
  static const editorDayGap = 6.0;

  /// 「每月」那排号里的一格：30×30 / 圆角 8（小一号的 `editorDay`）。
  static const taskDayNumber = 30.0;
  static const taskDayNumberRadius = 8.0;

  /// 「每月」日历下拉的面板宽：7 列 30 的方块（6 的缝）+ 分组内边距。
  static const taskMonthPanelWidth = 264.0;

  // ══ 项目看板页（看板 / 会话 / 规则）═══════════════════════════════════
  //
  // 三屏共用同一套骨架：`padding=[44,70]` → 面包屑(36) → 20 → 页头 →
  // 18 → 页内导航(32) → 20 → 这一屏自己的内容。看板那屏内容列是 1164
  // （四列 220 + 三道 16 的列距，右边留一截余量），其余两屏是 800。

  /// 页头 → 页内导航 18（`G1`）；页内导航 → 内容 20（`G2`）。
  static const boardNavTopGap = 18.0;
  static const boardBodyTopGap = 20.0;

  /// 页头右边那颗动作按钮（`+ 新建` / `新建会话`）：
  /// 高 32 / 圆角 8 / 内边距 `[0,12]` / gap 6 / 图标 16 / 字 14(w500)；
  /// 只有看板那颗「新建」后面还跟一颗 14 的小箭头（要弹菜单）。
  static const boardActionHeight = 32.0;
  static const boardActionRadius = 8.0;
  static const boardActionPadding = EdgeInsets.symmetric(horizontal: 12);
  static const boardActionGap = 6.0;
  static const boardActionIcon = 16.0;
  static const boardActionCaret = 14.0;

  /// 页内导航那一排：项间 6；每项高 32 / 圆角 8 / 内边距 `[0,12]` /
  /// 图标与文案之间 7 / 图标 15；`规划任务` 后面那颗 `↗` 13。
  static const boardNavItemGap = 6.0;
  static const boardNavHeight = 32.0;
  static const boardNavRadius = 8.0;
  static const boardNavPadding = EdgeInsets.symmetric(horizontal: 12);
  static const boardNavIconGap = 7.0;
  static const boardNavIcon = 15.0;
  static const boardNavOut = 13.0;

  /// 看板四列：列宽 248、列距 16；列底圆角 14、内边距 `[12,14,12,12]`
  /// （竖 14/12、横 12）、列内子项之间 10。
  ///
  /// 列宽**写死**这个数、不跟着窗口压：稿子是 220，实际用下来窄了点（两行标题
  /// 多），加到 248 —— 四列 + 三个 16 = 1040；窗口默认 1192（侧栏 252 + 左右各
  /// 70）只剩 800 装不下，那就横向滚（见 `BoardKanban`）。
  static const boardColumnWidth = 248.0;

  static const boardColumnGap = 16.0;

  /// 看板左右边缘那层渐隐的宽度（装不下时列是硬切在边缘上的，压一层就软了）。
  static const boardEdgeFade = 28.0;

  static const boardColumnRadius = 14.0;
  static const boardColumnPadding = EdgeInsets.fromLTRB(12, 14, 12, 12);
  static const boardColumnInnerGap = 10.0;

  /// 列底那层色 = 分区色 **12%**（`#b18cff1f`）。
  static const boardColumnTint = 0.12;

  /// 列头：高 26、子项之间 8；色点槽 16×16（圆角 5）里一颗 10×10 的圆点；
  /// 行尾那颗铅笔 26×26（圆角 8、图标 14）。
  static const boardColumnHeadHeight = 26.0;
  static const boardColumnHeadGap = 8.0;
  static const boardColumnDotSlot = 16.0;
  static const boardColumnDot = 10.0;
  static const boardColumnEdit = 26.0;
  static const boardColumnEditRadius = 8.0;
  static const boardColumnEditIcon = 14.0;

  /// 拖分区时跟着指针那颗胶囊（列头的浮起版）：内边距 `[10,8]`。
  static const boardSectionChipPadding = EdgeInsets.symmetric(
    horizontal: 10,
    vertical: 8,
  );

  /// 会话卡片：圆角 10、内边距 `[12,14]`（竖 12、横 14）、
  /// 卡片头子项之间 8；标题右边那几颗：状态图标 14、新消息那颗点 8、
  /// 子 agent 的 `bot` 那颗 14。
  static const boardCardRadius = 10.0;
  static const boardCardPadding = EdgeInsets.symmetric(
    vertical: 12,
    horizontal: 14,
  );
  static const boardCardGap = 8.0;
  static const boardCardStateIcon = 14.0;
  static const boardCardNewDot = 8.0;
  static const boardCardLead = 14.0;

  /// 卡片底下那颗 `N agent running` 的 tag：高 20、圆角 6、左右 8；行尾一颗
  /// 12 的收起 / 展开箭头；离题目 8。
  static const boardCardTagHeight = 20.0;
  static const boardCardTagRadius = 6.0;
  static const boardCardTagPadding = EdgeInsets.symmetric(horizontal: 8);
  static const boardCardTagIcon = 12.0;
  static const boardCardTagGap = 8.0;

  /// 拖拽那套（手机桌面那种让位）：落点**不说话**，靠让位动画 —— 到哪儿哪儿
  /// 空出一块地方（卡片那块按那张卡自己的高度让，量不到就退回下面这个默认卡
  /// 高），前面的滑开、后面的跟上；分区那块让的是一列的宽。拖起来那张卡倾角
  /// ≈1.8°、放大 1.03、影子 blur 24 / 下移 8 / 黑 40%；原位留下的幽灵卡 30%
  /// 透明（列头被拖走时也是这个数）。
  static const boardCardDropHeight = 44.0;
  static const boardDropYield = Duration(milliseconds: 160);
  static const boardCardDragTilt = 0.031;
  static const boardCardDragScale = 1.03;
  static const boardDragShadowBlur = 24.0;
  static const boardDragShadowDy = 8.0;
  static const boardDragShadowAlpha = 0.4;
  static const boardCardGhostOpacity = 0.3;

  /// 列尾那颗「新建会话」：高 40 / 圆角 10 / gap 7 / 图标 15。
  static const boardNewSessionHeight = 40.0;
  static const boardNewSessionRadius = 10.0;
  static const boardNewSessionGap = 7.0;
  static const boardNewSessionIcon = 15.0;

  /// 会话视图那排筛选：搜索框高 44（圆角 12、内边距 `[0,14]`、图标 17）、
  /// 两颗筛子高 38（圆角 10、内边距 `[0,14]`、gap 8、箭头 14）、
  /// 三者之间 12；筛选行 → `会话` 小节 20。
  static const boardSearchHeight = 44.0;
  static const boardSearchRadius = 12.0;
  static const boardSearchPadding = EdgeInsets.symmetric(horizontal: 14);
  static const boardSearchGap = 10.0;
  static const boardSearchIcon = 17.0;
  static const boardFilterHeight = 38.0;
  static const boardFilterRadius = 10.0;
  static const boardFilterPadding = EdgeInsets.symmetric(horizontal: 14);
  static const boardFilterGap = 8.0;
  static const boardFilterChevron = 14.0;
  static const boardFiltersGap = 12.0;
  static const boardFiltersBottomGap = 20.0;

  /// 会话视图的行：高 68（和技能列表一致）、gap 14；行首那颗 lead 图标槽 16
  /// （只有需要展开 / 标 Agent 的行才占这一槽，普通行跟技能行一样从图标起）；
  /// 图标块 40×40（圆角 10、图标 18）；两行文字之间 2；
  /// 行尾状态与它之间 10。
  static const boardRowHeight = 68.0;
  static const boardRowGap = 14.0;
  static const boardRowLead = 16.0;
  static const boardRowTile = 40.0;
  static const boardRowTileRadius = 10.0;
  static const boardRowTileIcon = 18.0;
  static const boardRowTextGap = 2.0;

  /// 状态（`运行中` / `已完成`）：高 22、圆点 7、圆点与字之间 6。
  static const boardStatusHeight = 22.0;
  static const boardStatusDot = 7.0;
  static const boardStatusGap = 6.0;

  /// 小节头 → 卡片 12；规则那屏的小节头 → 代码块也是 12（`G4`）。
  static const boardSectionGap = 12.0;

  /// 规则内容块（`Code Block`）：圆角 14、内边距 `[16,18]`、行高 1.7。
  static const boardCodePadding = EdgeInsets.symmetric(
    vertical: 16,
    horizontal: 18,
  );

  // ── 看板列头那颗铅笔开的「分区设置」（`Popup · Section Settings y6VF5`）──
  //
  // 和 `Popup · New Section` 同族（都是「名称 + 颜色」），但稿子这两张给的数
  // 不完全一样：这张四边都是 22、子项间距 14、标题 17/600、关闭 22×22
  // （圆角 7、图标 15）、名称 label 12/600（与框之间 6）、颜色 label 13/500
  // （与色板之间 8）、输入框圆角 9；页脚左边多一颗「删除分区」。
  static const sectionSettingsWidth = 480.0;
  static const sectionSettingsPadding = EdgeInsets.all(22);
  static const sectionSettingsGap = 14.0;
  static const sectionSettingsHeadHeight = 26.0;
  static const sectionSettingsClose = 22.0;
  static const sectionSettingsCloseRadius = 7.0;
  static const sectionSettingsCloseIcon = 15.0;
  static const sectionSettingsNameGap = 6.0;
  static const sectionSettingsColorGap = 8.0;
  static const sectionSettingsInputRadius = 9.0;
  static const sectionSettingsSwatchGap = 8.0;
  static const sectionSettingsButtonRadius = 9.0;
  static const sectionSettingsDeletePadding = EdgeInsets.symmetric(
    horizontal: 14,
  );
  static const sectionSettingsDeleteIcon = 14.0;
}
