import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/data/workspace_opener.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';
import 'support/scripted_repository.dart';

class _WorkspaceOpener extends WorkspaceOpener {
  String? revealed;
  final opened = <String>[];

  @override
  Future<void> open(String path) async => opened.add(path);

  @override
  Future<void> reveal(String path) async {
    revealed = path;
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets(
    'latest turn reviews changed files and hover shows every edit diff',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const turn = ShellChatTurn(
        id: 'turn-changes',
        question: 'please change the files',
        blocks: [
          ShellChatToolGroup([
            ShellChatEdit(
              path: 'lib/a.dart',
              diff: [
                ShellChatDiffLine(ShellChatDiffKind.removed, 'old-alpha'),
                ShellChatDiffLine(ShellChatDiffKind.added, 'alpha'),
              ],
            ),
            ShellChatEdit(
              path: 'lib/a.dart',
              diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'beta')],
            ),
            ShellChatEdit(
              path: 'lib/b.dart',
              diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'gamma')],
            ),
          ]),
          ShellChatParagraph('done'),
        ],
      );

      await tester.pumpWidget(
        harness(
          SizedBox(
            width: 900,
            height: 700,
            child: ChatBody(conversation: const [turn]),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('本轮修改 2 个文件'), findsOneWidget);
      // The prefix and file name have independent truncation and tap targets.
      expect(find.text('lib/'), findsNWidgets(2));
      expect(find.text('a.dart'), findsOneWidget);
      expect(find.text('b.dart'), findsOneWidget);
      expect(find.text('lib/a.dart'), findsNothing);
      expect(find.text('lib/b.dart'), findsNothing);
      expect(find.text('×2'), findsOneWidget);
      expect(find.text('beta'), findsNothing);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(
        tester.getCenter(
          find.byKey(const ValueKey('turn-change-row:lib/a.dart')),
        ),
      );
      final preview = find.byKey(
        const ValueKey('turn-change-preview:lib/a.dart'),
      );
      await tester.pump();
      expect(preview, findsNothing);
      await tester.pump(const Duration(milliseconds: 400));
      expect(preview, findsNothing);
      await tester.pump(const Duration(milliseconds: 100));

      expect(preview, findsOneWidget);
      expect(find.text('old-alpha'), findsOneWidget);
      expect(find.text('alpha'), findsOneWidget);
      expect(find.text('beta'), findsOneWidget);
    },
  );

  testWidgets('hover preview stays open while moving into it to scroll', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const turn = ShellChatTurn(
      id: 'hover-preview',
      blocks: [
        ShellChatToolGroup([
          ShellChatEdit(
            path: 'lib/a.dart',
            diff: [
              ShellChatDiffLine(ShellChatDiffKind.added, 'alpha 1'),
              ShellChatDiffLine(ShellChatDiffKind.added, 'alpha 2'),
              ShellChatDiffLine(ShellChatDiffKind.added, 'alpha 3'),
            ],
          ),
          ShellChatEdit(
            path: 'lib/b.dart',
            diff: [
              ShellChatDiffLine(ShellChatDiffKind.added, 'beta 1'),
              ShellChatDiffLine(ShellChatDiffKind.added, 'beta 2'),
              ShellChatDiffLine(ShellChatDiffKind.added, 'beta 3'),
            ],
          ),
          ShellChatEdit(
            path: 'lib/c.dart',
            diff: [
              ShellChatDiffLine(ShellChatDiffKind.added, 'gamma 1'),
              ShellChatDiffLine(ShellChatDiffKind.added, 'gamma 2'),
              ShellChatDiffLine(ShellChatDiffKind.added, 'gamma 3'),
            ],
          ),
        ]),
      ],
    );

    await tester.pumpWidget(
      harness(
        SizedBox(
          width: 900,
          height: 700,
          child: ChatBody(conversation: const [turn]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    final row = find.byKey(const ValueKey('turn-change-row:lib/c.dart'));
    await mouse.moveTo(tester.getCenter(row));
    final preview = find.byKey(
      const ValueKey('turn-change-preview:lib/c.dart'),
    );
    await tester.pump();
    expect(preview, findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    expect(preview, findsOneWidget);

    // Move slowly through the gap/rows above the hovered row. The preview must
    // survive until the pointer reaches the panel.
    final start = tester.getCenter(row);
    final target = tester.getCenter(preview);
    for (var step = 1; step <= 8; step++) {
      await mouse.moveTo(Offset.lerp(start, target, step / 8)!);
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(preview, findsOneWidget);

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(preview),
        scrollDelta: const Offset(0, 36),
      ),
    );
    await tester.pump();
    expect(preview, findsOneWidget);
  });

  testWidgets('changed files appear only after the turn and its answer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const blocks = <ShellChatBlock>[
      ShellChatToolGroup([
        ShellChatEdit(
          path: 'lib/a.dart',
          diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'alpha')],
        ),
        ShellChatEdit(
          path: 'lib/b.dart',
          diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'beta')],
        ),
      ]),
      ShellChatParagraph('final answer'),
    ];
    const runningTurn = ShellChatTurn(
      id: 'completed-card',
      question: 'please change the files',
      blocks: blocks,
      completed: false,
    );
    const completedTurn = ShellChatTurn(
      id: 'completed-card',
      question: 'please change the files',
      blocks: blocks,
    );

    await tester.pumpWidget(
      harness(
        SizedBox(
          width: 900,
          height: 700,
          child: ChatBody(conversation: const [runningTurn]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('final answer'), findsOneWidget);
    expect(find.text('本轮修改 2 个文件'), findsNothing);

    await tester.pumpWidget(
      harness(
        SizedBox(
          width: 900,
          height: 700,
          child: ChatBody(conversation: const [completedTurn]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('final answer'), findsOneWidget);
    final card = find.byKey(const ValueKey('turn-changes:completed-card'));
    expect(card, findsOneWidget);
    expect(
      tester.getTopLeft(find.text('final answer')).dy,
      lessThan(tester.getTopLeft(card).dy),
    );
  });

  testWidgets(
    'a single file after the answer highlights while its diff is open',
    (tester) async {
      const turn = ShellChatTurn(
        id: 'one',
        question: 'Update the parser',
        blocks: [
          ShellChatToolGroup([
            ShellChatEdit(
              path: 'lib/parser.dart',
              diff: [
                ShellChatDiffLine(ShellChatDiffKind.removed, 'old();'),
                ShellChatDiffLine(ShellChatDiffKind.added, 'parse();'),
              ],
            ),
          ]),
          ShellChatParagraph('Parser updated'),
        ],
      );
      await tester.pumpWidget(harness(ChatBody(conversation: const [turn])));
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('turn-change-row:lib/parser.dart'));
      final preview = find.byKey(
        const ValueKey('turn-change-preview:lib/parser.dart'),
      );
      final surface = find
          .descendant(of: row, matching: find.byType(Material))
          .first;
      final theme = tester.element(row).dwo;
      expect(find.text('本轮修改 1 个文件'), findsOneWidget);
      expect(
        tester.getTopLeft(row).dy,
        greaterThan(tester.getBottomLeft(find.text('Parser updated')).dy),
      );
      final rect = tester.getRect(surface);
      expect(rect.height, 28);
      expect(tester.widget<Material>(surface).color, Colors.transparent);

      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(preview, findsOneWidget);
      expect(tester.getRect(surface), rect);
      expect(
        tester.widget<Material>(surface).borderRadius,
        BorderRadius.circular(8),
      );
      expect(
        tester.widget<Material>(surface).color,
        Color.alphaBlend(theme.glassTrack, theme.chatCodeSurface),
      );
      final label = find.descendant(
        of: row,
        matching: find.text('parser.dart'),
      );
      expect(tester.widget<Text>(label).style?.color, theme.textPrimary);
      final close = find.byKey(const ValueKey('turn-change-preview-close'));
      final count = find.descendant(of: preview, matching: find.text('-1'));
      expect(
        tester.getTopRight(count).dx,
        lessThan(tester.getTopLeft(close).dx),
      );
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(preview, findsNothing);
      expect(tester.widget<Material>(surface).color, Colors.transparent);
    },
  );

  testWidgets('each finished turn keeps its own review card', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const oldTurn = ShellChatTurn(
      id: 'old',
      question: 'first prompt',
      blocks: [
        ShellChatToolGroup([
          ShellChatEdit(
            path: 'old_a.dart',
            diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'old a')],
          ),
          ShellChatEdit(
            path: 'old_b.dart',
            diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'old b')],
          ),
        ]),
        ShellChatParagraph('old answer'),
      ],
    );
    const currentTurn = ShellChatTurn(
      id: 'current',
      question: 'a follow-up',
      blocks: [
        ShellChatToolGroup([
          ShellChatEdit(
            path: 'new_a.dart',
            diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'new a')],
          ),
          ShellChatEdit(
            path: 'new_b.dart',
            diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'new b')],
          ),
        ]),
        ShellChatParagraph('new answer'),
      ],
    );

    await tester.pumpWidget(
      harness(
        SizedBox(
          width: 900,
          height: 700,
          child: ChatBody(conversation: const [oldTurn, currentTurn]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('turn-changes:old')), findsOneWidget);
    expect(find.byKey(const ValueKey('turn-changes:current')), findsOneWidget);
    expect(find.text('本轮修改 2 个文件'), findsNWidgets(2));
  });

  testWidgets('shows five files and expands the rest', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final turn = ShellChatTurn(
      id: 'many',
      blocks: [
        ShellChatToolGroup([
          for (var i = 0; i < 7; i++)
            ShellChatEdit(
              path: 'lib/f$i.dart',
              diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'line $i')],
            ),
        ]),
      ],
    );

    await tester.pumpWidget(
      harness(
        SizedBox(
          width: 900,
          height: 700,
          child: ChatBody(conversation: [turn]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('本轮修改 7 个文件'), findsOneWidget);
    for (var i = 0; i < 5; i++) {
      expect(
        find.byKey(ValueKey('turn-change-row:lib/f$i.dart')),
        findsOneWidget,
      );
    }
    expect(
      find.byKey(const ValueKey('turn-change-row:lib/f5.dart')),
      findsNothing,
    );
    final more = find.byKey(const ValueKey('turn-changes-show-more:many'));
    await tester.ensureVisible(more);
    expect(find.text('再显示 2 个文件'), findsOneWidget);
    await tester.tap(more);
    await tester.pumpAndSettle();

    for (var i = 0; i < 7; i++) {
      expect(
        find.byKey(ValueKey('turn-change-row:lib/f$i.dart')),
        findsOneWidget,
      );
    }
    expect(find.text('再显示 2 个文件'), findsNothing);
  });

  testWidgets('clicking a filename reveals it in the file browser', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const path = r'C:\work\repo\lib\a.dart';
    const turn = ShellChatTurn(
      id: 'open',
      blocks: [
        ShellChatToolGroup([
          ShellChatEdit(
            path: path,
            diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'alpha')],
          ),
          ShellChatEdit(
            path: r'C:\work\repo\lib\b.dart',
            diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'beta')],
          ),
        ]),
      ],
    );
    final opener = _WorkspaceOpener();

    await tester.pumpWidget(
      harness(
        ProviderScope(
          overrides: [
            daemonConnectionProvider.overrideWithValue(
              scriptedRepository({}, local: true).connection,
            ),
            workspaceOpenerProvider.overrideWithValue(opener),
          ],
          child: SizedBox(
            width: 900,
            height: 700,
            child: ChatBody(conversation: const [turn]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // With no cwd, absolute file locations remain discoverable.
    expect(find.byKey(const ValueKey('turn-changes-folder')), findsNothing);
    expect(find.text('a.dart'), findsOneWidget);
    expect(find.text('b.dart'), findsOneWidget);
    expect(find.text(path), findsNothing);
    expect(find.text(r'C:\work\repo\lib\b.dart'), findsNothing);
    final tooltip = tester.widget<Tooltip>(
      find.descendant(
        of: find.byKey(
          const ValueKey('turn-change-row:C:\\work\\repo\\lib\\a.dart'),
        ),
        matching: find.byType(Tooltip),
      ),
    );
    expect(tooltip.message, path);

    await tester.tap(
      find.byKey(
        const ValueKey('turn-change-open:C:\\work\\repo\\lib\\a.dart'),
      ),
    );
    await tester.pumpAndSettle();
    expect(opener.revealed, path);
  });

  const folder = ValueKey('turn-changes-folder');
  const location = ValueKey('turn-changes-location');
  const openFolder = ValueKey('turn-changes-open-folder');
  const file = r'C:\work\dwo\lib\main.dart';
  const turn = ShellChatTurn(
    id: 'workspace',
    blocks: [
      ShellChatToolGroup([
        ShellChatEdit(
          path: file,
          diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'hello')],
        ),
      ]),
      ShellChatParagraph('done'),
    ],
  );

  Future<_WorkspaceOpener> pumpWorkspace(
    WidgetTester tester, {
    required String cwd,
    bool local = true,
  }) async {
    final opener = _WorkspaceOpener();
    await tester.pumpWidget(
      harness(
        ProviderScope(
          overrides: [
            activeSessionCwdProvider.overrideWithValue(cwd),
            daemonConnectionProvider.overrideWithValue(
              scriptedRepository({}, local: local).connection,
            ),
            workspaceOpenerProvider.overrideWithValue(opener),
          ],
          child: ChatBody(conversation: const [turn]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return opener;
  }

  testWidgets(
    'folder tile and action use the session cwd; name stays regular',
    (tester) async {
      final opener = await pumpWorkspace(tester, cwd: r'\\?\C:\work\dwo');
      expect(find.text(r'C:\work\'), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('dwo')).style!.fontWeight,
        FontWeight.w400,
      );
      expect(find.text(r'lib\'), findsOneWidget);
      await tester.tap(find.byKey(folder));
      await tester.tap(find.byKey(openFolder));
      expect(opener.opened, [r'C:\work\dwo', r'C:\work\dwo']);
      await tester.tap(find.text('main.dart'));
      expect(opener.revealed, file);
      await tester.tap(find.text(r'lib\'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('turn-change-preview:$file')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'managed session opens its actual directory, not an edit parent',
    (tester) async {
      const path = r'C:\profile\runtime\workspaces\session-123';
      final opener = await pumpWorkspace(tester, cwd: path);
      await tester.tap(find.byKey(folder));
      expect(opener.opened, [path]);
      expect(find.text(r'C:\work\dwo\lib\'), findsOneWidget);
    },
  );

  testWidgets(
    'a provisional profile-relative cwd cannot open from the desktop cwd',
    (tester) async {
      await pumpWorkspace(tester, cwd: 'runtime/workspaces/session-123');
      expect(find.byKey(folder), findsNothing);
      expect(find.byKey(openFolder), findsNothing);
    },
  );

  testWidgets('remote paths copy and review without accessing local files', (
    tester,
  ) async {
    const path = r'C:\work\dwo';
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final opener = await pumpWorkspace(tester, cwd: path, local: false);
    expect(find.text('远程'), findsOneWidget);
    expect(find.byKey(folder), findsNothing);
    expect(find.byKey(openFolder), findsNothing);
    await tester.tap(find.byKey(location), buttons: kSecondaryMouseButton);
    await tester.pump();
    expect(copied, path);
    await tester.tap(find.text('main.dart'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('turn-change-preview:$file')),
      findsOneWidget,
    );
    expect(opener.opened, isEmpty);
    expect(opener.revealed, isNull);
  });
}
