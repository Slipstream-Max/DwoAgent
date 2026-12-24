import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/board/widget/board_kanban.dart';
import 'package:dwo_desktop/features/board/widget/board_rules.dart';
import 'package:dwo_desktop/features/board/widget/board_sessions.dart';
import 'package:dwo_desktop/features/board/page/project_board_page.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_status_bar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';
import 'package:dwo_desktop/features/tasks/page/tasks_page.dart';

import 'support/dwo_fonts.dart';
import 'support/shell_fixtures.dart';

/// 项目看板页的行为：怎么进去、页内导航、卡片 / 新建会话 / 分区设置。
///
/// 这一页是**一张 Tab**（`ShellTabKind.board`），所以大半的断言都落在标签条上
/// —— 进没进去、有没有重复开、导航如何切换。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Finder boardAction() => find.descendant(
    of: find.byType(ShellSidebar),
    matching: find.byIcon(FLucideIcons.squareKanban),
  );

  /// 看板页里的东西（侧栏 / 标签条上也有同名文案，得按页面圈一下）。
  Finder inBoard(Finder finder) =>
      find.descendant(of: find.byType(BoardKanban), matching: finder);

  Finder boardPageNav(Finder finder) =>
      find.descendant(of: find.byType(ProjectBoardPage), matching: finder);

  /// 会话那一屏里的东西 —— 侧栏那棵树也画着同一批标题。
  Finder inSessions(Finder finder) =>
      find.descendant(of: find.byType(BoardSessions), matching: finder);

  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: shellFixtureOverrides,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openBoard(WidgetTester tester) async {
    await tester.tap(boardAction());
    await tester.pumpAndSettle();
  }

  testWidgets('侧栏中间那颗按钮开看板 Tab；再点一次不重复开', (tester) async {
    await pumpShell(tester);
    // 启动态：一张 Tab 都没有，看板按钮点了才开。
    expect(find.byType(ShellTabView), findsNothing);

    await openBoard(tester);
    expect(find.byType(ShellTabView), findsOneWidget);
    // Tab 上挂的是项目名，图标是 `square-kanban`。
    expect(
      find.descendant(
        of: find.byType(ShellTabView),
        matching: find.text('dwoagent'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(ShellTabView),
        matching: find.byIcon(FLucideIcons.squareKanban),
      ),
      findsOneWidget,
    );

    await openBoard(tester);
    expect(find.byType(ShellTabView), findsOneWidget);
  });

  testWidgets('看板按分区出列：列头、计数、卡片、新建会话', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 项目名只作为页标题显示，不再重复绘制层级导航。
    expect(
      find.descendant(
        of: find.byType(ProjectBoardPage),
        matching: find.text('项目'),
      ),
      findsNothing,
    );
    expect(boardPageNav(find.text('dwoagent')), findsOneWidget);
    // 四个分区各一列（顺序跟着项目走：进行中 → 待查看 → 待办 → 已完成）。
    for (final name in ['进行中', '待查看', '待办', '已完成']) {
      expect(inBoard(find.text(name)), findsOneWidget);
    }
    // 计数 = 分区里几条（含子会话）：进行中 3、待查看 1、待办 4、已完成 3。
    expect(inBoard(find.text('3')), findsNWidgets(2));
    expect(inBoard(find.text('4')), findsOneWidget);
    expect(inBoard(find.text('新建会话')), findsNWidgets(4));
    // 卡片：根会话都在；子 agent（`Verify board interactions`）默认**收着** ——
    // 卡片底下那颗 `N agent` 的 tag 点开才出来。
    expect(inBoard(find.text('Implement desktop shell')), findsOneWidget);
    expect(inBoard(find.text('Verify board interactions')), findsNothing);
  });

  testWidgets('看板卡片：子 agent 标 bot、默认收着，点 tag 才出来', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 默认收着：看板上看不到子会话，父卡底下挂着一颗 `1 agent` 的 tag
    // （行尾那颗箭头指下）。
    expect(inBoard(find.text('Verify board interactions')), findsNothing);
    expect(inBoard(find.text('1 agent')), findsOneWidget);
    expect(inBoard(find.byIcon(FLucideIcons.chevronDown)), findsOneWidget);

    await tester.tap(inBoard(find.text('1 agent')));
    await tester.pumpAndSettle();

    // 出来了，而且带 `bot` 标注（它是 Agent 跑的子会话）。
    expect(inBoard(find.text('Verify board interactions')), findsOneWidget);
    expect(inBoard(find.byIcon(FLucideIcons.bot)), findsOneWidget);
    // tag 行尾那颗箭头翻成指上（再点一下就收回去）。
    expect(inBoard(find.byIcon(FLucideIcons.chevronUp)), findsOneWidget);

    // 侧栏收它自己那份 —— 看板这边不动（各管各的）。
    await tester.tap(
      find
          .descendant(
            of: find.byType(ShellSidebar),
            matching: find.byIcon(FLucideIcons.chevronUp),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(inBoard(find.text('Verify board interactions')), findsOneWidget);

    // 再点 tag 收起：又没了。
    await tester.tap(inBoard(find.text('1 agent')));
    await tester.pumpAndSettle();
    expect(inBoard(find.text('Verify board interactions')), findsNothing);
  });

  testWidgets('点卡片开那条会话的 Tab', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    await tester.tap(inBoard(find.text('Implement desktop shell')));
    await tester.pumpAndSettle();

    // 会话 Tab 排在看板那张后面，而且切过去了。
    expect(find.byType(ShellTabView), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byType(ShellTabView),
        matching: find.text('Implement desktop shell'),
      ),
      findsOneWidget,
    );
    expect(find.byType(BoardKanban), findsNothing);
    // 侧栏那条会话跟着高亮（和从侧栏点开是一个效果）。
    expect(
      find.descendant(
        of: find.byType(ShellSidebar),
        matching: find.text('Implement desktop shell'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('列尾那颗「新建会话」：开一张空态 Tab，hero 落在这一列上', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 第一列是「进行中」。
    await tester.tap(inBoard(find.text('新建会话')).first);
    await tester.pumpAndSettle();

    expect(find.byType(BoardKanban), findsNothing);
    expect(find.text('在'), findsOneWidget);
    expect(find.text('进行中'), findsWidgets);
    expect(find.text('里做什么？'), findsOneWidget);
  });

  testWidgets('看板没有返回键和层级面包屑', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    expect(boardPageNav(find.byIcon(FLucideIcons.chevronLeft)), findsNothing);
    expect(boardPageNav(find.byIcon(FLucideIcons.chevronRight)), findsNothing);
    expect(boardPageNav(find.text('dwoagent')), findsOneWidget);
    expect(find.byType(ShellTabView), findsOneWidget);
  });

  testWidgets('页内导航：会话 / 规则换的是同一张 Tab 的内容', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    await tester.tap(boardPageNav(find.text('会话')));
    await tester.pumpAndSettle();
    expect(find.byType(BoardSessions), findsOneWidget);
    expect(find.text('搜索会话'), findsOneWidget);
    // 这张 Tab 还是同一张。
    expect(find.byType(ShellTabView), findsOneWidget);

    await tester.tap(find.text('规则'));
    await tester.pumpAndSettle();
    // 正文是一整块 `Text.rich`（一行一行上色），断不了 `find.text` ——
    // 认这一屏自己那两样：小节头和无事可做的 `编辑`。
    expect(find.byType(BoardRules), findsOneWidget);
    expect(find.text('内容'), findsOneWidget);
    expect(find.text('编辑'), findsOneWidget);
  });

  testWidgets('「规划任务」带 ↗：跳去壳层那页任务', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    await tester.tap(
      find.descendant(
        of: find.byType(ProjectBoardPage),
        matching: find.text('规划任务'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TasksPage), findsOneWidget);
    expect(find.byType(BoardKanban), findsNothing);
    // 看板那张 Tab 还在条上，点回去还是看板。
    expect(find.byType(ShellTabView), findsOneWidget);
  });

  testWidgets('会话那一屏：搜索、筛子、子会话收起（和侧栏各管各的）', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);
    await tester.tap(boardPageNav(find.text('会话')));
    await tester.pumpAndSettle();

    expect(find.byType(BoardSessions), findsOneWidget);
    // 子 agent 默认收着：这一屏看不到它；侧栏那棵树是侧栏自己的事，照样摊着。
    expect(inSessions(find.text('Verify board interactions')), findsNothing);
    expect(
      find.descendant(
        of: find.byType(ShellSidebar),
        matching: find.text('Verify board interactions'),
      ),
      findsOneWidget,
    );

    // 展开（收起指右）：这一屏摊开。
    await tester.tap(inSessions(find.byIcon(FLucideIcons.chevronRight)).first);
    await tester.pumpAndSettle();
    expect(inSessions(find.text('Verify board interactions')), findsOneWidget);

    // 侧栏收它自己那份 —— 会话这屏**不跟着动**（各管各的）。
    await tester.tap(
      find
          .descendant(
            of: find.byType(ShellSidebar),
            matching: find.byIcon(FLucideIcons.chevronUp),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(ShellSidebar),
        matching: find.text('Verify board interactions'),
      ),
      findsNothing,
    );
    expect(inSessions(find.text('Verify board interactions')), findsOneWidget);

    // 搜索：筛出来只剩这一条。
    await tester.enterText(find.byType(TextField).first, 'Prototype');
    await tester.pumpAndSettle();
    expect(inSessions(find.text('Prototype design review')), findsOneWidget);
    expect(inSessions(find.text('MCP 工具权限提示')), findsNothing);
  });

  testWidgets('列头那颗铅笔：改名字 / 换色 / 删除', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    await tester.tap(find.byIcon(FLucideIcons.pencil).first);
    await tester.pumpAndSettle();
    expect(find.text('分区设置'), findsOneWidget);
    // 名称那一格带着当前分区的名字。
    expect(find.text('进行中'), findsWidgets);

    await tester.enterText(find.byType(TextField).first, '在跑');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(find.text('分区设置'), findsNothing);
    expect(inBoard(find.text('在跑')), findsOneWidget);
    expect(inBoard(find.text('进行中')), findsNothing);

    // 再打开一次，这次删掉它：整列没了。
    await tester.tap(find.byIcon(FLucideIcons.pencil).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除分区'));
    await tester.pumpAndSettle();
    expect(inBoard(find.text('在跑')), findsNothing);
  });

  testWidgets('拖一张卡片到另一列：会话改挂到那个分区下', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 「待查看」那列只有一条（Prototype design review），把它拖去「待办」。
    final card = inBoard(find.text('Prototype design review'));
    final drop = inBoard(find.text('Connect RPC transport'));
    final before = tester.getTopLeft(card).dx;

    final gesture = await tester.startGesture(tester.getCenter(card));
    await gesture.moveTo(tester.getCenter(drop));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    // 卡片落到右边那一列里了；两个计数跟着走（待查看 1→0、待办 4→5），
    // 总数没变 —— 只是换了归属。
    expect(
      tester.getTopLeft(inBoard(find.text('Prototype design review'))).dx,
      greaterThan(before),
    );
    expect(inBoard(find.text('0')), findsOneWidget);
    expect(inBoard(find.text('5')), findsOneWidget);
  });

  testWidgets('页头 `新建 ▾`：菜单往下弹，`新建分区` 打开分区编辑器', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 菜单默认收着（列尾那几颗 `+ 新建会话` 不算，它们不是菜单）。
    expect(find.byType(DwoPopupGroup), findsNothing);

    // 页头那颗在**页面骨架**里（不在看板那一屏里），所以不按 `inBoard` 圈。
    expect(find.text('新建'), findsOneWidget);
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();
    Finder inMenu(String label) =>
        find.descendant(of: find.byType(DwoPopupGroup), matching: find.text(label));
    expect(inMenu('新建会话'), findsOneWidget);
    expect(inMenu('新建分区'), findsOneWidget);

    await tester.tap(inMenu('新建分区'));
    await tester.pumpAndSettle();

    // 菜单收起、编辑器弹出来（「创建」是它那颗主按钮；标题跟菜单项同名）。
    expect(find.byType(DwoPopupGroup), findsNothing);
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('创建'), findsOneWidget);
    expect(find.text('新建分区'), findsOneWidget);
  });

  testWidgets('看板页不给状态栏（会话那排东西）；回到会话又回来', (tester) async {
    await pumpShell(tester);
    // 启动态：空态会话页，底下那条在。
    expect(find.byType(ShellStatusBar), findsOneWidget);

    await openBoard(tester);
    expect(find.byType(ShellStatusBar), findsNothing);

    // 通过标签栏关闭看板 Tab，回到空态，状态栏跟着回来。
    await tester.tap(
      find.descendant(
        of: find.byType(ShellTabView),
        matching: find.byType(TabCloseButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ShellStatusBar), findsOneWidget);
  });

  testWidgets('规则那屏：正文卡片撑满内容列（不缩在左边）', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);
    await tester.tap(find.text('规则'));
    await tester.pumpAndSettle();

    // 稿子那块 `Code Block` 是 `fill_container`：灰底和线框得是**同一个矩形**、
    // 铺满内容列。（之前量的是卡片外面那层 `Stack`，量不出「灰底缩在文字上」
    // 这个病 —— 直接量这块画出来的底才对。）
    expect(
      tester.getSize(find.byKey(const ValueKey('board-rule-panel'))).width,
      tester.getSize(find.byType(BoardRules)).width,
    );
  });

  testWidgets('列摆不下：竖向滚轮也把看板横着推（第四列够得着）', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 默认窗口：内容列 800 装不下四列 248 + 三个 16（= 1040），第四列在右边缘
    // 外面只露一点。
    final before = tester.getTopLeft(inBoard(find.text('已完成'))).dx;

    // 两边那层渐隐：静止时左边到底（不淡）、右边还有内容（淡）。
    List<double> fades() => tester
        .widgetList<AnimatedOpacity>(
          find.descendant(
            of: find.byType(BoardKanban),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .map((fade) => fade.opacity)
        .toList();

    expect(fades(), [0, 1]);

    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    pointer.hover(tester.getCenter(find.byType(BoardKanban)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 300)));
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(inBoard(find.text('已完成'))).dx, lessThan(before));
    // 滚到尾了：右边不再淡，左边开始淡。
    expect(fades(), [1, 0]);
  });

  testWidgets('规则那屏：点编辑 → 改 → 保存（跟工具页同一套做法）', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);
    await tester.tap(find.text('规则'));
    await tester.pumpAndSettle();

    // 只读态没有「保存」；点「编辑」才换出「取消 / 保存」。
    expect(find.text('保存'), findsNothing);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '# 新规则\n- 一\n- 二');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('保存'), findsNothing);
    expect(find.textContaining('新规则'), findsOneWidget);

    // 换屏再回来：存下来的那份还在（落在 provider 里，不是一时半会儿的草稿）。
    await tester.tap(find.text('看板'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('规则'));
    await tester.pumpAndSettle();
    expect(find.textContaining('新规则'), findsOneWidget);
  });

  testWidgets('卡片同列重排：拖到兄弟卡下半截，插在它后面', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 「进行中」里两条根会话：Implement desktop shell / Audit sidebar actions。
    final moving = inBoard(find.text('Implement desktop shell'));
    final sibling = inBoard(find.text('Audit sidebar actions'));

    final gesture = await tester.startGesture(tester.getCenter(moving));
    // 先挪一步把拖拽激活（`Draggable` 得过了 slop 才起来），再落到 Audit 中线
    // 下面 —— 指针在下半截 = 插在它后面。
    await gesture.moveTo(tester.getCenter(moving) + const Offset(0, 30));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(sibling) + const Offset(0, 18));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    // 两条换了位：Audit 在上面了（原来 Implement 在上）。
    expect(
      tester.getTopLeft(inBoard(find.text('Audit sidebar actions'))).dy,
      lessThan(
        tester.getTopLeft(inBoard(find.text('Implement desktop shell'))).dy,
      ),
    );
  });

  testWidgets('卡片拖到另一列也认落点：插在指针停的那一格，不是永远列尾', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 「待查看」唯一一条拖去「待办」，落在 Connect RPC transport 的**上半截**
    // —— 插在它前面（老代码只会往列尾追加）。
    final moving = inBoard(find.text('Prototype design review'));
    final first = inBoard(find.text('Connect RPC transport'));
    final connectBefore = tester.getTopLeft(first).dy;

    final gesture = await tester.startGesture(tester.getCenter(moving));
    await gesture.moveTo(tester.getCenter(moving) + const Offset(30, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(first) - const Offset(0, 12));
    await tester.pump();
    // 让位是滑过去的：把它走完再看。
    await tester.pump(DwoMetrics.boardDropYield);

    // 让位：停的这一格先空出一块卡大小的槽，Connect 被往下顶（不是只画一条缝）。
    final openDy = tester
        .getTopLeft(inBoard(find.text('Connect RPC transport')))
        .dy;
    expect(openDy, greaterThan(connectBefore + 30));

    await gesture.up();
    // 放下来就直接放：让出来那格的高度本来就是整张卡的，这一帧 Connect 一步都
    // 不动（不先长一截再缩回来）。
    await tester.pump();
    expect(
      tester.getTopLeft(inBoard(find.text('Connect RPC transport'))).dy,
      closeTo(openDy, 1.5),
    );
    await tester.pumpAndSettle();

    final landed = tester.getTopLeft(
      inBoard(find.text('Prototype design review')),
    );
    expect(
      landed.dy,
      lessThan(
        tester.getTopLeft(inBoard(find.text('Connect RPC transport'))).dy,
      ),
    );
    // 确实挪到第三列了（x 比第一列那张的还右）。
    expect(
      landed.dx,
      greaterThan(
        tester.getTopLeft(inBoard(find.text('Audit sidebar actions'))).dx,
      ),
    );
  });

  testWidgets('分区（列）能拖：列头拖到最前面，整列换头名', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 把第三列「待办」的列头拖到「进行中」左缘 → 插到第 0 列。
    final head = inBoard(find.text('待办'));
    final first = inBoard(find.text('进行中'));
    final firstBefore = tester.getTopLeft(first).dx;

    final gesture = await tester.startGesture(tester.getCenter(head));
    await gesture.moveTo(tester.getCenter(head) + const Offset(-40, 0));
    await tester.pump();
    await gesture.moveTo(
      Offset(tester.getTopLeft(first).dx + 4, tester.getCenter(head).dy),
    );
    await tester.pump();
    // 让位是滑过去的：把它走完再看。
    await tester.pump(DwoMetrics.boardDropYield);

    // 让位：第一列右边先空出一列的位置，整列被顶到右边去。
    expect(
      tester.getTopLeft(inBoard(find.text('进行中'))).dx,
      greaterThan(firstBefore + 100),
    );
    // 后头那一列这会儿的位置（松手后它得先不动、再前移）。
    final lastOpenDx = tester.getTopLeft(inBoard(find.text('已完成'))).dx;

    await gesture.up();
    // 放下来就直接放 + 原来那格还张着（空位摆回「待办」原来的位置）：这一帧后
    // 面的列一步都不动。
    await tester.pump();
    expect(
      tester.getTopLeft(inBoard(find.text('已完成'))).dx,
      closeTo(lastOpenDx, 1.5),
    );

    await tester.pumpAndSettle();
    // 收完：后面的列前移一格。
    expect(
      tester.getTopLeft(inBoard(find.text('已完成'))).dx,
      lessThan(lastOpenDx - 100),
    );

    expect(
      tester.getTopLeft(inBoard(find.text('待办'))).dx,
      lessThan(tester.getTopLeft(inBoard(find.text('进行中'))).dx),
    );
  });

  testWidgets('卡片停在自己那一格：不让位（原地不动）', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 「进行中」第一条拖起来、指针还停在它自己上下那两格里：松手顺序不变，
    // 所以后面的卡片一动不动。
    final moving = inBoard(find.text('Implement desktop shell'));
    // 子 agent 默认收着，这一列里它下面那条是 Audit。
    final below = inBoard(find.text('Audit sidebar actions'));
    final belowBefore = tester.getTopLeft(below).dy;

    final gesture = await tester.startGesture(tester.getCenter(moving));
    await gesture.moveTo(tester.getCenter(moving) + const Offset(0, 26));
    await tester.pump();
    await tester.pump(DwoMetrics.boardDropYield);

    expect(
      tester.getTopLeft(inBoard(find.text('Audit sidebar actions'))).dy,
      belowBefore,
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(inBoard(find.text('Audit sidebar actions'))).dy,
      belowBefore,
    );
  });

  testWidgets('分区停在自己那一格：后面的列不让位', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 拖着第一列「进行中」还停在它自己上下那两格里：后面的列一动不动。
    final head = inBoard(find.text('进行中'));
    final next = inBoard(find.text('待查看'));
    final nextBefore = tester.getTopLeft(next).dx;

    final gesture = await tester.startGesture(tester.getCenter(head));
    await gesture.moveTo(tester.getCenter(head) + const Offset(20, 10));
    await tester.pump();
    await tester.pump(DwoMetrics.boardDropYield);

    expect(tester.getTopLeft(inBoard(find.text('待查看'))).dx, nextBefore);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(inBoard(find.text('待查看'))).dx, nextBefore);
  });

  testWidgets('拖走之后原来那一列是滑着收的，不是立缩', (tester) async {
    await pumpShell(tester);
    await openBoard(tester);

    // 「进行中」第一条拖去「待查看」：进行中剩下的 Audit 一开始还在老地方（原地
    // 留了个往下收的空位），再滑上来。
    final moving = inBoard(find.text('Implement desktop shell'));
    final drop = inBoard(find.text('Prototype design review'));
    final auditBefore = tester
        .getTopLeft(inBoard(find.text('Audit sidebar actions')))
        .dy;

    final gesture = await tester.startGesture(tester.getCenter(moving));
    await gesture.moveTo(tester.getCenter(moving) + const Offset(0, 26));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(drop) - const Offset(0, 12));
    await tester.pump();
    await tester.pump(DwoMetrics.boardDropYield);

    await gesture.up();
    await tester.pump();
    await tester.pump();
    // 刚松手：Audit 还没动（那个空位这会儿还张着）。
    expect(
      tester.getTopLeft(inBoard(find.text('Audit sidebar actions'))).dy,
      closeTo(auditBefore, 2),
    );

    await tester.pumpAndSettle();
    // 收完：滑上来了。
    expect(
      tester.getTopLeft(inBoard(find.text('Audit sidebar actions'))).dy,
      lessThan(auditBefore - 20),
    );
  });
}
