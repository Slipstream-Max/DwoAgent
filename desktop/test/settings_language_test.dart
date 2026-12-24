import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/page/settings_page.dart';
import 'package:dwo_desktop/features/settings/state/language_controller.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/storage_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';
import 'support/scripted_repository.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('设置 / 常规：语言切换立即生效并落盘', (tester) async {
    final container = ProviderContainer(
      overrides: managementGuiFixtureOverrides,
    );
    addTearDown(container.dispose);

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) {
            final language =
                ref.watch(languageControllerProvider).value ?? DwoLanguage.zh;
            return MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: language.locale,
              supportedLocales: [
                for (final value in DwoLanguage.values) value.locale,
              ],
              localizationsDelegates: const [
                DwoL10n.delegate,
                // ignore: deprecated_member_use
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                // ignore: deprecated_member_use
                GlobalCupertinoLocalizations.delegate,
              ],
              theme: dwoMaterialTheme(Brightness.dark),
              home: const SettingsPage(section: SettingsSection.general),
              builder: (context, child) =>
                  Material(type: MaterialType.transparency, child: child),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认是具体的中文，不跟系统。
    expect(find.text('语言'), findsOneWidget);
    expect(find.text('外观'), findsOneWidget);
    expect(find.text('简体中文'), findsOneWidget);

    await tester.tap(find.text('简体中文'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();

    expect(find.text('Language'), findsOneWidget);
    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Theme'), findsOneWidget);
    expect(
      container.read(languageControllerProvider).asData?.value,
      DwoLanguage.en,
    );
    final stored = await container
        .read(storageProvider)
        .read(StorageKeys.settings);
    expect((stored as Map?)?['language'], 'en');

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('简体中文'));
    await tester.pumpAndSettle();
    expect(find.text('语言'), findsOneWidget);
    expect(find.text('外观'), findsOneWidget);
  });

  testWidgets('切换语言保留当前页面状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = DwoMetrics.shellSize;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: managementGuiFixtureOverrides,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) {
            final language =
                ref.watch(languageControllerProvider).value ?? DwoLanguage.zh;
            return MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: language.locale,
              supportedLocales: [
                for (final value in DwoLanguage.values) value.locale,
              ],
              localizationsDelegates: const [
                DwoL10n.delegate,
                // ignore: deprecated_member_use
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                // ignore: deprecated_member_use
                GlobalCupertinoLocalizations.delegate,
              ],
              theme: dwoMaterialTheme(Brightness.dark),
              home: const ShellPage(),
              builder: (context, child) =>
                  Material(type: MaterialType.transparency, child: child),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('本机').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('device-menu-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加设备'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '保留我');
    await tester.pump();

    await container
        .read(languageControllerProvider.notifier)
        .set(DwoLanguage.en);
    await tester.pumpAndSettle();

    // 弹窗和输入内容都还在，只是标题换成了英文。
    expect(find.text('Add device'), findsWidgets);
    expect(find.text('保留我'), findsOneWidget);
  });

  test('语言偏好同步给 Host 的渠道帮助与提示', () async {
    final writes = <Map<String, Object?>>[];
    final repo = scriptedRepository(
      {'client.prefs.set': <String, Object?>{}},
      methods: ['client.prefs.set'],
      onRequest: (method, params) {
        if (method == 'client.prefs.set') writes.add(params);
      },
    );
    final container = ProviderContainer(
      overrides: [daemonConnectionProvider.overrideWithValue(repo.connection)],
    );
    addTearDown(() async {
      DwoL10n.active = DwoLanguage.zh;
      container.dispose();
      await repo.connection.close();
    });
    await container.read(languageControllerProvider.future);
    await container
        .read(languageControllerProvider.notifier)
        .set(DwoLanguage.en);
    for (var i = 0; i < 20 && writes.length < 2; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(writes.map((params) => params['language']), ['zh', 'en']);
  });
}
