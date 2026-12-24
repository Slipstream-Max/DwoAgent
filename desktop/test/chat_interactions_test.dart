import 'package:dwo_desktop/design/components/dwo_step_spinner.dart';
import 'package:dwo_desktop/features/shell/data/chat_file_opener.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_copy_button.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/composer_attachments.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

class _FileOpener extends ChatFileOpener {
  String? opened;
  @override
  Future<bool> open(String path, {String? directory}) async {
    opened = path;
    return true;
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  test('file URIs resolve relative edits against the session directory', () {
    expect(
      ChatFileOpener.resolve(r'lib\chat body.dart', directory: r'C:\work\repo'),
      Uri.parse('file:///C:/work/repo/lib/chat%20body.dart'),
    );
    expect(
      ChatFileOpener.resolve('src/main.rs', directory: '/work/repo'),
      Uri.parse('file:///work/repo/src/main.rs'),
    );
    expect(
      ChatFileOpener.resolve(r'C:\work\chat.dart'),
      Uri.parse('file:///C:/work/chat.dart'),
    );
    expect(
      ChatFileOpener.resolve(r'C:\work\chat.dart:115'),
      Uri.parse('file:///C:/work/chat.dart'),
    );
    expect(
      ChatFileOpener.resolve('/C:/work/chat.dart:115'),
      Uri.parse('file:///C:/work/chat.dart'),
    );
    expect(
      ChatFileOpener.resolve('file:///C:/work/chat.dart:115'),
      Uri.parse('file:///C:/work/chat.dart'),
    );
    expect(
      ChatFileOpener.resolve('src/main.rs:27', directory: r'C:\work\repo'),
      Uri.parse('file:///C:/work/repo/src/main.rs'),
    );
    expect(
      ChatFileOpener.resolve('file:///C:/work/chat.dart#L115'),
      Uri.parse('file:///C:/work/chat.dart'),
    );
    expect(ChatFileOpener.resolve('relative.dart'), isNull);
    expect(
      ChatFileOpener.resolve(
        'docs/quarterly%20report.pdf',
        directory: r'C:\work\repo',
      ),
      Uri.parse('file:///C:/work/repo/docs/quarterly%20report.pdf'),
    );
    expect(
      ChatFileOpener.resolve(
        'test/chat_presenter_test.dart',
        directory: r'\\?\C:\work\dwo\desktop',
      ),
      Uri.parse('file:///C:/work/dwo/desktop/test/chat_presenter_test.dart'),
    );
    expect(
      ChatFileOpener.resolve(r'\\?\C:\work\dwo\desktop\lib\main.dart:42'),
      Uri.parse('file:///C:/work/dwo/desktop/lib/main.dart'),
    );
    expect(
      ChatFileOpener.resolve(r'\\?\UNC\server\share\readme.md'),
      Uri.parse('file://server/share/readme.md'),
    );
  });

  testWidgets('Markdown source links ignore a trailing line number', (
    tester,
  ) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      harness(
        Center(
          child: ChatMarkdown(
            data: '[source](/C:/work/repo/lib/chat.dart:115)',
            onOpenLink: (uri) async => opened.add(uri),
          ),
        ),
      ),
    );
    final richText = find.byWidgetPredicate(
      (widget) =>
          widget is RichText && widget.text.toPlainText().contains('source'),
    );
    await tester.tapAt(tester.getCenter(richText));
    await tester.pump();

    expect(opened, [Uri.parse('file:///C:/work/repo/lib/chat.dart')]);
  });

  testWidgets('Markdown Windows drive links open the file without the line', (
    tester,
  ) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      harness(
        Center(
          child: ChatMarkdown(
            data: '[source](C:/work/repo/lib/chat.dart:115)',
            onOpenLink: (uri) async => opened.add(uri),
          ),
        ),
      ),
    );
    final richText = find.byWidgetPredicate(
      (widget) =>
          widget is RichText && widget.text.toPlainText().contains('source'),
    );
    await tester.tapAt(tester.getCenter(richText));
    await tester.pump();

    expect(opened, [Uri.parse('file:///C:/work/repo/lib/chat.dart')]);
  });

  testWidgets('Markdown links open web URLs and local files externally', (
    tester,
  ) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      harness(
        Center(
          child: ChatMarkdown(
            data: '[website](https://example.com/docs) and [report](docs/report.pdf)',
            directory: r'C:\work\repo',
            onOpenLink: (uri) async => opened.add(uri),
          ),
        ),
      ),
    );
    final richText = find.byWidgetPredicate(
      (widget) =>
          widget is RichText && widget.text.toPlainText().contains('website'),
    );
    expect(richText, findsOneWidget);
    final line = tester.getRect(richText);
    await tester.tapAt(line.topLeft + const Offset(24, 10));
    await tester.pump();
    await tester.tapAt(line.topLeft + Offset(line.width - 42, 10));
    await tester.pump();

    expect(opened, [
      Uri.parse('https://example.com/docs'),
      Uri.parse('file:///C:/work/repo/docs/report.pdf'),
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'edit row shows filename and counts; expanded filename opens file',
    (tester) async {
      const path = r'C:\work\repo\lib\features\shell\widget\chat_body.dart';
      final opener = _FileOpener();
      await tester.pumpWidget(
        harness(
          ProviderScope(
            overrides: [chatFileOpenerProvider.overrideWithValue(opener)],
            child: const ChatBody(
              conversation: [
                ShellChatTurn(
                  blocks: [
                    ShellChatToolGroup([
                      ShellChatEdit(
                        path: path,
                        diff: [
                          ShellChatDiffLine(
                            ShellChatDiffKind.added,
                            'new line',
                          ),
                          ShellChatDiffLine(
                            ShellChatDiffKind.added,
                            'second line',
                          ),
                          ShellChatDiffLine(
                            ShellChatDiffKind.removed,
                            'old line',
                          ),
                        ],
                      ),
                    ]),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('已编辑'), findsOneWidget);
      expect(find.text('chat_body.dart'), findsOneWidget);
      expect(find.text('+2'), findsOneWidget);
      expect(find.text('-1'), findsOneWidget);
      expect(find.text(path), findsNothing);
      await tester.tap(find.text('chat_body.dart'));
      await tester.pumpAndSettle();
      expect(
        opener.opened,
        isNull,
        reason: 'Collapsed row first reveals its changes',
      );
      expect(find.text('已编辑的文件'), findsOneWidget);
      expect(find.text('new line'), findsOneWidget);
      expect(find.byTooltip(path), findsOneWidget);
      final copy = find.byWidgetPredicate(
        (widget) => widget is ChatCopyButton && widget.label == '复制修改内容',
      );
      final header = find.ancestor(of: copy, matching: find.byType(Row)).first;
      expect(
        tester.getRect(copy).right,
        closeTo(tester.getRect(header).right, .1),
      );
      await tester.tap(find.text('chat_body.dart'));
      await tester.pump();
      expect(opener.opened, path);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('failed edit exposes no filename or path', (tester) async {
    await tester.pumpWidget(
      harness(
        const ChatBody(
          conversation: [
            ShellChatTurn(
              blocks: [
                ShellChatToolGroup([
                  ShellChatEdit(path: '/private/work/file.dart', failed: true),
                ]),
              ],
            ),
          ],
        ),
      ),
    );
    expect(find.text('编辑失败'), findsOneWidget);
    expect(find.textContaining('file.dart'), findsNothing);
    expect(find.text('+0'), findsNothing);
  });

  testWidgets('diff 行底色铺到框边，滑块旁不再漏白缝', (tester) async {
    await tester.pumpWidget(
      harness(
        const ChatBody(
          conversation: [
            ShellChatTurn(
              blocks: [
                ShellChatToolGroup([
                  ShellChatEdit(
                    path: r'C:\work\repo\lib\example.dart',
                    diff: [
                      ShellChatDiffLine(
                        ShellChatDiffKind.added,
                        'final value = 1;',
                        newLine: 1,
                      ),
                      ShellChatDiffLine(
                        ShellChatDiffKind.added,
                        'final other = 2;',
                        newLine: 2,
                      ),
                    ],
                  ),
                ]),
              ],
            ),
          ],
        ),
        brightness: Brightness.light,
      ),
    );
    await tester.tap(find.text('example.dart'));
    await tester.pumpAndSettle();

    final line = find.text('final value = 1;');
    expect(line, findsOneWidget);
    final row = find.ancestor(of: line, matching: find.byType(Container)).first;
    final viewport = find
        .ancestor(of: line, matching: find.byType(SingleChildScrollView))
        .first;
    // 行底色（含滑块让位）必须铺满滚动视窗的整宽；以前外面留了 12 的
    // 空档，亮色主题下会在滑块旁边漏出一条白缝。
    expect(
      tester.getRect(row).width,
      closeTo(tester.getRect(viewport).width, .1),
    );
    expect(
      tester.getRect(row).right,
      closeTo(tester.getRect(viewport).right, .1),
    );
  });

  testWidgets(
    'large terminal output stays lazy until opened and virtualizes visible lines',
    (tester) async {
      var loads = 0;
      final lines = List.generate(
        10000,
        (i) => ShellChatOutputLine('output line $i'),
      );
      await tester.pumpWidget(
        harness(
          ChatBody(
            conversation: [
              ShellChatTurn(
                blocks: [
                  ShellChatToolGroup([
                    ShellChatRun(
                      command: 'long-running process',
                      loadOutput: () {
                        loads++;
                        return lines;
                      },
                    ),
                  ]),
                ],
              ),
            ],
          ),
        ),
      );
      expect(loads, 0);
      expect(find.text('output line 9999'), findsNothing);
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '命令输出',
        ),
      );
      await tester.pumpAndSettle();
      expect(loads, greaterThan(0));
      expect(find.text(r'$'), findsNothing);
      // 展开输出默认贴底：先看到最新一行，而不是从头开始。
      expect(find.text('output line 9999'), findsOneWidget);
      expect(find.text('output line 0'), findsNothing);
      final rendered = find.byWidgetPredicate(
        (w) => w is Text && (w.data?.startsWith('output line ') ?? false),
      );
      expect(rendered.evaluate().length, lessThan(80));
      final outputList = find
          .ancestor(
            of: find.text('output line 9999'),
            matching: find.byType(ListView),
          )
          .first;
      final controller = tester.widget<ListView>(outputList).controller!;
      expect(
        controller.position.pixels,
        closeTo(controller.position.maxScrollExtent, 0.5),
      );
      // 仍然可以手动翻回顶部，虚拟化照旧。
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.text('output line 0'), findsOneWidget);
      expect(find.text('output line 9999'), findsNothing);
      expect(rendered.evaluate().length, lessThan(80));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'expanded terminal follows new output until the reader scrolls up',
    (tester) async {
      List<ShellChatOutputLine> lines(int count) => [
        for (var i = 0; i < count; i++) ShellChatOutputLine('stream line $i'),
      ];
      final output = ValueNotifier(lines(40));
      addTearDown(output.dispose);

      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: output,
            builder: (_, current, _) => ChatBody(
              conversation: [
                ShellChatTurn(
                  blocks: [
                    ShellChatToolGroup([
                      ShellChatRun(
                        command: 'stream',
                        output: current,
                        running: true,
                      ),
                    ]),
                  ],
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '命令输出',
        ),
      );
      await tester.pumpAndSettle();

      final outputList = find
          .ancestor(
            of: find.text('stream line 39'),
            matching: find.byType(ListView),
          )
          .first;
      final controller = tester.widget<ListView>(outputList).controller!;
      expect(
        controller.position.pixels,
        closeTo(controller.position.maxScrollExtent, 0.5),
      );

      // 贴着底时继续追加，自动跟到最新一行。
      output.value = lines(45);
      await tester.pumpAndSettle();
      expect(find.text('stream line 44'), findsOneWidget);
      expect(
        controller.position.pixels,
        closeTo(controller.position.maxScrollExtent, 0.5),
      );

      // 用户手动翻上去之后，再有新输出也不能把他拽回底部。
      controller.jumpTo(0);
      await tester.pump();
      output.value = lines(50);
      await tester.pumpAndSettle();
      expect(controller.position.pixels, 0);
      expect(find.text('stream line 0'), findsOneWidget);
      expect(find.text('stream line 49'), findsNothing);
    },
  );

  testWidgets(
    'three steers precede one work disclosure with nested collections',
    (tester) async {
      // The expanded process is tall: give the turn room instead of relying on
      // a short fold.
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        harness(
          const ChatBody(
            conversation: [
              ShellChatTurn(
                question: 'initial prompt',
                blocks: [
                  ShellChatToolGroup([
                    ShellChatThink(body: 'first thought'),
                    ShellChatRead('lib/a.dart'),
                  ]),
                  ShellChatParagraph('intermediate response'),
                  ShellChatUserMessage(id: 's1', text: 'steer 1'),
                  ShellChatToolGroup([
                    ShellChatThink(body: 'second thought'),
                    ShellChatRun(command: 'flutter test'),
                  ]),
                  ShellChatUserMessage(id: 's2', text: 'steer 2'),
                  ShellChatUserMessage(id: 's3', text: 'steer 3'),
                  ShellChatParagraph('final result'),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      // One turn, one 工作过程 row. Collapsed it stands below the steering
      // prompts (they stay readable) and above the closing answer; expanding
      // it opens the raw timeline with the steers back in place.
      final rows = <Finder>[
        find.text('initial prompt'),
        find.text('steer 1'),
        find.text('steer 2'),
        find.text('steer 3'),
        find.text('工作过程'),
        find.text('final result'),
      ];
      for (var i = 1; i < rows.length; i++) {
        expect(
          tester.getTopLeft(rows[i]).dy,
          greaterThan(tester.getTopLeft(rows[i - 1]).dy),
        );
      }
      expect(find.text('工作过程'), findsOneWidget);
      expect(find.text('intermediate response'), findsNothing);
      expect(find.text('first thought'), findsNothing);
      await tester.tap(find.text('工作过程'));
      await tester.pumpAndSettle();
      expect(find.text('intermediate response'), findsOneWidget);
      final firstGroup = find.textContaining('思考 1 次').first;
      await tester.ensureVisible(firstGroup);
      await tester.tap(firstGroup);
      await tester.pumpAndSettle();
      expect(find.text('a.dart'), findsOneWidget);
      expect(find.text('first thought'), findsNothing);
      await tester.tap(find.text('思考').first);
      await tester.pumpAndSettle();
      expect(find.text('first thought'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('code, LaTeX and final response buttons copy source', (
    tester,
  ) async {
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    const source =
        '答案：\n\n```dart\n  final a = 1;\n    print(a);\n```\n\n'
        r'$$\frac{a}{b}$$';
    await tester.pumpWidget(
      harness(
        const ChatBody(
          conversation: [
            ShellChatTurn(blocks: [ShellChatParagraph(source)]),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> copy(String label) async {
      final button = find.byWidgetPredicate(
        (w) => w is ChatCopyButton && w.label == label,
      );
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
    }

    await copy('复制代码');
    expect(clipboard, '  final a = 1;\n    print(a);');
    await copy('复制 LaTeX');
    expect(clipboard, r'\frac{a}{b}');
    final answerButton = find.byWidgetPredicate(
      (w) => w is ChatCopyButton && w.label == '复制回答',
    );
    final fade = find
        .ancestor(of: answerButton, matching: find.byType(AnimatedOpacity))
        .first;
    await tester.ensureVisible(answerButton);
    await tester.pumpAndSettle();
    expect(
      tester.widget<AnimatedOpacity>(fade).opacity,
      0,
      reason: 'Idle answers keep the row but hide the copy button',
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(ChatMarkdown)));
    await tester.pump();
    expect(tester.widget<AnimatedOpacity>(fade).opacity, 1);
    await copy('复制回答');
    expect(clipboard, source);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(tester.widget<AnimatedOpacity>(fade).opacity, 0);
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('hover reveals command copy without changing command or output', (
    tester,
  ) async {
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final command = '\$lines = "${'long argument ' * 30}"\nWrite-Output \$lines';
    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 420,
            child: ChatBody(
              conversation: [
                ShellChatTurn(
                  blocks: [
                    ShellChatToolGroup([
                      ShellChatRun(
                        command: command,
                        output: const [ShellChatOutputLine('command output')],
                      ),
                    ]),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final button = find.byWidgetPredicate(
      (w) => w is ChatCopyButton && w.label == '复制命令',
    );
    expect(button, findsNothing);
    expect(find.text('command output'), findsNothing);
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '命令输出',
      ),
    );
    await tester.pumpAndSettle();
    expect(button, findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    final commandRect = tester.getRect(find.text(command));
    await mouse.moveTo(commandRect.center);
    await tester.pump();
    expect(button, findsOneWidget);
    expect(
      tester.getRect(find.text(command)),
      commandRect,
      reason: 'Hover must not reflow the command',
    );
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(button, findsNothing);
    await mouse.moveTo(commandRect.center);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();
    expect(
      clipboard,
      command,
      reason: 'Copy full source, including hidden lines',
    );
    expect(tester.widget<Text>(find.text(command)).maxLines, 1);
    expect(find.text('command output'), findsOneWidget);
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('mouse selection copies code from its shaded block', (
    tester,
  ) async {
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      if (call.method == 'Clipboard.hasStrings') {
        return {'value': clipboard != null};
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    const code = 'final selectedCode = 42;';
    await tester.pumpWidget(
      harness(
        const Center(
          child: SizedBox(
            width: 600,
            child: ChatMarkdown(data: '```dart\n$code\n```'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.text(code));
    final mouse = await tester.startGesture(
      rect.centerLeft + const Offset(1, 0),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveTo(rect.centerRight - const Offset(1, 0));
    await mouse.up();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(clipboard, code);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'inline code participates in normal keyboard selection and copy',
    (tester) async {
      String? clipboard;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String;
        }
        if (call.method == 'Clipboard.hasStrings') {
          return {'value': clipboard != null};
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        harness(
          const Center(
            child: SizedBox(
              width: 600,
              child: ChatMarkdown(data: 'before `selected_code` after'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.textContaining('selected_code', findRichText: true),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(clipboard, 'before selected_code after');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('user message copy button copies only its text', (tester) async {
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      harness(
        const ChatBody(
          conversation: [
            ShellChatTurn(
              question: '为啥你不重新读取而是硬想',
              blocks: [ShellChatParagraph('answer')],
            ),
          ],
        ),
      ),
    );
    final bubble = find.text('为啥你不重新读取而是硬想');
    final button = find.byWidgetPredicate(
      (w) => w is ChatCopyButton && w.label == '复制消息',
    );
    final fade = find
        .ancestor(of: button, matching: find.byType(AnimatedOpacity))
        .first;
    expect(button, findsOneWidget);
    expect(
      tester.widget<AnimatedOpacity>(fade).opacity,
      0,
      reason: 'Idle messages keep the row but hide the button',
    );
    expect(
      tester.getRect(button).top,
      greaterThanOrEqualTo(tester.getRect(bubble).bottom),
    );
    final bubbleRight = tester
        .getRect(
          find.ancestor(of: bubble, matching: find.byType(Container)).first,
        )
        .right;
    expect(
      tester.getRect(button).right,
      closeTo(bubbleRight, .1),
      reason: 'The copy button hangs under the bubble, aligned right',
    );
    // Hovering reveals it without growing the turn.
    final rowTop = tester.getRect(bubble).top;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(bubble));
    await tester.pump();
    expect(tester.widget<AnimatedOpacity>(fade).opacity, 1);
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getRect(bubble).top, rowTop, reason: 'Hover must not reflow');
    await tester.tap(button);
    await tester.pump();
    expect(clipboard, '为啥你不重新读取而是硬想');
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('attachment-only user message has nothing to copy', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        const ChatBody(
          conversation: [
            ShellChatTurn(
              attachments: [
                ShellAttachment(
                  id: 'a1',
                  kind: ShellAttachmentKind.file,
                  name: 'notes.md',
                ),
              ],
              blocks: [ShellChatParagraph('answer')],
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('notes.md'), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is ChatCopyButton && w.label == '复制消息'),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('user message edit action forwards turn and message ids', (
    tester,
  ) async {
    String? editedTurn;
    String? editedMessage;
    String? editedText;
    var current = false;
    var later = -1;
    String? forkedTurn;
    String? forkedMessage;
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: const [
            ShellChatTurn(
              id: 'turn-1',
              questionId: 'message-1',
              question: '改一下这句',
              blocks: [ShellChatParagraph('answer')],
            ),
          ],
          onEditMessage:
              ({
                required turnId,
                required messageId,
                required text,
                required attachments,
                required isCurrentTurn,
                required laterTurnCount,
              }) async {
                editedTurn = turnId;
                editedMessage = messageId;
                editedText = text;
                current = isCurrentTurn;
                later = laterTurnCount;
              },
          onForkMessage: ({required turnId, required messageId}) async {
            forkedTurn = turnId;
            forkedMessage = messageId;
          },
        ),
      ),
    );
    final bubble = find.text('改一下这句');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(bubble));
    await tester.pump();
    final edit = find.byIcon(FLucideIcons.pencil);
    expect(edit, findsOneWidget);
    await tester.tap(edit);
    await tester.pump();
    expect(editedTurn, 'turn-1');
    expect(editedMessage, 'message-1');
    expect(editedText, '改一下这句');
    expect(current, isTrue);
    expect(later, 0);
    // The user bubble comes before the answer footer in the tree.
    final fork = find.byIcon(FLucideIcons.gitFork).first;
    expect(fork, findsOneWidget);
    await tester.tap(fork);
    await tester.pump();
    expect(forkedTurn, 'turn-1');
    expect(forkedMessage, 'message-1');
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('running turn can branch from its prompt but cannot edit', (
    tester,
  ) async {
    String? forkedMessage;
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: const [
            ShellChatTurn(
              id: 'turn-1',
              questionId: 'message-1',
              question: '还在跑',
              completed: false,
            ),
          ],
          onEditMessage: ({
            required turnId,
            required messageId,
            required text,
            required attachments,
            required isCurrentTurn,
            required laterTurnCount,
          }) async {},
          onForkMessage: ({required turnId, required messageId}) async {
            forkedMessage = messageId;
          },
        ),
      ),
    );
    final bubble = find.text('还在跑');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(bubble));
    await tester.pump();
    expect(find.byIcon(FLucideIcons.pencil), findsNothing);
    expect(find.byIcon(FLucideIcons.gitFork), findsOneWidget);
    await tester.tap(find.byIcon(FLucideIcons.gitFork));
    await tester.pump();
    expect(forkedMessage, 'message-1');
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('an active latest turn allows branching an earlier turn', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: const [
            ShellChatTurn(
              id: 'turn-1',
              questionId: 'message-1',
              question: '第一轮已经完成',
              blocks: [ShellChatParagraph('answer')],
            ),
            ShellChatTurn(
              id: 'turn-2',
              questionId: 'message-2',
              question: '第二轮还在跑',
              completed: false,
            ),
          ],
          onEditMessage: ({
            required turnId,
            required messageId,
            required text,
            required attachments,
            required isCurrentTurn,
            required laterTurnCount,
          }) async {},
          onForkMessage: ({required turnId, required messageId}) async {},
        ),
      ),
    );
    final bubble = find.text('第一轮已经完成');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(bubble));
    await tester.pump();
    expect(find.byIcon(FLucideIcons.pencil), findsNothing);
    expect(find.byIcon(FLucideIcons.gitFork), findsNWidgets(2));
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'running turn branches from a completed answer, not partial output',
    (tester) async {
      String? forkedMessage;
      await tester.pumpWidget(
        harness(
          ChatBody(
            conversation: const [
              ShellChatTurn(
                id: 'turn-1',
                questionId: 'prompt-1',
                question: '开始',
                completed: false,
                blocks: [
                  ShellChatParagraph('已完成的回答', id: 'answer-1'),
                  ShellChatUserMessage(id: 'prompt-2', text: '继续'),
                  ShellChatParagraph(
                    '正在生成的回答',
                    id: 'answer-2',
                    forkable: false,
                  ),
                ],
              ),
            ],
            onForkMessage: ({required turnId, required messageId}) async {
              forkedMessage = messageId;
            },
          ),
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.text('已完成的回答')));
      await tester.pump();
      expect(find.byIcon(FLucideIcons.gitFork), findsNWidgets(3));
      await tester.tap(find.byIcon(FLucideIcons.gitFork).at(1));
      await tester.pump();
      expect(forkedMessage, 'answer-1');
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('attachment-only prompts remain editable', (tester) async {
    var editedAttachments = 0;
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: const [
            ShellChatTurn(
              id: 'turn-1',
              questionId: 'message-1',
              question: '',
              attachments: [
                ShellAttachment(
                  id: 'attachment-1',
                  kind: ShellAttachmentKind.file,
                  name: 'note.txt',
                  path: r'C:\work\note.txt',
                ),
              ],
            ),
          ],
          onEditMessage:
              ({
                required turnId,
                required messageId,
                required text,
                required attachments,
                required isCurrentTurn,
                required laterTurnCount,
              }) async {
                editedAttachments = attachments.length;
              },
        ),
      ),
    );
    final bubble = find.byType(ComposerAttachmentStrip);
    expect(bubble, findsOneWidget);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(bubble));
    await tester.pump();
    final edit = find.byIcon(FLucideIcons.pencil);
    expect(edit, findsOneWidget);
    await tester.tap(edit);
    await tester.pump();
    expect(editedAttachments, 1);
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('every prompt gets its own prompt-level branch action', (
    tester,
  ) async {
    String? forkedMessage;
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: const [
            ShellChatTurn(
              id: 'turn-1',
              questionId: 'message-1',
              question: '第一句',
              blocks: [
                ShellChatUserMessage(id: 'message-2', text: '第二句 steer'),
                ShellChatParagraph('answer', id: 'answer-1'),
              ],
            ),
          ],
          onForkMessage: ({required turnId, required messageId}) async {
            forkedMessage = messageId;
          },
        ),
      ),
    );
    final steer = find.text('第二句 steer');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(steer));
    await tester.pump();
    final branches = find.byIcon(FLucideIcons.gitFork);
    expect(branches, findsNWidgets(3));
    await tester.tap(branches.at(1));
    await tester.pump();
    expect(forkedMessage, 'message-2');
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('completed answer footer branches from the answer message', (
    tester,
  ) async {
    String? forkedMessage;
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: const [
            ShellChatTurn(
              id: 'turn-1',
              questionId: 'message-1',
              question: '第一句',
              blocks: [
                ShellChatUserMessage(id: 'message-2', text: '第二句 steer'),
                ShellChatParagraph('answer', id: 'answer-1'),
              ],
            ),
          ],
          onForkMessage: ({required turnId, required messageId}) async {
            forkedMessage = messageId;
          },
        ),
      ),
    );
    final answer = find.text('answer');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(answer));
    await tester.pump();
    final branches = find.byIcon(FLucideIcons.gitFork);
    expect(branches, findsNWidgets(3));
    await tester.tap(branches.last);
    await tester.pump();
    expect(forkedMessage, 'answer-1');
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'background terminal notice stays visible outside collapsed work',
    (tester) async {
      await tester.pumpWidget(
        harness(
          ChatBody(
            conversation: const [
              ShellChatTurn(
                id: 'turn-bg',
                blocks: [
                  ShellChatNotice(
                    id: 'notification:background_terminal:term-1',
                    category: 'background_terminal_exited',
                    level: 'info',
                    turnId: 'turn-bg',
                    data: {
                      'terminalId': 'term-1',
                      'command': 'cargo test',
                      'status': 'completed',
                      'exitCode': 0,
                      'timedOut': false,
                    },
                  ),
                  ShellChatParagraph('构建已完成，继续处理下一步。', id: 'answer-bg'),
                ],
              ),
            ],
          ),
        ),
      );

      expect(find.text('后台终端已完成 cargo test'), findsOneWidget);
      expect(find.byIcon(FLucideIcons.squareTerminal), findsOneWidget);
      expect(find.text('工作过程'), findsNothing);
      expect(find.text('构建已完成，继续处理下一步。'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'terminal summary row expands into command + output, wait shows live target, and idle background terminal shows at bottom',
    (tester) async {
      const multilineCmd = 'cargo test --workspace \\\n  --no-fail-fast';
      await tester.pumpWidget(
        harness(
          const ChatBody(
            conversation: [
              ShellChatTurn(
                completed: false,
                blocks: [
                  ShellChatToolGroup([
                    ShellChatRun(
                      summary: 'Run full Rust test suite',
                      command: multilineCmd,
                      output: [ShellChatOutputLine('test result: running...')],
                      running: true,
                      foregroundRunning: false,
                    ),
                    ShellChatActivity(
                      title: '等待任务或会话',
                      category: '等待',
                      target: 'Run full Rust test suite',
                      detail: 'tasks: term-1',
                      running: true,
                    ),
                  ]),
                ],
              ),
            ],
          ),
        ),
      );

      // Detached background terminal folds into the group; active wait stays visible outside.
      expect(find.text('运行 1 条命令，等待 1 次'), findsOneWidget);
      expect(find.text('正在等待'), findsOneWidget);
      expect(find.byIcon(FLucideIcons.clock), findsOneWidget);
      expect(find.byType(DwoStepSpinner), findsNothing);
      expect(find.text('Run full Rust test suite'), findsOneWidget);
      expect(find.text(multilineCmd), findsNothing);
      expect(find.text('test result: running...'), findsNothing);

      // Expand the group to see the collapsed terminal summary row [squareTerminal + summary + ›].
      await tester.tap(find.text('运行 1 条命令，等待 1 次'));
      await tester.pumpAndSettle();
      expect(find.byIcon(FLucideIcons.squareTerminal), findsOneWidget);
      expect(find.text(multilineCmd), findsNothing);

      // The summary opens the first command line and the output.
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '命令输出',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(r'$'), findsNothing);
      expect(find.text(multilineCmd), findsOneWidget);
      expect(find.text('test result: running...'), findsOneWidget);
      expect(tester.widget<Text>(find.text(multilineCmd)).maxLines, 1);

      // Expanding the command keeps the output selectable.
      await tester.tap(find.text(multilineCmd));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.text(multilineCmd)).maxLines, isNull);
      expect(find.text(r'$'), findsNothing);
      expect(find.text('test result: running...'), findsOneWidget);
      expect(find.byTooltip('复制输出'), findsOneWidget);

      // Background tasks no longer clutter the bottom of ChatBody (they live in the top-right Overview capsule).
      await tester.pumpWidget(
        harness(
          const ChatBody(
            conversation: [
              ShellChatTurn(
                completed: true,
                blocks: [
                  ShellChatParagraph('后台编译中，完成后自动继续。', id: 'ans-1'),
                ],
                backgroundRuns: [
                  ShellChatRun(
                    terminalId: 'bg-1',
                    summary: 'Build release binary',
                    command: 'cargo build --release',
                    output: [ShellChatOutputLine('Compiling dwo-agent v0.1.0')],
                    running: true,
                    foregroundRunning: false,
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(find.text('后台终端运行中 Build release binary'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'user prompt bubbles are selectable and keep inline session chips clickable',
    (tester) async {
      String? openedSessionId;
      await tester.pumpWidget(
        harness(
          ChatBody(
            onOpenSession: (id) async {
              openedSessionId = id;
            },
            conversation: const [
              ShellChatTurn(
                question: '请帮我检查这段日志并对比',
                completed: true,
                blocks: [
                  ShellChatUserMessage(
                    id: 'steer-1',
                    text:
                        '再看看 <session_reference id="sess-42" title="发布排查" /> 的结论',
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pump();

      final plainPrompt = find.text('请帮我检查这段日志并对比');
      expect(plainPrompt, findsOneWidget);
      expect(
        find.ancestor(of: plainPrompt, matching: find.byType(SelectionArea)),
        findsOneWidget,
      );

      final chipLabel = find.text('发布排查');
      expect(chipLabel, findsOneWidget);
      expect(
        find.ancestor(of: chipLabel, matching: find.byType(SelectionArea)),
        findsOneWidget,
      );
      await tester.tap(chipLabel);
      await tester.pump();
      expect(openedSessionId, 'sess-42');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
