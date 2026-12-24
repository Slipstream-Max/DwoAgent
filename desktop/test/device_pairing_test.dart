import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dwo_desktop/design/components/dwo_field.dart';
import 'package:dwo_desktop/design/components/dwo_qr_code.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/connection/data/device_pairing.dart';
import 'package:dwo_desktop/features/connection/dialog/device_pairing_dialog.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

DeviceInvite _invite({String scheme = 'wss', String? pin}) => DeviceInvite(
  hostId: '89e2679a-957f-4bd4-ac56-92e6b45725fa',
  name: '台式机',
  token: 'A' * 43,
  routes: [
    Uri.parse('$scheme://192.168.100.42:7878/'),
    Uri.parse('wss://example.test/'),
  ],
  expires: DateTime(2030),
  lanPin: pin,
);

void main() {
  testWidgets('the add-device dialog offers link and image-file pairing', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          localizationsDelegates: const [DwoL10n.delegate],
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDevicePairing(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Invite a device'), findsOneWidget);
    await tester.tap(find.text('Connect to another device'));
    await tester.pumpAndSettle();

    expect(find.byType(DwoField), findsOneWidget);
    expect(find.byType(DwoInput), findsOneWidget);
    expect(find.text('Paste link'), findsOneWidget);
    expect(find.text('Choose QR image'), findsOneWidget);
    await tester.enterText(find.byType(EditableText), 'invalid-link');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Request pairing'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid Dwo invite link.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('device invites require TLS and a pin for LAN routes', () {
    expect(DeviceInvite.parse(_invite().link), isNull);
    expect(
      DeviceInvite.parse(_invite(scheme: 'ws', pin: 'a' * 64).link),
      isNull,
    );
    final invite = _invite(pin: 'a' * 64);
    expect(invite.link, startsWith('dwo://pair/v2#'));
    expect(DeviceInvite.parse(invite.link.replaceFirst('/v2', '/v1')), isNull);
    final result = DeviceInvite.parse(invite.link)!;
    expect(result.routes, invite.routes);
    expect(result.lanPin, invite.lanPin);
    expect(result.name, invite.name);
  });

  for (final peerRoutes in [false, true]) {
    testWidgets(
      'gallery and rotated camera frames read the same Dwo invitation (peers: $peerRoutes)',
      (tester) async {
        final invite = _invite(pin: 'a' * 64);
        if (peerRoutes) {
          invite.routes.addAll([
            Uri.parse('iroh://${'a' * 64}/'),
            Uri.parse('easytier://${'b' * 64}/'),
          ]);
        }
        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: RepaintBoundary(
                key: key,
                child: ColoredBox(
                  color: Colors.white,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: DwoQrCode(
                      data: invite.link,
                      color: const Color(0xff111318),
                      size: 108,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final rendered = await boundary.toImage(pixelRatio: 4);
          final data = (await rendered.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          final rgba = (await rendered.toByteData())!;
          final width = rendered.height;
          final height = rendered.width;
          rendered.dispose();
          expect(
            await decodeDeviceInviteImage(data.buffer.asUint8List()),
            invite.link,
          );
          // A camera may deliver a rotated image with padding after each row.
          final stride = width + 24;
          final yPlane = Uint8List(stride * height);
          for (var y = 0; y < height; y++) {
            for (var x = 0; x < width; x++) {
              yPlane[y * stride + x] = rgba.getUint8(
                ((width - x - 1) * height + y) * 4,
              );
            }
          }
          expect(
            await decodeDeviceInviteLuma(
              yPlane,
              width: width,
              height: height,
              bytesPerRow: stride,
            ),
            invite.link,
          );
        });
        expect(tester.takeException(), isNull);
      },
    );
  }

  test('a truncated camera frame is ignored', () async {
    expect(
      await decodeDeviceInviteLuma(
        Uint8List(64),
        width: 8,
        height: 8,
        bytesPerRow: 12,
      ),
      isNull,
    );
  });
}
