import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../storage/settings_repository.dart';
import '../../../storage/storage_providers.dart';

/// 明暗主题（前端偏好，落在本地存储里）。
class ThemeController extends AsyncNotifier<DwoThemeMode> {
  int _setGeneration = 0;

  @override
  Future<DwoThemeMode> build() =>
      ref.read(settingsRepositoryProvider).readThemeMode();

  Future<void> set(DwoThemeMode mode) async {
    // 先本地生效：连点两下切换时，第二下要读到第一下已经切换后的值，
    // 否则两次都基于旧值算，双击等于只切了一次。
    final generation = ++_setGeneration;
    final previous = state;
    state = AsyncData(mode);
    try {
      await ref.read(settingsRepositoryProvider).writeThemeMode(mode);
    } catch (_) {
      // 失败时只有当自己还是最后一次切换才回滚；后一次已经接着切了就别盖它。
      if (ref.mounted && generation == _setGeneration) state = previous;
      rethrow;
    }
  }

  /// 在 light / dark 之间切换（`system` 视为 light 起跳）。
  Future<void> toggle() => set(switch (state.value) {
    DwoThemeMode.dark => DwoThemeMode.light,
    _ => DwoThemeMode.dark,
  });
}

final themeControllerProvider =
    AsyncNotifierProvider<ThemeController, DwoThemeMode>(ThemeController.new);
