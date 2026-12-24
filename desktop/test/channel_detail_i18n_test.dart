import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/channels/dialog/channel_detail_dialog.dart';
import 'package:dwo_desktop/features/channels/model/channel_models.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('渠道详情的回放轮数跟随界面语言', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1192, 755) * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: managementGuiFixtureOverrides,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [DwoL10n.delegate],
          supportedLocales: const [Locale('en')],
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: Center(
              child: ChannelDetailDialog(
                kind: ChannelKind.feishu,
                onBind: _noop,
                onClose: _noop,
              ),
            ),
          ),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Replay turns'), findsOneWidget);
    expect(find.text('5 turns'), findsOneWidget);
    expect(find.text('5 轮'), findsNothing);
    expect(find.text('Stream replies'), findsOneWidget);
    expect(find.text('Output mode'), findsOneWidget);
  });
}

void _noop() {}
