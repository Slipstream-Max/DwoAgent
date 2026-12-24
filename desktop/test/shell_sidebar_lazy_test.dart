import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';

import 'support/gui_fixtures.dart';

class _LargeSidebarController extends ShellController {
  _LargeSidebarController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    projects: [
      ShellProject(
        id: 'large-project',
        name: 'Large project',
        sections: [
          ShellSection(
            id: 'large-section',
            name: 'Sessions',
            color: const Color(0xFF6FD3A3),
            sessions: [
              for (var i = 0; i < 120; i++)
                ShellSession(id: 'large-$i', title: 'Session $i'),
            ],
          ),
        ],
      ),
    ],
    workSessions: [
      for (var i = 0; i < 120; i++)
        ShellWorkSession(
          id: 'work-$i',
          title: 'Work session $i',
          workspace: 'runtime/workspaces/work-$i',
        ),
    ],
  );
}

Finder _sidebarScrollable() => find
    .descendant(
      of: find.byType(ShellSidebar),
      matching: find.byType(Scrollable),
    )
    .first;

int _mountedTitles(WidgetTester tester, String prefix) => find
    .byWidgetPredicate(
      (widget) => widget is Text && (widget.data ?? '').startsWith(prefix),
    )
    .evaluate()
    .length;

Future<void> _pumpLargeShell(WidgetTester tester) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = DwoMetrics.shellSize * 2;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: guiFixtures(controller: _LargeSidebarController.new),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: dwoMaterialTheme(Brightness.dark),
        home: const ShellPage(),
        builder: (context, child) => Material(type: MaterialType.transparency, child: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'session tree mounts only nearby rows and still scrolls to later rows',
    (tester) async {
      await _pumpLargeShell(tester);

      expect(_mountedTitles(tester, 'Session '), lessThan(30));
      expect(find.text('Session 119'), findsNothing);

      await tester.scrollUntilVisible(
        find.text('Session 119'),
        180,
        scrollable: _sidebarScrollable(),
      );
      expect(find.text('Session 119'), findsOneWidget);
    },
  );

  testWidgets(
    'section view mounts nearby rows and keeps later rows reachable',
    (tester) async {
      await _pumpLargeShell(tester);
      await tester.tap(find.byIcon(FLucideIcons.list).first);
      await tester.pumpAndSettle();

      expect(_mountedTitles(tester, 'Session '), lessThan(30));
      expect(find.text('Session 119'), findsNothing);

      await tester.scrollUntilVisible(
        find.text('Session 119'),
        180,
        scrollable: _sidebarScrollable(),
      );
      expect(find.text('Session 119'), findsOneWidget);
    },
  );

  testWidgets(
    'Inbox mounts nearby entries and still scrolls to later entries',
    (tester) async {
      await _pumpLargeShell(tester);
      await tester.tap(find.byIcon(FLucideIcons.inbox).first);
      await tester.pumpAndSettle();

      expect(_mountedTitles(tester, 'Work session '), lessThan(30));
      expect(find.text('Work session 119'), findsNothing);

      await tester.scrollUntilVisible(
        find.text('Work session 119'),
        180,
        scrollable: _sidebarScrollable(),
      );
      expect(find.text('Work session 119'), findsOneWidget);
    },
  );
}
