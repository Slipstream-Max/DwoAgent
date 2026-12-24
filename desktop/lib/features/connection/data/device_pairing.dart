import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zxing_lib/common.dart' as zxing;
import 'package:zxing_lib/qrcode.dart' as zxing;
import 'package:zxing_lib/zxing.dart' as zxing;

import '../../../daemon/daemon_connection.dart';
import '../data/connection_repository.dart';
import '../model/connection_profile.dart';
import 'connect_bridge.dart';
import 'device_name.dart';

final localDeviceConnectionProvider =
    FutureProvider.autoDispose<DaemonConnection?>((ref) async {
      final active = ref.watch(daemonConnectionProvider);
      if (active == null || active.profile.isLocal) return active;
      final connector = ref.read(daemonConnectorProvider);
      DaemonConnection? local;
      ref.onDispose(() {
        if (local != null) unawaited(local.close());
      });
      final opened = await connector.open(
        const ConnectionProfile.local(),
        const ConnectionCredentials(),
      );
      if (!ref.mounted) {
        await opened.close();
        return null;
      }
      return local = opened;
    });

final localDeviceStatusProvider = FutureProvider.autoDispose<JsonObject?>((
  ref,
) async {
  final host = await ref.watch(localDeviceConnectionProvider.future);
  if (host == null || !host.supports('device.invite.add')) return null;
  return host.rpc.websocketGet();
});

final localDeviceRuntimeProvider = FutureProvider.autoDispose<JsonObject?>((
  ref,
) async {
  final host = await ref.watch(localDeviceConnectionProvider.future);
  if (host == null || !host.supports('daemon.get')) return null;
  return host.rpc.daemonGet();
});

class DeviceInvite {
  DeviceInvite({
    required this.hostId,
    required this.name,
    required this.token,
    required this.routes,
    required this.expires,
    this.lanPin,
  });

  final String hostId;
  final String name;
  final String token;
  final List<Uri> routes;
  final DateTime expires;
  final String? lanPin;

  String get link => Uri(
    scheme: 'dwo',
    host: 'pair',
    path: '/v2',
    fragment: base64Url
        .encode(
          utf8.encode(
            jsonEncode([
              hostId,
              name,
              token,
              routes.map((uri) => uri.toString()).toList(),
              expires.millisecondsSinceEpoch,
              lanPin,
            ]),
          ),
        )
        .replaceAll('=', ''),
  ).toString();

  static bool privateLanAddress(String host) {
    final ip = InternetAddress.tryParse(host);
    if (ip == null || ip.type != InternetAddressType.IPv4) return false;
    final a = ip.rawAddress;
    return a[0] == 10 ||
        a[0] == 192 && a[1] == 168 ||
        a[0] == 172 && a[1] >= 16 && a[1] <= 31;
  }

  static List<Uri>? parseRoutes(Object? endpoints, String? lanPin) {
    if (endpoints is! List || endpoints.isEmpty || endpoints.length > 8) {
      return null;
    }
    final routes = <Uri>[];
    for (final endpoint in endpoints) {
      if (endpoint is! String) return null;
      final route = Uri.tryParse(endpoint);
      if (route != null && isPeerRoute(route)) {
        if (!validPeerRoute(route) ||
            lanPin == null ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(lanPin)) {
          return null;
        }
        routes.add(route);
        continue;
      }
      if (route == null ||
          route.scheme != 'wss' ||
          route.host.isEmpty ||
          (InternetAddress.tryParse(route.host)?.isLoopback ?? false) ||
          route.userInfo.isNotEmpty ||
          route.hasQuery ||
          route.hasFragment ||
          !{'', '/'}.contains(route.path) ||
          route.port > 65535 ||
          route.port == 0 && route.hasPort ||
          privateLanAddress(route.host) && lanPin == null) {
        return null;
      }
      routes.add(route);
    }
    return routes;
  }

  static DeviceInvite? parse(String raw) {
    final text = raw.trim();
    if (text.length > 1700) return null;
    try {
      final uri = Uri.parse(text);
      if (uri.scheme != 'dwo' ||
          uri.host != 'pair' ||
          uri.path != '/v2' ||
          uri.hasQuery ||
          uri.userInfo.isNotEmpty ||
          uri.hasPort) {
        return null;
      }
      final parts = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(uri.fragment))),
      );
      if (parts is! List || parts.length != 6) return null;
      final id = parts[0];
      final name = parts[1];
      final token = parts[2];
      final endpoints = parts[3];
      final expiry = parts[4];
      final lanPin = parts[5];
      if (lanPin != null &&
          (lanPin is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(lanPin))) {
        return null;
      }
      if (id is! String ||
          !RegExp(r'^[0-9a-f-]{36}$').hasMatch(id) ||
          name is! String ||
          !validDeviceName(name) ||
          token is! String ||
          !RegExp(r'^[a-zA-Z0-9_-]{43}$').hasMatch(token) ||
          expiry is! int) {
        return null;
      }
      final routes = parseRoutes(endpoints, lanPin as String?);
      if (routes == null) {
        return null;
      }
      return DeviceInvite(
        hostId: id,
        name: name,
        token: token,
        routes: routes,
        expires: DateTime.fromMillisecondsSinceEpoch(expiry),
        lanPin: lanPin,
      );
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }
}

Future<DeviceInvite> createDeviceInvite(DwoRpcClient rpc) async {
  final result = await rpc.call('device.invite.add');
  final link = result['inviteLink'];
  final invite = link is String ? DeviceInvite.parse(link) : null;
  if (invite == null) {
    throw const FormatException('Expected a Dwo v2 invitation');
  }
  return invite;
}

