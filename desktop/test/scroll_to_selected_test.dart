import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dwo_desktop/design/components/dwo_scroll_to_selected.dart';

/// 打开列表时要直接停在选中项上（模型选择器靠它），而不是从顶部开始。
void main() {
  Widget list({required GlobalKey selectedKey, required int? selected}) {
    return MaterialApp(
      home: Center(
        child: SizedBox(
          width: 200,
          height: 100,
          child: DwoScrollToSelected(
            selectedKey: selectedKey,
            selected: selected,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (var i = 0; i < 50; i++)
                    SizedBox(
                      key: i == selected ? selectedKey : null,
                      height: 20,
                      child: Text('$i'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('打开时滚到选中项', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(list(selectedKey: key, selected: 30));
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.pixels, greaterThan(0));
    // 居中：选中项落在视口中线附近。
    final itemCenter = tester.getCenter(find.text('30')).dy;
    final viewportCenter = tester.getCenter(find.byType(Scrollable)).dy;
    expect(itemCenter, closeTo(viewportCenter, 2));
  });

  testWidgets('没有选中项时停在顶部', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(list(selectedKey: key, selected: null));
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.pixels, 0);
  });
}
