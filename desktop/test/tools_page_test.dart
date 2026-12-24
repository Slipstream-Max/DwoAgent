import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/app_shell/toast.dart';
import 'package:dwo_desktop/design/components/dwo_switch.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/data/folder_picker.dart';
import 'package:dwo_desktop/features/tools/dialog/add_skill_dialog.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';
import 'package:dwo_desktop/features/tools/dialog/skill_detail_dialog.dart';
import 'package:dwo_desktop/features/tools/model/hooks_models.dart';
import 'package:dwo_desktop/features/tools/model/tools_models.dart';
import 'package:dwo_desktop/features/tools/page/tools_page.dart';
import 'package:dwo_desktop/features/tools/state/hooks_controller.dart';
import 'package:dwo_desktop/features/tools/state/tools_controller.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  late ProviderContainer container;
  addTearDownContainer() => addTearDown(container.dispose);

  Future<void> pumpShell(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
    List<Override> overrides = const [],
    ToolsState? tools,
    HooksState? hooks,
  }) async {
    container = ProviderContainer(
      overrides: [
        ...managementGuiFixtures(tools: tools, hooks: hooks),
        ...overrides,
      ],
    );
    addTearDownContainer();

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

  /// 侧栏那颗 `定制`。定制页打开之后页面上还有一个 `定制` 大标题，所以得把
  /// 查找限定在侧栏里。
  Finder navTools() =>
      find.descendant(of: find.byType(ShellSidebar), matching: find.text('定制'));

  Future<void> openTools(WidgetTester tester) async {
    await tester.tap(navTools());
    await tester.pumpAndSettle();
  }

  test('侧栏导航：点一下进工具页，再点一下退回会话', () {
    container = ProviderContainer(overrides: managementGuiFixtureOverrides);
    addTearDownContainer();
    final controller = container.read(shellControllerProvider.notifier);

    expect(container.read(shellControllerProvider).nav, isNull);

    controller.toggleNav(ShellNav.tools);
    expect(container.read(shellControllerProvider).nav, ShellNav.tools);

    controller.toggleNav(ShellNav.tools);
    expect(container.read(shellControllerProvider).nav, isNull);
  });

  test('侧栏导航：开 Tab / 点会话都退回会话视图', () {
    container = ProviderContainer(overrides: managementGuiFixtureOverrides);
    addTearDownContainer();
    final controller = container.read(shellControllerProvider.notifier);

    controller.toggleNav(ShellNav.tools);
    controller.addTab();
    expect(container.read(shellControllerProvider).nav, isNull);

    controller.toggleNav(ShellNav.tools);
    controller.openSession(
      container
          .read(shellControllerProvider)
          .projects
          .first
          .sections
          .first
          .sessions
          .first,
    );
    expect(container.read(shellControllerProvider).nav, isNull);
  });

  testWidgets('工具页：侧栏点进来就是 `已安装` 那一列', (tester) async {
    await pumpShell(tester);
    await openTools(tester);

    expect(find.byType(ToolsPage), findsOneWidget);
    expect(find.text('已安装'), findsOneWidget);
    // 分段标签与分组头均展示计数。
    expect(find.text('${toolsSkills.length}'), findsAtLeastNWidgets(1));
    expect(find.text('image-gen'), findsOneWidget);
    expect(find.text('基于 gpt-image-2 生成图片'), findsOneWidget);
  });

  bool isActiveTab(WidgetTester tester) =>
      tester.widget<ShellTabView>(find.byType(ShellTabView)).active;

  /// 额外页不属于任何会话：Tab 照旧都在，但一条都不选中；点它切回会话就又亮起来。
  testWidgets('工具页：Tab 都在，只是不选中', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('Implement desktop shell'));
    await tester.pumpAndSettle();
    expect(find.byType(ShellTabView), findsOneWidget);
    expect(isActiveTab(tester), isTrue);

    await openTools(tester);
    expect(find.byType(ShellTabView), findsOneWidget);
    expect(isActiveTab(tester), isFalse);

    // 点那条 Tab：切回那个会话，选中态回来。
    await tester.tap(find.byType(ShellTabView));
    await tester.pumpAndSettle();
    expect(isActiveTab(tester), isTrue);
    expect(find.byType(ToolsPage), findsNothing);
  });

  /// 关 Tab 不是「去某个会话」：在工具页顺手把那条会话 Tab 关掉，工具页得留着。
  testWidgets('工具页：关掉会话 Tab 不会退出工具页', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('Implement desktop shell'));
    await tester.pumpAndSettle();
    await openTools(tester);

    // Tab 没选中时 `×` 要悬停才出来。
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.byType(ShellTabView)));
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(ShellTabView),
        matching: find.byIcon(FLucideIcons.x),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ShellTabView), findsNothing);
    expect(find.byType(ToolsPage), findsOneWidget);
    expect(container.read(shellControllerProvider).nav, ShellNav.tools);
  });

  testWidgets('工具页：搜索只留命中的，清掉词全回来', (tester) async {
    await pumpShell(tester);
    await openTools(tester);

    await tester.enterText(find.byType(TextField), 'image');
    await tester.pumpAndSettle();
    expect(find.text('image-gen'), findsOneWidget);
    expect(find.text('translate-pdf'), findsNothing);
    expect(
      find.descendant(of: find.byType(ToolsPage), matching: find.text('1')),
      findsAtLeastNWidgets(1),
    );

    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ToolsPage), const Offset(0, -550));
    await tester.pumpAndSettle();
    expect(find.text('translate-pdf'), findsOneWidget);
  });

  testWidgets('工具页：行尾那颗开关拨到关（skill.set）', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    resetManagementCommandCalls();

    // 第一行是 `codex-session`（后端按名字排序）。
    await tester.tap(find.byType(DwoSwitch).first);
    await tester.pumpAndSettle();

    final skills = container.read(toolsControllerProvider).skills;
    expect(skills.first.name, 'codex-session');
    expect(managementCommandCalls.single.method, 'skill.set');
    expect(managementCommandCalls.single.params['enabled'], isFalse);
    expect(managementCommandCalls.single.params['name'], 'codex-session');
    // 拨的是开关本身，不是整行 —— 没顺手点进详情页。
    expect(find.byType(SkillDetailDialog), findsNothing);
  });

  testWidgets('技能详情：点行弹出详情，点 ✕ 回列表', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    await tester.tap(find.text('image-gen'));
    await tester.pumpAndSettle();

    expect(find.byType(SkillDetailDialog), findsOneWidget);
    // 名字出现两次：底下那一行 + 弹窗标题。
    expect(find.text('image-gen'), findsNWidgets(2));
    expect(find.text('基本信息'), findsOneWidget);
    expect(find.text('路径'), findsOneWidget);
    expect(
      find.text('~/.dwoagent/profile/resource/skills/image-gen'),
      findsOneWidget,
    );

    await tester.tap(
      find.descendant(
        of: find.byType(SkillDetailDialog),
        matching: find.byIcon(FLucideIcons.x),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SkillDetailDialog), findsNothing);
    expect(find.text('已安装'), findsOneWidget);
  });

  testWidgets('技能详情：正文保持只读，入口改为打开目录', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    await tester.tap(find.text('image-gen'));
    await tester.pumpAndSettle();
    expect(find.text('打开目录'), findsOneWidget);
    expect(find.text('编辑'), findsNothing);
    expect(find.text('保存'), findsNothing);
    final contentField = find.descendant(
      of: find.byType(SkillDetailDialog),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(contentField).readOnly, isTrue);
    expect(
      container.read(toolsControllerProvider).selected!.content,
      contains('image-gen'),
    );

    // 测试环境没有本机连接：点一下只会把路径亮到 toast 里，不会真弹资源
    // 管理器；页面也不该因此报错。
    await tester.tap(find.text('打开目录'));
    await tester.pumpAndSettle();
    expect(container.read(toastProvider)?.text, contains('技能目录'));
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  /// 删除技能：先点 `删除` 进确认态（不直接删），确认后才走
  /// `skill.del`，而且发的是**目录名**。删完弹窗收掉、列表里也没了。
  testWidgets('技能详情：删除要先确认，skill.del 按目录名删', (tester) async {
    await pumpShell(tester);
    await openTools(tester);
    await tester.tap(find.text('image-gen'));
    await tester.pumpAndSettle();
    resetManagementCommandCalls();

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.textContaining('删除后无法恢复'), findsOneWidget);
    expect(managementCommandCalls, isEmpty);

    // 先取消：弹窗还在，什么都没发。
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(SkillDetailDialog), findsOneWidget);
    expect(managementCommandCalls, isEmpty);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(managementCommandCalls.single.method, 'skill.del');
    expect(managementCommandCalls.single.params['name'], 'image-gen');
    expect(find.byType(SkillDetailDialog), findsNothing);
    expect(find.text('image-gen'), findsNothing);
    expect(find.text('已安装'), findsOneWidget);
  });

  /// frontmatter 里的名字和目录名对不上时（`my-coffee-cli` 在 `my-coffee/`
  /// 目录里），删除发的仍是目录名 —— 后端只认目录。
  test('技能删除：名字与目录不同时发目录名', () async {
    container = ProviderContainer(overrides: managementGuiFixtureOverrides);
    addTearDownContainer();
    resetManagementCommandCalls();

    final ok = await container
        .read(toolsControllerProvider.notifier)
        .remove('my-coffee-cli');

    expect(ok, isTrue);
    expect(managementCommandCalls.single.method, 'skill.del');
    expect(managementCommandCalls.single.params['name'], 'my-coffee');
    expect(
      container.read(toolsControllerProvider).skills.map((s) => s.name),
      isNot(contains('my-coffee-cli')),
    );
  });

  /// 「添加技能」：中间是拖拽区 —— 点一下开系统目录对话框（真机上走原生对话框，
  /// 这里换成假的），选中的目录先进列表；攒够了一起按「添加」，一次装两个。
  ///
  /// 磁盘那一侧全走假的：真读文件是异步 IO，`testWidgets` 的假时钟推不动它
  /// （以后加文件也别这么写）；真实现的文件逻辑在下面那两个普通 `test` 里单独过。
  testWidgets('添加技能：点选攒两个，一次装两个', (tester) async {
    final picker = _FakeFolderPicker([
      r'C:\work\my-skill',
      r'D:\shared\other-skill',
    ]);
    await pumpShell(
      tester,
      overrides: [
        folderPickerProvider.overrideWithValue(picker),
        skillDirectoryCheckProvider.overrideWithValue((_) async => null),
        skillInstallFilesProvider.overrideWithValue(
          (_) async => [
            {
              'path': 'SKILL.md',
              'contentBase64': base64Encode(utf8.encode('# 技能')),
            },
          ],
        ),
      ],
    );
    await openTools(tester);
    await tester.tap(find.text('添加技能'));
    await tester.pumpAndSettle();

    expect(find.byType(AddSkillDialog), findsOneWidget);
    expect(find.text('拖拽文件夹到此处，或点击选择'), findsOneWidget);

    await tester.tap(dropZone());
    await tester.pumpAndSettle();
    await tester.tap(dropZone());
    await tester.pumpAndSettle();

    // 两条都进了列表（名字取路径最后一段）。
    expect(find.text('my-skill'), findsOneWidget);
    expect(find.text('other-skill'), findsOneWidget);

    resetManagementCommandCalls();
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    // 全成功：对话框收掉；后端收到两次 `skill.add`，名字 / 文件都对。
    expect(find.byType(AddSkillDialog), findsNothing);
    expect(managementCommandCalls.map((call) => call.method), [
      'skill.add',
      'skill.add',
    ]);
    expect(managementCommandCalls[0].params['name'], 'my-skill');
    expect(managementCommandCalls[1].params['name'], 'other-skill');
    final files = managementCommandCalls[0].params['files'] as List;
    expect((files.single as Map)['path'], 'SKILL.md');
  });

  /// 拖入那条路：`entered` 让拖拽区亮起来（文案换成「松手就加进列表」），
  /// `performOperation` 才是真松手 —— 一次两个目录全进列表；✕ 只摘掉一行。
  testWidgets('添加技能：从资源管理器拖入两个，摘掉一个再装', (tester) async {
    await pumpShell(
      tester,
      overrides: [
        skillDirectoryCheckProvider.overrideWithValue((_) async => null),
        skillInstallFilesProvider.overrideWithValue(
          (_) async => [
            {
              'path': 'SKILL.md',
              'contentBase64': base64Encode(utf8.encode('# 技能')),
            },
          ],
        ),
      ],
    );
    await openTools(tester);
    await tester.tap(find.text('添加技能'));
    await tester.pumpAndSettle();

    final zone = dropZone();
    await sendDrop(
      tester,
      'entered',
      physicalPixels(tester, tester.getCenter(zone)),
    );
    await tester.pumpAndSettle();
    expect(find.text('松手就加进列表'), findsOneWidget);

    await sendDrop(tester, 'performOperation', [
      r'C:\work\my-skill',
      r'D:\shared\other-skill',
    ]);
    await tester.pumpAndSettle();
    expect(find.text('my-skill'), findsOneWidget);
    expect(find.text('other-skill'), findsOneWidget);

    // 摘掉第二条（行尾那颗 ✕；前面还有标题那行的关闭，取最后一个）。
    await tester.tap(find.byIcon(FLucideIcons.x).last);
    await tester.pumpAndSettle();
    expect(find.text('other-skill'), findsNothing);
    expect(find.text('my-skill'), findsOneWidget);

    resetManagementCommandCalls();
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(managementCommandCalls.single.params['name'], 'my-skill');
    expect(find.byType(AddSkillDialog), findsNothing);
  });

  /// 目录不对（不存在 / 少了 SKILL.md）：当场在那一行标出原因，「添加」按不动、
  /// 也不发任何命令 —— 不假装能装。
  testWidgets('添加技能：目录不对当场标原因，添加不发命令', (tester) async {
    final picker = _FakeFolderPicker([r'C:\dwo\没有这个目录', r'D:\dwo\没写 SKILL']);
    await pumpShell(
      tester,
      overrides: [
        folderPickerProvider.overrideWithValue(picker),
        skillDirectoryCheckProvider.overrideWithValue(
          (path) async =>
              path.contains('没有这个目录') ? '找不到这个文件夹' : '目录里没有 SKILL.md',
        ),
      ],
    );
    await openTools(tester);
    await tester.tap(find.text('添加技能'));
    await tester.pumpAndSettle();

    await tester.tap(dropZone());
    await tester.pumpAndSettle();
    expect(find.text('找不到这个文件夹'), findsOneWidget);

    await tester.tap(dropZone());
    await tester.pumpAndSettle();
    expect(find.text('目录里没有 SKILL.md'), findsOneWidget);

    resetManagementCommandCalls();
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(find.byType(AddSkillDialog), findsOneWidget);
    expect(managementCommandCalls, isEmpty);
  });

  /// 真的检查器（普通 `test`，不在假时钟里跑）：四种回话。
  test('技能目录检查：找不到 / 是文件 / 缺 SKILL.md / 齐全', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final check = container.read(skillDirectoryCheckProvider);

    expect(await check(r'C:\dwo\并不存在的目录'), '找不到这个文件夹');

    final dir = Directory.systemTemp.createTempSync('dwo-check');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}SKILL.md');
    expect(await check(dir.path), '目录里没有 SKILL.md');
    file.writeAsStringSync('# 技能');
    expect(await check(file.path), '这是一个文件，不是文件夹');
    expect(await check(dir.path), isNull);
  });

  /// 真的读取器：SKILL.md 与子目录都装进 files（相对路径 + base64）；少
  /// SKILL.md 的目录读不了。
  test('技能目录读取：files 里是相对路径 + base64', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final read = container.read(skillInstallFilesProvider);

    final dir = Directory.systemTemp.createTempSync('dwo-install');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}${Platform.pathSeparator}SKILL.md')
        .writeAsStringSync('# 技能');
    Directory('${dir.path}${Platform.pathSeparator}scripts').createSync();
    File(
      '${dir.path}${Platform.pathSeparator}scripts${Platform.pathSeparator}run.py',
    ).writeAsStringSync('print(1)');

    final files = await read(dir.path);
    expect(files.map((file) => file['path']), ['SKILL.md', 'scripts/run.py']);
    expect(
      utf8.decode(base64Decode(files.first['contentBase64'] as String)),
      '# 技能',
    );

    final empty = Directory.systemTemp.createTempSync('dwo-install-empty');
    addTearDown(() => empty.deleteSync(recursive: true));
    await expectLater(read(empty.path), throwsFormatException);
  });

  test('技能目录扫描：同时支持单技能目录与包含多个子技能的父目录', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final scan = container.read(skillDirectoryScanProvider);

    final parent = Directory.systemTemp.createTempSync('dwo-parent-skills');
    addTearDown(() => parent.deleteSync(recursive: true));
    final s1 = Directory('${parent.path}${Platform.pathSeparator}alpha')
      ..createSync();
    final s2 = Directory('${parent.path}${Platform.pathSeparator}beta')
      ..createSync();
    File('${s1.path}${Platform.pathSeparator}SKILL.md')
        .writeAsStringSync('# alpha');
    File('${s2.path}${Platform.pathSeparator}SKILL.md')
        .writeAsStringSync('# beta');

    final parentRes = await scan(parent.path);
    expect(parentRes.isValid, isTrue);
    expect(parentRes.isCollection, isTrue);
    expect(parentRes.skillPaths.length, 2);

    final singleRes = await scan(s1.path);
    expect(singleRes.isValid, isTrue);
    expect(singleRes.isCollection, isFalse);
    expect(singleRes.skillPaths.length, 1);
  });

  testWidgets('添加技能：打开「仅引用，不复制」时发 skill.ref.add 而不复制', (tester) async {
    final picker = _FakeFolderPicker([r'D:\shared\team-skills']);
    await pumpShell(
      tester,
      overrides: [
        folderPickerProvider.overrideWithValue(picker),
        skillDirectoryScanProvider.overrideWithValue(
          (path) async => SkillDirectoryScanResult(
            skillPaths: ['$path/s1', '$path/s2'],
            isCollection: true,
          ),
        ),
      ],
    );
    await openTools(tester);
    await tester.tap(find.text('添加技能'));
    await tester.pumpAndSettle();

    await tester.tap(dropZone());
    await tester.pumpAndSettle();
    expect(find.text('team-skills'), findsOneWidget);
    expect(find.text('2 个技能'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('add-skill-reference-only')));
    await tester.pumpAndSettle();

    resetManagementCommandCalls();
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    expect(find.byType(AddSkillDialog), findsNothing);
    expect(managementCommandCalls.single.method, 'skill.ref.add');
    expect(managementCommandCalls.single.params['paths'], [
      r'D:\shared\team-skills',
    ]);
  });

  testWidgets('定制页：外置技能分组展示、独立开关与移除引用', (tester) async {
    const extSkill = ToolsSkill(
      id: 'external:d:/team-skills/review',
      name: 'team-review',
      description: '外置代码审查技能',
      content: '# review',
      directory: 'review',
      path: 'D:/team-skills/review/SKILL.md',
      managed: false,
      enabled: true,
      source: 'external',
      sourceRoot: 'D:/team-skills',
    );
    await pumpShell(
      tester,
      tools: ToolsState(
        skills: toolsSkills,
        externalGroups: const [
          ExternalSkillGroup(
            path: 'D:/team-skills',
            resolvedPath: 'D:/team-skills',
            exists: true,
            skills: [extSkill],
          ),
        ],
        query: '',
        selectedName: null,
      ),
    );
    await openTools(tester);

    await tester.drag(find.byType(ToolsPage), const Offset(0, -550));
    await tester.pumpAndSettle();
    expect(find.text('D:/team-skills'), findsOneWidget);
    expect(find.text('team-review'), findsOneWidget);

    // 拨动外置技能开关（最后一个 DwoSwitch），发送 skill.set 带稳定 id。
    resetManagementCommandCalls();
    await tester.ensureVisible(find.byType(DwoSwitch).last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DwoSwitch).last);
    await tester.pumpAndSettle();
    expect(managementCommandCalls.single.method, 'skill.set');
    expect(
      managementCommandCalls.single.params['id'],
      'external:d:/team-skills/review',
    );
    expect(managementCommandCalls.single.params['enabled'], isFalse);

    // 点击外置分组头移除引用按钮，发 skill.ref.del。
    resetManagementCommandCalls();
    await tester.tap(
      find.byKey(const ValueKey('remove-skill-ref:D:/team-skills')),
    );
    await tester.pumpAndSettle();
    expect(managementCommandCalls.single.method, 'skill.ref.del');
    expect(managementCommandCalls.single.params['path'], 'D:/team-skills');
  });

  testWidgets('定制页：三段式切换「提示词与规则」并保存，「Hooks」独立开关与信任工作区', (
    tester,
  ) async {
    const hooksFixture = HooksState(
      globalFile: 'C:/Users/me/.dwoagent/.agents/hooks.json',
      sources: [
        HookSourceItem(
          scope: 'global',
          path: 'C:/Users/me/.dwoagent/.agents/hooks.json',
          exists: true,
          trustStatus: 'trusted',
        ),
        HookSourceItem(
          scope: 'workspace',
          path: 'D:/repo/.agents/hooks.json',
          exists: true,
          trustStatus: 'untrusted',
        ),
      ],
      hooks: [
        HookItem(
          id: 'h-global-1',
          event: 'PreToolUse',
          scope: 'global',
          sourcePath: 'C:/Users/me/.dwoagent/.agents/hooks.json',
          matcher: 'Bash',
          handlerType: 'command',
          summary: 'python guard.py',
          timeoutSecs: 60,
          isAsync: false,
          enabled: true,
          trustStatus: 'trusted',
        ),
        HookItem(
          id: 'h-ws-1',
          event: 'Stop',
          scope: 'workspace',
          sourcePath: 'D:/repo/.agents/hooks.json',
          handlerType: 'prompt',
          summary: 'check all tests passed',
          timeoutSecs: 30,
          isAsync: false,
          enabled: true,
          trustStatus: 'untrusted',
        ),
      ],
    );

    await pumpShell(tester, hooks: hooksFixture);
    await openTools(tester);

    // 1) 切到「提示词与规则」分段：修改系统提示词并通过右上角固定「保存」按钮提交。
    await tester.tap(find.byKey(const ValueKey('customization-tab-prompts')));
    await tester.pumpAndSettle();
    expect(find.text('SYSTEM.md'), findsOneWidget);
    expect(find.text('AGENTS.md'), findsOneWidget);

    resetManagementCommandCalls();
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('customization-system-prompt')),
        matching: find.byType(TextField),
      ),
      '新的系统提示词',
    );
    await tester.pumpAndSettle();
    expect(find.text('未保存'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('customization-primary-save-prompts')),
    );
    await tester.pumpAndSettle();
    expect(managementCommandCalls.single.method, 'prompt.set');
    expect(managementCommandCalls.single.params['name'], 'SYSTEM.md');
    expect(managementCommandCalls.single.params['content'], '新的系统提示词');

    // 2) 切到「Hooks」分段：展示工作区未信任提示、事件分组、独立开关。
    await tester.tap(find.byKey(const ValueKey('customization-tab-hooks')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('customization-primary-edit-hooks')),
      findsOneWidget,
    );
    expect(find.text('PreToolUse'), findsOneWidget);
    expect(find.text('python guard.py'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('信任并启用'), findsOneWidget);

    // 拨动 global hook 开关。
    await tester.tap(find.byKey(const ValueKey('hook-switch:h-global-1')));
    await tester.pumpAndSettle();
    expect(
      container
          .read(hooksControllerProvider)
          .hooks
          .firstWhere((h) => h.id == 'h-global-1')
          .enabled,
      isFalse,
    );

    // 点击「信任并启用」信任工作区 hooks.json。
    await tester.tap(
      find.byKey(const ValueKey('hook-trust-btn:D:/repo/.agents/hooks.json')),
    );
    await tester.pumpAndSettle();
    expect(
      container.read(hooksControllerProvider).untrustedSources,
      isEmpty,
    );
    // 让保存成功 toast 的自动收起计时器走完。
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('定制页：三段页签切换时不发生水平或垂直抖动', (tester) async {
    await pumpShell(tester);
    await openTools(tester);

    final skillsFinder = find.byKey(const ValueKey('customization-tab-skills'));
    final promptsFinder = find.byKey(
      const ValueKey('customization-tab-prompts'),
    );
    final hooksFinder = find.byKey(const ValueKey('customization-tab-hooks'));

    final initialSkills = tester.getRect(skillsFinder);
    final initialPrompts = tester.getRect(promptsFinder);
    final initialHooks = tester.getRect(hooksFinder);

    await tester.tap(promptsFinder);
    await tester.pumpAndSettle();
    expect(tester.getRect(skillsFinder), initialSkills);
    expect(tester.getRect(promptsFinder), initialPrompts);
    expect(tester.getRect(hooksFinder), initialHooks);

    await tester.tap(hooksFinder);
    await tester.pumpAndSettle();
    expect(tester.getRect(skillsFinder), initialSkills);
    expect(tester.getRect(promptsFinder), initialPrompts);
    expect(tester.getRect(hooksFinder), initialHooks);
  });
}

