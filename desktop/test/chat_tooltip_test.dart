import 'package:dwo_desktop/design/tokens/dwo_colors.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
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

  testWidgets(
    'path tooltip appears above the hovered point rather than row center',
    (tester) async {
      const path = 'lib/daemon/daemon_settings.dart';
      await tester.pumpWidget(
        harness(
          const Center(
            child: SizedBox(
              width: 760,
              height: 300,
              child: ChatBody(
                conversation: [
                  ShellChatTurn(
                    blocks: [
                      ShellChatToolGroup([ShellChatRead(path)]),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final target = tester.getRect(find.text('daemon_settings.dart'));
      final pointer = Offset(target.left + 230, target.center.dy);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(pointer);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump(const Duration(milliseconds: 200));
      final hint = tester.getRect(find.text(path, findRichText: true));
      expect(hint.bottom, lessThan(pointer.dy));
      expect(hint.center.dx, closeTo(pointer.dx, 20));
      await mouse.removePointer();
      await tester.pump(const Duration(seconds: 1));
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'terminal IDs and full path/command hints in ${brightness.name}',
      (tester) async {
        final command =
            'pwsh -Command "${'long argument ' * 30}"\nsecond command';
        const path = r'C:\work\repo\lib\features\shell\chat_body.dart';
        await tester.pumpWidget(
          harness(
            ChatBody(
              conversation: [
                ShellChatTurn(
                  blocks: [
                    ShellChatToolGroup([
                      ShellChatTerminalRef(
                        terminalId: 'terminal-12',
                        command: command,
                      ),
                    ]),
                    const ShellChatToolGroup([ShellChatRead(path)]),
                  ],
                ),
              ],
            ),
            brightness: brightness,
          ),
        );
        expect(find.text('terminal-12'), findsOneWidget);
        expect(find.text(command, findRichText: true), findsNothing);
        expect(find.text('chat_body.dart'), findsOneWidget);
        expect(find.text(path, findRichText: true), findsNothing);
        final originalRow = tester.getRect(find.text('terminal-12'));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        final colors = brightness == Brightness.dark
            ? DwoColors.dark
            : DwoColors.light;
        for (final (target, message) in [
          ('terminal-12', command),
          ('chat_body.dart', path),
        ]) {
          await mouse.moveTo(tester.getCenter(find.text(target)));
          await tester.pump(const Duration(milliseconds: 450));
          await tester.pump(const Duration(milliseconds: 200));
          final hint = find.text(message, findRichText: true);
          expect(hint, findsOneWidget);
          expect(tester.getSize(hint).width, lessThanOrEqualTo(536));
          final tooltip = tester.widget<Tooltip>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is Tooltip &&
                  (widget.message ?? widget.richMessage?.toPlainText()) ==
                      message,
            ),
          );
          expect((tooltip.decoration! as BoxDecoration).color, colors.menu);
          expect(tooltip.textStyle!.color, colors.textPrimary);
          if (message == command) {
            expect(tooltip.richMessage, isNotNull);
            expect(
              tester.getSize(hint).height,
              greaterThan(tooltip.textStyle!.fontSize! * 2),
            );
            expect(tester.getRect(find.text('terminal-12')), originalRow);
          }
          await mouse.moveTo(Offset.zero);
          await tester.pump(const Duration(milliseconds: 500));
        }
        await mouse.removePointer();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
