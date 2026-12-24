@Tags(['golden'])
library;

import 'dart:io';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/image_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
    for (final (family, variant) in const [
      ('KaTeX_Main', 'Regular'),
      ('KaTeX_Math', 'Italic'),
    ]) {
      final loader = FontLoader('packages/flutter_math_fork/$family')
        ..addFont(
          rootBundle.load(
            'packages/flutter_math_fork/lib/katex_fonts/fonts/$family-$variant.ttf',
          ),
        );
      await loader.load();
    }
  });
  for (final brightness in Brightness.values) {
    testWidgets('chat work details ${brightness.name}', (tester) async {
      tester.view.physicalSize = const Size(960, 1360);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const command =
          'pwsh -NoProfile -Command "flutter test '
          'test/chat_thought_motion_test.dart test/chat_initial_tail_test.dart '
          'test/chat_interactions_test.dart --reporter expanded"';
      final pixels = bitmapFixture(280, 140);
      // A deterministic gradient makes the thumbnail's aspect ratio visible.
      for (var y = 0; y < 140; y++) {
        for (var x = 0; x < 280; x++) {
          final offset = 54 + (y * 280 + x) * 3;
          pixels[offset] = 120 + x * 100 ~/ 280;
          pixels[offset + 1] = 90 + y * 120 ~/ 140;
          pixels[offset + 2] = 40 + x * 90 ~/ 280;
        }
      }
      final imageDirectory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('dwo-chat-details-'),
      );
      if (imageDirectory == null) fail('Missing image fixture directory');
      addTearDown(() => imageDirectory.deleteSync(recursive: true));
      final imageFile = File(
        '${imageDirectory.path}${Platform.pathSeparator}preview.bmp',
      );
      await tester.runAsync(() => imageFile.writeAsBytes(pixels));
      final conversation = [
        ShellChatTurn(
          question: '优化聊天的滚动、文件编辑和复制体验。',
          completed: false,
          blocks: [
            const ShellChatToolGroup([
              ShellChatEdit(
                path: r'C:\work\dwo_desktop\lib\features\shell\widget\chat_body.dart',
                diff: [
                  ShellChatDiffLine(ShellChatDiffKind.added, '  followTail();'),
                  ShellChatDiffLine(
                    ShellChatDiffKind.removed,
                    '  jumpToTop();',
                  ),
                ],
              ),
            ]),
            const ShellChatToolGroup([
              ShellChatRead(
                r'C:\work\dwo_desktop\lib\features\shell\widget\chat_body.dart',
              ),
            ]),
            const ShellChatToolGroup([
              ShellChatTerminalRef(terminalId: 'terminal-12', command: command),
            ]),
            ShellChatToolGroup([
              ShellChatRead(imageFile.path, mimeType: 'image/bmp'),
            ]),
            const ShellChatToolGroup([
              ShellChatPlan(updating: true, creating: true),
            ]),
            const ShellChatToolGroup([
              ShellChatActivity(title: '模型向你提问', category: '提问'),
            ]),
            const ShellChatToolGroup([
              ShellChatActivity(title: '模型分配了子会话', category: '分配子会话'),
            ]),
            const ShellChatParagraph('文件修改可以悬浮查看，点击文件名在资源管理器里定位。'),
            const ShellChatToolGroup([
              ShellChatEdit(
                path: r'C:\work\dwo_desktop\lib\features\shell\widget\chat_markdown.dart',
                diff: [
                  ShellChatDiffLine(
                    ShellChatDiffKind.context,
                    'Widget build(BuildContext context) {',
                  ),
                  ShellChatDiffLine(
                    ShellChatDiffKind.removed,
                    '  return MarkdownBody(data: source);',
                  ),
                  ShellChatDiffLine(
                    ShellChatDiffKind.added,
                    '  return GptMarkdown(source);',
                  ),
                  ShellChatDiffLine(ShellChatDiffKind.context, '}'),
                ],
              ),
            ]),
            ShellChatToolGroup([
              const ShellChatRead('lib/features/shell/widget/chat_body.dart'),
              ShellChatThink(
                body: List.generate(
                  24,
                  (i) => '第 $i 步：验证思考的真实高度与窗口高度，按固定速度消费新内容。',
                ).join('\n'),
                running: true,
              ),
              const ShellChatRun(
                command: 'flutter test test/chat_thought_motion_test.dart',
                running: true,
              ),
            ]),
            const ShellChatParagraph(
              '代码与公式可以单独复制：\n\n```dart\n'
              '  final offset = pixels + speed * seconds;\n'
              '  scroll.jumpTo(offset);\n```\n\n'
              r'行内 `source` 可以正常选择；公式 $v = \frac{\Delta x}{\Delta t}$。',
            ),
          ],
        ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: guiFixtureOverrides,
          child: RepaintBoundary(
            key: const ValueKey('chat-details-preview'),
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: dwoMaterialTheme(brightness),
              builder: (context, child) => Material(child: child),
              home: Builder(
                builder: (context) => ColoredBox(
                  color: context.dwo.surface,
                  child: ChatBody(conversation: conversation),
                ),
              ),
            ),
          ),
        ),
      );
      // This fixture intentionally contains running tool spinners. Waiting
      // for global quiescence would never finish; advance a deterministic
      // frame instead.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('已编辑').last);
      // Let the drawer reach its final height before tapping the next row.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final imageRow = find
          .ancestor(of: find.text('preview.bmp'), matching: find.byType(Row))
          .first;
      await tester.tap(
        find.descendant(of: imageRow, matching: find.text('读取')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      for (var frame = 0; frame < 30; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (tester.widget<RawImage>(find.byType(RawImage)).image != null) {
          break;
        }
      }
      await tester.pump();
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('chat-details-preview')),
        matchesGoldenFile('goldens/chat_work_details_${brightness.name}.png'),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.text('terminal-12')));
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text(command, findRichText: true), findsOneWidget);
      await expectLater(
        find.byKey(const ValueKey('chat-details-preview')),
        matchesGoldenFile(
          'goldens/chat_work_details_hover_${brightness.name}.png',
        ),
      );
      await mouse.removePointer();
    });
  }
}
