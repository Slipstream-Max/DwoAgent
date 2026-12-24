@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/components/dwo_model_menu_list.dart';
import 'package:dwo_desktop/design/components/dwo_outer_shadow.dart';
import 'package:dwo_desktop/design/components/dwo_step_spinner.dart';
import 'package:dwo_desktop/design/components/dwo_scroll_fade.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/data/folder_picker.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/workspace.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/dialog/new_project_dialog.dart';
import 'package:dwo_desktop/features/shell/dialog/new_section_dialog.dart';
import 'package:dwo_desktop/features/shell/dialog/project_settings_dialog.dart';
import 'package:dwo_desktop/design/components/dwo_dialog_shell.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/popup/model_popup.dart';
import 'package:dwo_desktop/features/shell/popup/picker_popup.dart';
import 'package:dwo_desktop/features/shell/popup/project_menu_popup.dart';
import 'package:dwo_desktop/features/shell/state/new_session_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_status_bar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_work_surface.dart';
import 'package:dwo_desktop/features/shell/widget/sidebar_resize_handle.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

/// 壳层的黄金图（`flutter test --update-goldens` 生成/更新）。
///
/// 尺寸就是设计稿根帧尺寸（1192×755），这样黄金图能直接和稿子逐像素比。
/// （无边框窗口的客户区会被隐藏边框吃掉一圈，那是窗口创建时要单独修的事。）
///
// 字体加载在 `support/dwo_fonts.dart`（工具页那几个测试也用同一份）。

/// 某条会话行左侧那个 lead 图标（`chevron-up` / `chevron-right` / `bot`）。
///
/// 项目行**行首**现在也有一颗同款 chevron，直接 `find.byIcon` 会抓错 ——
/// 所以按「这一行里有这条标题」定位：会话行最外面那层是 `DwoOuterShadow`。
Finder _sessionLead(String title, IconData icon) => find.descendant(
  of: find.ancestor(
    of: find.text(title),
    matching: find.byType(DwoOuterShadow),
  ),
  matching: find.byIcon(icon),
);

/// 侧栏范围内的图标 —— 状态栏那两颗药丸也画 `chevron-up`，按图标一把抓会混。
Finder _sidebarIcon(IconData icon) =>
    find.descendant(of: find.byType(ShellSidebar), matching: find.byIcon(icon));

/// 新建项目「位置」栏右端那颗浏览 —— 侧栏项目行也画 `folder-open`，按图标一把
/// 抓会混，得按卡片圈一下。
Finder _browseButton() => find.descendant(
  of: find.byType(NewProjectDialog),
  matching: find.byIcon(FLucideIcons.folderOpen),
);

/// 「运行中」那一态的对话（稿子 `S3 Running`）：摘要行是**实时进度**，
/// 终端已经在流式输出、页脚 `运行中…`。
///
/// 这个形态在 mock 对话里不会自然出现（那是跑完的会话），所以测试自己喂一条。
const _runningConversation = <ShellChatTurn>[
  ShellChatTurn(
    question: '跑一遍回归。',
    completed: false,
    blocks: [
      ShellChatParagraph('先把 session-store 的回归跑起来，读路径那边还没验。'),
      ShellChatToolGroup([
        ShellChatThink(body: '回归里最花时间的是 store.rs 那段读路径，先把缓存命中率看清楚。'),
        ShellChatRead('crates/session-store/src/store.rs'),
        ShellChatRun(
          command: 'cargo test -p session-store',
          output: [
            ShellChatOutputLine('running 47 tests'),
            ShellChatOutputLine('..................................'),
          ],
          running: true,
        ),
      ], liveSummary: '运行中，已读取 1 个文件，正在运行 cargo test'),
    ],
  ),
];

/// 假的系统「选择文件夹」对话框：测试里说了算（真机上走平台通道，单测里没人
/// 应答）。
class _FakeFolderPicker extends FolderPicker {
  _FakeFolderPicker(this.picked);

  /// 下一回打开对话框选中的目录；`null` = 用户取消。
  String? picked;

  /// 最后一次打开时给的初始目录（断言用）。
  String? lastInitialDirectory;

  @override
  Future<String?> pickFolder({String? initialDirectory}) async {
    lastInitialDirectory = initialDirectory;
    return picked;
  }
}

/// Work 范围里塞两条未分类会话：一条在跑、一条静着 —— 试 Work 那一行的转圈
/// （`ShellWorkSession.running`）。
class _WorkRunController extends ShellController {
  _WorkRunController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    workSessions: const [
      ShellWorkSession(
        id: 'w-run',
        title: '跑着的未分类会话',
        workspace: 'runtime/workspaces/w-run',
        running: true,
      ),
      ShellWorkSession(
        id: 'w-idle',
        title: '静着的未分类会话',
        workspace: 'runtime/workspaces/w-idle',
        finishedAgo: Duration(hours: 3),
      ),
    ],
  );
}

Finder _statusText(String label) => find.descendant(
  of: find.byType(ShellStatusBar),
  matching: find.text(label),
);

