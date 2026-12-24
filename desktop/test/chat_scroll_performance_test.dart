import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('rapid reversals measure transcript remount and frame work', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 800);
    addTearDown(tester.view.reset);
    const paragraph =
        '这里是性能回归正文，包含 **粗体**、`inline_code` 和链接。'
        '快速来回滚动时应复用近期消息，避免反复解析排版。\n\n'
        '- first item\n- 第二项\n\n'
        '```dart\nfinal result = await load();\nprint(result);\n```\n\n';
    final turns = List.generate(
      60,
      (i) => ShellChatTurn(
        id: 'turn-$i',
        question: 'question $i',
        blocks: [ShellChatParagraph('## Reply $i\n\n${paragraph * 4}')],
      ),
    );
    await tester.pumpWidget(harness(ChatSurface(conversation: turns)));
    await tester.pumpAndSettle();
    final body = find.byType(ChatBody);
    final controller = tester.widget<ChatBody>(body).controller!;
    final pointer = tester.getCenter(body);
    final mounted = HashSet<Element>.identity();
    final timings = <int>[];
    var framesWithMounts = 0;
    var maxMounted = 0;
    var maxRetained = 0;
    for (var cycle = 0; cycle < 5; cycle++) {
      for (final direction in [-1, 1]) {
        for (var frame = 0; frame < 6; frame++) {
          final watch = Stopwatch()..start();
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: pointer,
              scrollDelta: Offset(0, direction * 600),
            ),
          );
          await tester.pump(const Duration(milliseconds: 16));
          watch.stop();
          timings.add(watch.elapsedMicroseconds);
          final current = find.byType(ChatMarkdown).evaluate().toList();
          if (current.any((element) => !mounted.contains(element))) {
            framesWithMounts++;
          }
          mounted.addAll(current);
          if (current.length > maxMounted) maxMounted = current.length;
          final retained = find
              .byType(ChatMarkdown, skipOffstage: false)
              .evaluate()
              .length;
          if (retained > maxRetained) maxRetained = retained;
        }
      }
    }
    timings.sort();
    final result = {
      'frames': timings.length,
      'median_ms': timings[timings.length ~/ 2] / 1000,
      'p95_ms': timings[(timings.length * .95).floor()] / 1000,
      'max_ms': timings.last / 1000,
      'markdown_mounts': mounted.length,
      'frames_with_mounts': framesWithMounts,
      'max_visible_markdown': maxMounted,
      'max_retained_markdown': maxRetained,
    };
    // Mount counts observe elements when they enter the visible region;
    // offscreen preloads are counted only if they are subsequently displayed.
    // This measures debug UI work, not native Release raster time or FPS.
    // ignore: avoid_print
    print(jsonEncode(result));
    const output = String.fromEnvironment('DWO_CHAT_SCROLL_RESULT');
    if (output.isNotEmpty) {
      await tester.runAsync(
        () => File(output).writeAsString(jsonEncode(result)),
      );
    }
    expect(
      mounted.length,
      lessThanOrEqualTo(20),
      reason: 'Reversing across the same history must reuse nearby Markdown',
    );
    expect(
      maxRetained,
      lessThan(12),
      reason: 'Retaining nearby rows must stay bounded',
    );
    expect(controller.position.extentAfter, closeTo(0, 1));
    expect(tester.takeException(), isNull);
  });
}
