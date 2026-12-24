import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';

import 'support/gui_fixtures.dart';

/// 一个分区里塞 25 条会话：分区行尾的计数是**两位数**。
///
/// 回归点：计数槽只有 14 宽（跟会话行的 dot 同一个槽），字宽比槽宽时
/// 直接写 `Text` 会被折成「2 / 5」上下两行 —— 看着像两个数。
class _BigSectionController extends ShellController {
  _BigSectionController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    listMode: ShellListMode.sections,
    projects: [
      ShellProject(
        id: 'big',
        name: 'dwo_desktop',
        sections: [
          ShellSection(
            id: 'sec-default',
            name: '默认',
            color: const Color(0xFF6FD3A3),
            sessions: [
              for (var i = 0; i < 25; i++)
                ShellSession(id: 's-$i', title: 'Session $i'),
            ],
          ),
        ],
      ),
    ],
  );
}

void main() {
  testWidgets('分区计数两位数横着排，不折成上下两行', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtures(controller: _BigSectionController.new),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Inbox 入口的 count 是未读数；分区计数在侧栏列表里，排除入口那一行。
    final count = find.text('25');
    expect(count, findsOneWidget);
    // 折行时两行约 32 高；平铺后单行只有 13.5 字号那点高度（~16）。
    expect(tester.getSize(count).height, lessThan(24));
  });
}
