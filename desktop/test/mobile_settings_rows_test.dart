import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/mobile/mobile_settings.dart';
import 'package:dwo_desktop/features/mobile/mobile_tokens.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/management_fixtures.dart';

const _longModel = 'A provider model name longer than a phone settings row';

Future<void> _openSettings(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...managementGuiFixtures(
          settings: () => SettingsController(
            fixture: const SettingsSnapshot(defaultModel: 'sample/long'),
            availableModelsFixture: const [
              {'id': 'sample/long', 'name': _longModel, 'provider': 'sample'},
            ],
          ),
        ),
        mobileClientProvider.overrideWithValue(true),
      ],
      child: MaterialApp(
        theme: dwoMaterialTheme(Brightness.light, touch: true),
        home: const MobileSettings(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Finder _row(String id) => find.byKey(ValueKey('mobile-settings-$id'));
Finder _inside(Finder row, Finder item) =>
    find.descendant(of: row, matching: item);

void main() {
  testWidgets('settings center icons, labels and values at 360 dp', (
    tester,
  ) async {
    await _openSettings(tester);
    for (final (id, icon, label) in [
      ('defaults', FLucideIcons.box, '默认模型'),
      ('policy', FLucideIcons.shieldCheck, '默认权限策略'),
      ('catalog', FLucideIcons.boxes, '供应商与模型'),
      ('usage', FLucideIcons.chartColumn, '模型用量'),
      ('storage', FLucideIcons.hardDrive, '存储管理'),
    ]) {
      final row = _row(id);
      final center = tester.getCenter(row).dy;
      for (final part in [
        find.byIcon(icon),
        find.text(label),
        find.byIcon(FLucideIcons.chevronRight),
        if (id == 'defaults') find.text(_longModel),
      ]) {
        expect(
          tester.getCenter(_inside(row, part)).dy,
          closeTo(center, .5),
          reason: '$label must center each part in the tap target',
        );
      }
    }
  });

  testWidgets('settings dividers extend left to the icon column', (
    tester,
  ) async {
    await _openSettings(tester);
    final row = _row('defaults');
    final card = find.ancestor(of: row, matching: find.byType(MobileCard));
    final dividers = _inside(card, find.byType(Divider));
    expect(dividers, findsNWidgets(4));
    final firstIcon = tester.getRect(
      _inside(row, find.byIcon(FLucideIcons.box)),
    );
    final chevron = tester.getRect(
      _inside(row, find.byIcon(FLucideIcons.chevronRight)),
    );
    for (var i = 0; i < dividers.evaluate().length; i++) {
      final line = dividers.at(i);
      final rect = tester.getRect(line);
      final divider = tester.widget<Divider>(line);
      // The glyph is centered in a slightly larger leading icon slot.
      expect(rect.left + (divider.indent ?? 0), closeTo(firstIcon.left, 2));
      expect(rect.right - (divider.endIndent ?? 0), closeTo(chevron.right, 2));
    }
  });

  testWidgets('long model values flex without wrapping or crowding the title', (
    tester,
  ) async {
    await _openSettings(tester);
    final row = _row('defaults');
    final value = _inside(row, find.text(_longModel));
    var previous = 0.0;
    for (final width in [320.0, 360.0, 430.0]) {
      tester.view.physicalSize = Size(width, 800);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final title = tester.getRect(_inside(row, find.text('默认模型')));
      final detail = tester.getRect(value);
      final chevron = tester.getRect(
        _inside(row, find.byIcon(FLucideIcons.chevronRight)),
      );
      final text = tester.widget<Text>(value);
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
      expect(
        tester.renderObject<RenderParagraph>(value).didExceedMaxLines,
        isTrue,
      );
      expect(detail.width, greaterThan(previous));
      expect(detail.left, greaterThan(title.right));
      expect(detail.right, lessThan(chevron.left));
      expect(chevron.right, lessThan(width));
      expect(detail.center.dy, closeTo(title.center.dy, .5));
      previous = detail.width;
    }
  });
}
