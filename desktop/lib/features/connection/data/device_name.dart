import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _pairingChannel = MethodChannel('com.dwoagent.mobile/pairing');
final _unsafeCharacters = RegExp(
  r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
);
final _placeholder = RegExp(
  r'^(?:localhost(?:\..*)?|ip6-localhost|127(?:\.\d+){3}|0\.0\.0\.0|\[?::1\]?|unknown|\(none\))$',
  caseSensitive: false,
);

/// Names in the pairing protocol are limited to 64 Unicode scalar values.
bool validDeviceName(String name) {
  final value = name.trim();
  return value.isNotEmpty &&
      value.runes.length <= 64 &&
      !_unsafeCharacters.hasMatch(value) &&
      !_placeholder.hasMatch(value);
}

String? _displayName(String? raw) {
  final clean = raw?.replaceAll(_unsafeCharacters, '').trim() ?? '';
  final name = String.fromCharCodes(clean.runes.take(64)).trim();
  return validDeviceName(name) ? name : null;
}

/// The phone's system name takes precedence over its model and platform.
/// Do not use a mobile network hostname, which is often just "localhost".
Future<String> pairingDeviceName() async {
  final fallback = switch (defaultTargetPlatform) {
    TargetPlatform.android => 'Android',
    TargetPlatform.iOS => 'iOS',
    _ => null,
  };
  if (fallback == null) {
    try {
      return _displayName(Platform.localHostname) ?? Platform.operatingSystem;
    } on OSError {
      return Platform.operatingSystem;
    }
  }
  try {
    final info = await _pairingChannel
        .invokeMapMethod<String, String?>('deviceInfo')
        .timeout(const Duration(seconds: 2));
    final name = _displayName(info?['name']);
    // iOS may supply the device family in place of the user-assigned name.
    final generic =
        name == fallback ||
        (defaultTargetPlatform == TargetPlatform.iOS &&
            (name == 'iPhone' || name == 'iPad'));
    if (name != null && !generic) return name;
    return _displayName(info?['model']) ?? fallback;
  } on MissingPluginException {
    return fallback;
  } on PlatformException {
    return fallback;
  } on TimeoutException {
    return fallback;
  }
}
