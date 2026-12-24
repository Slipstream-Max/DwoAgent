import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_colors.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_mermaid/flutter_mermaid.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';

/// 最小脚手架：只搭 [ChatMarkdown] 需要的主题（设计 token 挂在 FTheme 上）。
Widget _chatHost(Widget child) => ProviderScope(
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: dwoMaterialTheme(Brightness.dark),
    home: child,
    builder: (context, child) =>
        Material(type: MaterialType.transparency, child: child),
  ),
);

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('chat-media-thumbnail')));
  await tester.pumpAndSettle();
}

final _flowchart = find.byWidgetPredicate(
  (w) => w is CustomPaint && w.painter is FlowchartPainter,
);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<void> pumpMarkdown(WidgetTester tester, String data) async {
    await tester.pumpWidget(
      _chatHost(
        Center(
          child: SizedBox(width: 640, child: ChatMarkdown(data: data)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  const flow =
      '```mermaid\n'
      'graph TD\n'
      '  A[开始] --> B{判断}\n'
      '  B -->|是| C[继续]\n'
      '```';

  testWidgets('mermaid 围栏渲染成图表卡片', (tester) async {
    await pumpMarkdown(tester, '流程如下：\n\n$flow\n\n如上。');

    expect(_flowchart, findsOneWidget);
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(find.byTooltip('重置视图'), findsNothing);
    expect(
      tester.getSize(find.byKey(const ValueKey('chat-media-thumbnail'))).height,
      lessThanOrEqualTo(180),
    );
    expect(find.textContaining('如上', findRichText: true), findsOneWidget);

    final painter =
        tester.widget<CustomPaint>(_flowchart).painter! as FlowchartPainter;
    expect(painter.diagram.nodes.map((node) => node.label), contains('开始'));
    expect(painter.style.fontFamily, 'HarmonyOS Sans SC');
    await _open(tester);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.byTooltip('复制源码，右键复制渲染图'), findsOneWidget);
    expect(find.byTooltip('重置视图'), findsOneWidget);
    expect(find.byTooltip('保存为图片'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('非流程图也能在同一个查看器打开', (tester) async {
    await pumpMarkdown(
      tester,
      '```mermaid\nsequenceDiagram\n A->>B: hello\n```',
    );
    expect(find.byType(MermaidDiagram), findsOneWidget);
    await _open(tester);
    expect(
      find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.byType(MermaidDiagram),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('鼠标拖拽平移、滚轮缩放直接可用', (tester) async {
    await pumpMarkdown(tester, flow);
    await _open(tester);
    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    final controller = viewer.transformationController!;

    // 鼠标拖拽 → 平移矩阵变化。
    final before = controller.value.getTranslation();
    final drag = await tester.startGesture(
      tester.getCenter(find.byType(InteractiveViewer)),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(-60, -40));
    await drag.moveBy(const Offset(-30, -20));
    await drag.up();
    await tester.pumpAndSettle();
    final after = controller.value.getTranslation();
    final moved = (after.x - before.x).abs() + (after.y - before.y).abs();
    expect(moved, greaterThan(1));

    // 滚轮 → 缩放倍率变大。
    final scaleBefore = controller.value.getMaxScaleOnAxis();
    final center = tester.getCenter(find.byType(InteractiveViewer));
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(center));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -240)));
    await tester.pumpAndSettle();
    expect(controller.value.getMaxScaleOnAxis(), greaterThan(scaleBefore));
    expect(tester.takeException(), isNull);
  });

  testWidgets('滚轮缩放锚在鼠标位置（场景点不漂移）', (tester) async {
    await pumpMarkdown(tester, flow);
    await _open(tester);
    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    final controller = viewer.transformationController!;
    final rect = tester.getRect(find.byType(InteractiveViewer));

    var pointerId = 31;
    Future<double> driftOf(Offset local, double dy) async {
      final before = controller.toScene(local);
      final mouse = TestPointer(pointerId++, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(rect.topLeft + local));
      await tester.sendEventToBinding(mouse.scroll(Offset(0, dy)));
      await tester.pumpAndSettle();
      final after = controller.toScene(local);
      return (after - before).distance;
    }

    for (final f in const [Offset(0.3, 0.35), Offset(0.7, 0.6)]) {
      final local = Offset(rect.width * f.dx, rect.height * f.dy);

      expect(await driftOf(local, -120), lessThan(1.0), reason: '放大：$f');
      expect(await driftOf(local, 120), lessThan(1.0), reason: '缩小：$f');

      // 缩到最小档后再放大 —— 边界钳制最容易露馅的路径。
      await driftOf(local, 120);
      await driftOf(local, 120);
      await driftOf(local, 120);
      expect(await driftOf(local, -120), lessThan(1.0), reason: '最小档放大：$f');
      expect(await driftOf(local, -120), lessThan(1.0), reason: '最小档放大(2)：$f');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄图宽卡：连缩到底再回放大，锚点全程不跳', (tester) async {
    await tester.pumpWidget(
      _chatHost(
        Center(
          child: SizedBox(
            width: 860,
            height: 520,
            child: ListView(
              children: [
                const SizedBox(height: 120),
                ChatMarkdown(data: flow),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _open(tester);

    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    final controller = viewer.transformationController!;
    final rect = tester.getRect(find.byType(InteractiveViewer));

    var pointerId = 91;
    for (final fx in const [0.2, 0.8]) {
      final local = Offset(rect.width * fx, rect.height * 0.5);
      // 放大 2 步 → 连缩 6 步（触底最小档）→ 从最小档回放大 3 步。
      // 旧实现里「触底 / 从底回弹」这两段会被边界钳制截断，锚点横跳。
      for (final dy in const <double>[
        -120,
        -120,
        120,
        120,
        120,
        120,
        120,
        120,
        -120,
        -120,
        -120,
      ]) {
        final before = controller.toScene(local);
        final mouse = TestPointer(pointerId++, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(mouse.hover(rect.topLeft + local));
        await tester.sendEventToBinding(mouse.scroll(Offset(0, dy)));
        await tester.pumpAndSettle();
        final drift = (controller.toScene(local) - before).distance;
        expect(drift, lessThan(1.0), reason: 'fx=$fx dy=$dy');
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('滚动容器里的卡片滚轮只缩放、不滚列表', (tester) async {
    await tester.pumpWidget(
      _chatHost(
        Center(
          child: SizedBox(
            width: 640,
            height: 360,
            child: ListView(
              children: [
                const SizedBox(height: 240, child: Text('上方内容')),
                ChatMarkdown(data: flow),
                const SizedBox(height: 1200, child: Text('下方内容')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _open(tester);

    final listState = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    final controller = viewer.transformationController!;

    // 先把列表滚到中途，让「往上滚」有空间可滚。
    listState.position.jumpTo(100);
    await tester.pumpAndSettle();

    final listBefore = listState.position.pixels;
    final scaleBefore = controller.value.getMaxScaleOnAxis();

    final listRect = tester.getRect(find.byType(ListView));
    final mouse = TestPointer(42, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      mouse.hover(Offset(listRect.center.dx, listRect.center.dy)),
    );
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -120)));
    await tester.pumpAndSettle();

    expect(
      controller.value.getMaxScaleOnAxis(),
      greaterThan(scaleBefore),
      reason: '卡片应响应滚轮缩放',
    );
    expect(
      listState.position.pixels,
      moreOrLessEquals(listBefore, epsilon: 0.5),
      reason: '列表不应被同一个滚轮事件滚动（否则屏幕上的缩放锚点会被带跑）',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('重置按钮把视图还原到初始适配', (tester) async {
    await pumpMarkdown(tester, flow);
    await _open(tester);
    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    final controller = viewer.transformationController!;
    final fitted = controller.value.clone();

    // 先拖远、再放大。
    final drag = await tester.startGesture(
      tester.getCenter(find.byType(InteractiveViewer)),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(-140, -80));
    await drag.moveBy(const Offset(-60, -40));
    await drag.up();
    await tester.pumpAndSettle();

    final mouse = TestPointer(51, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      mouse.hover(tester.getCenter(find.byType(InteractiveViewer))),
    );
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -120)));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('重置视图'));
    await tester.pumpAndSettle();

    for (var i = 0; i < 16; i++) {
      expect(
        controller.value.storage[i],
        moreOrLessEquals(fitted.storage[i], epsilon: 0.01),
        reason: '重置后矩阵第 $i 项应回到初始值',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('卡片与图表背景跟聊天底色一致', (tester) async {
    await pumpMarkdown(tester, flow);
    await _open(tester);
    final painter =
        tester.widget<CustomPaint>(_flowchart.last).painter!
            as FlowchartPainter;
    expect(painter.style.backgroundColor, DwoColors.dark.surface.toARGB32());

    final backgrounds = tester.widgetList<ColoredBox>(
      find.ancestor(of: _flowchart.last, matching: find.byType(ColoredBox)),
    );
    expect(
      backgrounds.map((box) => box.color),
      contains(DwoColors.dark.surface),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('复制按钮把源码放进剪贴板', (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await pumpMarkdown(tester, flow);
    await _open(tester);
    await tester.tap(find.byTooltip('复制源码，右键复制渲染图'));
    await tester.pump(const Duration(milliseconds: 100));

    final copied = calls
        .where((call) => call.method == 'Clipboard.setData')
        .map((call) => (call.arguments as Map)['text'] as String)
        .toList();
    expect(copied, hasLength(1));
    expect(copied.single, contains('graph TD'));
    expect(find.byIcon(FLucideIcons.check), findsOneWidget);

    // 让反馈定时器落地，避免挂起。
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('普通代码块与行内代码不受影响', (tester) async {
    const source =
        '```dart\n'
        'final x = 1;\n'
        '```\n'
        '\n'
        '行内 `code`；公式 \$x^2\$。';
    await pumpMarkdown(tester, source);

    expect(find.byType(MermaidDiagram), findsNothing);
    expect(_flowchart, findsNothing);
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(
      find.textContaining('final x = 1', findRichText: true),
      findsOneWidget,
    );
    expect(find.byType(Math), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('画不出来的 mermaid 落回源码', (tester) async {
    await pumpMarkdown(tester, '```mermaid\n这不是一个图表\n```');

    expect(find.byType(MermaidDiagram), findsNothing);
    expect(_flowchart, findsNothing);
    expect(find.textContaining('这不是一个图表', findRichText: true), findsOneWidget);
    expect(find.textContaining('渲染失败', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('触控板捏合：缩放中心钉在光标，pan 漂移不带跑锚点', (tester) async {
    await pumpMarkdown(tester, flow);
    await _open(tester);
    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    expect(
      viewer.trackpadScrollCausesScale,
      isTrue,
      reason: '关闭时焦点=光标+pan，触控板捏合会把缩放中心甩到光标旁边',
    );
    final controller = viewer.transformationController!;
    final rect = tester.getRect(find.byType(InteractiveViewer));

    // 光标钉在卡片偏右的位置（复刻「缩放中心偏到光标右边」的现场）。
    final local = Offset(rect.width * 0.75, rect.height * 0.5);
    final cursor = rect.topLeft + local;
    final sceneBefore = controller.toScene(local);
    final scaleBefore = controller.value.getMaxScaleOnAxis();

    final trackpad = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    await trackpad.panZoomStart(cursor);
    await tester.pump();
    // 捏拢（scale 递减）＋手指漂移（pan 累积上百像素，真机常态）。
    for (final step in const [
      (scale: 0.94, pan: Offset(30, 12)),
      (scale: 0.88, pan: Offset(80, 34)),
      (scale: 0.82, pan: Offset(130, 55)),
    ]) {
      await trackpad.panZoomUpdate(cursor, pan: step.pan, scale: step.scale);
      await tester.pump();
    }
    await trackpad.panZoomEnd();
    await tester.pumpAndSettle();

    expect(
      controller.value.getMaxScaleOnAxis(),
      lessThan(scaleBefore),
      reason: '捏拢应当缩小',
    );
    final drift = (controller.toScene(local) - sceneBefore).distance;
    expect(drift, lessThan(1.5), reason: '光标下的场景点不应随 pan 漂移');
    expect(tester.takeException(), isNull);
  });

  testWidgets('触控板两指上下滑动＝缩放，锚点同样钉在光标', (tester) async {
    await pumpMarkdown(tester, flow);
    await _open(tester);
    final viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    final controller = viewer.transformationController!;
    final rect = tester.getRect(find.byType(InteractiveViewer));

    final local = Offset(rect.width * 0.4, rect.height * 0.45);
    final cursor = rect.topLeft + local;
    final sceneBefore = controller.toScene(local);
    final scaleBefore = controller.value.getMaxScaleOnAxis();

    final trackpad = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    await trackpad.panZoomStart(cursor);
    await tester.pump();
    // 纯滑动（scale 恒 1）：向上滑 pan.dy 为负 → 放大。
    for (final dy in const [-40.0, -90.0, -140.0]) {
      await trackpad.panZoomUpdate(cursor, pan: Offset(0, dy));
      await tester.pump();
    }
    await trackpad.panZoomEnd();
    await tester.pumpAndSettle();

    expect(
      controller.value.getMaxScaleOnAxis(),
      greaterThan(scaleBefore),
      reason: '两指向上滑应放大（与滚轮方向一致）',
    );
    final drift = (controller.toScene(local) - sceneBefore).distance;
    expect(drift, lessThan(1.5), reason: '滑动缩放同样锚在光标');
    expect(tester.takeException(), isNull);
  });
}
