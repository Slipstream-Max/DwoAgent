@Tags(['golden'])
library;

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/page/settings_page.dart';
import 'package:dwo_desktop/features/settings/state/language_controller.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/management_fixtures.dart';

/// English shell screenshots: catch layout regressions from longer labels.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  setUp(() => DwoL10n.active = DwoLanguage.en);
  tearDown(() => DwoL10n.active = DwoLanguage.zh);

  testWidgets('English shell', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtureOverrides,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: DwoLanguage.en.locale,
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
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 设备菜单标题也要跟着语言走。
    await tester.tap(find.text('This machine').first);
    await tester.pumpAndSettle();
    expect(find.text('本机'), findsNothing);
    expect(find.text('Settings'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('device-menu-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Add device'), findsOneWidget);
    expect(find.text('添加设备'), findsNothing);
    await tester.tapAt(const Offset(600, 200));
    await tester.pumpAndSettle();

    expect(find.text('What should we do'), findsOneWidget);
    expect(find.text("'s"), findsOneWidget);
    expect(find.text('Board'), findsOneWidget);

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_new_session_en.png'),
    );

    // 不选择项目：英文文案退成 `What should we do in here?`。
    await tester.tap(find.text('dwoagent').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('No project'));
    await tester.pumpAndSettle();
    expect(find.text('What should we do'), findsOneWidget);
    expect(find.text('here'), findsOneWidget);
    expect(find.text("'s"), findsNothing);
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_new_session_unassigned_en.png'),
    );

    // 选回项目，后面的会话截图保持原状态。
    await tester.tap(find.text('here'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('dwoagent').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Audit sidebar actions').first);
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_chat_en.png'),
    );
  });

  testWidgets('English settings', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: managementGuiFixtureOverrides,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: DwoLanguage.en.locale,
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
          home: Builder(
            builder: (context) => ColoredBox(
              color: context.dwo.surface,
              child: const SettingsPage(section: SettingsSection.general),
            ),
          ),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await container
        .read(languageControllerProvider.notifier)
        .set(DwoLanguage.en);
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(SettingsPage),
      matchesGoldenFile('goldens/settings_general_en.png'),
    );
  });
}
