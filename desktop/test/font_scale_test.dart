import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/app.dart';
import 'package:dwo_desktop/app_shell/glass_router.dart';
import 'package:dwo_desktop/features/connection/widget/local_connection_gate.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/settings/widget/dwo_font_scale.dart';

void main() {
  test('字号基准：界面与聊天统一用 15 作 1.0', () {
    expect(dwoUiFontScale(15), 1.0);
    expect(dwoChatFontScale(15), 1.0);
    expect(dwoUiFontScale(20), closeTo(4 / 3, 0.0001));
    expect(dwoChatFontScale(8), closeTo(11 / 15, 0.0001));
  });

  testWidgets('字号设置真的落到 MediaQuery：界面和聊天各管各的', (tester) async {
    final container = ProviderContainer(
      overrides: [
        settingsControllerProvider.overrideWith(
          () => SettingsController(
            fixture: const SettingsSnapshot(uiFontSize: 18, chatFontSize: 20),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    late TextScaler uiScaler;
    late TextScaler chatScaler;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: DwoUiFontScale(
            child: Builder(
              builder: (context) {
                uiScaler = MediaQuery.textScalerOf(context);
                return DwoChatFontScale(
                  child: Builder(
                    builder: (context) {
                      chatScaler = MediaQuery.textScalerOf(context);
                      return const SizedBox.shrink();
                    },
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(uiScaler.scale(15), closeTo(18, 0.0001));
    // 聊天与界面共用 15 基准，但各自独立：界面 18 时聊天仍是 15 × 20/15。
    expect(chatScaler.scale(15), closeTo(20, 0.0001));

    await container.read(settingsControllerProvider.notifier).setUiFontSize(20);
    await tester.pumpAndSettle();
    expect(uiScaler.scale(15), closeTo(20, 0.0001));
    expect(chatScaler.scale(15), closeTo(20, 0.0001));

    await container
        .read(settingsControllerProvider.notifier)
        .setChatFontSize(12);
    await tester.pumpAndSettle();
    expect(uiScaler.scale(15), closeTo(20, 0.0001));
    expect(chatScaler.scale(15), closeTo(12, 0.0001));
  });

  testWidgets('应用根上确实套了界面字号', (tester) async {
    tester.view.physicalSize = const Size(1192, 755);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStartupProvider.overrideWith((ref) async {}),
          settingsControllerProvider.overrideWith(
            () => SettingsController(
              fixture: const SettingsSnapshot(uiFontSize: 20),
            ),
          ),
        ],
        child: const DwoApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final router = tester.element(find.byType(DwoGlassRouter));
    expect(MediaQuery.textScalerOf(router).scale(15), closeTo(20, 0.0001));
  });
}
