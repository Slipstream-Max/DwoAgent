import 'dart:async';

import 'package:flutter/material.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/components/dwo_model_menu_list.dart';
import 'package:dwo_desktop/features/shell/popup/model_popup.dart';
import 'package:dwo_desktop/features/shell/state/model_directory.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/tools/state/hooks_controller.dart';
import 'package:dwo_desktop/features/tools/widget/customization_prompts_tab.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/storage_providers.dart';
import 'package:dwo_rpc/dwo_rpc.dart';

import 'support/memory_daemon_transport.dart';

class _TestTransport extends MemoryTransport {
  final prefsGate = Completer<void>();
  bool delayPrefs = false;
  Completer<void>? writeGate;
  List<String> pins = ['root'];
  final hookIds = <Object?>[];
  Completer<void>? gate;
  JsonObject get prefs => {
    'pinnedSessionIds': pins,
    'projectOrder': <String>[],
    'boardOrder': <String, List<String>>{},
  };
  @override
  Future<JsonObject> request(JsonObject envelope) async {
    final method = envelope['method'];
    if (method != 'client.prefs.get' &&
        method != 'client.prefs.set' &&
        method != 'hook.list') {
      return super.request(envelope);
    }
    calls.add(envelope);
    final session = (envelope['params'] as Map?)?['sessionId'];
    final snapshot = prefs;
    if (method == 'client.prefs.get' && delayPrefs) await prefsGate.future;
    if (method == 'client.prefs.set') await writeGate?.future;
    if (method == 'hook.list') {
      hookIds.add(session);
      if (gate != null) await gate!.future;
    }
    return {
      'jsonrpc': '2.0',
      'id': envelope['id'],
      'result': method == 'hook.list'
          ? {'globalFile': session ?? 'global'}
          : snapshot,
    };
  }
}

