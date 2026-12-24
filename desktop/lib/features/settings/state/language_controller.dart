import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../storage/storage_providers.dart';

/// 前端 UI 语言（本地偏好）。
class LanguageController extends AsyncNotifier<DwoLanguage> {
  int _setGeneration = 0;
  Future<void> _remoteTail = Future.value();

  @override
  Future<DwoLanguage> build() async {
    final language = await ref.read(settingsRepositoryProvider).readLanguage();
    DwoL10n.active = language;
    ref.listen(daemonConnectionProvider, (previous, next) {
      if (next != null && next != previous) {
        _queueRemote(DwoL10n.active, next);
      }
    });
    final connection = ref.read(daemonConnectionProvider);
    if (connection != null) _queueRemote(language, connection);
    return language;
  }

  Future<void> set(DwoLanguage language) async {
    final generation = ++_setGeneration;
    final previous = state;
    final previousActive = DwoL10n.active;
    // 先本地生效，控件立刻切过去；落盘失败再回滚最后一次选择。
    DwoL10n.active = language;
    state = AsyncData(language);
    try {
      await ref.read(settingsRepositoryProvider).writeLanguage(language);
      final connection = ref.read(daemonConnectionProvider);
      if (connection != null) _queueRemote(language, connection);
    } catch (_) {
      if (ref.mounted && generation == _setGeneration) {
        DwoL10n.active = previousActive;
        state = previous;
      }
      rethrow;
    }
  }

  void _queueRemote(DwoLanguage language, DaemonConnection connection) {
    _remoteTail = _remoteTail.then((_) async {
      if (!ref.mounted || ref.read(daemonConnectionProvider) != connection) {
        return;
      }
      if (!connection.supports('client.prefs.set')) return;
      try {
        await connection.rpc.clientPrefsSet({'language': language.name});
      } catch (_) {
        // The local UI preference remains authoritative; retry on reconnect.
      }
    });
  }
}

final languageControllerProvider =
    AsyncNotifierProvider<LanguageController, DwoLanguage>(
      LanguageController.new,
    );
