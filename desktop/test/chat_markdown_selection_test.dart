import 'dart:ui' as ui;

import 'package:dwo_desktop/design/tokens/dwo_colors.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

void main() {
  setUpAll(loadDwoFonts);

  // 行内代码的底色画在选中高亮上面（`RenderParagraph.paint` 先画高亮、
  // 再让 `TextPainter` 画文字与 `backgroundColor`），一旦底色不透明，
  // 选中时这一小段就完全没有反应。这条用例直接在像素上盯着它。
  for (final brightness in Brightness.values) {
    testWidgets(
      'inline code keeps the selection highlight visible: ${brightness.name}',
      (tester) async {
        const captureKey = ValueKey('markdown selection capture');
        await tester.pumpWidget(
          harness(
            Center(
              child: RepaintBoundary(
                key: captureKey,
                child: ColoredBox(
                  color: brightness == Brightness.dark
                      ? DwoColors.dark.surface
                      : DwoColors.light.surface,
                  child: const SizedBox(
                    width: 600,
                    child: ChatMarkdown(data: 'before `selected_code` after'),
                  ),
                ),
              ),
            ),
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();

        final paragraphFinder = find.byWidgetPredicate(
          (w) =>
              w is RichText && w.text.toPlainText().contains('selected_code'),
        );
        final paragraph = tester.renderObject<RenderParagraph>(paragraphFinder);
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(captureKey),
        );
        final start = paragraph.text.toPlainText().indexOf('selected_code');
        final chip = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: start, extentOffset: start + 13),
            )
            .first
            .toRect();
        final chipRect = Rect.fromPoints(
          paragraph.localToGlobal(chip.topLeft, ancestor: boundary),
          paragraph.localToGlobal(chip.bottomRight, ancestor: boundary),
        );

        /// 代码块底色：取框内出现次数最多的颜色，避开字形本身。
        Future<int> chipBackground() async {
          final bytes = (await tester.runAsync(() async {
            final image = await boundary.toImage();
            try {
              return (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!.buffer.asUint8List();
            } finally {
              image.dispose();
            }
          }))!;
          final width = boundary.size.width.toInt();
          final counts = <int, int>{};
          for (
            var y = chipRect.top.ceil() + 1;
            y < chipRect.bottom.floor() - 1;
            y++
          ) {
            for (
              var x = chipRect.left.ceil() + 1;
              x < chipRect.right.floor() - 1;
              x++
            ) {
              final offset = (y * width + x) * 4;
              final rgb =
                  bytes[offset] << 16 |
                  bytes[offset + 1] << 8 |
                  bytes[offset + 2];
              counts.update(rgb, (value) => value + 1, ifAbsent: () => 1);
            }
          }
          return counts.entries
              .reduce((a, b) => a.value >= b.value ? a : b)
              .key;
        }

        final idle = await chipBackground();

        await tester.tap(paragraphFinder);
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();

        final selected = await chipBackground();
        expect(tester.takeException(), isNull);
        expect(selected, isNot(idle), reason: '行内代码选中后底色必须变化，否则高亮被不透明底色盖住了');

        int channel(int rgb, int shift) => (rgb >> shift) & 0xFF;
        final delta =
            (channel(selected, 16) - channel(idle, 16)).abs() +
            (channel(selected, 8) - channel(idle, 8)).abs() +
            (channel(selected, 0) - channel(idle, 0)).abs();
        expect(delta, greaterThan(24), reason: '选中色要真的透出来，而不是只差一点抗锯齿');
      },
    );
  }
}
