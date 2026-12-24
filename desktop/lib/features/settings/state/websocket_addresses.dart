import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../model/settings_models.dart';
import 'settings_controller.dart';

final websocketAddressesProvider = FutureProvider.autoDispose<List<String>>((
  ref,
) async {
  final settings = ref.watch(settingsControllerProvider).asData?.value;
  final connection = ref.watch(daemonConnectionProvider);
  if (settings == null || !settings.wsEnabled || connection == null) return [];
  if (settings.wsMode == WebsocketMode.local) {
    return ['ws://127.0.0.1:${settings.wsPort}'];
  }
  if (!connection.profile.isLocal) {
    // A remote endpoint may be a TLS proxy. Preserve its known reachable URL;
    // local interface discovery would otherwise expose this client's IPs.
    return [connection.profile.endpoint!.toString()];
  }
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  );
  return {
    for (final interface in interfaces)
      for (final address in interface.addresses)
        if (!address.isLoopback) 'ws://${address.address}:${settings.wsPort}',
  }.toList()..sort();
});
