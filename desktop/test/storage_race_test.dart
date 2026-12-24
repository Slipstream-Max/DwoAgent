import 'dart:io';

import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/settings_repository.dart';
import 'package:dwo_desktop/features/theme/state/theme_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('主题和 UI 设置并发保存不会互相覆盖', () async {
    final storage = InMemoryStorage();
    final repository = SettingsRepository(storage);

    await Future.wait([
      repository.writeThemeMode(DwoThemeMode.dark),
      repository.writeUiSettings({'uiFontSize': 15}),
    ]);

    final raw =
        await storage.read(StorageKeys.settings) as Map<String, Object?>;
    expect(raw['themeMode'], 'dark');
    expect(raw['ui'], {'uiFontSize': 15});
  });

  test('更新 UI 偏好时保留其他和未来版本的键', () async {
    final storage = InMemoryStorage();
    final repository = SettingsRepository(storage);
    await repository.writeUiSettings({
      'uiFontSize': 15,
      'futurePreference': 'keep',
    });

    await repository.updateUiSettings({'inputPredictionEnabled': true});

    final ui = (await storage.read(StorageKeys.settings) as Map)['ui'];
    expect(ui, {
      'uiFontSize': 15,
      'futurePreference': 'keep',
      'inputPredictionEnabled': true,
    });
  });

  test('JsonFileStorage 并发写多个 key 后文件里都有', () async {
    final directory = await Directory.systemTemp.createTemp('dwo-storage-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}${Platform.pathSeparator}store.json');
    final storage = JsonFileStorage(file);

    await Future.wait([
      for (var index = 0; index < 10; index++) storage.write('k$index', index),
    ]);

    final loaded = await JsonFileStorage(file).snapshot();
    for (var index = 0; index < 10; index++) {
      expect(loaded['k$index'], index);
    }
  });

  test('连点两下主题切换，第二下基于第一下之后的值', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(themeControllerProvider.future);
    final controller = container.read(themeControllerProvider.notifier);

    final first = controller.toggle();
    final second = controller.toggle();
    await Future.wait([first, second]);

    expect(container.read(themeControllerProvider).value, DwoThemeMode.light);
  });
}
