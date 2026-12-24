import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/widget/composer_action_button.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

/// 输入条右侧那颗动作键的三副面孔：
/// 空闲 → 发送；跑着（空草稿）→ 停止；跑着但打了字 → 又变回发送；
/// 刚被停下（idle + `cancelled`）→ 继续（点它发 `/resume`）。
class _RecordingRuntime extends ChatRuntimeController {
  final cancelled = <String>[];
  final resumed = <String>[];

  @override
  ChatRuntimeState build() => const ChatRuntimeState(connected: true);

  @override
  void cancel(String id) => cancelled.add(id);

  @override
  Future<void> resume(String id) async => resumed.add(id);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<ProviderContainer> pumpComposer(
    WidgetTester tester, {
    required AcpSessionView? session,
    required _RecordingRuntime runtime,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...guiFixtureOverrides,
          activeAcpSessionProvider.overrideWithValue(session),
          chatRuntimeProvider.overrideWith(() => runtime),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: Center(child: SizedBox(width: 768, child: ShellComposer())),
          ),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(
      tester.element(find.byType(ShellComposer)),
    );
  }

  testWidgets('空闲：发送键（草稿空着就禁用）', (tester) async {
    final runtime = _RecordingRuntime();
    await pumpComposer(tester, session: null, runtime: runtime);

    expect(find.byKey(ComposerActionButton.sendKey), findsOneWidget);
    expect(find.byKey(ComposerActionButton.stopKey), findsNothing);
    expect(find.byKey(ComposerActionButton.resumeKey), findsNothing);

    await tester.tap(find.byKey(ComposerActionButton.surfaceKey));
    await tester.pump();
    expect(runtime.cancelled, isEmpty);
    expect(runtime.resumed, isEmpty);
  });

  testWidgets('跑着：空草稿画停止（点它取消）；打了字又变回发送', (tester) async {
    final runtime = _RecordingRuntime();
    await pumpComposer(
      tester,
      session: const AcpSessionView(sessionId: 's1', state: 'running'),
      runtime: runtime,
    );

    expect(find.byKey(ComposerActionButton.stopKey), findsOneWidget);
    expect(find.byKey(ComposerActionButton.sendKey), findsNothing);

    // 打一句话：这颗键立刻翻回「发送」（这句话是补充指令，不该顺手停掉）。
    await tester.enterText(find.byType(TextField), '再补一句');
    await tester.pump();
    expect(find.byKey(ComposerActionButton.sendKey), findsOneWidget);
    expect(find.byKey(ComposerActionButton.stopKey), findsNothing);

    // 清掉草稿：又回到「停止」，点下去就是取消这条会话。
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    await tester.tap(find.byKey(ComposerActionButton.surfaceKey));
    await tester.pump();
    expect(runtime.cancelled, ['s1']);
  });

  testWidgets('刚停下（idle + cancelled）：继续键，点它发 /resume', (tester) async {
    final runtime = _RecordingRuntime();
    await pumpComposer(
      tester,
      session: const AcpSessionView(
        sessionId: 's2',
        state: 'idle',
        stopReason: 'cancelled',
      ),
      runtime: runtime,
    );

    expect(find.byKey(ComposerActionButton.resumeKey), findsOneWidget);
    await tester.tap(find.byKey(ComposerActionButton.surfaceKey));
    await tester.pumpAndSettle();
    expect(runtime.resumed, ['s2']);

    // 一开始打字，就回到普通「发送」。
    await tester.enterText(find.byType(TextField), '接着做');
    await tester.pump();
    expect(find.byKey(ComposerActionButton.resumeKey), findsNothing);
    expect(find.byKey(ComposerActionButton.sendKey), findsOneWidget);
  });

  testWidgets('读屏直接停止任务，补充指令时按钮会改名', (tester) async {
    final runtime = _RecordingRuntime();
    await pumpComposer(
      tester,
      session: const AcpSessionView(sessionId: 's1', state: 'running'),
      runtime: runtime,
    );
    final stop = find.semantics.byLabel('停止（取消当前任务）');
    expect(stop, findsOne);
    await tester.enterText(find.byType(TextField), '再补一句');
    await tester.pumpAndSettle();
    expect(stop, findsNothing);
    expect(find.semantics.byLabel('发送补充指令（不取消当前任务）'), findsOne);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    tester.semantics.tap(stop);
    await tester.pump();
    expect(runtime.cancelled, ['s1']);
  });

  testWidgets('跑完（idle + end_turn）：就是普通发送，不给「继续」', (tester) async {
    final runtime = _RecordingRuntime();
    await pumpComposer(
      tester,
      session: const AcpSessionView(
        sessionId: 's3',
        state: 'idle',
        stopReason: 'end_turn',
      ),
      runtime: runtime,
    );

    expect(find.byKey(ComposerActionButton.sendKey), findsOneWidget);
    expect(find.byKey(ComposerActionButton.resumeKey), findsNothing);
  });
}
