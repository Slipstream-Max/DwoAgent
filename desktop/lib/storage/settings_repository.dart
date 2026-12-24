import 'dwo_storage.dart';
import '../l10n/dwo_l10n.dart';

/// 主题模式。前端自己的偏好，与后端配置无关。
enum DwoThemeMode { system, light, dark }

/// 前端 UI 设置的读写。
class SettingsRepository {
  SettingsRepository(this._storage);

  final DwoStorage _storage;

  /// `themeMode` 和 `ui` 是同一个 JSON 里的两块：两个保存并发时各自
  /// 读旧值 → 改自己那块 → 整份写回，后完成的那次会把前一块吞掉。
  /// 读改写整条串起来。
  Future<void> _writeTail = Future.value();

  Future<DwoThemeMode> readThemeMode() async {
    await _writeTail;
    final settings = await _settings();
    return switch (settings['themeMode']) {
      'light' => DwoThemeMode.light,
      'dark' => DwoThemeMode.dark,
      _ => DwoThemeMode.system,
    };
  }

  Future<void> writeThemeMode(DwoThemeMode mode) =>
      _update((settings) => settings['themeMode'] = mode.name);

  Future<DwoLanguage> readLanguage() async {
    await _writeTail;
    final settings = await _settings();
    return DwoLanguage.fromCode(settings['language'] as String?);
  }

  Future<void> writeLanguage(DwoLanguage language) =>
      _update((settings) => settings['language'] = language.name);

  /// 设置页那份 UI 偏好（`settings` JSON 里的 `ui` 一块）。
  ///
  /// 主题不在里面 —— 它由 `ThemeController` 写在顶层 `themeMode`。
  Future<Map<String, Object?>> readUiSettings() async {
    await _writeTail;
    final settings = await _settings();
    final raw = settings['ui'];
    return raw is Map<String, Object?> ? {...raw} : <String, Object?>{};
  }

  Future<void> writeUiSettings(Map<String, Object?> ui) =>
      _update((settings) => settings['ui'] = ui);

  Future<void> updateUiSettings(Map<String, Object?> patch) =>
      _update((settings) {
        final raw = settings['ui'];
        final ui = raw is Map
            ? Map<String, Object?>.from(raw)
            : <String, Object?>{};
        ui.addAll(patch);
        settings['ui'] = ui;
      });

  /// 通知偏好（`settings` JSON 顶层的 `notifications`）：桌面提醒的三档
  /// 开关和提示音。频道账号的跨会话开关不在本地，跟着 daemon 的账号走。
  Future<Map<String, Object?>> readNotificationSettings() async {
    await _writeTail;
    final settings = await _settings();
    final raw = settings['notifications'];
    return raw is Map<String, Object?> ? {...raw} : <String, Object?>{};
  }

  Future<void> writeNotificationSettings(Map<String, Object?> value) =>
      _update((settings) => settings['notifications'] = value);

  Future<void> _update(void Function(Map<String, Object?> settings) mutate) {
    final result = _writeTail.then((_) async {
      final settings = await _settings();
      mutate(settings);
      await _storage.write(StorageKeys.settings, settings);
    });
    _writeTail = result.then((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<Map<String, Object?>> _settings() async {
    final raw = await _storage.read(StorageKeys.settings);
    return raw is Map<String, Object?> ? {...raw} : <String, Object?>{};
  }
}
