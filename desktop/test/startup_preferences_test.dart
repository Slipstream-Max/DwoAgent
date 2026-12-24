import 'dart:async';

import 'package:dwo_desktop/app.dart';
import 'package:dwo_desktop/app_shell/provider_scope.dart';
import 'package:dwo_desktop/design/components/dwo_brand_mark.dart';
import 'package:dwo_desktop/features/connection/widget/local_connection_gate.dart';
import 'package:dwo_desktop/features/settings/state/language_controller.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/theme/state/theme_controller.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/settings_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/management_fixtures.dart';

class _DelayedStorage extends InMemoryStorage {
  _DelayedStorage(super.seed);
  final ready = Completer<void>();

  @override
  Future<Object?> read(String key) async {
    await ready.future;
    return super.read(key);
  }
}

void main() {
  test(
    'startup waits for theme, language and UI preferences together',
    () async {
      final storage = _DelayedStorage({
        StorageKeys.settings: {
          'themeMode': 'light',
          'language': 'en',
          'ui': {'uiFontSize': 18},
        },
      });
      var prepared = false;
      final preparation = prepareDwoContainer(storage: storage).then((value) {
        prepared = true;
        return value;
      });
      await Future<void>.delayed(Duration.zero);
      expect(prepared, isFalse);
      storage.ready.complete();
      final container = await preparation;
      addTearDown(container.dispose);
      expect(
        container.read(themeControllerProvider).requireValue,
        DwoThemeMode.light,
      );
      expect(
        container.read(languageControllerProvider).requireValue,
        DwoLanguage.en,
      );
      expect(
        container.read(settingsControllerProvider).requireValue.uiFontSize,
        18,
      );
    },
  );

  for (final saved in [DwoThemeMode.light, DwoThemeMode.dark]) {
    testWidgets(
      'first frame uses saved ${saved.name}, not the opposite system theme',
      (tester) async {
        tester.view.physicalSize = const Size(1192, 755);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final expected = saved == DwoThemeMode.light
            ? Brightness.light
            : Brightness.dark;
        tester.binding.platformDispatcher.platformBrightnessTestValue =
            expected == Brightness.light ? Brightness.dark : Brightness.light;
        addTearDown(
          tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
        );
        final storage = InMemoryStorage({
          StorageKeys.settings: {'themeMode': saved.name, 'language': 'en'},
        });
        final container = await prepareDwoContainer(
          storage: storage,
          overrides: [
            ...managementGuiFixtureOverrides,
            localStartupProvider.overrideWith((ref) async {}),
          ],
        );
        await tester.pumpWidget(
          DwoProviderScope(
            storage: storage,
            container: container,
            child: const DwoApp(),
          ),
        );
        final context = tester.element(find.byType(DwoBrandMark));
        expect(ProviderScope.containerOf(context), same(container));
        expect(Theme.of(context).brightness, expected);
        expect(Localizations.localeOf(context).languageCode, 'en');
        await tester.pump();
        expect(Theme.of(context).brightness, expected);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
