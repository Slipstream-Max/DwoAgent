import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

void main() {
  setUpAll(loadDwoFonts);

  for (final brightness in Brightness.values) {
    testWidgets(
      'composer paints an opaque, unfiltered background: ${brightness.name}',
      (tester) async {
        const captureKey = ValueKey('composer capture');
        final background = ValueNotifier<Color>(Colors.red);
        addTearDown(background.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: guiFixtureOverrides,
            child: MaterialApp(
              theme: dwoMaterialTheme(brightness),
              home: Material(
                type: MaterialType.transparency,
                child: RepaintBoundary(
                  key: captureKey,
                  child: ValueListenableBuilder<Color>(
                    valueListenable: background,
                    builder: (_, color, _) => ColoredBox(
                      color: color,
                      child: const Center(child: ShellComposer(hint: '')),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ShellComposer),
            matching: find.byType(BackdropFilter),
          ),
          findsNothing,
        );

        final composer = tester.getRect(find.byType(ShellComposer));
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(captureKey),
        );

        Future<Uint8List> pixels() async => (await tester.runAsync(() async {
          final image = await boundary.toImage();
          try {
            return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
                .buffer
                .asUint8List();
          } finally {
            image.dispose();
          }
        }))!;

        int centerPixel(Uint8List bytes) {
          final x = composer.center.dx.floor();
          final y = composer.center.dy.floor();
          final offset = (y * boundary.size.width.toInt() + x) * 4;
          return bytes[offset] << 16 |
              bytes[offset + 1] << 8 |
              bytes[offset + 2];
        }

        final redBackground = centerPixel(await pixels());
        background.value = Colors.blue;
        await tester.pumpAndSettle();
        final blueBackground = centerPixel(await pixels());
        expect(
          blueBackground,
          redBackground,
          reason: 'Composer fill is opaque, so content behind it cannot show',
        );

        await tester.enterText(find.byType(TextField), '输入仍然正常');
        expect(find.text('输入仍然正常'), findsOneWidget);
      },
    );
  }
}
