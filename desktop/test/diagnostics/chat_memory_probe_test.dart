// flutter test --enable-vmservice --no-dds --dart-define=DWO_MEMORY_PROBE=true
//   test/diagnostics/chat_memory_probe_test.dart --reporter expanded
// Measures the real ACP -> Riverpod -> chat/compose/status path, without a model API.
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/app_shell/provider_scope.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/shell_status_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_gui_host.dart'
    show FakeGuiHost, eventually, guiTestTokens;
import '../support/dwo_fonts.dart';
import '../support/gui_fixtures.dart';

class _RealHttp extends HttpOverrides {}

class _ChatProbe extends ConsumerWidget {
  const _ChatProbe();
  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    children: [
      Expanded(
        child: ChatSurface(
          conversation: ref.watch(activeChatProvider) ?? const [],
        ),
      ),
      const ShellStatusBar(),
    ],
  );
}

Future<void> memorySample(String label) async {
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
    Future<Map> rpc(String method, Map<String, String> params) async {
      final request = await http.getUrl(
        uri
            .resolve(method)
            .replace(queryParameters: {'isolateId': isolate, ...params}),
      );
      final response = jsonDecode(
        await utf8.decoder.bind(await request.close()).join(),
      ) as Map;
      if (response['error'] != null) throw StateError('${response['error']}');
      return response['result'] as Map;
    }

    final profile = await rpc('getAllocationProfile', {'gc': 'true'});
    final classes = (profile['members'] as List).cast<Map>();
    classes.sort(
      (a, b) => (b['bytesCurrent'] as int).compareTo(a['bytesCurrent'] as int),
    );
    // Counts only: never log user content or connection credentials.
    debugPrint(
      jsonEncode({
        'sample': label,
        'rss': ProcessInfo.currentRss,
        'peakRss': ProcessInfo.maxRss,
        'memory': profile['memoryUsage'],
        'lifetimes': {
          for (final c in classes)
            if (const {
              'AcpSessionView',
              'AcpMessage',
              'ShellChatTurn',
              'ShellChatThink',
              '_ChatSurfaceState',
              '_ChatMarkdownImageState',
            }.contains((c['class'] as Map)['name']))
              (c['class'] as Map)['name']: c['instancesCurrent'],
        },
        'largest': classes
            .take(12)
            .map(
              (c) => {
                'name': (c['class'] as Map)['name'],
                'count': c['instancesCurrent'],
                'bytes': c['bytesCurrent'],
              },
            )
            .toList(),
      }),
    );
    const retainingPaths = bool.fromEnvironment('DWO_MEMORY_RETAINING_PATHS');
    // Inspecting live instances can itself retain the inspected object graph.
    // Keep that mode separate from release-to-zero measurements.
    if (retainingPaths && (label == 'chunks-6400' || label == 'released')) {
      final type = classes.firstWhere(
        (c) => (c['class'] as Map)['name'] == 'AcpSessionView',
      );
      final instances = await rpc('getInstances', {
        'objectId': (type['class'] as Map)['id'] as String,
        'limit': '3',
      });
      for (final instance in (instances['instances'] as List).cast<Map>()) {
        final retaining = await rpc('getRetainingPath', {
          'targetId': instance['id'] as String,
          'limit': '40',
        });
        debugPrint(
          jsonEncode({
            'retainedSession': {
              'sample': label,
              'root': retaining['gcRootType'],
              'path': (retaining['elements'] as List)
                  .cast<Map>()
                  .map(
                    (e) => {
                      'class':
                          ((e['value'] as Map?)?['class'] as Map?)?['name'],
                      'field': e['parentField'],
                      'index': e['parentListIndex'],
                    },
                  )
                  .toList(),
            },
          }),
        );
      }
    }
    if (label == 'released' && !retainingPaths) {
      for (final name in [
        'AcpSessionView',
        'AcpMessage',
        'ShellChatTurn',
        'ShellChatThink',
        '_ChatSurfaceState',
      ]) {
        final type = classes.firstWhere(
          (c) => (c['class'] as Map)['name'] == name,
        );
        expect(type['instancesCurrent'], 0, reason: '$name after release');
      }
    }
  } finally {
    http.close();
  }
}

void main() {
  testWidgets(
    'sustained thought streaming memory profile',
    (tester) async {
      await loadDwoFonts();
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final host = FakeGuiHost()..addSession('s1');
      final container = createDwoContainer(
        storage: InMemoryStorage(),
        overrides: guiModelFixtureOverrides,
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: dwoMaterialTheme(Brightness.dark),
            home: const _ChatProbe(),
            builder: (_, child) => Material(type: MaterialType.transparency, child: child),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await host.start();
        await container
            .read(daemonControllerProvider.notifier)
            .connect(host.profile(), guiTestTokens);
        await eventually(
          () => container.read(chatRuntimeProvider).connected,
          'ACP connected',
        );
        final shell = container.read(shellControllerProvider.notifier);
        await shell.refresh();
        shell.openSessionById('s1');
        await container.read(chatRuntimeProvider.notifier).ensureLoaded('s1');
      });
      await tester.pumpAndSettle();
      await tester.runAsync(() => memorySample('baseline'));
      var count = 0;
      const probeFrames = int.fromEnvironment(
        'DWO_MEMORY_PROBE_FRAMES',
        defaultValue: 400,
      );
      for (var batch = 0; batch < 2; batch++) {
        for (var frame = 0; frame < probeFrames; frame++) {
          await tester.runAsync(() async {
            for (var i = 0; i < 8; i++) {
              count++;
              host.update('s1', {
                'sessionUpdate': 'agent_thought_chunk',
                'messageId': 'thought',
                'content': {
                  'type': 'text',
                  'text': 'Thinking about this implementation. ',
                },
                '_meta': {'chunk': count},
              });
            }
            await eventually(
              () =>
                  container
                      .read(activeAcpSessionProvider)
                      ?.messages['thought']
                      ?.meta['chunk'] ==
                  count,
              'chunk received',
            );
          });
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.runAsync(() => memorySample('chunks-$count'));
      }
      await tester.runAsync(() async {
        await container.read(daemonControllerProvider.notifier).disconnect();
        await host.stop();
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      container.dispose();
      await tester.runAsync(() => memorySample('released'));
      expect(host.unexpected, isEmpty);
    },
    skip: !const bool.fromEnvironment('DWO_MEMORY_PROBE'),
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
