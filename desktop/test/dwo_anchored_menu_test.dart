import 'package:dwo_desktop/design/components/dwo_icon_button.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('锚定浮层菜单不依赖父级重建即可打开并自动向下定位', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: dwoMaterialTheme(Brightness.dark),
        home: Scaffold(
          body: Center(
            child: DwoAnchoredPopup(
              popupBuilder: (context, close) => DwoPopupPanel(
                width: DwoMetrics.menuWidth,
                child: DwoPopupGroup(
                  children: [
                    DwoPopupItem(title: '编辑', onPressed: close),
                    DwoPopupItem(
                      title: '删除',
                      foreground: context.dwo.dangerAction,
                      onPressed: close,
                    ),
                  ],
                ),
              ),
              child: const DwoMoreButton(),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(DwoMoreButton));
    await tester.pumpAndSettle();

    expect(find.byType(DwoPopupPanel), findsOneWidget);
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byType(DwoPopupPanel)).dy,
      greaterThan(tester.getBottomLeft(find.byType(DwoMoreButton)).dy),
    );
  });
}
