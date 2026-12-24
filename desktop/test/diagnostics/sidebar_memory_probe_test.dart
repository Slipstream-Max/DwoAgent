// flutter test --enable-vmservice --no-dds --dart-define=DWO_SIDEBAR_MEMORY_PROBE=true
//   test/diagnostics/sidebar_memory_probe_test.dart --reporter expanded
// Compares the same large session inventory with collapsed, session, and Inbox
// sidebar content. Reports process RSS and live Dart heap; it is diagnostic only.
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../support/dwo_fonts.dart';
import '../support/gui_fixtures.dart';

class _ProbeShellController extends ShellController {
  _ProbeShellController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    projectsExpanded: false,
    sessionsExpanded: false,
    projects: [
      ShellProject(
        id: 'memory-probe',
        name: 'Memory probe',
        sections: [
          ShellSection(
            id: 'memory-probe-section',
            name: 'Sessions',
            color: const Color(0xFF6FD3A3),
            sessions: [
              for (var i = 0; i < 3000; i++)
                ShellSession(id: 'probe-$i', title: 'Probe session $i'),
            ],
          ),
        ],
      ),
    ],
  );
}

class _RealHttp extends HttpOverrides {}

Future<void> _sample(String label) async {
  final uri = (await developer.Service.getInfo()).serverUri;
  final isolate = developer.Service.getIsolateId(Isolate.current);
  if (uri == null || isolate == null) {
    throw StateError('Run with --enable-vmservice');
  }
  final http = HttpOverrides.runWithHttpOverrides(
    () => HttpClient(),
    _RealHttp(),
  );
  try {
    final request = await http.getUrl(
      uri
          .resolve('getAllocationProfile')
          .replace(queryParameters: {'isolateId': isolate, 'gc': 'true'}),
    );
    final response = jsonDecode(
      await utf8.decoder.bind(await request.close()).join(),
    ) as Map;
    if (response['error'] != null) {
      throw StateError('${response['error']}');
    }
    final profile = response['result'] as Map;
    final classes = (profile['members'] as List).cast<Map>()
      ..sort(
        (a, b) =>
            (b['bytesCurrent'] as int).compareTo(a['bytesCurrent'] as int),
      );
    debugPrint(
      jsonEncode({
        'sample': label,
        'rss': ProcessInfo.currentRss,
        'peakRss': ProcessInfo.maxRss,
        'heap': profile['memoryUsage'],
        'largest': classes
            .take(8)
            .map(
              (entry) => {
                'class': (entry['class'] as Map)['name'],
                'count': entry['instancesCurrent'],
                'bytes': entry['bytesCurrent'],
              },
            )
            .toList(),
      }),
    );
  } finally {
    http.close();
  }
}

void main() {
  testWidgets(
    'sidebar memory profile for collapsed, sessions, and Inbox views',
    (tester) async {
      await loadDwoFonts();
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = DwoMetrics.shellSize * 2;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: guiFixtures(controller: _ProbeShellController.new),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: dwoMaterialTheme(Brightness.dark),
            home: const ShellPage(),
            builder: (context, child) => Material(type: MaterialType.transparency, child: child),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => _sample('collapsed'));

      await tester.tap(find.text('项目'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => _sample('sessions-expanded'));

      await tester.tap(find.byIcon(FLucideIcons.inbox).first);
      await tester.pumpAndSettle();
      await tester.runAsync(() => _sample('inbox'));
    },
    skip: !const bool.fromEnvironment('DWO_SIDEBAR_MEMORY_PROBE'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
