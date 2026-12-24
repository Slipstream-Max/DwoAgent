import 'package:dwo_desktop/app_shell/startup_window.dart';
import 'package:dwo_desktop/app_shell/window_glass.dart';
import 'package:dwo_desktop/design/components/dwo_glass_window.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'startup precaches the rendered platform backdrop',
    (tester) async {
      final platform = defaultTargetPlatform;
      final previousGlass = DwoWindowGlass.enabled;
      DwoWindowGlass.enabled = true;
      addTearDown(() => DwoWindowGlass.enabled = previousGlass);
      tester.binding.imageCache.clear();
      await tester.runAsync(() async {
        await DwoStartupWindow.precacheAssets(dark: false);
        final blurred = platform != TargetPlatform.linux;
        final key = await DwoGlassBackdrop.imageProvider(
          dark: false,
          blurred: blurred,
        ).obtainKey(const ImageConfiguration());
        expect(tester.binding.imageCache.statusForKey(key).keepAlive, isTrue);
        expect(tester.binding.imageCache.currentSize, 1);
        if (blurred) {
          expect(
            tester.binding.imageCache.currentSizeBytes,
            lessThan(1024 * 1024),
          );
        }
      });
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );

  for (final dark in [false, true]) {
    for (final blurred in [false, true]) {
      testWidgets('startup assets load: dark=$dark blurred=$blurred', (
        tester,
      ) async {
        tester.binding.imageCache.clear();
        await tester.runAsync(() async {
          await DwoStartupWindow.precacheAssets(dark: dark, blurred: blurred);
          await DwoStartupWindow.precacheAssets(dark: dark, blurred: blurred);
          final key = await DwoGlassBackdrop.imageProvider(
            dark: dark,
            blurred: blurred,
          ).obtainKey(const ImageConfiguration());
          expect(tester.binding.imageCache.statusForKey(key).keepAlive, isTrue);
          if (blurred) {
            final original = await AssetImage(
              dark ? DwoGlassBackdrop.darkAsset : DwoGlassBackdrop.lightAsset,
            ).obtainKey(const ImageConfiguration());
            expect(
              tester.binding.imageCache.statusForKey(original).keepAlive,
              isFalse,
            );
            expect(tester.binding.imageCache.currentSize, 1);
            expect(
              tester.binding.imageCache.currentSizeBytes,
              lessThan(1024 * 1024),
            );
          }
        });
        expect(tester.takeException(), isNull);
      });
    }
  }
}
