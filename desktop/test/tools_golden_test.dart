@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/components/dwo_switch.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/data/folder_picker.dart';
import 'package:dwo_desktop/features/tools/dialog/add_skill_dialog.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/tools/page/tools_page.dart';
import 'package:dwo_desktop/features/tools/state/tools_controller.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';

/// 工具页的黄金图（`flutter test --update-goldens` 生成/更新）。
///
/// 两种取景：
/// - `shell_tools_*.png`：整窗 1192×755 —— 侧栏点开 `Tools` 之后的样子
///   （导航选中态、工作区换页、状态栏都在一张图里）；
/// - `tools_*.png`：**只画工作区里那一页**（940×673、1x）—— 尺寸和稿子
///   `Tools Skills QxWvW` / `Skill Detail U6AWgS` 的帧一样，能直接叠着比。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<void> pumpShell(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
    List<Override> overrides = const [],
  }) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [...managementGuiFixtureOverrides, ...overrides],
    );
    addTearDown(container.dispose);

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

  /// 只画一页：940×673 就是稿子那两帧的尺寸（帧自己带 `$surface` 底和圆角，
  /// 那是**工作区**的活儿，见 `ShellWorkSurface`，这里铺个底就行）。
  Future<void> pumpPage(
    WidgetTester tester,
    Widget page, {
    Brightness brightness = Brightness.dark,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(940, 673);
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: managementGuiFixtureOverrides,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(brightness),
          home: Builder(
            builder: (context) => ColoredBox(
              color: context.dwo.surface,
              child: ClipRect(child: page),
            ),
          ),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 进工具页（侧栏那颗 `Tools`；此时整窗只有它一个 `Tools`）。
  Future<void> openTools(WidgetTester tester) async {
    await tester.tap(find.text('定制'));
    await tester.pumpAndSettle();
  }

  testWidgets('Tools Skills（暗色）', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_tools_skills.png'),
    );
  });

  testWidgets('Tools Skills（亮色）', (tester) async {
    await pumpShell(tester, brightness: Brightness.light);
    await openTools(tester);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_tools_skills_light.png'),
    );
  });

  testWidgets('Tools Skills：工作区那一页（940×673）', (tester) async {
    await pumpPage(tester, ToolsPage(onAddSkill: () {}));
    await expectLater(
      find.byType(ToolsPage),
      matchesGoldenFile('goldens/tools_skills.png'),
    );
  });

  testWidgets('Tools Skills：工作区那一页（亮色）', (tester) async {
    await pumpPage(
      tester,
      ToolsPage(onAddSkill: () {}),
      brightness: Brightness.light,
    );
    await expectLater(
      find.byType(ToolsPage),
      matchesGoldenFile('goldens/tools_skills_light.png'),
    );
  });

  /// 关掉一枚（稿子 `Tools Skills` 里 `codex-session` 那颗就是关着的）：
  /// 轨道换成 `$glass-inset`、滑块靠左。
  testWidgets('Tools Skills：关掉一枚', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    await tester.tap(find.byType(DwoSwitch).first);
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_tools_skills_disabled.png'),
    );
  });

  testWidgets('Tools Skills：搜索', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    await tester.enterText(find.byType(TextField), 'image');
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_tools_skills_search.png'),
    );
  });

  /// 悬停那一行：高亮得**铺满整张卡**（左右都到边），不能只亮半行 ——
  /// 行的左右 18 内边距挂在行自己头上，就是为了这个（见 `cardRowPadding`）。
  testWidgets('Tools Skills：悬停一行', (tester) async {
    await pumpShell(tester);
    await openTools(tester);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.text('codex-session')));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_tools_skills_hover.png'),
    );
  });

  /// 额外页不属于任何会话：标题栏那条会话 Tab 照旧在，但**不选中**。
  testWidgets('Tools Skills：有会话 Tab 时不选中', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('Implement desktop shell'));
    await tester.pumpAndSettle();
    await openTools(tester);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_tools_skills_inactive_tab.png'),
    );
  });

  testWidgets('Skill Detail（暗色）', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    await tester.tap(find.text('image-gen'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_tools_skill_detail.png'),
    );
  });

  testWidgets('Skill Detail：工作区那一页（940×673）', (tester) async {
    await pumpPage(tester, ToolsPage(onAddSkill: () {}));
    await tester.tap(find.text('image-gen'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/tools_skill_detail.png'),
    );
  });

  testWidgets('Popup · Add Skill', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    await tester.tap(find.text('添加技能'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_dialog_add_skill.png'),
    );
  });

  testWidgets('Popup · Add Skill（亮色）', (tester) async {
    await pumpShell(tester, brightness: Brightness.light);
    await openTools(tester);
    await tester.tap(find.text('添加技能'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_dialog_add_skill_light.png'),
    );
  });

  /// 拖拽区里已经摆着两条：一条能装（名字 + 路径）、一条不行（名字 + 原因，
  /// 图标换成警告）—— 点选 / 拖入进的是同一张列表。
  testWidgets('Popup · Add Skill：摆上两条目录', (tester) async {
    final picker = _FakeFolderPicker([r'C:\work\image-gen', r'D:\shared\旧技能']);
    await pumpShell(
      tester,
      overrides: [
        folderPickerProvider.overrideWithValue(picker),
        skillDirectoryCheckProvider.overrideWithValue(
          (path) async => path.endsWith('旧技能') ? '目录里没有 SKILL.md' : null,
        ),
      ],
    );
    await openTools(tester);
    await tester.tap(find.text('添加技能'));
    await tester.pumpAndSettle();

    await tester.tap(_dropZone());
    await tester.pumpAndSettle();
    await tester.tap(_dropZone());
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_dialog_add_skill_staged.png'),
    );
  });

  /// 拖着文件夹悬在拖拽区上：一圈 accent 虚线 + 文案换成「松手就加进列表」。
  testWidgets('Popup · Add Skill：拖着文件夹悬停', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    await tester.tap(find.text('添加技能'));
    await tester.pumpAndSettle();

    final zone = _dropZone();
    await _sendDrop(
      tester,
      'entered',
      _physicalPixels(tester, tester.getCenter(zone)),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_dialog_add_skill_drag.png'),
    );
  });
}

Finder _dropZone() => find.descendant(
  of: find.byType(AddSkillDialog),
  matching: find.byIcon(FLucideIcons.folderUp),
);

Future<void> _sendDrop(WidgetTester tester, String method, Object? args) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'desktop_drop',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
    (_) {},
  );
}

List<double> _physicalPixels(WidgetTester tester, Offset logical) {
  final ratio = tester.view.devicePixelRatio;
  return [logical.dx * ratio, logical.dy * ratio];
}

/// 假的系统「选择文件夹」对话框：按队列一次挑一个。
class _FakeFolderPicker extends FolderPicker {
  _FakeFolderPicker(this.queue);

  final List<String> queue;

  @override
  Future<String?> pickFolder({String? initialDirectory}) async =>
      queue.isEmpty ? null : queue.removeAt(0);
}