/// 拖拽区（中间那块）—— 认它那颗 `folder-up`；整块是一个热区，点这儿就是
/// 「开目录对话框」。
Finder dropZone() => find.descendant(
  of: find.byType(AddSkillDialog),
  matching: find.byIcon(FLucideIcons.folderUp),
);

/// 把 `desktop_drop` 那条原生通道当平台侧手动送一件：`entered` 是悬进拖拽区
/// （Windows 那支按 DPR 缩回逻辑坐标，所以要给**物理**像素），
/// `performOperation` 是松手（一串路径）。
Future<void> sendDrop(WidgetTester tester, String method, Object? args) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'desktop_drop',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
    (_) {},
  );
}

List<double> physicalPixels(WidgetTester tester, Offset logical) {
  final ratio = tester.view.devicePixelRatio;
  return [logical.dx * ratio, logical.dy * ratio];
}

/// 假的系统「选择文件夹」对话框：按队列一次挑一个（真机上走平台通道，单测里
/// 没人应答；跟 `shell_golden_test` 那只同一套路，这只多个「连点」）。
class _FakeFolderPicker extends FolderPicker {
  _FakeFolderPicker(this.queue);

  final List<String> queue;

  @override
  Future<String?> pickFolder({String? initialDirectory}) async =>
      queue.isEmpty ? null : queue.removeAt(0);
}
