import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/widget/settings_detail.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/management_fixtures.dart';

void main() {
  test('WebSocket port and mode save independently; invalid ports never reach backend', () async {
    resetManagementCommandCalls();
    final container = ProviderContainer(overrides: managementFixtureOverrides);
    addTearDown(container.dispose);
    await container.read(settingsControllerProvider.future);
    final controller = container.read(settingsControllerProvider.notifier);
    expect(await controller.setWsPort('9001'), isTrue);
    expect(managementCommandCalls.last.method, 'websocket.set');
    expect(managementCommandCalls.last.params, {'port': 9001});
    expect(await controller.setWsMode(WebsocketMode.lan), isTrue);
    expect(managementCommandCalls.last.method, 'websocket.set');
    expect(managementCommandCalls.last.params, {'mode': 'lan'});
    expect(
      container.read(settingsControllerProvider).requireValue.wsPort,
      9001,
    );
    expect(
      container.read(settingsControllerProvider).requireValue.wsMode,
      WebsocketMode.lan,
    );
    expect(await controller.setWsMode(WebsocketMode.local), isTrue);
    final before = managementCommandCalls.length;
    for (final value in ['', '0', '-1', '65536', '1.5', '127.0.0.1:7878']) {
      expect(await controller.setWsPort(value), isFalse, reason: value);
    }
    expect(managementCommandCalls, hasLength(before));
  });

  testWidgets(
    'confirmed settings update a clean field and preserve an edited draft',
    (tester) async {
      var confirmed = 'Initial';
      var draft = '';
      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return SettingsInputRow(
                  label: 'Base URL',
                  value: confirmed,
                  onChanged: (value) => draft = value,
                );
              },
            ),
          ),
        ),
      );
      final input = find.byType(TextField);
      rebuild(() => confirmed = 'External');
      await tester.pump();
      expect(tester.widget<TextField>(input).controller!.text, 'External');
      await tester.tap(input);
      await tester.enterText(input, 'Local draft');
      rebuild(() => confirmed = 'New external');
      await tester.pump();
      expect(tester.widget<TextField>(input).controller!.text, 'Local draft');
      expect(draft, 'Local draft');
      tester.widget<TextField>(input).focusNode!.unfocus();
      await tester.pump();
      expect(tester.widget<TextField>(input).controller!.text, 'Local draft');
      // A successful confirmation clears dirty state and allows later updates.
      rebuild(() => confirmed = 'Local draft');
      await tester.pump();
      rebuild(() => confirmed = 'Confirmed elsewhere');
      await tester.pump();
      expect(
        tester.widget<TextField>(input).controller!.text,
        'Confirmed elsewhere',
      );
    },
  );
}
