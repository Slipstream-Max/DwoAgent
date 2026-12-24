// ignore_for_file: avoid_print

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/todo_models.dart';
import 'package:dwo_desktop/features/shell/state/todo_state.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

/// 复现「思维流式输出时触摸/触控板滑动被顶住」：
/// 长上下文 + 思考流式追加的同时，模拟滑动并全程对照
/// 「手势位移 → 实际滚动位移」，输出逐步数据表（含内部跟尾时间线）。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('滑动数据跟踪：静止 vs 思维流式输出', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    List<ShellChatTurn> transcript({
      required bool running,
      int thinkLines = 40,
    }) => [
      for (var t = 0; t < 8; t++)
        ShellChatTurn(
          id: 'ctx$t',
          question: 'context question $t',
          completed: true,
          blocks: [
            ShellChatParagraph(
              List.filled(
                4,
                'Context paragraph $t：这是一段用来撑满上下文的正文，方便复现滑动。',
              ).join('\n\n'),
            ),
            ShellChatToolGroup([
              ShellChatRun(
                command: 'echo ctx-$t',
                output: [ShellChatOutputLine('output $t')],
                exitCode: 0,
              ),
            ]),
          ],
        ),
      ShellChatTurn(
        id: 'live',
        question: 'live question',
        completed: !running,
        blocks: [
          ShellChatToolGroup([
            ShellChatThink(
              body: [
                for (var i = 0; i < thinkLines; i++)
                  '思考 line $i —— 检查布局与滚动行为，确认光标下的滚动目标。',
              ].join('\n'),
              running: running,
            ),
          ]),
        ],
      ),
    ];

    final turns = ValueNotifier(transcript(running: false));
    addTearDown(turns.dispose);
    await tester.pumpWidget(
      harness(
        ValueListenableBuilder(
          valueListenable: turns,
          builder: (_, conversation, _) =>
              ChatSurface(conversation: conversation),
        ),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChatSurface)),
    );
    container.read(shellTodoProvider.notifier).state = const ShellTodoView(
      todo: ShellTodo(),
    );
    await tester.pumpAndSettle();

    final body = find.byType(ChatBody);
    final outer = tester.widget<ChatBody>(body).controller!;
    outer.jumpTo(outer.position.maxScrollExtent);
    await tester.pumpAndSettle();

    final trace = <String>[];
    ChatSurface.debugTrace = (event, data) {
      final fields = data.entries
          .map((entry) => '${entry.key}=${entry.value}')
          .join(' ');
      trace.add('$event  $fields');
    };
    addTearDown(() => ChatSurface.debugTrace = null);

    final steps = <String>[];
    double last = outer.position.pixels;
    void mark(String label) => trace.add('──── $label ────');
    final deltas = <double>[];

    Future<void> dragTouch(
      int count,
      double dy, {
      bool stream = false,
      int tick = 0,
      String label = 'touch',
    }) async {
      final rect = tester.getRect(body);
      final gesture = await tester.startGesture(
        Offset(rect.center.dx + 80, rect.top + 140),
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      for (var i = 0; i < count; i++) {
        await gesture.moveBy(Offset(0, dy));
        await tester.pump(const Duration(milliseconds: 16));
        if (stream && i % 2 == 0) {
          turns.value = transcript(running: true, thinkLines: 40 + tick + i);
          await tester.pump(const Duration(milliseconds: 33));
        }
        final now = outer.position.pixels;
        deltas.add(now - last);
        steps.add(
          '$label[$i] 滑 ${dy >= 0 ? '+' : ''}${dy.toStringAsFixed(0)} → '
          'Δ滚动 ${(now - last).toStringAsFixed(1)} (pixels=${now.toStringAsFixed(1)})',
        );
        last = now;
      }
      await gesture.up();
      await tester.pump();
    }

    // ── A. 基准：没有在思考 ────────────────────────────────────────
    await dragTouch(12, 26, label: 'A 静止');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 33));
    }
    steps.add('A 松手后 pixels=${outer.position.pixels.toStringAsFixed(1)}');

    // ── B. 思维流式输出中（拖动期间持续追加思考行）─────────────────
    turns.value = transcript(running: true);
    await tester.pump(const Duration(milliseconds: 33));
    outer.jumpTo(outer.position.maxScrollExtent);
    await tester.pumpAndSettle();
    last = outer.position.pixels;
    await dragTouch(12, 26, stream: true, label: 'B 思考中');
    for (var i = 0; i < 6; i++) {
      turns.value = transcript(running: true, thinkLines: 60 + i);
      await tester.pump(const Duration(milliseconds: 33));
    }
    steps.add('B 松手+继续流式后 pixels=${outer.position.pixels.toStringAsFixed(1)}');

    // ── C0. 触控板双指（PanZoom）对照：没有思考、没有流式 ──────────
    outer.jumpTo(outer.position.maxScrollExtent);
    await tester.pumpAndSettle();
    last = outer.position.pixels;
    final trackpad0 = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    final cursor0 = tester.getCenter(body);
    mark('C0 触控板·静止 begin');
    await trackpad0.panZoomStart(cursor0);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      trace.add('┈ C0[$i] update 前');
      await trackpad0.panZoomUpdate(
        cursor0,
        pan: Offset(0, 26.0 * (i + 1)),
        timeStamp: Duration(milliseconds: 8 * (i + 1)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      final now = outer.position.pixels;
      steps.add(
        'C0 触控板·静止[$i] pan +26 → Δ滚动 ${(now - last).toStringAsFixed(1)} '
        '(pixels=${now.toStringAsFixed(1)})',
      );
      last = now;
      trace.add('┈ C0[$i] update 后 pixels=${now.toStringAsFixed(1)}');
    }
    await trackpad0.panZoomEnd(timeStamp: const Duration(milliseconds: 96));
    await tester.pump();
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 16));
      steps.add(
        'C0 fling[$k] pixels=${outer.position.pixels.toStringAsFixed(1)}',
      );
    }
    mark('C0 end');

    // ── C. 触控板双指（PanZoom）在思考中 ───────────────────────────
    outer.jumpTo(outer.position.maxScrollExtent);
    await tester.pumpAndSettle();
    last = outer.position.pixels;
    final trackpad = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    final cursor = tester.getCenter(body);
    mark('C 触控板·思考中 begin');
    await trackpad.panZoomStart(cursor);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      trace.add('┈ C[$i] update 前');
      await trackpad.panZoomUpdate(
        cursor,
        pan: Offset(0, 26.0 * (i + 1)),
        timeStamp: Duration(milliseconds: 8 * (i + 1)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      if (i % 2 == 0) {
        trace.add('┈ C[$i] 追加思考流');
        turns.value = transcript(running: true, thinkLines: 70 + i);
        await tester.pump(const Duration(milliseconds: 33));
      }
      final now = outer.position.pixels;
      steps.add(
        'C 触控板[$i] pan +26 → Δ滚动 ${(now - last).toStringAsFixed(1)} '
        '(pixels=${now.toStringAsFixed(1)})',
      );
      last = now;
      trace.add('┈ C[$i] update 后 pixels=${now.toStringAsFixed(1)}');
    }
    await trackpad.panZoomEnd(timeStamp: const Duration(milliseconds: 96));
    await tester.pump();
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 16));
      steps.add(
        'C fling[$k] pixels=${outer.position.pixels.toStringAsFixed(1)}',
      );
    }
    mark('C end');

    // ── D. 起点落在思考框上的触摸拖动 ──────────────────────────────
    outer.jumpTo(outer.position.maxScrollExtent);
    await tester.pumpAndSettle();
    last = outer.position.pixels;
    final box = find.byKey(const ValueKey('chat-think-box'));
    if (box.evaluate().isNotEmpty) {
      final gesture = await tester.startGesture(
        tester.getCenter(box.last),
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(0, 26));
        await tester.pump(const Duration(milliseconds: 16));
        if (i % 2 == 0) {
          turns.value = transcript(running: true, thinkLines: 90 + i);
          await tester.pump(const Duration(milliseconds: 33));
        }
        final now = outer.position.pixels;
        steps.add(
          'D 思考框上[$i] 滑 +26 → Δ滚动 ${(now - last).toStringAsFixed(1)} '
          '(pixels=${now.toStringAsFixed(1)})',
        );
        last = now;
      }
      await gesture.up();
      await tester.pump();
    } else {
      steps.add('D 跳过：运行中没找到思考框');
    }

    // ── 输出全部数据 ───────────────────────────────────────────────
    print('========== STEPS ==========');
    for (final line in steps) {
      print(line);
    }
    print('========== TRACE (${trace.length} 行) ==========');
    for (final line in trace) {
      print(line);
    }

    // 手势位移 → 滚动位移应当 1:1（首步扣触摸 slop；每一步 ≈ -26）。
    for (final delta in deltas.where((d) => d != 0)) {
      expect(delta, inInclusiveRange(-34, -18), reason: '滚动位移被放大/吞掉：$delta');
    }
    expect(tester.takeException(), isNull);
  });
}
