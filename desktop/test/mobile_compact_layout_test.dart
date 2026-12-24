import 'package:dwo_desktop/app.dart';
import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/design/tokens/dwo_colors.dart';
import 'package:dwo_desktop/features/connection/data/connection_probe.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/features/connection/state/connection_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/theme/state/theme_controller.dart';
import 'package:dwo_desktop/storage/settings_repository.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart';

class _Hosts extends ConnectionController {
  _Hosts(this.connected);
  final bool connected;

  @override
  Future<ConnectionState> build() async => connected
      ? const ConnectionState(
          connections: [ConnectionProfile(id: 'home', name: '一台名称特别长的工作室电脑')],
        )
      : const ConnectionState();

  @override
  Future<ProbeResult> connect(ConnectionProfile profile) async {
    state = AsyncData(state.requireValue.copyWith(activeId: profile.id));
    return const ProbeResult.success(Duration.zero);
  }
}

class _Theme extends ThemeController {
  _Theme(this.mode);
  final DwoThemeMode mode;

  @override
  Future<DwoThemeMode> build() async => mode;
}

Finder _key(String id) => find.byKey(ValueKey(id));

Future<void> _phone(
  WidgetTester tester, {
  required Size size,
  bool connected = true,
  DwoThemeMode theme = DwoThemeMode.light,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...guiFixtureOverrides,
        mobileClientProvider.overrideWithValue(true),
        connectionControllerProvider.overrideWith(() => _Hosts(connected)),
        themeControllerProvider.overrideWith(() => _Theme(theme)),
      ],
      child: const DwoApp(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('pairing actions remain side by side at larger font sizes', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _phone(tester, size: const Size(320, 640), connected: false);
    final gallery = _key('mobile-onboarding-gallery');
    final link = _key('mobile-onboarding-link');
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    expect(tester.getCenter(gallery).dy, tester.getCenter(link).dy);
    expect(tester.getSize(gallery).width, tester.getSize(link).width);
    expect(tester.getSize(link).height, greaterThanOrEqualTo(44));
    final title = tester.widget<Text>(find.text('连接你的电脑'));
    expect(title.style!.fontFamily, 'HarmonyOS Sans SC');
    expect(tester.takeException(), isNull);
  });

  testWidgets('small and large phones keep the same usable home controls', (
    tester,
  ) async {
    await _phone(tester, size: const Size(360, 792));
    final create = _key('mobile-home-create');
    final compactHeight = tester.getSize(create).height;
    for (final width in [320.0, 360.0, 430.0]) {
      tester.view.physicalSize = Size(width, 792);
      await tester.pumpAndSettle();
      for (final key in [
        'mobile-sidebar-search',
        'mobile-sidebar-host',
        'mobile-home-inbox',
        'mobile-home-projects',
        'mobile-home-sessions',
        'mobile-home-create',
      ]) {
        final control = _key(key);
        expect(tester.getSize(control).height, greaterThanOrEqualTo(44));
        expect(tester.getRect(control).right, lessThanOrEqualTo(width));
      }
      expect(tester.takeException(), isNull);
    }
    expect(compactHeight, lessThan(tester.getSize(create).height));
  });

  for (final mode in [DwoThemeMode.light, DwoThemeMode.dark]) {
    testWidgets('phone chat fades to the ${mode.name} header and toolbar', (
      tester,
    ) async {
      await _phone(tester, size: const Size(360, 792), theme: mode);
      await tester.tap(_key('mobile-session-s-implement'));
      await tester.pumpAndSettle();
      final transcript = tester.getRect(find.byType(ChatBody));
      expect(transcript.width, closeTo(360 * .95, .1));
      expect(transcript.center.dx, closeTo(180, .1));
      final backdrop = _key('mobile-chat-toolbar-backdrop');
      final surface = mode == DwoThemeMode.dark
          ? DwoColors.dark.surface
          : Colors.white;
      expect(tester.widget<ColoredBox>(backdrop).color, surface);
      for (final side in ['top', 'bottom']) {
        final strip = _key('mobile-chat-$side-fade');
        final box =
            tester.widget<DecoratedBox>(strip).decoration as BoxDecoration;
        final gradient = box.gradient! as LinearGradient;
        expect(gradient.colors.first, surface);
        expect(gradient.colors.last.a, 0);
        expect(
          gradient.begin,
          side == 'top' ? Alignment.topCenter : Alignment.bottomCenter,
        );
        expect(tester.getSize(strip).width, transcript.width);
      }
      void verifyToolbar() {
        final backing = tester.getRect(backdrop);
        expect(
          tester.getBottomLeft(_key('mobile-chat-bottom-fade')).dy,
          closeTo(backing.top, .1),
        );
        for (final button in [
          'mobile-composer-policy',
          'mobile-chat-model-trigger',
        ]) {
          expect(backing.contains(tester.getCenter(_key(button))), isTrue);
        }
        expect(tester.takeException(), isNull);
      }

      verifyToolbar();
      final collapsedHeight = tester.getSize(backdrop).height;
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.enterText(find.byType(TextField).first, '第一行\n第二行\n第三行');
      await tester.pumpAndSettle();
      verifyToolbar();
      expect(tester.getSize(backdrop).height, greaterThan(collapsedHeight));
      expect(tester.getRect(backdrop).bottom, lessThanOrEqualTo(792 - 260));
    });
  }
}
