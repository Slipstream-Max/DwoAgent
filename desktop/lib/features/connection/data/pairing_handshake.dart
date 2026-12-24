import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';

import 'device_name.dart';
import 'device_pairing.dart';

const _qrImageMaxBytes = 10 * 1024 * 1024;
const _pairingTimeout = Duration(minutes: 15, seconds: 5);

const _qrImageTypes = [
  XTypeGroup(
    label: 'QR code image',
    extensions: ['png', 'jpg', 'jpeg'],
    uniformTypeIdentifiers: ['public.png', 'public.jpeg'],
  ),
];

/// Result of picking and decoding a QR image from the OS gallery/file picker.
sealed class GalleryInvitePickResult {
  const GalleryInvitePickResult();
}

final class GalleryInviteCancelled extends GalleryInvitePickResult {
  const GalleryInviteCancelled();
}

final class GalleryInviteDecoded extends GalleryInvitePickResult {
  const GalleryInviteDecoded({required this.invite, required this.filename});

  final DeviceInvite invite;
  final String filename;
}

final class GalleryInviteInvalid extends GalleryInvitePickResult {
  const GalleryInviteInvalid();
}

final class GalleryInviteReadError extends GalleryInvitePickResult {
  const GalleryInviteReadError();
}

/// Opens the system image picker and decodes a `dwo://pair/` QR code if present.
Future<GalleryInvitePickResult> pickDeviceInviteImage() async {
  try {
    final file = await openFile(acceptedTypeGroups: _qrImageTypes);
    if (file == null) return const GalleryInviteCancelled();
    final text = await file.length() <= _qrImageMaxBytes
        ? await decodeDeviceInviteImage(await file.readAsBytes())
        : null;
    final invite = text == null ? null : DeviceInvite.parse(text);
    if (invite == null) return const GalleryInviteInvalid();
    return GalleryInviteDecoded(invite: invite, filename: file.name);
  } catch (_) {
    return const GalleryInviteReadError();
  }
}

/// Outcome of a WebSocket pairing handshake with a host daemon.
sealed class PairingHandshakeOutcome {
  const PairingHandshakeOutcome();
}

final class PairingHandshakeAccepted extends PairingHandshakeOutcome {
  const PairingHandshakeAccepted(this.token);

  final String token;
}

final class PairingHandshakeDeclined extends PairingHandshakeOutcome {
  const PairingHandshakeDeclined();
}

final class PairingHandshakeExpired extends PairingHandshakeOutcome {
  const PairingHandshakeExpired();
}

final class PairingHandshakeFailed extends PairingHandshakeOutcome {
  const PairingHandshakeFailed();
}

final class PairingHandshakeCancelled extends PairingHandshakeOutcome {
  const PairingHandshakeCancelled();
}

/// Manages a cancellable WebSocket pairing handshake shared by desktop & mobile.
class PairingHandshakeSession {
  WebSocket? _socket;
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    final socket = _socket;
    _socket = null;
    unawaited(socket?.close());
  }

  Future<PairingHandshakeOutcome> run(DeviceInvite invite) async {
    if (!invite.expires.isAfter(DateTime.now())) {
      return const PairingHandshakeExpired();
    }
    try {
      final deviceName = await pairingDeviceName();
      if (_cancelled) return const PairingHandshakeCancelled();
      final socket = await openPairingSocket(invite);
      if (_cancelled) {
        await socket.close();
        return const PairingHandshakeCancelled();
      }
      _socket = socket;
      socket.add(jsonEncode({'name': deviceName}));
      await for (final text in socket.timeout(_pairingTimeout)) {
        if (_cancelled) return const PairingHandshakeCancelled();
        final reply = jsonDecode(text as String) as Map;
        switch (reply['status']) {
          case 'waiting':
            continue;
          case 'accepted':
            return PairingHandshakeAccepted(reply['token'] as String);
          case 'declined':
            return const PairingHandshakeDeclined();
          default:
            return const PairingHandshakeExpired();
        }
      }
      return _cancelled
          ? const PairingHandshakeCancelled()
          : const PairingHandshakeFailed();
    } catch (_) {
      return _cancelled
          ? const PairingHandshakeCancelled()
          : const PairingHandshakeFailed();
    } finally {
      final socket = _socket;
      _socket = null;
      unawaited(socket?.close());
    }
  }
}