void main() {
  late _TestTransport tr;
  late StreamController<DwoEvent> events;
  late ProviderContainer c;
  setUp(() {
    tr = _TestTransport();
    events = StreamController<DwoEvent>.broadcast();
    c = ProviderContainer(
      overrides: [
        daemonConnectionProvider.overrideWith((ref) => ref.watch(linkProvider)),
        daemonEventsProvider.overrideWith((_) => events.stream),
        storageProvider.overrideWithValue(
          InMemoryStorage({
            'boardOrder': {
              'a': ['root'],
            },
          }),
        ),
      ],
    );
    c
        .read(linkProvider.notifier)
        .set(connection(tr, methods: const ['client.prefs.get', 'hook.list']));
  });
  tearDown(() async {
    c.dispose();
    await events.close();
  });
  test(
    'prompt drafts retain unsaved changes and only retry failed documents',
    () async {
      final system = PromptDraft()..sync('original');
      final rules = PromptDraft()..sync('old rule');
      addTearDown(system.dispose);
      addTearDown(rules.dispose);
      system.text = 'new prompt';
      rules.text = 'new rule';
      final writes = <String>[];
      Future<bool> write(String text) async {
        writes.add(text);
        return writes.length != 2;
      }

      expect(await system.save(write), isTrue);
      expect(await rules.save(write), isFalse);
      system.sync('original');
      rules.sync('remote rule');
      expect(system.text, 'new prompt');
      expect(system.dirty, isFalse);
      expect(rules.text, 'new rule');
      expect(rules.dirty, isTrue);
      await system.save(write);
      await rules.save(write);
      expect(writes, ['new prompt', 'new rule', 'new rule']);
      expect(rules.dirty, isFalse);
    },
  );

  test('pin -> replace -> clear from a remote change', () async {
    c.listen(shellControllerProvider, (_, _) {});
    await drain();
    List<String> pins() => c.read(shellControllerProvider).pinnedSessionIds;
    expect(pins(), ['root']);
    tr.pins = ['work'];
    events.add(
      DwoEvent(seq: 1, name: 'client.prefs.changed', params: tr.prefs),
    );
    await drain();
    expect(pins(), ['work']);
    tr.pins = [];
    events.add(
      DwoEvent(seq: 2, name: 'client.prefs.changed', params: tr.prefs),
    );
    await drain();
    expect(tr.named('client.prefs.get'), hasLength(1));
    expect(pins(), isEmpty);
  });
  test(
    'a late prefs.get cannot overwrite a newer complete change event',
    () async {
      tr.delayPrefs = true;
      c.listen(shellControllerProvider, (_, _) {});
      await drain();
      expect(tr.named('client.prefs.get'), hasLength(1));
      tr.pins = ['work'];
      events.add(
        DwoEvent(seq: 1, name: 'client.prefs.changed', params: tr.prefs),
      );
      await drain();
      tr.prefsGate.complete();
      await drain();
      expect(c.read(shellControllerProvider).pinnedSessionIds, ['work']);
      tr.pins = [];
      events.add(
        const DwoEvent(seq: 2, name: 'client.prefs.changed', params: {}),
      );
      await drain();
      expect(tr.named('client.prefs.get'), hasLength(2));
      expect(c.read(shellControllerProvider).pinnedSessionIds, isEmpty);
    },
  );

  test(
    'remote order is a snapshot and clearing restores inventory order',
    () async {
      tr.projects.add(secondProject());
      tr.records['s2'] = record('s2');
      (tr.projects.first['sessionAssignments'] as List).add({
        'sessionId': 's2',
        'sectionId': 'a',
      });
      c.listen(shellControllerProvider, (_, _) {});
      await drain();
      List<String> order() => [
        for (final project in c.read(shellControllerProvider).projects) ...[
          project.id,
          for (final s in project.sections.first.sessions) s.id,
        ],
      ];
      final initial = order();
      expect(initial, ['p', 'root', 's2', 'p2']);
      events.add(
        DwoEvent(
          seq: 1,
          name: 'client.prefs.changed',
          params: {
            ...tr.prefs,
            'projectOrder': ['p2', 'p'],
            'boardOrder': {
              'a': ['s2', 'root'],
            },
          },
        ),
      );
      await drain();
      expect(order(), ['p2', 'p', 's2', 'root']);
      events.add(
        DwoEvent(seq: 2, name: 'client.prefs.changed', params: tr.prefs),
      );
      await drain();
      expect(order(), initial);
    },
  );

  test('a stalled write cannot block preferences on a new host', () async {
    const methods = ['client.prefs.get', 'client.prefs.set'];
    final link = c.read(linkProvider.notifier);
    link.set(connection(tr, methods: methods));
    tr.writeGate = Completer<void>();
    c.listen(shellControllerProvider, (_, _) {});
    await drain();
    final shell = c.read(shellControllerProvider.notifier);
    shell.togglePinnedSession('root');
    await drain();
    expect(tr.named('client.prefs.set'), hasLength(1));
    final other = _TestTransport()..pins = ['work'];
    link.set(connection(other, id: 'second', methods: methods));
    await drain();
    expect(c.read(shellControllerProvider).pinnedSessionIds, ['work']);
    shell.togglePinnedSession('work');
    await drain();
    expect(other.named('client.prefs.set'), hasLength(1));
    tr.writeGate!.complete();
    await drain();
    expect(c.read(shellControllerProvider).pinnedSessionIds, isEmpty);
  });

  test('unranked sessions precede the locally ordered ones', () async {
    c.read(linkProvider.notifier).set(connection(tr));
    tr.records['s2'] = record('s2');
    (tr.projects.first['sessionAssignments'] as List).add({
      'sessionId': 's2',
      'sectionId': 'a',
    });
    c.listen(shellControllerProvider, (_, _) {});
    await drain();
    final order = c
        .read(shellControllerProvider)
        .projects
        .single
        .sections
        .first
        .sessions
        .map((s) => s.id)
        .toList();
    expect(order, ['s2', 'root']);
  });
  test('session hook scope leaving a session', () async {
    c.listen(hooksControllerProvider, (_, _) {});
    await drain();
    final h = c.read(hooksControllerProvider.notifier);
    await h.refresh(sessionId: 'root');
    await h.refresh(sessionId: null);
    expect(tr.hookIds.last, isNull);
  });
  test('two hook scopes while the first query is active', () async {
    c.listen(hooksControllerProvider, (_, _) {});
    await drain();
    final h = c.read(hooksControllerProvider.notifier);
    final shown = <String>[];
    c.listen(hooksControllerProvider, (_, next) {
      shown.add(next.globalFile);
    });
    tr.gate = Completer<void>();
    final first = h.refresh(sessionId: 'root');
    await drain();
    expect(tr.hookIds.last, 'root');
    final gate = tr.gate!;
    tr.gate = null;
    await h.refresh(sessionId: 'work');
    expect(c.read(hooksControllerProvider).globalFile, 'work');
    gate.complete();
    await first;
    await drain();
    expect(shown.last, 'work');
    expect(shown, isNot(contains('root')));
  });
  test('repeated refreshes coalesce into a single trailing request', () async {
    c.listen(hooksControllerProvider, (_, _) {});
    await drain();
    final hooks = c.read(hooksControllerProvider.notifier);
    tr.gate = Completer<void>();
    final first = hooks.refresh(sessionId: 'work');
    await drain();
    final second = hooks.refresh(sessionId: 'work');
    final third = hooks.refresh(sessionId: 'work');
    tr.gate!.complete();
    await Future.wait([first, second, third]);
    expect(tr.hookIds, [null, 'work', 'work']);
  });

  testWidgets('searching by the displayed model name in the real menu', (
    tester,
  ) async {
    const item = {'id': 'lab/m42', 'name': 'Orchid', 'provider': 'lab'};
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          daemonConnectionProvider.overrideWithValue(null),
          daemonEventsProvider.overrideWith((_) => const Stream.empty()),
          storageProvider.overrideWithValue(InMemoryStorage()),
          sessionModelDirectoryProvider.overrideWith(
            (_) async => const SessionModelDirectory(models: [item]),
          ),
        ],
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: const Scaffold(body: Center(child: ModelPopup())),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final menu = find.byType(ModelPopup);
    final container = ProviderScope.containerOf(tester.element(menu));
    final controller = container.read(shellControllerProvider.notifier);
    expect(controller.fixtureMode, isFalse);
    controller.openModelList();
    await tester.pumpAndSettle();
    final field = find.descendant(of: menu, matching: find.byType(TextField));
    List<(String, String)> entries() => tester
        .widget<DwoModelMenuList>(find.byType(DwoModelMenuList))
        .groups
        .expand((g) => g.entries)
        .toList();
    expect(entries(), [('lab/m42', 'Orchid')]);
    await tester.enterText(field, 'm42');
    await tester.pumpAndSettle();
    expect(entries(), [('lab/m42', 'Orchid')]);
    await tester.enterText(field, 'Orchid');
    await tester.pumpAndSettle();
    expect(entries(), [('lab/m42', 'Orchid')]);
  });
}
