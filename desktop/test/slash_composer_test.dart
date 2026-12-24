import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/data/workspace_path_searcher.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/composer_attachments.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeWorkspacePathSearcher extends WorkspacePathSearcher {
  _FakeWorkspacePathSearcher(this.entries) : super(null);

  final List<WorkspacePathEntry> entries;
  final List<String> queries = [];

  @override
  Future<WorkspacePathSearchResult> search({
    String? sessionId,
    String? cwd,
    required String query,
    int limit = 50,
  }) async {
    queries.add(query);
    final needle = query.trim().toLowerCase();
    final matched = needle.isEmpty
        ? entries
        : [
            ...entries.where((e) => e.name.toLowerCase() == needle),
            ...entries.where(
              (e) =>
                  e.name.toLowerCase() != needle &&
                  e.name.toLowerCase().contains(needle),
            ),
            ...entries.where(
              (e) =>
                  !e.name.toLowerCase().contains(needle) &&
                  e.relativePath.toLowerCase().contains(needle),
            ),
          ];
    return WorkspacePathSearchResult(
      root: '/repo/dwo',
      entries: matched.take(limit).toList(),
      supported: true,
    );
  }
}

class RecordingComposer extends ComposerController {
  final sent = <String>[];
  @override
  Future<void> submit({Future<bool> Function(int)? confirmEditRewind}) async {
    sent.add(state.text);
    clear();
  }
}

class _SuggestionFixture extends NextInputSuggestionsController {
  @override
  Map<String, NextInputSuggestion> build() => const {
    'session-1': NextInputSuggestion(
      turnId: 'turn-1',
      text: 'Could you explain the change?',
    ),
  };
}

class _PredictionShellController extends ShellController {
  _PredictionShellController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    tabs: const [
      ShellTab(
        id: 'tab-1',
        kind: ShellTabKind.session,
        title: 'One',
        sessionId: 'session-1',
      ),
      ShellTab(
        id: 'tab-2',
        kind: ShellTabKind.session,
        title: 'Two',
        sessionId: 'session-2',
      ),
    ],
    activeTabId: 'tab-1',
  );

  void activate(String tabId) => state = state.copyWith(activeTabId: tabId);
}

class _RecordingSuggestionFixture extends NextInputSuggestionsController {
  int requests = 0;

  @override
  Map<String, NextInputSuggestion> build() => const {};

  @override
  Future<void> predict(String sessionId, String turnId) async {
    requests++;
    state = {
      sessionId: NextInputSuggestion(
        turnId: turnId,
        text: 'Could you explain the change?',
      ),
    };
  }
}