Finder _popupModel(String name) => find
    .descendant(of: find.byType(ModelPopup), matching: find.text(name))
    .first;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('01 Project（暗色）', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtureOverrides,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_01_project.png'),
    );
  });

  testWidgets('Project Light（亮色）', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtureOverrides,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.light),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_project_light.png'),
    );
  });

  /// 依次点开四个浮层，各出一张黄金图 —— 浮层是贴着触发控件弹的，
  /// 只有真的点下去才能验到锚点位置。
  ///
  /// [overrides] 再叠一层测试自己的（比如把系统目录对话框换成假的）。
  Future<void> pumpShell(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
    List<Override> overrides = const [],
  }) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [...guiFixtureOverrides, ...overrides],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(brightness),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Workspace · Detached tab', (tester) async {
    await pumpShell(tester, brightness: Brightness.light);
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final ctl = scope.read(shellControllerProvider.notifier);
    await tester.tap(find.text('Audit sidebar actions'));
    await tester.pumpAndSettle();
    final tab = scope.read(shellControllerProvider).activeTab!;
    ctl.openView(
      WorkspaceTarget(WorkspacePage.timeline, tab.sessionId!),
      source: tab.id,
    );
    await tester.pumpAndSettle();
    final source = find.byType(ShellTabView).first;
    final gesture = await tester.startGesture(tester.getCenter(source));
    await gesture.moveBy(const Offset(0, 52));
    await tester.pump();
    await gesture.moveTo(const Offset(821, 320));
    await tester.pump(const Duration(milliseconds: 350));
    expect(
      find.byKey(const ValueKey('workspace-tab-feedback')),
      findsOneWidget,
    );
    await expectLater(
      find.byType(Overlay).first,
      matchesGoldenFile('goldens/shell_tab_drag_split.png'),
    );
    await gesture.cancel();
    await tester.pumpAndSettle();
  });

  testWidgets('Popup · User Menu', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('本机'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_user_menu.png'),
    );
  });

  testWidgets('Popup · Policy', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('完全访问'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_policy.png'),
    );
  });

  testWidgets('Popup · Context', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('24%'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_context.png'),
    );
  });

  /// 颜色要跟着**模式**走：选了 Confirm 之后，菜单里 Full Access 仍是橙色，
  /// 状态栏那个按钮也变成 Confirm 的图标 + 正常文字色。
  testWidgets('Popup · Policy → Confirm', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('完全访问'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_policy_confirm.png'),
    );
  });

  for (final brightness in Brightness.values) {
    testWidgets('Popup · Persistent ${brightness.name}', (tester) async {
      await pumpShell(tester, brightness: brightness);
      await tester.tap(_statusText('GPT 5.6 Sol'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('High'));
      await tester.pumpAndSettle();
      await tester.tap(_statusText('GPT 5.6 Sol'));
      await tester.pumpAndSettle();
      if (brightness == Brightness.light) {
        await expectLater(
          find.byType(ShellPage),
          matchesGoldenFile('goldens/shell_popup_thinking_light.png'),
        );
      }
      await tester.tap(find.byKey(const ValueKey('model-persistent')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(ShellPage),
        matchesGoldenFile(
          'goldens/shell_popup_persistent_${brightness.name}.png',
        ),
      );
    });
  }

  testWidgets('Popup · Thinking → Models', (tester) async {
    final oldCursor = EditableText.debugDeterministicCursor;
    EditableText.debugDeterministicCursor = true;
    addTearDown(() => EditableText.debugDeterministicCursor = oldCursor);
    await pumpShell(tester);
    await tester.tap(_statusText('GPT 5.6 Sol'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_thinking.png'),
    );
    // 推理档位和模型列表在同一个面板里同时存在（列表藏在下半屏等推上来），
    // 所以这里要点上面那个。
    await tester.tap(_popupModel('GPT 5.6 Sol'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_models.png'),
    );
    // 顶上那行现在是真搜索框。
    await tester.enterText(
      find.descendant(
        of: find.byType(ModelPopup),
        matching: find.byType(TextField),
      ),
      'grok',
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_models_search.png'),
    );
  });

  /// 推理页随内容变高，模型列表固定 190，两页同宽。
  /// 顶上能搜、列表能滚、选中落回原来那一屏。
  testWidgets('模型列表：搜索 + 滚动 + 落回', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    await tester.tap(_statusText('GPT 5.6 Sol'));
    await tester.pumpAndSettle();
    await tester.tap(_popupModel('GPT 5.6 Sol'));
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).modelStage,
      ModelPanelStage.models,
    );
    // 模型列表有独立的固定高度。
    expect(tester.getSize(find.byType(ModelPopup)), const Size(240, 190));

    // 列表比面板高 → 必须能滚（`OverflowBox` 那版这儿是死的）。
    await tester.scrollUntilVisible(
      find.text('Grok 4.6'),
      60,
      // 两层动画视图各有一个滚动区，列表在第二层。
      scrollable: find.descendant(
        of: find.byType(DwoModelMenuList),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grok 4.6').hitTestable());
    await tester.pumpAndSettle();

    var state = container.read(shellControllerProvider);
    expect(state.model, 'Grok 4.6');
    expect(state.modelStage, ModelPanelStage.thinking);
    // 4 个档位、持续执行和模型共 6 行，3 组内边距和 2 条分隔线。
    expect(tester.getSize(find.byType(ModelPopup)), const Size(240, 244));

    // 落回之后推理档位那屏又能点了（反向动画走完）。
    await tester.tap(_popupModel('Grok 4.6'));
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).modelStage,
      ModelPanelStage.models,
    );

    // 顶上那行是真搜索框：只对模型名做大小写无关的子串匹配。
    await tester.enterText(
      find.descendant(
        of: find.byType(ModelPopup),
        matching: find.byType(TextField),
      ),
      'grok',
    );
    await tester.pumpAndSettle();
    expect(find.text('Grok 4.5'), findsOneWidget);
    expect(find.text('DeepSeek V4 Pro'), findsNothing);

    // 选中过滤后的那一行 → 落回，并把搜索词清干净。
    await tester.tap(find.text('Grok 4.5'));
    await tester.pumpAndSettle();
    state = container.read(shellControllerProvider);
    expect(state.model, 'Grok 4.5');
    expect(state.modelStage, ModelPanelStage.thinking);
    expect(state.modelQuery, '');
  });

  /// 重新打开模型列表时要停在当前模型上，而不是每次都从顶部开始。
  testWidgets('模型列表：打开停在当前模型', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    // 先把当前模型换成目录里靠后的 Grok 4.6。
    container.read(shellControllerProvider.notifier).selectModel('Grok 4.6');
    await tester.pumpAndSettle();

    await tester.tap(_statusText('Grok 4.6'));
    await tester.pumpAndSettle();
    // 点浮层底部那行当前模型，滑进模型列表。
    await tester.tap(_popupModel('Grok 4.6'));
    await tester.pumpAndSettle();

    final listScrollable = find.descendant(
      of: find.byType(DwoModelMenuList),
      matching: find.byType(Scrollable),
    );
    expect(
      tester.state<ScrollableState>(listScrollable).position.pixels,
      greaterThan(0),
    );
  });

  /// 里面选了什么，状态栏那颗药丸上就得看得出来（模型 · 推理档位）。
  testWidgets('状态栏：模型 · 推理档位', (tester) async {
    await pumpShell(tester);
    expect(_statusText('GPT 5.6 Sol'), findsOneWidget);
    expect(_statusText('关闭'), findsOneWidget);

    // 选推理档位：面板收起，药丸上立刻换。
    await tester.tap(_statusText('GPT 5.6 Sol'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('High'));
    await tester.pumpAndSettle();
    expect(_statusText('GPT 5.6 Sol'), findsOneWidget);
    expect(_statusText('High'), findsOneWidget);

    // 换模型也一样（顺带验一下最长的那个名字不会把状态栏撑爆）。
    await tester.tap(_statusText('GPT 5.6 Sol'));
    await tester.pumpAndSettle();
    await tester.tap(_popupModel('GPT 5.6 Sol'));
    await tester.pumpAndSettle();
    // 列表按需构建，先用浮层里的搜索框找到长模型名。
    await tester.enterText(
      find.descendant(of: find.byType(ModelPopup), matching: find.byType(TextField)),
      'Vision',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('DeepSeek V4 Flash Vision'));
    await tester.pumpAndSettle();
    expect(_statusText('DeepSeek V4 Flash Vision'), findsOneWidget);
    expect(_statusText('High'), findsOneWidget);
  });

  /// 侧栏：拖右缘调宽（夹在 200–420）、收起 / 展开（宽度留着）。
  testWidgets('Sidebar：拖拽调宽 + 收起', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final sidebar = find.byType(ShellSidebar);
    double width() => container.read(shellControllerProvider).sidebarWidth;

    expect(tester.getSize(sidebar).width, DwoMetrics.shellSidebarWidth);

    // 右拖 60 → 312。Titlebar 那块跟着侧栏一起宽，所以两边永远对齐。
    // 这里**只推一帧**：拖拽不走过渡动画，宽度必须当帧到位（否则手感像橡皮筋）。
    await tester.drag(find.byType(SidebarResizeHandle), const Offset(60, 0));
    await tester.pump();
    expect(width(), DwoMetrics.shellSidebarWidth + 60);
    expect(tester.getSize(sidebar).width, 312);

    // 两头都夹住：拖过头不会跑出 420 / 200。
    await tester.drag(find.byType(SidebarResizeHandle), const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(width(), DwoMetrics.shellSidebarMaxWidth);
    await tester.drag(find.byType(SidebarResizeHandle), const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(width(), DwoMetrics.shellSidebarMinWidth);
    expect(tester.getSize(sidebar).width, DwoMetrics.shellSidebarMinWidth);
    // 最窄这一档单独留张图：分段控件要跟着缩（选中那段先让位），不能溢出。
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_sidebar_narrow.png'),
    );

    // 收起时侧栏往左滑出，工作区的左边缘最终停在窗口外沿的留白处。
    double leftEdge() => tester.getTopLeft(find.byType(ShellWorkSurface)).dx;
    expect(leftEdge(), DwoMetrics.shellSidebarMinWidth);
    await tester.tap(find.byIcon(FLucideIcons.panelLeftClose));
    await tester.pump();
    await tester.pump(DwoMetrics.shellSidebarAnimDuration ~/ 2);
    expect(sidebar, findsOneWidget);
    expect(leftEdge(), greaterThan(0));
    expect(leftEdge(), lessThan(DwoMetrics.shellSidebarMinWidth));

    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).sidebarHidden, isTrue);
    expect(
      leftEdge(),
      DwoMetrics.shellFrameInset(tester.view.devicePixelRatio),
    );
    expect(sidebar, findsNothing);
    expect(find.byType(SidebarResizeHandle), findsNothing);
    expect(find.byIcon(FLucideIcons.panelLeft), findsOneWidget);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_sidebar_collapsed.png'),
    );

    // 展开：宽度还是收起前那条，不用重新拖。
    await tester.tap(find.byIcon(FLucideIcons.panelLeft));
    await tester.pumpAndSettle();
    expect(width(), DwoMetrics.shellSidebarMinWidth);
    expect(tester.getSize(sidebar).width, DwoMetrics.shellSidebarMinWidth);
  });

  testWidgets('Collapsed Light（亮色收起）', (tester) async {
    await pumpShell(tester, brightness: Brightness.light);
    await tester.tap(find.byIcon(FLucideIcons.panelLeftClose));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_sidebar_collapsed_light.png'),
    );
  });

  /// 侧栏列表：`Project → Section → Session`（稿子 `06 Overview`，Topic 那层不要）。
  testWidgets('侧栏项目行：`+` 在这个项目里开新会话', (tester) async {
    await pumpShell(tester);

    // 分区那几颗 `+` 都删了，侧栏里就剩项目行这一颗。
    final projectPlus = find.byWidgetPredicate(
      (widget) => widget is RowAction && widget.icon == FLucideIcons.plus,
    );
    expect(projectPlus, findsOneWidget);

    await tester.tap(projectPlus);
    await tester.pumpAndSettle();

    // 开出来一个还没开口的新会话 Tab。
    expect(find.text('新会话'), findsWidgets);
  });

  testWidgets('侧栏项目行：`⋯` 弹的是标准浮层 —— 改名 / 删掉这个项目', (tester) async {
    await pumpShell(tester);

    final projectMenu = find.byWidgetPredicate(
      (widget) => widget is RowAction && widget.icon == FLucideIcons.ellipsis,
    );
    expect(projectMenu, findsOneWidget);

    // `⋯` → 跟别的浮层一样那套壳：编辑 / 删除。
    await tester.tap(projectMenu);
    await tester.pumpAndSettle();

    expect(find.byType(ProjectMenuPopup), findsOneWidget);
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);

    // 编辑 → 就地改名 → 保存。
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();

    expect(find.byType(ProjectSettingsDialog), findsOneWidget);
    final projectFields = find.descendant(
      of: find.byType(ProjectSettingsDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(projectFields.first, 'dwoagent-renamed');
    await tester.enterText(projectFields.last, 'C:\\Projects\\dwoagent');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    expect(find.byType(ProjectMenuPopup), findsNothing);
    expect(find.byType(ProjectSettingsDialog), findsNothing);
    expect(find.text('dwoagent-renamed'), findsWidgets);
    expect(
      container.read(shellControllerProvider).projects.map((p) => p.name),
      contains('dwoagent-renamed'),
    );

    // 再点 `⋯` → 删除 → 确认，这个项目就没了。
    await tester.tap(projectMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dwo-confirm-ok')));
    await tester.pumpAndSettle();

    expect(
      container.read(shellControllerProvider).projects.map((p) => p.name),
      isNot(contains('dwoagent-renamed')),
    );
  });

  testWidgets('侧栏列表：分区 + 会话', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    // 四个分区、计数 = 里面的会话数。
    // 默认是**会话视图**（稿子 `01 Project`）：项目下面直接平铺会话，没有分区行。
    expect(find.text('进行中'), findsNothing);
    expect(find.text('Implement desktop shell'), findsOneWidget);
    // 按钮上的图标 = 当前模式（平铺 = `list`）。
    expect(find.byIcon(FLucideIcons.list), findsOneWidget);
    // 子会话紧跟父会话（稿子 `01 Project` 那条 `bot` 行）。
    expect(find.text('Verify board interactions'), findsOneWidget);

    // 父会话左侧那个 chevron 管着子会话的收起 / 展开：**展开指上、收起指右**。
    await tester.tap(
      _sessionLead('Implement desktop shell', FLucideIcons.chevronUp),
    );
    await tester.pumpAndSettle();
    expect(find.text('Verify board interactions'), findsNothing);
    await tester.tap(
      _sessionLead('Implement desktop shell', FLucideIcons.chevronRight),
    );
    await tester.pumpAndSettle();
    expect(find.text('Verify board interactions'), findsOneWidget);

    // 点 `list-tree` 切到**分区视图**（稿子 `06 Overview`）。
    await tester.tap(find.byIcon(FLucideIcons.list));
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).listMode,
      ShellListMode.sections,
    );
    // 图标跟着换成 `list-tree`。
    expect(find.byIcon(FLucideIcons.listTree), findsOneWidget);
    expect(
      container
          .read(shellControllerProvider)
          .projects
          .single
          .sections
          .map((section) => '${section.name}:${section.count}'),
      ['进行中:3', '待查看:1', '待办:4', '已完成:3'],
    );
    // 展开的画会话，收起的两个不画。
    expect(find.text('Implement desktop shell'), findsOneWidget);
    expect(find.text('Connect RPC transport'), findsNothing);

    // 点分区行收起「进行中」→ 里面的会话收掉；再点回来。
    await tester.tap(find.text('进行中'));
    await tester.pumpAndSettle();
    expect(find.text('Implement desktop shell'), findsNothing);
    await tester.tap(find.text('进行中'));
    await tester.pumpAndSettle();
    expect(find.text('Implement desktop shell'), findsOneWidget);

    // 点会话行 → 高亮 + 开一个 Tab。
    await tester.tap(find.text('Audit sidebar actions'));
    await tester.pumpAndSettle();
    final state = container.read(shellControllerProvider);
    expect(state.selectedSessionId, 's-audit');
    expect(state.tabs.single.title, 'Audit sidebar actions');

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_sidebar_sections.png'),
    );
  });

  /// 会话子树的收起 / 展开：内容整个不进 widget 树，
  /// 而且收起后**不白留**行间距（`Column.spacing` 在高度 0 时照样占一份）。
  testWidgets('会话子树：收起 / 展开', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    // 子树下面那一行（`待查看` 里的会话）用来量位置：收起一行，它正好上移
    // 「行高 30 + 间距 4」；要是白留一份间距，就只会上去 30。
    const collapsedDelta = DwoMetrics.shellRowHeight + DwoMetrics.shellListGap;
    double belowY() =>
        tester.getTopLeft(find.text('Prototype design review')).dy;
    final expandedY = belowY();

    await tester.tap(
      _sessionLead('Implement desktop shell', FLucideIcons.chevronUp),
    );
    await tester.pumpAndSettle();
    // 「不进树」而不是「只裁掉」。
    expect(find.text('Verify board interactions'), findsNothing);
    expect(
      container
          .read(shellControllerProvider)
          .projects
          .single
          .sections
          .first
          .sessions
          .first
          .expanded,
      isFalse,
    );
    expect(belowY(), expandedY - collapsedDelta);

    // 再展开：位置和内容原样回来。
    await tester.tap(
      _sessionLead('Implement desktop shell', FLucideIcons.chevronRight),
    );
    await tester.pumpAndSettle();
    expect(find.text('Verify board interactions'), findsOneWidget);
    expect(belowY(), expandedY);
  });

  /// 项目行：点「文件夹 + 名字」收起 → 它下面的分区 / 会话全不见；再点 → 原样回来。
  testWidgets('项目行：收起 / 展开整个项目', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    // 项目行**没有箭头**，整块「文件夹 + 名字」就是收起 / 展开的开关。
    final projectToggle = find.byIcon(FLucideIcons.folderOpen);
    // 项目下面那一组「会话」的组头：项目收起时它会随内容一起上移。
    final belowProject = find.byKey(const ValueKey('sessions-header'));

    expect(
      container.read(shellControllerProvider).projects.single.expanded,
      isTrue,
    );
    final expandedY = tester.getTopLeft(belowProject).dy;
    expect(find.text('Implement desktop shell'), findsOneWidget);
    expect(find.text('Verify board interactions'), findsOneWidget);

    await tester.tap(projectToggle);
    await tester.pumpAndSettle();
    // 收起 = 分区 / 会话全都不进树。
    expect(find.text('Implement desktop shell'), findsNothing);
    expect(find.text('Verify board interactions'), findsNothing);
    expect(
      container.read(shellControllerProvider).projects.single.expanded,
      isFalse,
    );
    expect(tester.getTopLeft(belowProject).dy, lessThan(expandedY));
    // 项目收起后，会话行连同它们自己的 chevron 全都不在树里。
    expect(_sidebarIcon(FLucideIcons.chevronRight), findsNothing);
    expect(_sidebarIcon(FLucideIcons.chevronUp), findsNothing);

    // 再点一下展开。
    await tester.tap(projectToggle);
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).projects.single.expanded,
      isTrue,
    );
    expect(tester.getTopLeft(belowProject).dy, expandedY);
    expect(find.text('Implement desktop shell'), findsOneWidget);
    expect(find.text('Verify board interactions'), findsOneWidget);
  });

  /// 项目 / 分区选择弹层：hero 那句大字里点项目名、点主题名，各弹一张卡片。
  testWidgets('弹层：项目选择 / 分区选择', (tester) async {
    await pumpShell(tester);

    // 侧栏项目行也叫 `dwoagent`，hero 里那个在它后面，取 last。
    await tester.tap(find.text('dwoagent').last);
    await tester.pumpAndSettle();
    expect(find.text('搜索项目'), findsOneWidget);
    expect(find.text('新建项目'), findsOneWidget);
    expect(find.text('不选择项目'), findsOneWidget);
    // 列表内容跟真实项目同步：现在只有一个 `dwoagent`，选中态那个勾在它行尾。
    expect(find.byIcon(FLucideIcons.check), findsOneWidget);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_project_picker.png'),
    );

    // 搜索真的过滤：敲一个匹配不上的词，项目那一组整个消失（只剩底部动作）。
    // 输入框要指名道姓地找：输入条（`Composer`）现在也是个真的 `TextField`，
    // 全树抓 `EditableText` 会抓到两个。
    await tester.enterText(
      find.descendant(
        of: find.byType(ProjectPickerPopup),
        matching: find.byType(EditableText),
      ),
      'zzz',
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(FLucideIcons.check), findsNothing);
    expect(find.text('新建项目'), findsOneWidget);

    // 搜索把项目行过滤掉了；先清空搜索，再点浮层里那行收起它。
    // 直接点背后的大字会落在遮罩上，测试框架会报 tap 命中警告。
    await tester.enterText(
      find.descendant(
        of: find.byType(ProjectPickerPopup),
        matching: find.byType(EditableText),
      ),
      '',
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(ProjectPickerPopup),
        matching: find.text('dwoagent'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('看板分区'));
    await tester.pumpAndSettle();
    expect(find.text('搜索分区'), findsOneWidget);
    expect(find.text('新建分区'), findsOneWidget);
    expect(find.text('待查看'), findsOneWidget);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_section_picker.png'),
    );
  });

  /// 两个选择弹层的亮色版（稿子里的 `Popup Light · … Picker`）。
  testWidgets('弹层：项目选择 / 分区选择（亮色）', (tester) async {
    await pumpShell(tester, brightness: Brightness.light);

    await tester.tap(find.text('dwoagent').last);
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_project_picker_light.png'),
    );

    // 先点浮层里的项目行收起，再点主题名看分区弹层。
    await tester.tap(
      find.descendant(
        of: find.byType(ProjectPickerPopup),
        matching: find.text('dwoagent'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('看板分区'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_section_picker_light.png'),
    );
  });

  /// 新建项目：侧栏那颗 `folder-plus` 开的就是稿子 `Popup · New Project`。
  /// 卡片尺寸、字段、按钮文案都按稿子验一遍。
  testWidgets('弹层：新建项目', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    await tester.tap(find.byIcon(FLucideIcons.folderPlus));
    await tester.pumpAndSettle();

    expect(
      container.read(shellControllerProvider).dialog,
      ShellDialog.newProject,
    );
    expect(find.text('新建项目'), findsOneWidget);
    expect(find.text('项目名称'), findsOneWidget);
    expect(find.text('位置'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('创建项目'), findsOneWidget);
    // 「位置」栏右边那颗浏览按钮（稿子里没有，功能后加）。
    expect(_browseButton(), findsOneWidget);
    // 卡片宽 520（稿子 `Popup · New Project`）。
    expect(
      tester.getSize(find.byType(NewProjectDialog)).width,
      DwoMetrics.shellNewProjectWidth,
    );
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_new_project.png'),
    );

    // 「位置」也空着 → 没有能解析出名称的东西，什么都不做，卡片还开着。
    await tester.tap(find.text('创建项目'));
    await tester.pumpAndSettle();
    expect(find.text('新建项目'), findsOneWidget);

    final fields = find.descendant(
      of: find.byType(NewProjectDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.first, '文档站');
    await tester.enterText(fields.last, 'C:/work/doc-site');
    await tester.tap(find.text('创建项目'));
    await tester.pumpAndSettle();

    final state = container.read(shellControllerProvider);
    expect(state.dialog, isNull);
    // 项目挂进侧栏最上面（`createProject` 把新项目排在前面）、带上填的 pwd、
    // 并且有一个默认分区 —— 后端 `project.create` 就是这么建的。
    expect(state.projects.map((project) => project.name).toList(), [
      '文档站',
      'dwoagent',
    ]);
    expect(state.projects.first.pwd, 'C:/work/doc-site');
    expect(state.projects.first.sections.single.name, shellDefaultSectionName);
    // hero 里那句大字跟着换成刚建的项目（和点项目选择弹层里那一条一样）。
    expect(container.read(newSessionProjectProvider), '文档站');

    // 菜单里那一项开的是同一张卡片（侧栏那颗按钮 + 项目选择弹层那一项，
    // 两条入口都通到 `Popup · New Project`）。
    await tester.tap(find.text('文档站').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建项目'));
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).dialog,
      ShellDialog.newProject,
    );

    // 点遮罩收起。
    await tester.tapAt(const Offset(40, 700));
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).dialog, isNull);
  });

  /// 「位置」栏那颗浏览按钮：开系统目录对话框挑文件夹（真机上走原生对话框，
  /// 这里换成假的）。选中的目录填进「位置」，目录名自动带进「项目名称」——
  /// 不用手写。
  testWidgets('弹层：新建项目 · 浏览选目录', (tester) async {
    final picker = _FakeFolderPicker(r'C:\work\doc-site');
    await pumpShell(
      tester,
      overrides: [folderPickerProvider.overrideWithValue(picker)],
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    await tester.tap(find.byIcon(FLucideIcons.folderPlus));
    await tester.pumpAndSettle();

    final fields = find.descendant(
      of: find.byType(NewProjectDialog),
      matching: find.byType(TextField),
    );
    // 「位置」里已经填着一段路径 → 浏览对话框从这儿打开（initialDirectory）。
    await tester.enterText(fields.last, 'C:/work');
    await tester.tap(_browseButton());
    await tester.pumpAndSettle();
    expect(picker.lastInitialDirectory, 'C:/work');

    // 选中的目录 → 「位置」；目录名 → 「项目名称」。
    expect(
      tester.widget<TextField>(fields.last).controller!.text,
      r'C:\work\doc-site',
    );
    expect(tester.widget<TextField>(fields.first).controller!.text, 'doc-site');

    // 「创建项目」直接按解析出来的名称建，不用手写。
    await tester.tap(find.text('创建项目'));
    await tester.pumpAndSettle();

    final state = container.read(shellControllerProvider);
    expect(state.dialog, isNull);
    expect(state.projects.first.name, 'doc-site');
    expect(state.projects.first.pwd, r'C:\work\doc-site');
    expect(container.read(newSessionProjectProvider), 'doc-site');
  });

  /// 名称的两条兜底：手写过的名称不被浏览覆盖（取消也不动别的）；「位置」手打
  /// 了路径、名称空着，创建时拿目录名兜底（后端 `project.create` 同款语义）。
  testWidgets('弹层：新建项目 · 名称不被覆盖与目录名兜底', (tester) async {
    final picker = _FakeFolderPicker(r'C:\work\doc-site');
    await pumpShell(
      tester,
      overrides: [folderPickerProvider.overrideWithValue(picker)],
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    await tester.tap(find.byIcon(FLucideIcons.folderPlus));
    await tester.pumpAndSettle();

    final fields = find.descendant(
      of: find.byType(NewProjectDialog),
      matching: find.byType(TextField),
    );
    // 手写的名称先占住：浏览只填「位置」，不动名称。
    await tester.enterText(fields.first, '文档站');
    await tester.tap(_browseButton());
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fields.first).controller!.text, '文档站');
    expect(
      tester.widget<TextField>(fields.last).controller!.text,
      r'C:\work\doc-site',
    );

    // 再浏览一次（换个目录）也不覆盖；取消（`null`）什么都不动。
    picker.picked = r'C:\work\other-site';
    await tester.tap(_browseButton());
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fields.first).controller!.text, '文档站');
    expect(
      tester.widget<TextField>(fields.last).controller!.text,
      r'C:\work\other-site',
    );
    picker.picked = null;
    await tester.tap(_browseButton());
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(fields.last).controller!.text,
      r'C:\work\other-site',
    );

    // 换一张干净的卡：名称空着、只在「位置」里手打路径 → 创建时拿目录名兜底。
    await tester.tapAt(const Offset(40, 700));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FLucideIcons.folderPlus));
    await tester.pumpAndSettle();
    await tester.enterText(fields.last, 'C:/work/doc-site');
    await tester.tap(find.text('创建项目'));
    await tester.pumpAndSettle();

    final state = container.read(shellControllerProvider);
    expect(state.dialog, isNull);
    expect(state.projects.first.name, 'doc-site');
    expect(state.projects.first.pwd, 'C:/work/doc-site');
  });

  /// 新建分区：分区选择弹层里那一项开稿子 `Popup · New Section`
  /// （浮层名是 `New Section`，中文文案是「新建分区」）。
  testWidgets('弹层：新建分区', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    await tester.tap(find.text('看板分区'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建分区'));
    await tester.pumpAndSettle();

    expect(
      container.read(shellControllerProvider).dialog,
      ShellDialog.newSection,
    );
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('颜色'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('创建'), findsOneWidget);
    // 卡片宽 480（稿子 `Popup · New Section`）；六颗色板都画出来了。
    expect(
      tester.getSize(find.byType(NewSectionDialog)).width,
      DwoMetrics.shellNewSectionWidth,
    );
    expect(find.byType(ShellDialogSwatch), findsNWidgets(6));
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_popup_new_section.png'),
    );

    // 名称空着 → 什么都不做。
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();
    expect(find.text('名称'), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byType(NewSectionDialog),
        matching: find.byType(TextField),
      ),
      '发布前回归',
    );
    // 换一颗色板（第 5 颗是稿子多给的红）。
    await tester.tap(find.byType(ShellDialogSwatch).at(4));
    await tester.pumpAndSettle();
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();

    final state = container.read(shellControllerProvider);
    expect(state.dialog, isNull);
    final section = state.projects.single.sections.last;
    expect(section.name, '发布前回归');
    expect(section.color, shellSectionSwatches[4]);
    // hero 里那句大字跟着换成刚建的主题。
    expect(container.read(newSessionSectionProvider), '发布前回归');
  });

  /// 「不选择项目」：后端 `session.new` 既不带 `project_id` 也不带 `cwd` ——
  /// Host 在 `runtime/workspaces/<session-id>` 建一个 managed workspace，
  /// Session 不写 Project assignment。落到 `Work` 范围的 `未分类会话` 里。
  testWidgets('不选择项目：不建会话，只把文案退成「在这做什么？」', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    // 侧栏项目行也叫 `dwoagent`，hero 里那个在它后面，取 last。
    await tester.tap(find.text('dwoagent').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('不选择项目'));
    await tester.pumpAndSettle();

    final state = container.read(shellControllerProvider);
    expect(state.popup, isNull);
    // 「不选择项目」这一下**什么都不建**：不踢会话、不切范围、不动项目清单。
    expect(state.workSessions, isEmpty);
    expect(state.scope, ShellScope.sessions);
    expect(state.projects.single.name, 'dwoagent');
    // 只有 hero 那句大字退了：项目 / 分区整段不画，读作「在这做什么？」。
    expect(find.text('这'), findsOneWidget);
    expect(find.text('做什么？'), findsOneWidget);
    expect(find.text('里做什么？'), findsNothing);
    expect(find.text('未分类会话'), findsNothing);

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_new_session_unassigned.png'),
    );
  });

  /// Inbox 那一支：收件箱式的列表 —— 三组（进行中 / 已完成 / 更久远）+ 每行右端
  /// 一个相对时间标签（`刚刚 / 45 分钟前 / 1 天前 …`）。
  testWidgets('Inbox：进行中 / 已完成 / 更久远 + 时间档', (tester) async {
    await pumpShell(tester);
    // 未选中的段只画图标，所以按图标点。
    await tester.tap(find.byIcon(FLucideIcons.inbox).first);
    await tester.pumpAndSettle();

    // 三个组头（项目列表那一支在 Inbox 下不画，所以这些字只出现一次）。
    expect(find.text('进行中'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('更久远'), findsOneWidget);

    // 时间档各来一个：工作中 / 刚刚 / 45 分钟前 / 5 小时前 / 2 天前 / 1 周前 /
    // 3 周前 / 1 个月前 / 4 个月前 / 1 年前。
    expect(find.text('工作中'), findsOneWidget);
    expect(find.text('刚刚'), findsOneWidget);
    expect(find.text('45 分钟前'), findsOneWidget);
    expect(find.text('5 小时前'), findsOneWidget);
    expect(find.text('2 天前'), findsOneWidget);
    expect(find.text('1 周前'), findsOneWidget);
    expect(find.text('3 周前'), findsOneWidget);
    expect(find.text('1 个月前'), findsOneWidget);
    expect(find.text('4 个月前'), findsOneWidget);

    // 正在跑的那条：不给时间标签，改成行尾那颗转圈（Inbox 下只此一颗）。
    expect(find.text('now'), findsNothing);
    expect(find.byType(DwoStepSpinner), findsOneWidget);

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_inbox.png'),
    );

    // 列表是懒加载的：最老的那条在视口下面，滚到底再确认时间档。
    await tester.scrollUntilVisible(
      find.text('1 年前'),
      200,
      scrollable: find
          .descendant(
            of: find.byType(ShellSidebar),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('1 年前'), findsOneWidget);
  });

  /// 「会话」那一组：跑着的未分类会话右端有转圈 —— 跟项目里的会话行、
  /// Inbox 的行同一档。
  testWidgets('Sidebar · 会话组：跑着的行右端有转圈', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtures(controller: _WorkRunController.new),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 项目和会话现在是同一页的两组；项目树占满一屏后，会话组的下半截在视口外。
    expect(find.text('跑着的未分类会话'), findsOneWidget);
    // 跑着的那条有转圈、静着的那条没有；转圈在标题右边、跟它同一行。
    // 项目那一组里也有一条跑着的会话，所以按这一行圈一下。
    final spinner = find.descendant(
      of: find.ancestor(
        of: find.text('跑着的未分类会话'),
        matching: find.byType(DwoOuterShadow),
      ),
      matching: find.byType(DwoStepSpinner),
    );
    expect(spinner, findsOneWidget);
    expect(
      tester.getCenter(spinner).dx,
      greaterThan(tester.getCenter(find.text('跑着的未分类会话')).dx),
    );
    // 静着的那条是懒加载的：滚到它可见再出图。
    await tester.scrollUntilVisible(
      find.text('静着的未分类会话'),
      120,
      scrollable: find
          .descendant(
            of: find.byType(ShellSidebar),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('静着的未分类会话'), findsOneWidget);

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_sidebar_work.png'),
    );
  });

  /// Inbox 要把没有项目归属的会话也收进来 —— 之前只遍历项目树，正在
  /// 「会话」组里跑的那条在「进行中」里根本看不到。
  testWidgets('Inbox：未分类会话也进收件箱', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtures(controller: _WorkRunController.new),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(FLucideIcons.inbox).first);
    await tester.pumpAndSettle();

    // 跑着的 Work 会话进「进行中」，静着的那条按 finishedAgo 落「已完成」。
    expect(find.text('跑着的未分类会话'), findsOneWidget);
    expect(find.text('静着的未分类会话'), findsOneWidget);
    expect(find.text('3 小时前'), findsOneWidget);
    // 项目里那条 running 和 Work 里这条 running 都写「工作中」。
    expect(find.text('工作中'), findsNWidgets(2));
  });

  /// 标签一多不能顶出 overflow：标签条自己横向滚。
  ///
  /// 以前那儿是个自然宽的 `Row`，加它十来条就把右边甩出那条黄黑斜纹
  /// （`RenderFlex overflow` —— 在测试里那本身就是异常，会直接挂）。
  testWidgets('Titlebar：标签多了自己滚，不溢出', (tester) async {
    await pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final before = container.read(shellControllerProvider).tabs.length;

    // 每条 170 宽，十条早就超过标题栏剩下的宽度了。
    for (var i = 0; i < 10; i++) {
      container.read(shellControllerProvider.notifier).addTab();
    }
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).tabs,
      hasLength(before + 10),
    );

    // ① 没溢出：标题栏那一行还是 40 高（真溢出了上面 pumpAndSettle 就先炸了）。
    expect(find.byType(ShellTitlebar), findsOneWidget);

    // ② 真能滚：加完十条后标签条已经自动滚到末尾（`_revealLast`）—— 最后那条在
    //    视口里，第一条反倒被推到左边外面去了。
    final lastTab = find.byType(ShellTabView).last;
    final lastRect = tester.getRect(lastTab);
    final lastLeft = lastRect.left;
    expect(
      lastRect.right,
      lessThanOrEqualTo(tester.getSize(find.byType(ShellTitlebar)).width),
      reason: '新加的标签要被带进视野（滚到末尾）',
    );

    // `ReorderableListView` 只构建视口里的 Tab，所以不能拿「第一条 Tab 的
    // 坐标小于 0」判断滚动位置；直接看滚动控制器的偏移。
    final tabList = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    final tabScroll = tabList.scrollController!;
    expect(tabScroll.offset, greaterThan(0), reason: '加完标签应自动滚到末尾');

    // 再往回滚一把：整条标签往右走。
    tabScroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(ShellTabView).last).dx,
      greaterThan(lastLeft),
      reason: '标签条应该能横向滚动',
    );

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_titlebar_many_tabs.png'),
    );
  });

  /// 打开一条**已经有对话**的会话 —— 工作区出对话（不是空态）。
  Future<void> pumpChat(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
    List<ShellChatTurn>? conversation,
  }) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtures(
          conversation: conversation ?? shellChatConversation,
        ),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(brightness),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Implement desktop shell'));
    await tester.pumpAndSettle();
  }

  /// 会话 Tab = 稿子 `Session Chat JEYDx8`：用户气泡 → 助手正文 → 过程组 →
  /// 助手正文。
  ///
  /// 过程组**默认收起**（`S3 Collapsed`：只留一行摘要），点摘要铺开一层
  /// （`S3 L1`：思考/读取/编辑/运行逐条列出），再点某一条才是它自己的正文
  /// （`S3 Full`：思考全文 / diff / 终端输出）。
  Finder outputArrow() => find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.label == '命令输出',
  );

  Future<void> openHistory(WidgetTester tester) async {
    // 两层：先摊开外层「工作过程」（过程正文 + 过程组摘要都在这一层后面），
    // 再点过程组摘要铺开它自己的工具列表。
    await tester.tap(find.text('工作过程'));
    await tester.pumpAndSettle();
    final summary = find.text('思考 2 次，读取 2 个文件，编辑 2 个文件，运行 1 条命令');
    await tester.ensureVisible(summary);
    await tester.pumpAndSettle();
    await tester.tap(summary);
    await tester.pumpAndSettle();
  }

  testWidgets('会话对话：收起 → 一层 → 完全展开', (tester) async {
    await pumpChat(tester, conversation: [shellChatConversation.first]);
    expect(find.text('读取'), findsNothing);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_chat_collapsed.png'),
    );
    await openHistory(tester);
    expect(find.text('思考'), findsNWidgets(2));
    expect(find.text('running 47 tests'), findsNothing);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_chat_group.png'),
    );
    await tester.ensureVisible(outputArrow());
    await tester.pumpAndSettle();
    await tester.tap(outputArrow());
    await tester.pumpAndSettle();
    expect(find.text('running 47 tests'), findsOneWidget);
    await tester.ensureVisible(find.text('已编辑').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('已编辑').first);
    await tester.pumpAndSettle();
    expect(find.text('    summary: Summary,'), findsOneWidget);
    expect(find.text('    summary_cache: SummaryCache,'), findsOneWidget);
    expect(find.text('struct ReplayNode {'), findsNothing);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_chat_full.png'),
    );
  });

  testWidgets('会话对话（亮色）', (tester) async {
    await pumpChat(
      tester,
      brightness: Brightness.light,
      conversation: [shellChatConversation.first],
    );
    await openHistory(tester);
    await tester.ensureVisible(find.text('已编辑').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('已编辑').first);
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_chat_light.png'),
    );
  });

  testWidgets('会话对话：展开 / 收起立即生效', (tester) async {
    await pumpChat(tester, conversation: [shellChatConversation.first]);
    // 过程组摘要藏在外层「工作过程」后面，先点开那层。
    await tester.tap(find.text('工作过程'));
    await tester.pumpAndSettle();
    final summary = find.text('思考 2 次，读取 2 个文件，编辑 2 个文件，运行 1 条命令');
    final groupBox = find
        .ancestor(of: summary, matching: find.byType(Column))
        .first;
    final before = tester.getSize(groupBox).height;
    // 字号统一后这行可能被顶到视口下面：先滚进来再点，否则点了个空气。
    await tester.ensureVisible(summary);
    await tester.pumpAndSettle();
    await tester.tap(summary);
    // 铺开有 220ms 的抽屉动画，等它走完再量高度。
    await tester.pumpAndSettle();
    expect(tester.getSize(groupBox).height, greaterThan(before));
    expect(find.text('读取'), findsNWidgets(2));
    await tester.ensureVisible(summary);
    await tester.pumpAndSettle();
    await tester.tap(summary);
    await tester.pumpAndSettle();
    expect(find.text('读取'), findsNothing);
  });

  testWidgets('会话对话：diff / 终端封顶 + 内部滚动', (tester) async {
    await pumpChat(
      tester,
      conversation: [
        ShellChatTurn(
          question: '检查改动和命令输出',
          blocks: [
            ShellChatToolGroup([
              ShellChatEdit(
                path: 'lib/example.dart',
                diff: List.generate(
                  30,
                  (i) => ShellChatDiffLine(
                    ShellChatDiffKind.added,
                    'final value$i = $i;',
                    newLine: i + 1,
                  ),
                ),
              ),
              ShellChatRun(
                command: 'cargo test',
                exitCode: 0,
                output: List.generate(
                  30,
                  (i) => ShellChatOutputLine('test case $i ... ok'),
                ),
              ),
            ]),
          ],
        ),
      ],
    );
    await tester.tap(find.text('编辑 1 个文件，运行 1 条命令'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已编辑'));
    await tester.pumpAndSettle();
    final row = find.text('final value0 = 0;');
    final code = find
        .ancestor(of: row, matching: find.byType(Scrollable))
        .first;
    final position = tester.state<ScrollableState>(code).position;
    expect(position.viewportDimension, DwoMetrics.shellChatCodeHeight);
    expect(position.maxScrollExtent, greaterThan(0));
    await tester.drag(row, const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    await tester.ensureVisible(outputArrow());
    await tester.pumpAndSettle();
    await tester.tap(outputArrow());
    await tester.pumpAndSettle();
    final output = find
        .ancestor(
          of: find.text('test case 29 ... ok'),
          matching: find.byType(Scrollable),
        )
        .first;
    final outputPosition = tester.state<ScrollableState>(output).position;
    expect(outputPosition.pixels, closeTo(outputPosition.maxScrollExtent, 0.5));
    expect(outputPosition.viewportDimension, DwoMetrics.shellChatCodeHeight);
    expect(
      find.ancestor(of: output, matching: find.byType(DwoScrollFade)),
      findsAtLeastNWidgets(1),
    );
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_chat_code_scroll.png'),
    );
  });

  testWidgets('会话对话：运行中', (tester) async {
    await pumpChat(tester, conversation: _runningConversation);
    expect(find.text('cargo test -p session-store'), findsOneWidget);
    expect(find.text('读取'), findsNothing);
    expect(find.text('思考'), findsNothing);
    expect(find.text('running 47 tests'), findsNothing);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_chat_running.png'),
    );
    await tester.tap(outputArrow());
    await tester.pumpAndSettle();
    expect(find.text('running 47 tests'), findsOneWidget);
    await tester.tap(outputArrow());
    await tester.pumpAndSettle();
    expect(find.text('running 47 tests'), findsNothing);
  });

  testWidgets('会话对话：仅预览当前思考', (tester) async {
    await pumpChat(
      tester,
      brightness: Brightness.light,
      conversation: const [
        ShellChatTurn(
          question: '检查聊天界面的流式交互',
          completed: false,
          blocks: [
            ShellChatParagraph('正在检查思考结束到回答开始的切换。'),
            ShellChatToolGroup([
              ShellChatRun(command: 'old command', exitCode: 0),
              ShellChatRead('lib/old_file.dart'),
              ShellChatThink(body: 'earlier thought'),
              ShellChatThink(
                body: '1. 保留 **底部跟随** 的状态。\n2. 只在用户主动滚动时暂停。\n3. 验证 `Markdown` 回答逐步增长的情况。',
                running: true,
              ),
            ]),
          ],
        ),
      ],
    );
    expect(find.text('old command'), findsNothing);
    expect(find.text('old_file.dart'), findsNothing);
    expect(find.text('思考'), findsOneWidget);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_chat_thought_preview.png'),
    );
  });
}
