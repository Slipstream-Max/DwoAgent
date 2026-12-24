import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/design/components/dwo_scroll_fade.dart';

/// 列表场景：400×160 的视口，内容是 20 条 40 高的条（=800）—— 上下都能滚。
Widget _scene({bool fadeStart = true}) => Directionality(
  textDirection: TextDirection.ltr,
  child: Center(
    child: SizedBox(
      width: 400,
      height: 160,
      child: DwoScrollFade(
        fadeColor: const Color(0xFFFF0000),
        edgeFade: 28,
        fadeStart: fadeStart,
        child: ClipRect(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < 20; i++)
                  SizedBox(
                    height: 40,
                    child: ColoredBox(
                      color: i.isEven
                          ? const Color(0xFF000000)
                          : const Color(0xFFFFFFFF),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  ),
);

/// 盖在列表上的那条渐变（组件里唯一的 `DecoratedBox`）。
LinearGradient _veil(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(
      of: find.byType(DwoScrollFade),
      matching: find.byType(DecoratedBox),
    ),
  );
  return (box.decoration as BoxDecoration).gradient! as LinearGradient;
}

void main() {
  test('渐隐强度：这一端藏起来多少就渐隐多少，夹在 0–1', () {
    expect(DwoScrollFade.edgeStrength(hidden: 0, edgeFade: 28), 0);
    expect(DwoScrollFade.edgeStrength(hidden: 7, edgeFade: 28), 0.25);
    expect(DwoScrollFade.edgeStrength(hidden: 28, edgeFade: 28), 1);
    expect(DwoScrollFade.edgeStrength(hidden: 200, edgeFade: 28), 1);
    // 没配渐隐宽度 / 混进负数都不渐隐。
    expect(DwoScrollFade.edgeStrength(hidden: 5, edgeFade: 0), 0);
  });

  test('渐隐渐变：端头透明度 = 那端的强度，中间全透明', () {
    const fadeColor = Color(0xFF112233);
    final gradient = DwoScrollFade.edgeGradient(
      extent: 200,
      edgeFade: 28,
      startStrength: 0.5,
      endStrength: 1,
      fadeColor: fadeColor,
    );
    expect(gradient.colors.first.a, 0.5);
    expect(gradient.colors.last.a, 1);
    expect(gradient.colors[1].a, 0);
    expect(gradient.colors[2].a, 0);
    // 颜色就是 fadeColor —— 变的只有透明度。
    expect(gradient.colors.first.withValues(alpha: 1), fadeColor);
    expect(gradient.stops, [
      0,
      closeTo(28 / 200, 0.0001),
      closeTo(1 - 28 / 200, 0.0001),
      1,
    ]);
  });

  test('渐隐渐变：不渐隐时整条全透明；视口比两段还窄时各收一半', () {
    const fadeColor = Color(0xFF112233);
    final idle = DwoScrollFade.edgeGradient(
      extent: 200,
      edgeFade: 28,
      startStrength: 0,
      endStrength: 0,
      fadeColor: fadeColor,
    );
    expect(idle.colors.every((color) => color.a == 0), isTrue);

    final narrow = DwoScrollFade.edgeGradient(
      extent: 40,
      edgeFade: 28,
      startStrength: 1,
      endStrength: 1,
      fadeColor: fadeColor,
    );
    expect(narrow.stops, [0, 0.5, 0.5, 1]);
  });

  test('startInset：吸顶条那一段保持不透明，从它下缘才开始渐隐', () {
    const fadeColor = Color(0xFF112233);
    final veil = DwoScrollFade.edgeGradient(
      extent: 200,
      edgeFade: 28,
      startStrength: 1,
      endStrength: 0,
      fadeColor: fadeColor,
      startInset: 36,
    );
    // 0–36 是吸顶条：overlay 全透明；36→37 的 1px 硬切之后才开始盖，
    // 64 处淡到全透明。这一段不能从 0 直接插值到 36，否则组头自己也会淡。
    expect(veil.colors, hasLength(6));
    expect(veil.colors[0].a, 0);
    expect(veil.colors[1].a, 0);
    expect(veil.colors[2].a, 1);
    expect(veil.colors[3].a, 0);
    expect(veil.stops, [
      0,
      closeTo(36 / 200, 0.0001),
      closeTo(37 / 200, 0.0001),
      closeTo(64 / 200, 0.0001),
      closeTo(172 / 200, 0.0001),
      1,
    ]);

    final mask = DwoScrollFade.edgeMaskGradient(
      extent: 200,
      edgeFade: 28,
      startStrength: 1,
      endStrength: 0,
      startInset: 36,
    );
    // 遮罩模式反过来：吸顶条 alpha = 1，36 处硬切到 alpha = 0，64 处恢复 1。
    expect(mask.colors, hasLength(6));
    expect(mask.colors[0].a, 1);
    expect(mask.colors[1].a, 1);
    expect(mask.colors[2].a, 0);
    expect(mask.colors[3].a, 1);
    expect(mask.stops, veil.stops);
  });

  testWidgets('贴边的那端不盖；滚开多少盖多少；滚到端头又收掉', (tester) async {
    await tester.pumpWidget(_scene());
    // 首帧之后位置才把 `ScrollMetricsNotification`（microtask）推上来，
    // 多走一帧收一下。
    await tester.pumpAndSettle();

    // 静止：上面没有藏起来的内容（不盖）；下面藏了一整屏（满强度）。
    var veil = _veil(tester);
    expect(veil.colors.first.a, 0);
    expect(veil.colors.last.a, 1);

    // 滚下去一点：上面按「藏起来多少 / 28」渐显。
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -14));
    await tester.pumpAndSettle();
    veil = _veil(tester);
    expect(veil.colors.first.a, closeTo(14 / 28, 0.001));
    // 下面还藏着，保持满强度。
    expect(veil.colors.last.a, 1);

    // 滚到底：下面那端收掉，上面满强度。
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -2000),
    );
    await tester.pumpAndSettle();
    veil = _veil(tester);
    expect(veil.colors.first.a, 1);
    expect(veil.colors.last.a, 0);
  });

  testWidgets('滚着的时候视口变矮：偏移被夹回去，渐隐跟着走到位、不炸', (tester) async {
    await tester.pumpWidget(_scene());
    await tester.pumpAndSettle();
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -100),
    );
    await tester.pumpAndSettle();

    // 视口 160 → 100：布局里会把偏移夹回去（这条路上位置会再发一次通知）。
    tester.view.physicalSize = const Size(800, 100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final veil = _veil(tester);
    expect(veil.colors.first.a, 1);
    expect(veil.colors.last.a, 1);
  });

  testWidgets('fadeStart: false：顶端始终不盖，只留底端渐隐', (tester) async {
    await tester.pumpWidget(_scene(fadeStart: false));
    await tester.pumpAndSettle();

    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();

    final veil = _veil(tester);
    expect(veil.colors.first.a, 0, reason: '吸顶组头的列表不能把组头渐隐掉');
    expect(veil.colors.last.a, 1);
  });

  testWidgets('横向：左端贴边不盖，右端藏内容才盖，滚到右端收掉', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 400,
            height: 40,
            child: DwoScrollFade(
              axis: Axis.horizontal,
              fadeColor: const Color(0xFFFF0000),
              edgeFade: 28,
              child: ClipRect(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < 20; i++)
                        SizedBox(
                          width: 40,
                          height: 40,
                          child: ColoredBox(
                            color: i.isEven
                                ? const Color(0xFF000000)
                                : const Color(0xFFFFFFFF),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    var veil = _veil(tester);
    expect(veil.begin, Alignment.centerLeft);
    expect(veil.end, Alignment.centerRight);
    expect(veil.colors.first.a, 0);
    expect(veil.colors.last.a, 1);

    await tester.drag(find.byType(SingleChildScrollView), const Offset(-14, 0));
    await tester.pumpAndSettle();
    veil = _veil(tester);
    expect(veil.colors.first.a, closeTo(14 / 28, 0.001));
    expect(veil.colors.last.a, 1);

    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(-2000, 0),
    );
    await tester.pumpAndSettle();
    veil = _veil(tester);
    expect(veil.colors.first.a, 1);
    expect(veil.colors.last.a, 0);
  });
}
