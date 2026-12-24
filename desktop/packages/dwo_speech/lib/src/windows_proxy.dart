import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

final class _ProxyConfig extends Struct {
  @Int32()
  external int autoDetect;
  external Pointer<Utf16> autoConfigUrl;
  external Pointer<Utf16> proxy;
  external Pointer<Utf16> bypass;
}

/// Desktop GUI apps rarely inherit HTTPS_PROXY. Use the user's static Windows
/// proxy for the model download if there is no environment override.
void configureWindowsProxy(HttpClient client) {
  final getConfig = DynamicLibrary.open('winhttp.dll')
      .lookupFunction<
        Int32 Function(Pointer<_ProxyConfig>),
        int Function(Pointer<_ProxyConfig>)
      >('WinHttpGetIEProxyConfigForCurrentUser');
  final free = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('GlobalFree');
  final config = calloc<_ProxyConfig>();
  try {
    if (getConfig(config) == 0 || config.ref.proxy == nullptr) return;
    final entries = config.ref.proxy.toDartString().split(';');
    final proxy = entries
        .map((s) => s.trim())
        .firstWhere(
          (s) => s.startsWith('https=') || !s.contains('='),
          orElse: () => '',
        )
        .replaceFirst('https=', '');
    if (proxy.isEmpty) return;
    final bypass = config.ref.bypass == nullptr
        ? <String>[]
        : config.ref.bypass.toDartString().toLowerCase().split(';');
    client.findProxy = (uri) {
      final override = HttpClient.findProxyFromEnvironment(uri);
      if (override != 'DIRECT' || uri.scheme != 'https') return override;
      if (bypass.any(
        (host) =>
            host == uri.host ||
            host == '*' ||
            (host.startsWith('*.') && uri.host.endsWith(host.substring(1))),
      )) {
        return 'DIRECT';
      }
      return 'PROXY $proxy; DIRECT';
    };
  } finally {
    for (final s in [
      config.ref.proxy,
      config.ref.autoConfigUrl,
      config.ref.bypass,
    ]) {
      if (s != nullptr) free(s.cast());
    }
    calloc.free(config);
  }
}
