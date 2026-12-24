// Opt in through backend/crates/dwo-server/tests/mobile_client.rs only.
// The Rust test owns the temporary host, desktop approval and terminal grant.
import 'dart:io';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/connection/data/connection_repository.dart';
import 'package:dwo_desktop/features/connection/data/device_pairing.dart';
import 'package:dwo_desktop/features/connection/data/pairing_handshake.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/protocol/acp/terminal_text.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final link = Platform.environment['DWO_LIVE_MOBILE_INVITE'];
  final workspace = Platform.environment['DWO_LIVE_MOBILE_WORKSPACE'];

  test(
    'mobile client pairs over WSS, reconnects and runs a permitted shell',
    () async {
      // Use the real network stack. A widget test binding stubs HttpClient.
      WidgetsFlutterBinding.ensureInitialized();
      File marker(String phase) => File('$workspace/$phase');
      Future<void> waitFor(String phase) async {
        final timer = Stopwatch()..start();
        while (!await marker(phase).exists()) {
          if (timer.elapsed > const Duration(seconds: 10)) {
            fail('Desktop did not signal $phase');
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }

      Matcher rpcFailure(String code) =>
          throwsA(isA<DwoRpcException>().having((e) => e.code, 'code', code));

      await marker('started').create();
      final invite = DeviceInvite.parse(link!);
      if (invite == null ||
          invite.lanPin == null ||
          !invite.routes.every(
            (r) => r.scheme == 'wss' && DeviceInvite.privateLanAddress(r.host),
          )) {
        fail('Expected a pinned LAN-only invitation from the test host');
      }
      final pairing = PairingHandshakeSession();
      addTearDown(pairing.cancel);
      await marker('pairing').create();
      final outcome = await pairing
          .run(invite)
          .timeout(const Duration(seconds: 20));
      if (outcome is! PairingHandshakeAccepted) {
        fail('Unexpected pairing result: ${outcome.runtimeType}');
      }
      await marker('paired').create();
      final profile = ConnectionProfile(
        id: invite.hostId,
        name: invite.name,
        address: invite.routes.first.toString(),
        alternateAddresses: invite.routes
            .skip(1)
            .map((uri) => uri.toString())
            .toList(),
        pairingHostId: invite.hostId,
        lanPin: invite.lanPin,
      );
      final credentials = ConnectionCredentials(token: outcome.token);
      const connector = DaemonConnector(LocalDaemonLauncher());

      final first = await connector.open(profile, credentials);
      late final String sessionId;
      try {
        await marker('connected').create();
        expect(first.endpoint?.scheme, 'wss');
        final session = (await first.rpc.sessions()).single;
        expect(session['title'], 'Mobile live test');
        sessionId = session['sessionId']! as String;
        final deviceId = await marker('device-id').readAsString();
        expect(deviceId.isNotEmpty, isTrue);
        await expectLater(
          first.rpc.call(
            'device.terminal.set',
            params: {'id': deviceId, 'allow': true},
          ),
          rpcFailure('permission_denied'),
        );
        await marker('self-grant-refused').create();
        await expectLater(
          first.rpc.call('terminal.open', params: {'sessionId': sessionId}),
          rpcFailure('permission_denied'),
        );
      } finally {
        await first.close();
      }
      // Synchronize consent explicitly, never rely on timing or resend a command.
      await marker('denied').create();
      await waitFor('authorized');

      final second = await connector.open(profile, credentials);
      try {
        await marker('reconnected').create();
        expect(second.endpoint?.scheme, 'wss');
        expect((await second.rpc.sessions()).single['sessionId'], sessionId);
        expect(second.supports('terminal.open'), isTrue);
        final terminal = await second.rpc.call(
          'terminal.open',
          params: {'sessionId': sessionId},
        );
        final handle = {'terminalId': terminal['terminalId']! as String};
        try {
          await marker('opened').create();
          expect(terminal['exited'], isFalse);
          expect(
            await FileSystemEntity.identical(
              terminal['cwd']! as String,
              workspace!,
            ),
            isTrue,
          );
          // Same paired device and workspace, different connection. The owner
          // must still be able to read the terminal after this refused read.
          final other = await connector.open(profile, credentials);
          try {
            await expectLater(
              other.rpc.call('terminal.read', params: handle),
              rpcFailure('not_found'),
            );
          } finally {
            await other.close();
          }
          await marker('isolated').create();
          final command = Platform.isWindows
              ? 'Write-Output (20+22)\r'
              : 'echo \$((20+22))\r';
          await second.rpc.call(
            'terminal.write',
            params: {...handle, 'input': command},
          );
          await marker('sent').create();
          var output = terminal['output']! as String;
          final deadline = Stopwatch()..start();
          while (deadline.elapsed < const Duration(seconds: 20)) {
            final chunk = await second.rpc.call(
              'terminal.read',
              params: handle,
            );
            output += chunk['output']! as String;
            if (renderTerminalText(output)
                .split('\n')
                .any((line) => line.trim() == '42')) {
              await marker('answer').create();
              break;
            }
            if (chunk['exited'] == true) break;
          }
          expect(
            await marker('answer').exists(),
            isTrue,
            reason: 'No arithmetic result in the rendered PTY',
          );
        } finally {
          final response = await second.rpc.call(
            'terminal.close',
            params: handle,
          );
          expect(response['closed'], isTrue);
        }
        await marker('closed').create();

        // Revoke with a live PTY, no pending read and no client-side close.
        final active = await second.rpc.call(
          'terminal.open',
          params: {'sessionId': sessionId},
        );
        final activeId = active['terminalId']! as String;
        expect(active['exited'], isFalse);
        final disconnected = second.transport.sessionEvents
            .handleError((Object _) {})
            .drain<void>();
        await marker('revoke-requested').create();
        await waitFor('revoked');
        await disconnected.timeout(const Duration(seconds: 5));
        await expectLater(
          second.rpc.call(
            'terminal.write',
            params: {'terminalId': activeId, 'input': 'echo revoked\r'},
          ),
          throwsStateError,
        );
        await marker('disconnected').create();
      } finally {
        await second.close();
      }
      final afterRevoke = await connector.open(profile, credentials);
      try {
        // Only terminal access should be lost. The pairing must still work.
        expect(
          (await afterRevoke.rpc.sessions()).single['sessionId'],
          sessionId,
        );
        await expectLater(
          afterRevoke.rpc.call(
            'terminal.open',
            params: {'sessionId': sessionId},
          ),
          rpcFailure('permission_denied'),
        );
      } finally {
        await afterRevoke.close();
      }
      await marker('done').create();
    },
    skip: link == null || workspace == null,
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
