import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/settings/widget/dwo_font_scale.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/management_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('字号拉到最大：壳层、聊天、设置页都不溢出', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = DwoMetrics.shellSize;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...guiFixtureOverrides,
          settingsControllerProvider.overrideWith(
            () => SettingsController(
              fixture: const SettingsSnapshot(
                uiFontSize: SettingsSnapshot.maxFontSize,
                chatFontSize: SettingsSnapshot.maxFontSize,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: DwoUiFontScale(child: ShellPage()),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      MediaQuery.textScalerOf(tester.element(find.byType(ShellPage))).scale(15),
      closeTo(20, 0.0001),
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Implement desktop shell'));
    await tester.pumpAndSettle();
    expect(
      MediaQuery.textScalerOf(tester.element(find.byType(ChatBody))).scale(15),
      closeTo(20, 0.0001),
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('本机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('字号拉到最大：工具 / 任务 / 频道页都不溢出', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = DwoMetrics.shellSize;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...managementGuiFixtures(
            settings: () => SettingsController(
              fixture: const SettingsSnapshot(
                uiFontSize: SettingsSnapshot.maxFontSize,
                chatFontSize: SettingsSnapshot.maxFontSize,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: DwoUiFontScale(child: ShellPage()),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final label in ['定制', '规划任务', '频道']) {
      await tester.tap(find.text(label).first);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$label 页溢出');
      if (label == '规划任务') {
        await tester.tap(find.text('甘特'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '甘特视图溢出');
        await tester.tap(find.text('列表'));
        await tester.pumpAndSettle();
      }
    }
  });
}
