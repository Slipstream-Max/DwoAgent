@Tags(['golden'])
library;

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:dwo_desktop/features/tasks/page/tasks_page.dart';
import 'package:dwo_desktop/features/tasks/state/tasks_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';

/// 任务页的黄金图（`flutter test --update-goldens` 生成/更新）。
///
/// 两种取景：
/// - `shell_tasks*.png`：整窗 1192×755 —— 侧栏点开 `Tasks` 之后的样子；
/// - `tasks_*.png`：**只画工作区里那一页**（940×673、1x）—— 尺寸和稿子
///   `Tasks IvmHA` / `Task Editor aoz2Q` / `Task Detail FvNBs` 的帧一样。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  late ProviderContainer container;

  Future<void> pumpShell(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
  }) async {
    container = ProviderContainer(
      overrides: [
        ...managementGuiFixtureOverrides,
        // 黄金图里的「明天 09:00」得跟着 fixture 那条基准时刻走，不能跟真日历漂。
        tasksNowProvider.overrideWithValue(taskMockNow),
      ],
    );
    addTearDown(container.dispose);

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(brightness),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
    Size size = const Size(940, 673),
  }) async {
    container = ProviderContainer(
      overrides: [
        ...managementGuiFixtureOverrides,
        tasksNowProvider.overrideWithValue(taskMockNow),
      ],
    );
    addTearDown(container.dispose);

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(brightness),
          home: Builder(
            builder: (context) => ColoredBox(
              color: context.dwo.surface,
              child: const ClipRect(child: TasksPage()),
            ),
          ),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder navTasks() => find.descendant(
    of: find.byType(ShellSidebar),
    matching: find.text('规划任务'),
  );

  testWidgets('Tasks（暗色）', (tester) async {
    await pumpShell(tester);
    await tester.tap(navTasks());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_tasks.png'),
    );
  });

  testWidgets('Tasks（亮色）', (tester) async {
    await pumpShell(tester, brightness: Brightness.light);
    await tester.tap(navTasks());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_tasks_light.png'),
    );
  });

  testWidgets('Tasks：工作区那一页（940×673）', (tester) async {
    await pumpPage(tester);
    await expectLater(
      find.byType(TasksPage),
      matchesGoldenFile('goldens/tasks_list.png'),
    );
  });

  testWidgets('Tasks：工作区那一页（亮色）', (tester) async {
    await pumpPage(tester, brightness: Brightness.light);
    await expectLater(
      find.byType(TasksPage),
      matchesGoldenFile('goldens/tasks_list_light.png'),
    );
  });

  testWidgets('Tasks：甘特（940×755）', (tester) async {
    await pumpPage(tester, size: const Size(940, 755));
    await tester.tap(find.text('甘特'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(TasksPage),
      matchesGoldenFile('goldens/tasks_timeline.png'),
    );
  });

  testWidgets('Tasks：甘特（亮色）', (tester) async {
    await pumpPage(
      tester,
      brightness: Brightness.light,
      size: const Size(940, 755),
    );
    await tester.tap(find.text('甘特'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(TasksPage),
      matchesGoldenFile('goldens/tasks_timeline_light.png'),
    );
  });

  testWidgets('Tasks：甘特周视图', (tester) async {
    await pumpPage(tester, size: const Size(940, 755));
    await tester.tap(find.text('甘特'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(TasksPage),
      matchesGoldenFile('goldens/tasks_timeline_week.png'),
    );
  });

  testWidgets('Tasks：甘特在 940×673 也不溢出', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('甘特'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Task 弹窗：新建任务', (tester) async {
    await pumpPage(tester);
    container.read(tasksControllerProvider.notifier).startCreate();
    await tester.pumpAndSettle();
    // 弹窗在路由浮层里，拍整棵应用这棵树。
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/task_dialog_new.png'),
    );
  });

  testWidgets('Task 弹窗：编辑每日站会摘要', (tester) async {
    await pumpPage(tester);
    container.read(tasksControllerProvider.notifier).startEdit('每日站会摘要');
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/task_dialog_edit.png'),
    );
  });
}