HttpClient? pinnedLanClient(Uri route, String? pin) {
  if (pin == null ||
      (!DeviceInvite.privateLanAddress(route.host) &&
          route.host != '127.0.0.1')) {
    return null;
  }
  final client = HttpClient(context: SecurityContext(withTrustedRoots: false));
  client.findProxy = (_) => 'DIRECT';
  client.badCertificateCallback = (certificate, host, port) =>
      host == route.host &&
      port == (route.hasPort ? route.port : 443) &&
      sha256.convert(certificate.der).toString() == pin;
  return client;
}

Future<T> withDeviceRoute<T>(
  Uri route,
  String? pin,
  String token,
  Future<T> Function(Uri endpoint, HttpClient? client, Duration timeout) open,
) async {
  final peer = isPeerRoute(route);
  if (peer && (pin == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(pin))) {
    throw const FormatException('Peer certificate pin required');
  }
  final endpoint = peer ? await dialPeer(route, token) : route;
  final client = pinnedLanClient(endpoint, pin);
  try {
    return await open(
      endpoint,
      client,
      peer ? const Duration(seconds: 21) : const Duration(seconds: 5),
    );
  } finally {
    client?.close();
  }
}

Future<WebSocket> openPairingSocket(DeviceInvite invite) async {
  final (_, winner) = await firstConnected<WebSocket>(
    invite.routes,
    (route) => withDeviceRoute(route, invite.lanPin, invite.token, (
      endpoint,
      client,
      timeout,
    ) async {
      final connecting = WebSocket.connect(
        endpoint.replace(path: '/pair').toString(),
        headers: {'Authorization': 'Bearer ${invite.token}'},
        customClient: client,
      );
      try {
        return await connecting.timeout(timeout);
      } catch (_) {
        unawaited(
          connecting.then<void>((socket) async {
            await socket.close();
          }, onError: (Object _) {}),
        );
        rethrow;
      }
    }),
    (socket) async {
      await socket.close();
    },
  );
  return winner;
}

bool _isPngOrJpeg(Uint8List bytes) {
  final isPng =
      bytes.length >= 4 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47;
  final isJpeg =
      bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff;
  return isPng || isJpeg;
}

Future<String?> decodeDeviceInviteImage(Uint8List bytes) async {
  if (bytes.length > 10 * 1024 * 1024 || !_isPngOrJpeg(bytes)) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? frameImage;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final srcWidth = descriptor.width;
    final srcHeight = descriptor.height;
    if (srcWidth <= 0 || srcHeight <= 0 || srcWidth * srcHeight > 20000000) {
      return null;
    }
    int? targetWidth;
    int? targetHeight;
    if (srcWidth > 1800 || srcHeight > 1800) {
      if (srcWidth >= srcHeight) {
        targetWidth = 1800;
        targetHeight = math.max(1, (srcHeight * 1800 / srcWidth).round());
      } else {
        targetHeight = 1800;
        targetWidth = math.max(1, (srcWidth * 1800 / srcHeight).round());
      }
    }
    codec = await descriptor.instantiateCodec(
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
    frameImage = (await codec.getNextFrame()).image;
    final width = frameImage.width;
    final height = frameImage.height;
    final data = await frameImage.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (data == null) return null;
    final rgba = Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    return await compute(_decodeQrRgba, (rgba, width, height));
  } catch (_) {
    return null;
  } finally {
    frameImage?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

String? _decodeQrRgba((Uint8List, int, int) payload) {
  final (rgba, width, height) = payload;
  try {
    final pixelCount = width * height;
    if (rgba.length < pixelCount * 4) return null;
    final rgb = Int32List(pixelCount);
    for (var i = 0, p = 0; i < pixelCount; i++, p += 4) {
      final a = rgba[p + 3];
      final r = a == 255 ? rgba[p] : (rgba[p] * a + 255 * (255 - a)) ~/ 255;
      final g = a == 255
          ? rgba[p + 1]
          : (rgba[p + 1] * a + 255 * (255 - a)) ~/ 255;
      final b = a == 255
          ? rgba[p + 2]
          : (rgba[p + 2] * a + 255 * (255 - a)) ~/ 255;
      rgb[i] = (r << 16) | (g << 8) | b;
    }
    return _readQr(zxing.RGBLuminanceSource(width, height, rgb));
  } catch (_) {
    return null;
  }
}

/// CameraX and AVFoundation both expose the Y plane first in YUV420.
/// Pass only this plane to the isolate and crop row padding, not image pixels.
Future<String?> decodeDeviceInviteLuma(
  Uint8List bytes, {
  required int width,
  required int height,
  required int bytesPerRow,
}) async {
  if (width <= 0 ||
      height <= 0 ||
      bytesPerRow < width ||
      bytes.length < (height - 1) * bytesPerRow + width) {
    return null;
  }
  return compute(_decodeQrLuma, (bytes, width, height, bytesPerRow));
}

String? _decodeQrLuma((Uint8List, int, int, int) payload) {
  final (bytes, width, height, stride) = payload;
  return _readQr(
    zxing.PlanarYUVLuminanceSource(bytes, stride, height, width: width),
  );
}

String? _readQr(zxing.LuminanceSource source) {
  try {
    final bitmap = zxing.BinaryBitmap(zxing.HybridBinarizer(source));
    return zxing.QRCodeReader()
        .decode(bitmap, zxing.DecodeHint(tryHarder: true))
        .text;
  } catch (_) {
    return null;
  }
}
