import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_session_capsule.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

const _tab = ShellTab(
  id: 'tab-plan',
  kind: ShellTabKind.session,
  title: '优化登录体验',
  sessionId: 'session-plan',
);

class _PlanShell extends ShellController {
  _PlanShell() : super(fixtureMode: true);

  @override
  ShellState build() =>
      super.build().copyWith(tabs: const [_tab], activeTabId: _tab.id);
}

const _entries = [
  {'content': '核对登录入口', 'status': 'completed'},
  {'content': '更新配对流程', 'status': 'completed'},
  {'content': '验证扫码配对', 'status': 'in_progress'},
];

Future<void> _openOverview(
  WidgetTester tester, {
  required Map<String, Object?>? plan,
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = const Size(360, 352);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...guiFixtures(controller: _PlanShell.new),
        activeAcpSessionProvider.overrideWithValue(
          AcpSessionView(sessionId: _tab.sessionId!, plan: plan),
        ),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: dwoMaterialTheme(brightness)
            .copyWith(platform: TargetPlatform.windows),
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(20),
            child: Align(
              alignment: Alignment.topRight,
              child: ChatSessionCapsule(conversation: []),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('capsule-overview-btn')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
  expect(
    find.byKey(const ValueKey('capsule-overview-popover')),
    findsOneWidget,
  );
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  final title = find.text('任务进度');
  final bar = find.byType(LinearProgressIndicator);

  for (final brightness in Brightness.values) {
    testWidgets('活动详情的任务进度条与标题、计数同行，点击可收展 · ${brightness.name}', (
      tester,
    ) async {
      await _openOverview(
        tester,
        plan: const {'entries': _entries},
        brightness: brightness,
      );
      final count = find.text('2/3');
      final bounds = tester.getRect(bar);
      expect(bounds.size, const Size(72, 4));
      expect(tester.widget<LinearProgressIndicator>(bar).value, 2 / 3);
      expect(bounds.left, greaterThan(tester.getRect(title).right));
      expect(bounds.right, lessThan(tester.getRect(count).left));
      expect(bounds.center.dy, closeTo(tester.getCenter(title).dy, 0.5));
      expect(bounds.center.dy, closeTo(tester.getCenter(count).dy, 0.5));

      expect(find.byIcon(FLucideIcons.chevronDown), findsNothing);
      expect(find.byIcon(FLucideIcons.circleCheck), findsNWidgets(2));
      for (final entry in _entries) {
        final label = find.text(entry['content']!);
        final style = tester.widget<Text>(label).style!;
        if (entry['status'] == 'completed') {
          expect(style.decoration, TextDecoration.none);
        } else {
          expect(style.color, tester.element(label).dwo.accent);
        }
      }
      await tester.tap(title);
      await tester.pump();
      for (final entry in _entries) {
        expect(find.text(entry['content']!), findsNothing);
      }
      expect(count, findsOneWidget);
      expect(find.byIcon(FLucideIcons.chevronRight), findsNothing);
      expect(tester.getRect(bar), bounds);
      await tester.tap(bar);
      await tester.pump();
      for (final entry in _entries) {
        expect(find.text(entry['content']!), findsOneWidget);
      }
    });
  }

  testWidgets('空计划的任务进度为零', (tester) async {
    await _openOverview(tester, plan: const {'entries': []});
    expect(title, findsOneWidget);
    expect(find.text('0/0'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(bar).value, 0);
  });

  testWidgets('没有计划时隐藏任务进度', (tester) async {
    await _openOverview(tester, plan: null);
    expect(title, findsNothing);
    expect(bar, findsNothing);
  });
}
