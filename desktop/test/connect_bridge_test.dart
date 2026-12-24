import 'dart:async';

import 'package:dwo_desktop/features/connection/data/connect_bridge.dart';
import 'package:dwo_desktop/features/connection/data/device_pairing.dart';
import 'package:dwo_desktop/features/settings/dialog/tunnel_settings_dialog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final lan = Uri.parse('wss://192.168.1.2:7878/');
  final iroh = Uri.parse('iroh://${'a' * 64}/');
  final easy = Uri.parse('easytier://${'b' * 64}/');
  final tunnel = Uri.parse('wss://dwo.example.opentunnel.xyz/');

  test('all enabled channels travel in a single pinned invitation', () {
    final invite = DeviceInvite(
      hostId: '89e2679a-957f-4bd4-ac56-92e6b45725fa',
      name: 'Desktop',
      token: 'x' * 43,
      routes: [lan, iroh, easy, tunnel],
      expires: DateTime(2030),
      lanPin: 'c' * 64,
    );
    expect(invite.link, startsWith('dwo://pair/v2#'));
    final decoded = DeviceInvite.parse(invite.link)!;
    expect(decoded.routes, invite.routes);
    expect(decoded.lanPin, invite.lanPin);
    expect(DeviceInvite.parse(invite.link.replaceFirst('/v2', '/v1')), isNull);
  });

  test('peer routes cannot target arbitrary listeners or omit pins', () {
    expect(DeviceInvite.parseRoutes([iroh.toString()], null), isNull);
    for (final bad in [
      'iroh://host/',
      'easytier://${'1' * 64}:7890/',
      '${iroh}other',
      '$easy?target=localhost',
      'wss://127.0.0.1:8080/',
    ]) {
      expect(DeviceInvite.parseRoutes([bad], 'a' * 64), isNull, reason: bad);
    }
  });

  test(
    'slow local handshake does not hold up fallback or leak a socket',
    () async {
      final slow = Completer<String>();
      final opened = <Uri>[];
      final closed = <String>[];
      final winner = await firstConnected<String>(
        [lan, iroh, iroh, easy, tunnel],
        (route) async {
          opened.add(route);
          if (route == lan) return slow.future;
          if (route == iroh) throw StateError('offline');
          return route.scheme;
        },
        (value) async => closed.add(value),
        stagger: const Duration(milliseconds: 5),
      );
      expect(winner, (easy, 'easytier'));
      slow.complete('lan');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(closed, ['lan']);
      expect(opened, [lan, iroh, easy]);
    },
  );

  test('complete failure is reported when all providers fail', () async {
    await expectLater(
      firstConnected<void>(
        [iroh, easy],
        (_) async => throw StateError('offline'),
        (_) async {},
        stagger: Duration.zero,
      ),
      throwsStateError,
    );
  });

  test('only built-in channels can appear in settings', () {
    final settings = TunnelSnapshot.fromJson({
      'builtins': [
        for (final name in ['iroh', 'easytier', 'opentunnel'])
          {'id': 'builtin-$name', 'name': name, 'runtimeAvailable': true},
      ],
      'plugins': [
        {'id': 'opentunnel'},
      ],
      'enabled': true,
      'activeChannels': ['opentunnel', 'builtin-iroh'],
    });
    expect(settings.channels, hasLength(3));
    expect(settings.byId('opentunnel'), isNull);
    expect(settings.byId('builtin-iroh')!.runtimeAvailable, isTrue);
    expect(settings.activeChannels, {'builtin-iroh'});
  });
}
