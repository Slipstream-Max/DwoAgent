import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import 'settings_controller.dart';

/// Secrets are fetched separately and never included in settings snapshots.
final websocketTokenProvider = FutureProvider.autoDispose<String?>((ref) async {
  ref.listen(daemonEventsProvider, (_, next) {
    next.whenData((event) {
      if (event.name == 'websocket.changed' &&
          event.params['tokenReset'] == true) {
        ref.invalidateSelf();
      }
    });
  });
  final enabled = ref.watch(
    settingsControllerProvider.select(
      (state) => state.asData?.value.wsEnabled ?? false,
    ),
  );
  if (!enabled || ref.watch(daemonConnectionProvider) == null) return null;
  final result = await ref
      .watch(daemonRepositoryProvider)
      .object('websocket.token.get');
  return result['token'] as String?;
});