void main() {
  testWidgets('跟随会话预测时当前 Tab 结束会请求', (tester) async {
    final sessionProvider = StateProvider<AcpSessionView?>(
      (ref) => const AcpSessionView(
        sessionId: 'session-1',
        state: 'running',
        activeTurnId: 'turn-1',
      ),
    );
    final container = ProviderContainer(
      overrides: [
        shellControllerProvider.overrideWith(_PredictionShellController.new),
        activeAcpSessionProvider.overrideWith(
          (ref) => ref.watch(sessionProvider),
        ),
        nextInputSuggestionsProvider.overrideWith(
          _RecordingSuggestionFixture.new,
        ),
        settingsControllerProvider.overrideWith(
          () => SettingsController(
            fixture: const SettingsSnapshot(inputPredictionEnabled: true),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: const ShellComposer(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    container.read(sessionProvider.notifier).state = const AcpSessionView(
      sessionId: 'session-1',
      state: 'idle',
      activeTurnId: 'turn-1',
      stopReason: 'end_turn',
    );
    await tester.pumpAndSettle();
    expect(
      (container.read(
        nextInputSuggestionsProvider.notifier,
      ) as _RecordingSuggestionFixture).requests,
      1,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('仅已打开且运行至结束的当前 Tab 预测，并实际绘制灰字', (tester) async {
    final sessionProvider = StateProvider<AcpSessionView?>(
      (ref) => const AcpSessionView(
        sessionId: 'session-1',
        state: 'running',
        activeTurnId: 'turn-1',
      ),
    );
    final container = ProviderContainer(
      overrides: [
        shellControllerProvider.overrideWith(_PredictionShellController.new),
        activeAcpSessionProvider.overrideWith(
          (ref) => ref.watch(sessionProvider),
        ),
        nextInputSuggestionsProvider.overrideWith(
          _RecordingSuggestionFixture.new,
        ),
        settingsControllerProvider.overrideWith(
          () => SettingsController(
            fixture: const SettingsSnapshot(
              inputPredictionEnabled: true,
              inputPredictionModel: 'deepseek/deepseek-flash',
              inputPredictionReasoning: 'low',
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: const ShellComposer(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final shell = container.read(
      shellControllerProvider.notifier,
    ) as _PredictionShellController;
    final suggestions = container.read(
      nextInputSuggestionsProvider.notifier,
    ) as _RecordingSuggestionFixture;
    shell.activate('tab-2');
    container.read(sessionProvider.notifier).state = const AcpSessionView(
      sessionId: 'session-1',
      state: 'idle',
      activeTurnId: 'turn-1',
      stopReason: 'end_turn',
    );
    await tester.pumpAndSettle();
    expect(suggestions.requests, 0);

    shell.activate('tab-1');
    await tester.pumpAndSettle();
    expect(
      suggestions.requests,
      0,
      reason: 'Opening a completed tab must not predict',
    );
    container.read(sessionProvider.notifier).state = const AcpSessionView(
      sessionId: 'session-1',
      state: 'running',
      activeTurnId: 'turn-2',
    );
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    container.read(sessionProvider.notifier).state = const AcpSessionView(
      sessionId: 'session-1',
      state: 'idle',
      activeTurnId: 'turn-2',
      stopReason: 'end_turn',
    );
    await tester.pumpAndSettle();
    expect(suggestions.requests, 1);
    container.read(sessionProvider.notifier).state = const AcpSessionView(
      sessionId: 'session-1',
      state: 'idle',
      activeTurnId: 'turn-2',
      stopReason: 'end_turn',
    );
    await tester.pumpAndSettle();
    expect(suggestions.requests, 1);
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    expect(
      editable.renderEditable.text?.toPlainText(),
      'Could you explain the change?',
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('未输入斜杠时 Tab 优先接受预测，即使会话有命令', (tester) async {
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        activeAcpSessionProvider.overrideWithValue(
          const AcpSessionView(
            sessionId: 'session-1',
            state: 'idle',
            activeTurnId: 'turn-1',
            stopReason: 'end_turn',
          ),
        ),
        activeSlashCommandsProvider.overrideWithValue([
          {'name': 'status', 'description': 'Current status'},
        ]),
        nextInputSuggestionsProvider.overrideWith(_SuggestionFixture.new),
        settingsControllerProvider.overrideWith(
          () => SettingsController(
            fixture: const SettingsSnapshot(
              inputPredictionEnabled: true,
              inputPredictionModel: 'deepseek/deepseek-flash',
              inputPredictionReasoning: 'low',
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, 'Could you');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();

    expect(
      container.read(composerProvider).text,
      'Could you explain the change?',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'ACP slash suggestions complete with keyboard and preserve submission semantics',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          composerProvider.overrideWith(RecordingComposer.new),
          activeSlashCommandsProvider.overrideWithValue([
            {'name': 'status', 'description': 'Current status'},
            {'name': 'skill review', 'description': 'Review source'},
          ]),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: dwoMaterialTheme(Brightness.dark),
            home: Scaffold(
              body: Center(
                child: const ShellComposer(),
              ),
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      await tester.enterText(field, '/');
      // 浮层挂在输入条上方的 Overlay 里：帧后插入，多泵一会儿让它长出来。
      await tester.pumpAndSettle();

      // 空 `/` 根菜单只展示紧凑的「引用」（文件 / 会话 / 技能）+「命令」，不被技能刷屏。
      expect(find.text('引用'), findsOneWidget);
      expect(find.text('文件'), findsOneWidget);
      expect(find.text('会话'), findsOneWidget);
      expect(find.text('技能'), findsOneWidget);
      expect(find.text('命令'), findsOneWidget);
      expect(find.text('状态'), findsOneWidget);
      expect(find.text('review'), findsNothing);
      expect(find.text('显示会话 ID、上下文余量和额度'), findsOneWidget);

      // 选到「技能」按 Tab：补成 `/skill ` 且浮层不消失，原地切到技能二级浮层。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(container.read(composerProvider).text, '/skill ');
      expect(find.text('状态'), findsNothing);
      expect(find.text('review'), findsOneWidget);
      expect(find.text('运行「review」技能'), findsOneWidget);

      // 在技能二级浮层按 Tab：落成技能块并收起浮层。
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(container.read(composerProvider).text, '/skill review ');
      expect(find.text('命令'), findsNothing);
      expect(find.byType(ComposerSkillChip), findsOneWidget);
      expect(find.text('review'), findsOneWidget);

      // 空格的坎：敲到 `/skill ` 也不许关菜单，还得能接着写名字做补全。
      await tester.enterText(field, '/skill ');
      await tester.pumpAndSettle();
      expect(find.text('状态'), findsNothing);
      expect(find.text('技能'), findsOneWidget);
      expect(find.text('review'), findsOneWidget);
      await tester.enterText(field, '/skill review ');
      await tester.pumpAndSettle();
      expect(find.text('命令'), findsNothing);
      await tester.enterText(field, '/skill review src');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(
        (container.read(composerProvider.notifier) as RecordingComposer).sent,
        ['/skill review src'],
      );
      await tester.enterText(field, '/status');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
      await tester.pump();
      expect(container.read(composerProvider).text, '/status\n');
      expect(
        (container.read(composerProvider.notifier) as RecordingComposer).sent,
        hasLength(1),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('正文里空格后的斜杠也弹名单，选技能只替换那一段', (tester) async {
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        activeSlashCommandsProvider.overrideWithValue([
          {'name': 'status', 'description': 'Current status'},
          {'name': 'skill review', 'description': 'Review source'},
        ]),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, '请用 /rev');
    await tester.pumpAndSettle();

    // 斜杠前面有正文也照样弹；这里只剩技能命中，内置命令那一组不显示。
    expect(find.text('命令'), findsNothing);
    expect(find.text('技能'), findsOneWidget);
    expect(find.text('review'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(container.read(composerProvider).text, '请用 /skill review ');
    expect(
      (container.read(composerProvider.notifier) as RecordingComposer).sent,
      isEmpty,
    );

    await tester.enterText(field, '请用 /skill review src');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(
      (container.read(composerProvider.notifier) as RecordingComposer).sent,
      ['请用 /skill review src'],
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('内置命令在浮层里按回车直接执行', (tester) async {
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        activeSlashCommandsProvider.overrideWithValue([
          {'name': 'cancel', 'description': 'Cancel the active turn'},
          {'name': 'compact', 'description': 'Compact context'},
          {'name': 'status', 'description': 'Current status'},
          {'name': 'skill review', 'description': 'Review source'},
        ]),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    final recorder =
        container.read(composerProvider.notifier) as RecordingComposer;

    await tester.enterText(field, '/sta');
    await tester.pumpAndSettle();
    expect(find.text('状态'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(recorder.sent, ['/status']);
    expect(container.read(composerProvider).text, isEmpty);

    await tester.enterText(field, '/can');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(recorder.sent, ['/status', '/cancel']);
    expect(find.text('命令'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('斜杠：超过 8 条也全部列出（列表内部滚）', (tester) async {
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        activeSlashCommandsProvider.overrideWithValue([
          for (var i = 1; i <= 10; i++)
            {'name': 'cmd-$i', 'description': '第 $i 条'},
        ]),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, '/');
    await tester.pumpAndSettle();

    // 第 8 条以后的没被截掉（旧实现的 `take(8)` 会吞掉 cmd-9、cmd-10）。
    expect(find.text('cmd-1'), findsOneWidget);
    expect(find.text('cmd-10'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('技能块单字符对齐不偏移，且光标移到正文前方或块后都能触发斜杠并自动补空格', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        activeSlashCommandsProvider.overrideWithValue([
          {'name': 'status', 'description': 'Current status'},
          {'name': 'skill review', 'description': 'Review source'},
          {'name': 'skill deploy', 'description': 'Deploy build'},
        ]),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );

    final field = find.byType(TextField);
    await tester.tap(field);
    await tester.pump();
    final controller = tester.widget<TextField>(field).controller!;

    // 先有一句正文，再把光标移到最前面敲 `/` 选技能：自动补空格且保留后面的文字。
    await tester.enterText(field, '检查这段代码');
    await tester.pumpAndSettle();
    controller.value = const TextEditingValue(
      text: '/rev检查这段代码',
      selection: TextSelection.collapsed(offset: 4),
    );
    container.read(composerProvider.notifier).setText('/rev检查这段代码');
    await tester.pumpAndSettle();

    expect(find.text('技能'), findsOneWidget);
    expect(find.text('review'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();

    expect(container.read(composerProvider).text, '/skill review 检查这段代码');
    expect(find.byType(ComposerSkillChip), findsOneWidget);

    // 校验含技能 chip 时的 RenderEditable TextSpan 长度与 controller.text 严格 1:1！
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    expect(
      editable.renderEditable.text!
          .toPlainText(includeSemanticsLabels: false)
          .length,
      controller.text.length,
    );
    // 光标停在 `/skill review ` 的空格之后（编辑器内偏移 = 2：1 字符 chip + 1 字符空格）。
    expect(controller.selection.extentOffset, 2);

    // 在当前光标处紧接着再敲 `/` 选第二个技能 deploy：照样触发浮层并自动带空格，不重复加双空格。
    final nextText = controller.text.replaceRange(2, 2, '/dep');
    controller.value = TextEditingValue(
      text: nextText,
      selection: const TextSelection.collapsed(offset: 6),
    );
    await tester.pumpAndSettle();
    expect(find.text('deploy'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      container.read(composerProvider).text,
      '/skill review /skill deploy 检查这段代码',
    );
    expect(find.byType(ComposerSkillChip), findsNWidgets(2));
    expect(
      editable.renderEditable.text!
          .toPlainText(includeSemanticsLabels: false)
          .length,
      controller.text.length,
    );

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('/file 二级搜索浮层：限定切换、搜文件与文件夹、落成行内块并支持退格返回', (
    tester,
  ) async {
    final searcher = _FakeWorkspacePathSearcher(const [
      WorkspacePathEntry(
        name: 'composer_io.dart',
        relativePath: 'desktop/lib/features/shell/data/composer_io.dart',
        path: '/repo/dwo/desktop/lib/features/shell/data/composer_io.dart',
        uri: 'file:///repo/dwo/desktop/lib/features/shell/data/composer_io.dart',
        isDir: false,
        size: 1024,
      ),
      WorkspacePathEntry(
        name: 'shell',
        relativePath: 'desktop/lib/features/shell',
        path: '/repo/dwo/desktop/lib/features/shell',
        uri: 'file:///repo/dwo/desktop/lib/features/shell/',
        isDir: true,
        size: 0,
      ),
    ]);
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        activeComposerCwdProvider.overrideWithValue('/repo/dwo'),
        workspacePathSearcherProvider.overrideWithValue(searcher),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );

    final field = find.byType(TextField);
    await tester.enterText(field, '/f');
    await tester.pumpAndSettle();
    expect(find.text('搜索工作区文件或文件夹'), findsOneWidget);

    // Tab 补全为 `/file `，原地切到文件二级搜索浮层，不关闭浮层。
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(container.read(composerProvider).text, '/file ');
    expect(find.text('composer_io.dart'), findsOneWidget);
    expect(find.text('shell/'), findsOneWidget);
    expect(find.text('浏览系统文件…'), findsOneWidget);

    // 退格去掉空格退回 `/file` → 无缝回到一级菜单。
    await tester.enterText(field, '/file');
    await tester.pumpAndSettle();
    expect(find.text('引用'), findsOneWidget);

    // 搜文件并回车落成行内文件块。
    await tester.enterText(field, '/file composer');
    await tester.pumpAndSettle();
    expect(find.text('composer_io.dart'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.byType(ComposerInlineAttachment), findsOneWidget);
    expect(container.read(composerProvider).attachments, hasLength(1));
    expect(
      container.read(composerProvider).attachments.first.name,
      'composer_io.dart',
    );
    final controller = tester.widget<TextField>(field).controller!;
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    expect(
      editable.renderEditable.text!
          .toPlainText(includeSemanticsLabels: false)
          .length,
      controller.text.length,
    );

    // 再搜文件夹并回车落成文件夹块。
    final afterFirst = '${controller.text}/file shell';
    controller.value = TextEditingValue(
      text: afterFirst,
      selection: TextSelection.collapsed(offset: afterFirst.length),
    );
    container.read(composerProvider.notifier).setText(afterFirst);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(container.read(composerProvider).attachments, hasLength(2));
    expect(container.read(composerProvider).attachments.last.isFolder, isTrue);
    expect(container.read(composerProvider).attachments.last.name, 'shell');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('/session 二级搜索浮层：选会话落成会话块、展开为 /session <id> 并保持 1:1 对齐', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        mentionableSessionsProvider.overrideWithValue(const [
          ComposerSessionRef(
            id: 'session-alpha',
            title: '后端接口重构',
            projectName: 'dwo',
            running: true,
          ),
          ComposerSessionRef(
            id: 'session-beta',
            title: '样式排查',
            projectName: 'dwo',
          ),
        ]),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );

    final field = find.byType(TextField);
    await tester.enterText(field, '问一下 /session ');
    await tester.pumpAndSettle();
    expect(find.text('后端接口重构'), findsOneWidget);
    expect(find.text('样式排查'), findsOneWidget);

    await tester.enterText(field, '问一下 /session 重构');
    await tester.pumpAndSettle();
    expect(find.text('后端接口重构'), findsOneWidget);
    expect(find.text('样式排查'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(container.read(composerProvider).text, '问一下 /session session-alpha ');
    expect(find.byType(ComposerSessionChip), findsOneWidget);
    expect(find.text('后端接口重构'), findsOneWidget);

    final controller = tester.widget<TextField>(field).controller!;
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    expect(
      editable.renderEditable.text!
          .toPlainText(includeSemanticsLabels: false)
          .length,
      controller.text.length,
    );

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('/ 后直接敲文件或会话关键词即可直达，按 Esc 收起浮层不删字', (tester) async {
    final searcher = _FakeWorkspacePathSearcher(const [
      WorkspacePathEntry(
        name: 'composer_io.dart',
        relativePath: 'desktop/lib/features/shell/data/composer_io.dart',
        path: '/repo/dwo/desktop/lib/features/shell/data/composer_io.dart',
        uri: 'file:///repo/dwo/desktop/lib/features/shell/data/composer_io.dart',
        isDir: false,
      ),
    ]);
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        activeComposerCwdProvider.overrideWithValue('/repo/dwo'),
        workspacePathSearcherProvider.overrideWithValue(searcher),
        mentionableSessionsProvider.overrideWithValue(const [
          ComposerSessionRef(
            id: 'session-alpha',
            title: '后端接口重构',
            projectName: 'dwo',
          ),
        ]),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );

    final field = find.byType(TextField);
    // 直接敲 `/composer` 命中文件并回车插入文件块。
    await tester.enterText(field, '/composer');
    await tester.pumpAndSettle();
    expect(find.text('composer_io.dart'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(container.read(composerProvider).attachments, hasLength(1));

    // 直接敲 `/重构` 命中会话并回车插入会话块。
    await tester.enterText(field, '/重构');
    await tester.pumpAndSettle();
    expect(find.text('后端接口重构'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(container.read(composerProvider).text, '/session session-alpha ');
    expect(find.byType(ComposerSessionChip), findsOneWidget);

    // 敲 `/` 后按 Esc 收起浮层，但不删输入框里的 `/` 文本。
    await tester.enterText(field, '/');
    await tester.pumpAndSettle();
    expect(find.text('引用'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('引用'), findsNothing);
    expect(container.read(composerProvider).text, '/');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('编辑含 <session_reference> 的历史消息时还原为会话块', (tester) async {
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        mentionableSessionsProvider.overrideWithValue(const [
          ComposerSessionRef(
            id: 'session-alpha',
            title: '后端接口重构',
            projectName: 'dwo',
          ),
        ]),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );

    container.read(composerProvider.notifier).beginEdit(
      sessionId: 'session-current',
      turnId: 'turn-1',
      messageId: 'msg-1',
      text: '问一下 <session_reference id="session-alpha" title="后端接口重构" /> 进展',
      attachments: const [],
      confirmRewind: false,
      laterTurnCount: 0,
    );
    await tester.pumpAndSettle();

    expect(
      container.read(composerProvider).text,
      '问一下 /session session-alpha 进展',
    );
    expect(find.byType(ComposerSessionChip), findsOneWidget);
    expect(find.text('后端接口重构'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('一级 / 菜单顺序：继续、压缩、状态、分叉、取消 在上，文件、技能、会话 在下', (tester) async {
    final container = ProviderContainer(
      overrides: [
        composerProvider.overrideWith(RecordingComposer.new),
        activeSlashCommandsProvider.overrideWithValue([
          {'name': 'cancel', 'description': 'Cancel'},
          {'name': 'compact', 'description': 'Compact'},
          {'name': 'fork', 'description': 'Fork'},
          {'name': 'status', 'description': 'Status'},
          {'name': 'resume', 'description': 'Resume'},
          {'name': 'skill review', 'description': 'Review'},
        ]),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const ShellComposer(),
            ),
          ),
        ),
      ),
    );

    final field = find.byType(TextField);
    await tester.enterText(field, '/');
    await tester.pumpAndSettle();

    final ordered = ['继续', '压缩', '状态', '分叉', '取消', '文件', '技能', '会话'];
    final ys = [for (final label in ordered) tester.getTopLeft(find.text(label)).dy];
    for (var i = 1; i < ys.length; i++) {
      expect(
        ys[i],
        greaterThan(ys[i - 1]),
        reason: '${ordered[i]} should appear below ${ordered[i - 1]}',
      );
    }

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
