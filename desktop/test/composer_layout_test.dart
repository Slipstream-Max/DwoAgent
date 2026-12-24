import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/popup/shell_popup_trigger.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/widget/composer_action_button.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

void main() {
  setUpAll(loadDwoFonts);
  for (final mini in [true, false]) {
    testWidgets('${mini ? "小窗" : "主窗"}正文通栏，越过按钮后文末空行随正文滚动', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: guiFixtureOverrides,
          child: MaterialApp(
            theme: dwoMaterialTheme(Brightness.light)
                .copyWith(platform: TargetPlatform.windows),
            home: Material(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: mini ? 324 : 768,
                  child: ShellComposer(mini: mini),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final composer = find.byType(ShellComposer);
      final viewport = find.byKey(const ValueKey('composer-viewport'));
      final scroll = tester
          .state<ScrollableState>(
            find
                .descendant(of: viewport, matching: find.byType(Scrollable))
                .first,
          )
          .position;
      final buttons = [
        find.byIcon(FLucideIcons.paperclip),
        if (mini) find.byType(ShellPopupTrigger),
        find.byIcon(FLucideIcons.mic),
        find.byKey(ComposerActionButton.surfaceKey),
      ];
      final positions = buttons.map(tester.getCenter).toList();
      for (var i = 1; i < positions.length; i++) {
        expect(positions[i].dx, greaterThan(positions[i - 1].dx));
      }
      final editable = tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable;
      final controller = tester.widget<TextField>(field).controller!;
      Future<double> type(String text) async {
        await tester.enterText(field, text);
        await tester.pumpAndSettle();
        expect(controller.text, text);
        expect(buttons.map(tester.getCenter), orderedEquals(positions));
        return tester.getSize(composer).height;
      }

      final initial = tester.getSize(composer).height;
      expect(await type('短句'), initial);
      expect(tester.getSize(field).width, tester.getSize(composer).width - 50);
      // 以本机字体实际排版的一行作边界，确保测试覆盖软换行。
      await type('中' * 100);
      final count = editable.getLineAtOffset(const TextPosition(offset: 0)).end;
      final full = '中' * (count - 1);
      final raised = await type(full);
      expect(raised, greaterThan(initial));
      expect(
        tester.getBottomRight(field).dy,
        lessThanOrEqualTo(tester.getTopRight(buttons.last).dy),
      );
      expect(
        editable.getLineAtOffset(TextPosition(offset: full.length)).start,
        0,
      );
      final line = editable.preferredLineHeight;
      expect(raised, closeTo(initial + line, 1));
      expect(await type('$full中文'), closeTo(raised + line, 1));
      expect(await type('$full\n短句'), closeTo(raised + line, 1));
      expect(await type('短句\n短句'), closeTo(raised, 1));
      expect(await type('短句'), initial);

      final rows = mini ? 4 : 8;
      final atLimit = await type(List.filled(rows, '短句').join('\n'));
      final long = List.filled(rows + 2, full).join('\n');
      expect(await type(long), closeTo(atLimit, 1));
      expect(scroll.maxScrollExtent, greaterThan(0));
      expect(scroll.pixels, closeTo(scroll.maxScrollExtent, 1));
      expect(
        tester.getBottomRight(field).dy,
        lessThanOrEqualTo(tester.getTopRight(buttons.last).dy),
      );
      // 用键盘从文首回到文末时也需要露出空行，不能把光标藏在发送按钮下。
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pumpAndSettle();
      expect(controller.selection.extentOffset, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(controller.selection.extentOffset, long.length);
      expect(scroll.pixels, closeTo(scroll.maxScrollExtent, 1));
      expect(await type('$long\n短句'), closeTo(atLimit, 1));
      expect(scroll.pixels, closeTo(scroll.maxScrollExtent, 1));
      final bounds = tester.getRect(viewport);
      expect(
        tester.getBottomRight(field).dy,
        closeTo(tester.getTopRight(buttons.last).dy, 1),
      );
      // 上滚一行即可在按钮左侧看到末行，视口和滚动范围保持不变。
      final maxScroll = scroll.maxScrollExtent;
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: bounds.centerLeft + const Offset(20, 0),
          scrollDelta: Offset(0, -line),
        ),
      );
      await tester.pumpAndSettle();
      expect(scroll.pixels, closeTo(maxScroll - line, 1));
      expect(tester.getRect(viewport), bounds);
      expect(scroll.maxScrollExtent, maxScroll);
      expect(tester.getBottomRight(field).dy, greaterThan(positions.last.dy));
      // 末行滚进按钮左侧的空间后，该行文字仍可点选。
      await tester.tapAt(
        Offset(bounds.left + 2, positions.last.dy),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(controller.selection.extentOffset, long.length + 1);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(field).dy, closeTo(bounds.top, 1));
      expect(tester.getRect(viewport), bounds);
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(
        tester.getBottomRight(field).dy,
        closeTo(tester.getTopRight(buttons.last).dy, 1),
      );
      await tester.tapAt(
        Offset(bounds.left + 2, positions.last.dy),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(controller.selection.extentOffset, controller.text.length);
      expect(await type(''), initial);
    });
  }

  for (final scale in [1.0, 1.5]) {
    testWidgets(
      'composer follows multiline input and preserves IME at scale $scale',
      (tester) async {
        tester.view.physicalSize = const Size(2384, 1511);
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            overrides: guiFixtureOverrides,
            child: MaterialApp(
              theme: dwoMaterialTheme(Brightness.dark),
              home: MediaQuery(
                data: MediaQueryData(
                  size: const Size(1192, 755.5),
                  devicePixelRatio: 2,
                  textScaler: TextScaler.linear(scale),
                ),
                child: const Material(
                  type: MaterialType.transparency,
                  child: Center(child: ShellComposer()),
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

        final first = tester.getRect(find.byType(ShellComposer));
        expect(first.width, lessThan(1192));
        expect(first.height, lessThan(160));
        await tester.tap(find.byType(TextField));
        await tester.pump();
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'zhongwen',
            selection: TextSelection.collapsed(offset: 8),
            composing: TextRange(start: 0, end: 8),
          ),
        );
        await tester.pump();
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .controller
              .value
              .composing,
          const TextRange(start: 0, end: 8),
        );
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: '中文输入\n第二行\n第三行',
            selection: TextSelection.collapsed(offset: 12),
          ),
        );
        await tester.pumpAndSettle();
        final grown = tester.getRect(find.byType(ShellComposer));
        expect(grown.height, greaterThan(first.height));
        expect(grown.height, lessThan(300));
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('点击输入条里的空白也会把光标放进去，打字不会跑到别处', (tester) async {
    tester.view.physicalSize = const Size(2384, 1511);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtureOverrides,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Material(
            type: MaterialType.transparency,
            child: Center(child: ShellComposer()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellComposer)),
    );
    final box = tester.getRect(find.byType(ShellComposer));

    // 卡片内边距（正文上方 / 下方）也是视觉上的「输入框」。点这些地方
    // 必须把焦点送回输入框 —— 以前这些位置是死区，点了没反应，用户会
    // 以为字跑到别处去了。
    await tester.tapAt(Offset(box.center.dx, box.top + 3));
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );

    await tester.tapAt(Offset(box.center.dx, box.bottom - 3));
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );

    await tester.enterText(find.byType(TextField), '点哪儿写哪儿');
    await tester.pump();
    expect(container.read(composerProvider).text, '点哪儿写哪儿');
  });
}
