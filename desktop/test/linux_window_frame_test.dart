import 'dart:ui' as ui;

import 'package:dwo_desktop/app_shell/linux_window_frame.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:window_manager/window_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> expectCornerAlpha(
    WidgetTester tester,
    GlobalKey boundaryKey,
    double scale,
    int cornerAlpha,
  ) async {
    await tester.runAsync(() async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: scale);
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      // Native window corners are genuinely cut out, not painted a fake color.
      expect(bytes.getUint8(3), cornerAlpha);
      expect(bytes.getUint8((image.width - 1) * 4 + 3), cornerAlpha);
      expect(
        bytes.getUint8((image.width * (image.height - 1)) * 4 + 3),
        cornerAlpha,
      );
      expect(
        bytes.getUint8((image.width * image.height - 1) * 4 + 3),
        cornerAlpha,
      );
      expect(bytes.getUint8((image.width ~/ 2) * 4 + 3), 255);
      expect(
        bytes.getUint8(
          (image.width * (image.height ~/ 2) + image.width ~/ 2) * 4 + 3,
        ),
        255,
      );
      image.dispose();
    });
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('rounded corners, hit testing and window state at ${scale}x', (
      tester,
    ) async {
      tester.view.devicePixelRatio = scale;
      tester.view.physicalSize = Size(100 * scale, 100 * scale);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const channel = MethodChannel('window_manager');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => false);
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final key = GlobalKey();
      var taps = 0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: DwoLinuxWindowFrame(
            child: Listener(
              onPointerDown: (_) => taps++,
              child: const SizedBox.expand(
                child: ColoredBox(color: Color(0xFF2468AC)),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectCornerAlpha(tester, key, scale, 0);
      await tester.tapAt(const Offset(1, 1));
      expect(taps, 0);
      await tester.tapAt(const Offset(50, 50));
      expect(taps, 1);
      await tester.pump(const Duration(milliseconds: 350));

      for (final listener in windowManager.listeners) {
        listener.onWindowMaximize();
      }
      await tester.pump();
      await expectCornerAlpha(tester, key, scale, 255);
      expect(
        tester
            .widget<DragToResizeArea>(find.byType(DragToResizeArea))
            .enableResizeEdges,
        isEmpty,
      );

      for (final listener in windowManager.listeners) {
        listener.onWindowUnmaximize();
        listener.onWindowEnterFullScreen();
      }
      await tester.pump();
      await expectCornerAlpha(tester, key, scale, 255);

      for (final listener in windowManager.listeners) {
        listener.onWindowLeaveFullScreen();
      }
      await tester.pump();
      await expectCornerAlpha(tester, key, scale, 0);
      expect(
        tester
            .widget<DragToResizeArea>(find.byType(DragToResizeArea))
            .enableResizeEdges,
        isNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('restored maximized windows have no resize handles', (
    tester,
  ) async {
    const channel = MethodChannel('window_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'isMaximized') return true;
          if (call.method == 'isFullScreen') return false;
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    await tester.pumpWidget(
      const DwoLinuxWindowFrame(child: SizedBox.expand()),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final area = tester.widget<DragToResizeArea>(find.byType(DragToResizeArea));
    expect(area.enableResizeEdges, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
