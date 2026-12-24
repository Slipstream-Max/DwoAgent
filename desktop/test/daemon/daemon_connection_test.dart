import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/daemon/daemon_repository.dart';
import 'package:dwo_desktop/features/connection/data/connection_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_gui_host.dart';

void main() {
  late FakeGuiHost host;
  late ProviderContainer container;
  late DaemonConnectionController controller;

  setUp(() async {
    host = FakeGuiHost();
    await host.start();
    container = ProviderContainer();
    controller = container.read(daemonControllerProvider.notifier);
  });

  tearDown(() async {
    await controller.disconnect();
    container.dispose();
    await host.stop();
    expect(host.unexpected, isEmpty, reason: 'No lifecycle or unknown RPCs');
  });

  test(
    'connect negotiates v4, checks health and subscribes with management token',
    () async {
      final phases = <DaemonConnectionPhase>[];
      container.listen(
        daemonControllerProvider,
        (_, next) => phases.add(next.phase),
      );
      await controller.connect(host.profile(), guiTestTokens);
      expect(
        phases,
        containsAllInOrder([
          DaemonConnectionPhase.connecting,
          DaemonConnectionPhase.connected,
        ]),
      );
      final connection = container.read(daemonConnectionProvider)!;
      expect(connection.profile.id, host.name);
      expect(connection.supports('session.get'), isTrue);
      expect(connection.supports('daemon.stop'), isFalse);
      expect(host.handshakes.single, (
        path: '/',
        authorization: 'Bearer connection-test-token',
      ));
      expect(host.requests.map((call) => call.method), [
        'dwo.capabilities',
        'daemon.get',
        'event.subscribe',
      ]);
      expect(host.calls('event.subscribe').single.params, {'limit': 500});
      expect(
        host.requests.every((call) => !call.message.containsKey('route')),
        isTrue,
      );
      final count = host.requests.length;
      await controller.disconnect();
      await eventually(
        () => host.closedSockets.length == 1,
        'management detach',
      );
      expect(container.read(daemonConnectionProvider), isNull);
      expect(
        container.read(daemonControllerProvider).phase,
        DaemonConnectionPhase.disconnected,
      );
      expect(host.requests, hasLength(count));
    },
  );

  for (final failure in ['v3', 'unhealthy', 'subscribe']) {
    test(
      'failed $failure handshake closes transport and leaves no connection',
      () async {
        if (failure == 'v3') host.protocolVersion = 3;
        if (failure == 'unhealthy') host.healthy = false;
        if (failure == 'subscribe') host.rejectedMethods.add('event.subscribe');
        await expectLater(
          controller.connect(host.profile(), guiTestTokens),
          throwsA(anyOf(isA<Exception>(), isA<StateError>())),
        );
        expect(container.read(daemonConnectionProvider), isNull);
        expect(
          container.read(daemonControllerProvider).phase,
          DaemonConnectionPhase.disconnected,
        );
        expect(container.read(daemonControllerProvider).error, isNotEmpty);
        await eventually(
          () => host.closedSockets.length == 1,
          'failed handshake cleanup',
        );
      },
    );
  }

  test('incomplete credentials fail before opening a socket', () async {
    await expectLater(
      controller.connect(host.profile(), const ConnectionCredentials()),
      throwsStateError,
    );
    expect(host.handshakes, isEmpty);
    expect(container.read(daemonConnectionProvider), isNull);
  });

  test('event patches features without a global reload and reconnect resumes the cursor', () async {
    await controller.connect(host.profile(), guiTestTokens);
    final first = container.read(daemonConnectionProvider);
    final revision = container.read(daemonRevisionProvider);
    final received = controller.events.firstWhere((event) => event.seq == 19);
    host.event(19);
    await received.timeout(const Duration(seconds: 3));
    expect(container.read(daemonRevisionProvider), revision);
    expect(container.read(daemonConnectionProvider), same(first));
    final lost = <DaemonConnectionState>[];
    container.listen(daemonControllerProvider, (_, next) => lost.add(next));
    await host.drop('/dwo');
    await eventually(
      () => lost.any(
        (s) =>
            s.phase == DaemonConnectionPhase.reconnecting &&
            s.connection == null,
      ),
      'loss is visible',
    );
    await eventually(
      () => container.read(daemonConnectionProvider) != null,
      'automatic management reconnect',
    );
    expect(container.read(daemonConnectionProvider), isNot(same(first)));
    expect(host.calls('event.subscribe').last.params, {
      'cursor': 19,
      'limit': 500,
    });
    expect(host.calls('dwo.capabilities'), hasLength(2));
    expect(host.calls('daemon.get'), hasLength(2));
  });

  test(
    'switching hosts isolates event cursors and repository instances',
    () async {
      final other = FakeGuiHost(name: 'other');
      await other.start();
      addTearDown(other.stop);
      await controller.connect(host.profile(), guiTestTokens);
      final repository = container.read(daemonRepositoryProvider);
      final received = controller.events.firstWhere((event) => event.seq == 31);
      host.event(31);
      await received.timeout(const Duration(seconds: 3));
      await controller.connect(other.profile(), guiTestTokens);
      expect(container.read(daemonRepositoryProvider), isNot(same(repository)));
      expect(
        other.calls('event.subscribe').single.params.containsKey('cursor'),
        isFalse,
      );
      await controller.connect(host.profile(), guiTestTokens);
      expect(host.calls('event.subscribe').last.params['cursor'], 31);
      expect(other.unexpected, isEmpty);
    },
  );

  test(
    'disconnect during handshake discards and closes the late connection',
    () async {
      host.heldMethods.add('dwo.capabilities');
      final connecting = controller.connect(host.profile(), guiTestTokens);
      final handshake = await host.waitFor('dwo.capabilities');
      await controller.disconnect();
      host.respond(handshake);
      await connecting;
      expect(container.read(daemonConnectionProvider), isNull);
      expect(
        container.read(daemonControllerProvider).phase,
        DaemonConnectionPhase.disconnected,
      );
      expect(host.calls('event.subscribe'), isEmpty);
      await eventually(
        () => host.closedSockets.length == 1,
        'stale socket closed',
      );
    },
  );

  test('cancelled handshake cannot replace a successful retry', () async {
    final other = FakeGuiHost(name: 'retry');
    await other.start();
    addTearDown(other.stop);
    host.heldMethods.add('dwo.capabilities');
    final stale = controller.connect(host.profile(), guiTestTokens);
    final handshake = await host.waitFor('dwo.capabilities');
    controller.cancelPendingConnect();
    expect(
      container.read(daemonControllerProvider).phase,
      DaemonConnectionPhase.disconnected,
    );
    await controller.connect(other.profile(), guiTestTokens);
    final connected = container.read(daemonConnectionProvider);
    host.respond(handshake);
    await stale;
    expect(container.read(daemonConnectionProvider), same(connected));
    expect(connected?.profile.id, 'retry');
    expect(host.calls('event.subscribe'), isEmpty);
    await eventually(
      () => host.closedSockets.length == 1,
      'cancelled socket closed',
    );
  });

  test('cancelling a host switch preserves the active connection', () async {
    final other = FakeGuiHost(name: 'cancelled');
    await other.start();
    addTearDown(other.stop);
    await controller.connect(host.profile(), guiTestTokens);
    final connected = container.read(daemonConnectionProvider);
    other.heldMethods.add('event.subscribe');
    final switching = controller.connect(other.profile(), guiTestTokens);
    final subscription = await other.waitFor('event.subscribe');
    controller.cancelPendingConnect();
    expect(container.read(daemonConnectionProvider), same(connected));
    expect(host.closedSockets, isEmpty);
    other.respond(subscription);
    await switching;
    expect(container.read(daemonConnectionProvider), same(connected));
    await eventually(
      () => other.closedSockets.length == 1,
      'cancelled candidate closed',
    );
  });

  test('failed device switch keeps the active transport and events', () async {
    final other = FakeGuiHost(name: 'unhealthy');
    await other.start();
    addTearDown(other.stop);
    await controller.connect(host.profile(), guiTestTokens);
    final first = container.read(daemonConnectionProvider);
    final revision = container.read(daemonRevisionProvider);
    other.healthy = false;
    await expectLater(
      controller.connect(other.profile(), guiTestTokens),
      throwsStateError,
    );
    expect(container.read(daemonConnectionProvider), same(first));
    expect(container.read(daemonRevisionProvider), revision);
    expect(host.closedSockets, isEmpty);
    final received = controller.events.firstWhere((event) => event.seq == 63);
    host.event(63);
    await received.timeout(const Duration(seconds: 3));
    other.healthy = true;
    await controller.connect(other.profile(), guiTestTokens);
    expect(container.read(daemonConnectionProvider)?.profile.id, 'unhealthy');
  });

  test(
    'active host stays connected while a new handshake is pending',
    () async {
      final other = FakeGuiHost(name: 'pending');
      await other.start();
      addTearDown(other.stop);
      await controller.connect(host.profile(), guiTestTokens);
      final first = container.read(daemonConnectionProvider);
      other.heldMethods.add('event.subscribe');
      final switching = controller.connect(other.profile(), guiTestTokens);
      final handshake = await other.waitFor('event.subscribe');
      expect(container.read(daemonConnectionProvider), same(first));
      expect(host.closedSockets, isEmpty);
      other.respond(handshake);
      await switching;
      expect(container.read(daemonConnectionProvider)?.profile.id, 'pending');
      await eventually(
        () => host.closedSockets.isNotEmpty,
        'previous host closes after switch',
      );
    },
  );

  test('overlapping connects keep the most recently requested host', () async {
    final other = FakeGuiHost(name: 'other');
    await other.start();
    addTearDown(other.stop);
    host.heldMethods.add('dwo.capabilities');
    // Start both calls before either async disconnect has finished. A delayed
    // first handshake must never replace the user's second selection.
    var firstFinished = false;
    final first = controller.connect(host.profile(), guiTestTokens).then((_) {
      firstFinished = true;
    });
    final second = controller.connect(other.profile(), guiTestTokens);
    await second;
    expect(container.read(daemonConnectionProvider)?.profile.id, 'other');
    // A correct implementation may discard the first attempt before opening
    // its socket, or close it when its handshake eventually completes.
    await eventually(
      () => firstFinished || host.calls('dwo.capabilities').isNotEmpty,
      'first connection discarded or waiting for its handshake',
    );
    if (!firstFinished) host.respond(host.calls('dwo.capabilities').single);
    await first;
    expect(container.read(daemonConnectionProvider)?.profile.id, 'other');
    await eventually(
      () => host.closedSockets.length == host.sockets['/dwo']!.length,
      'superseded host detached',
    );
  });

  test(
    'editing an endpoint under the same profile ID starts a fresh event cursor',
    () async {
      final other = FakeGuiHost(name: 'other');
      await other.start();
      addTearDown(other.stop);
      await controller.connect(host.profile('shared-profile'), guiTestTokens);
      final received = controller.events.firstWhere((event) => event.seq == 91);
      host.event(91);
      await received.timeout(const Duration(seconds: 3));
      await controller.connect(other.profile('shared-profile'), guiTestTokens);
      expect(
        other.calls('event.subscribe').single.params['cursor'],
        anyOf(isNull, 0),
        reason: 'An unrelated daemon must not inherit cursor 91 from the old endpoint',
      );
    },
  );

  test('a paired host keeps its event cursor across route changes', () async {
    await controller.connect(
      host.profile('paired').copyWith(pairingHostId: 'host-identity'),
      guiTestTokens,
    );
    final received = controller.events.firstWhere((event) => event.seq == 42);
    host.event(42);
    await received.timeout(const Duration(seconds: 3));
    final other = FakeGuiHost(name: 'other');
    await other.start();
    addTearDown(other.stop);
    await controller.connect(
      other.profile('paired').copyWith(pairingHostId: 'host-identity'),
      guiTestTokens,
    );
    expect(
      other.calls('event.subscribe').single.params['cursor'],
      42,
      reason: 'The same paired host on another route keeps one event stream',
    );
  });

  test(
    'a known state host pipelines one subscription with the live scope check',
    () async {
      host.extraMethods.add('event.read');
      await controller.connect(host.profile(), guiTestTokens);
      final original = container.read(daemonConnectionProvider);
      host.heldMethods.add('dwo.capabilities');
      final reconnect = controller.connect(host.profile(), guiTestTokens);
      final caps = await host.waitFor('dwo.capabilities', count: 2);
      final health = await host.waitFor('daemon.get', count: 2);
      final sub = await host.waitFor('event.subscribe', count: 2);
      expect(caps.params['compact'], isTrue);
      expect(health.params['healthOnly'], isTrue);
      expect(sub.params['cursor'], host.cursor);
      expect(sub.params['bootId'], host.bootId);
      expect(container.read(daemonConnectionProvider), same(original));
      host.release('dwo.capabilities');
      await reconnect;
      expect(host.calls('event.subscribe'), hasLength(2));
      expect(
        container.read(daemonConnectionProvider)!.replayedInventory,
        isTrue,
      );
    },
  );

  test('wake probes share one read and recover a lost final event', () async {
    host.extraMethods.add('event.read');
    await controller.connect(host.profile(), guiTestTokens);
    host.heldMethods.add('event.read');
    final next = host.cursor + 1;
    final received = controller.events.firstWhere((event) => event.seq == next);
    controller.suspend();
    controller.resume();
    controller.probeOrReconnect();
    final read = await host.waitFor('event.read');
    expect(read.params['cursor'], host.cursor);
    expect(read.params['bootId'], host.bootId);
    read.reply({
      'bootId': host.bootId,
      'cursor': host.cursor,
      'nextCursor': next,
      'oldestCursor': 1,
      'truncated': false,
      'events': [
        {
          'seq': next,
          'event': 'session.changed',
          'params': {'sessionId': 'a'},
        },
      ],
    });
    expect(
      (await received.timeout(const Duration(seconds: 3))).isReplay,
      isTrue,
    );
    expect(host.calls('event.read'), hasLength(1));
    expect(host.calls('daemon.get'), hasLength(1));
    expect(host.calls('event.subscribe'), hasLength(1));
    expect(host.handshakes, hasLength(1));
  });

  test('a slow resume probe does not tear down a healthy connection', () async {
    await controller.connect(host.profile(), guiTestTokens);
    final first = container.read(daemonConnectionProvider);
    host.heldMethods.add('daemon.get');
    controller.probeOrReconnect();
    await host.waitFor('daemon.get', count: 2);
    // First probe times out at 4s; the retry is released just after it.
    await Future<void>.delayed(const Duration(milliseconds: 4500));
    host.release('daemon.get');
    await eventually(
      () =>
          container.read(daemonControllerProvider).phase ==
          DaemonConnectionPhase.connected,
      'probe completes without reconnecting',
    );
    expect(container.read(daemonConnectionProvider), same(first));
    expect(host.calls('dwo.capabilities'), hasLength(1));
    expect(host.handshakes, hasLength(1));
  });

  test('repeated resume probes share one reconnect attempt', () async {
    await controller.connect(host.profile(), guiTestTokens);
    await host.drop('/dwo');
    await eventually(
      () =>
          container.read(daemonControllerProvider).phase ==
              DaemonConnectionPhase.reconnecting &&
          container.read(daemonConnectionProvider) == null,
      'loss observed',
    );
    host.heldMethods.add('dwo.capabilities');
    controller.probeOrReconnect();
    controller.probeOrReconnect();
    controller.probeOrReconnect();
    await host.waitFor('dwo.capabilities', count: 2);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      host.calls('dwo.capabilities'),
      hasLength(2),
      reason: 'Only the first probe may open a socket while it is in flight',
    );
    host.release('dwo.capabilities');
    await eventually(
      () =>
          container.read(daemonControllerProvider).phase ==
          DaemonConnectionPhase.connected,
      'single reconnect completes',
    );
    expect(host.handshakes, hasLength(2));
  });

  test('suspend stops retries until the app resumes', () async {
    await controller.connect(host.profile(), guiTestTokens);
    controller.suspend();
    await host.drop('/dwo');
    await eventually(
      () =>
          container.read(daemonControllerProvider).phase ==
          DaemonConnectionPhase.reconnecting,
      'loss observed while suspended',
    );
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(
      host.calls('dwo.capabilities'),
      hasLength(1),
      reason: 'A backgrounded app must not reconnect behind the OS freeze',
    );
    controller.resume();
    await eventually(
      () =>
          container.read(daemonControllerProvider).phase ==
          DaemonConnectionPhase.connected,
      'resume reconnects once',
    );
    expect(host.calls('dwo.capabilities'), hasLength(2));
  });

  test('repository follows pages and rejects a repeated cursor', () async {
    await controller.connect(host.profile(), guiTestTokens);
    final repository = container.read(daemonRepositoryProvider);
    host.sessionList = (call) => {
      'sessions': [
        {'sessionId': call.params.containsKey('cursor') ? 'second' : 'first'},
      ],
      'nextCursor': call.params.containsKey('cursor') ? null : 200,
    };
    expect(
      (await repository.sessions(archived: true)).map((s) => s['sessionId']),
      ['first', 'second'],
    );
    expect(
      host
          .calls('session.list')
          .every(
            (call) =>
                call.params['all'] == true &&
                call.params['archived'] == true &&
                call.params['limit'] == 200,
          ),
      isTrue,
    );
    host.sessionList = (_) => {'sessions': <Object>[], 'nextCursor': 200};
    await expectLater(repository.sessions(), throwsFormatException);
  });
}
