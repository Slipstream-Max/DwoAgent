import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dwo_desktop/design/components/dwo_glass_window.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _decode(ImageProvider provider) async {
  final result = Completer<ui.Image>();
  final stream = provider.resolve(const ImageConfiguration());
  final listener = ImageStreamListener((info, _) {
    result.complete(info.image.clone());
    info.dispose();
  }, onError: result.completeError);
  stream.addListener(listener);
  try {
    return await result.future;
  } finally {
    stream.removeListener(listener);
  }
}

Widget _originalBackdrop(bool dark) => Opacity(
  opacity: 0.3,
  child: ClipRect(
    child: ImageFiltered(
      imageFilter: ui.ImageFilter.blur(
        sigmaX: 20,
        sigmaY: 20,
        tileMode: ui.TileMode.clamp,
      ),
      child: Image.asset(
        dark ? DwoGlassBackdrop.darkAsset : DwoGlassBackdrop.lightAsset,
        fit: BoxFit.cover,
        alignment: Alignment.topLeft,
        filterQuality: FilterQuality.medium,
      ),
    ),
  ),
);

void main() {
  for (final dark in [false, true]) {
    testWidgets('only the blurred $dark backdrop uses a bounded asset', (
      tester,
    ) async {
      Future<void> pump(double sigma) => tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(dark ? Brightness.dark : Brightness.light),
          home: DwoGlassBackdrop(blurSigma: sigma),
        ),
      );

      await pump(0);
      var provider = tester.widget<Image>(find.byType(Image)).image;
      expect(provider, isA<AssetImage>());
      expect(
        (provider as AssetImage).assetName,
        dark ? DwoGlassBackdrop.darkAsset : DwoGlassBackdrop.lightAsset,
      );

      await pump(20);
      provider = tester.widget<Image>(find.byType(Image)).image;
      expect(find.byType(ImageFiltered), findsNothing);
      expect(provider, isA<ResizeImage>());
      final resized = provider as ResizeImage;
      expect(resized.width, 512);
      expect(resized.allowUpscaling, isFalse);
      expect(
        (resized.imageProvider as AssetImage).assetName,
        dark
            ? DwoGlassBackdrop.darkBlurredAsset
            : DwoGlassBackdrop.lightBlurredAsset,
      );
      await tester.runAsync(() async {
        final image = await _decode(provider);
        expect(image.width, 512);
        expect(image.height, lessThanOrEqualTo(325));
        expect(image.width * image.height * 4, lessThan(1024 * 1024));
        image.dispose();
      });

      await pump(10);
      expect(find.byType(ImageFiltered), findsOneWidget);
      expect(tester.widget<Image>(find.byType(Image)).image, isA<AssetImage>());
      expect(tester.takeException(), isNull);
    });

    for (final size in [
      const Size(900, 600),
      const Size(1192, 755),
      const Size(1920, 1080),
      const Size(2560, 1440),
    ]) {
      testWidgets('blurred $dark cloud matches at $size', (tester) async {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = size * 2;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final boundaryKey = GlobalKey();

        Future<Uint8List> render(Widget backdrop) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: dwoMaterialTheme(
                dark ? Brightness.dark : Brightness.light,
              ),
              home: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(color: Colors.white, child: backdrop),
              ),
            ),
          );
          final provider = tester.widget<Image>(find.byType(Image)).image;
          await tester.runAsync(() async {
            final image = await _decode(provider);
            image.dispose();
          });
          await tester.pump();
          return (await tester.runAsync(() async {
            final boundary =
                boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 2);
            try {
              return (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!.buffer.asUint8List();
            } finally {
              image.dispose();
            }
          }))!;
        }

        final original = await render(_originalBackdrop(dark));
        final optimized = await render(
          const DwoGlassBackdrop(
            blurSigma: 20,
            opacity: 0.3,
            alignment: Alignment.topLeft,
          ),
        );
        expect(optimized.length, original.length);
        var total = 0;
        var differing = 0;
        for (var i = 0; i < original.length; i += 4) {
          var maximum = 0;
          for (var channel = 0; channel < 3; channel++) {
            final difference = (original[i + channel] - optimized[i + channel])
                .abs();
            total += difference;
            if (difference > maximum) maximum = difference;
          }
          if (maximum > 8) differing++;
        }
        final mean = total / (original.length / 4 * 3);
        final fraction = differing / (original.length / 4);
        // RGB values are 0..255; tolerate minor resampling and kernel differences.
        expect(mean, lessThan(2));
        expect(fraction, lessThan(0.01));
        debugPrint('Backdrop dark=$dark size=$size mean=$mean >8=$fraction');
        expect(tester.takeException(), isNull);
      });
    }
  }
}
