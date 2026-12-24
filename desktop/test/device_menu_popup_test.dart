import 'dart:io';
import 'dart:ui' as ui;

import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/connection/data/connection_probe.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/features/connection/state/connection_controller.dart';
import 'package:dwo_desktop/features/shell/popup/device_menu_popup.dart';
import 'package:dwo_desktop/features/shell/popup/model_popup.dart';
import 'package:dwo_desktop/features/shell/popup/shell_popup_layer.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

class _MenuConnections extends ConnectionController {
  _MenuConnections(this.initial);

  final ConnectionState initial;
  final attempts = <String>[];
  final rejected = <String>{};

  @override
  Future<ConnectionState> build() async => initial;

  @override
  Future<ProbeResult> connect(ConnectionProfile profile) async {
    attempts.add(profile.id);
    if (rejected.contains(profile.id)) {
      state = AsyncData(
        state.requireValue.copyWith(
          errors: {...state.requireValue.errors, profile.id: 'Unavailable'},
        ),
      );
      return const ProbeResult.failure('Unavailable');
    }
    state = AsyncData(state.requireValue.copyWith(activeId: profile.id));
    return const ProbeResult.success(Duration.zero);
  }
}

void main() {
  setUpAll(loadDwoFonts);
  late _MenuConnections controller;
  final previewKey = GlobalKey();
  final toggle = find.byKey(const ValueKey('device-menu-toggle'));
  final list = find.byKey(const ValueKey('device-menu-list'));
  final add = find.byKey(const ValueKey('device-menu-add'));
  final settings = find.byKey(const ValueKey('device-menu-settings'));

  Future<void> pumpMenu(
    WidgetTester tester, {
    int devices = 2,
    bool sidebar = false,
    bool model = false,
    bool reducedMotion = false,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = const Size(480, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final profiles = [
      const ConnectionProfile.local(),
      for (var i = 1; i < devices; i++)
        ConnectionProfile(id: 'remote-$i', name: 'Workstation $i'),
    ];
    controller = _MenuConnections(
      ConnectionState(
        connections: profiles,
        activeId: devices > 1 ? 'remote-1' : 'local',
        status: {
          for (final profile in profiles) profile.id: ConnectionStatus.online,
        },
      ),
    );
    final container = ProviderContainer(
      overrides: [
        ...guiFixtureOverrides,
        connectionControllerProvider.overrideWith(() => controller),
      ],
    );
    addTearDown(container.dispose);
    await container.read(connectionControllerProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh'), Locale('en')],
          localizationsDelegates: const [
            DwoL10n.delegate,
            // ignore: deprecated_member_use
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            // ignore: deprecated_member_use
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: dwoMaterialTheme(brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: reducedMotion),
            child: child!,
          ),
          home: RepaintBoundary(
            key: previewKey,
            child: Material(
              child: sidebar
                  ? const Stack(
                      children: [
                        Row(
                          children: [
                            ShellSidebar(width: 280),
                            Expanded(child: SizedBox()),
                          ],
                        ),
                        ShellPopupLayer(),
                      ],
                    )
                  : Center(
                      child: model
                          ? const ModelPopup()
                          : const DeviceMenuPopup(),
                    ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> capture(WidgetTester tester, String name) async {
    final output = Platform.environment['DWO_DEVICE_MENU_PREVIEW_OUTPUT'];
    if (output == null) return;
    await tester.runAsync(() async {
      final boundary =
          previewKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory(output)..createSync(recursive: true);
      await File('${directory.path}/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  testWidgets(
    'collapsed menu shows only current device, up arrow and settings',
    (tester) async {
      await pumpMenu(tester);
      final current = tester.widget<DwoPopupItem>(toggle);
      expect(current.title, 'Workstation 1');
      expect(current.trailing, FLucideIcons.chevronUp);
      expect(list, findsNothing);
      expect(add, findsNothing);
      expect(settings, findsOneWidget);
      expect(
        tester.getTopLeft(settings).dy - tester.getBottomLeft(toggle).dy,
        DwoMetrics.shellPopupGroupGap * 2 +
            DwoMetrics.shellPopupSeparatorHeight,
      );
      expect(controller.attempts, isEmpty);
    },
  );

  testWidgets(
    'arrow expands upward and add device only appears in expanded area',
    (tester) async {
      await pumpMenu(tester);
      await tester.tap(
        find.descendant(
          of: toggle,
          matching: find.byIcon(FLucideIcons.chevronUp),
        ),
      );
      await tester.pumpAndSettle();
      expect(list, findsOneWidget);
      expect(add, findsOneWidget);
      expect(
        tester.getBottomLeft(list).dy,
        lessThan(tester.getTopLeft(add).dy),
      );
      expect(
        tester.getBottomLeft(add).dy,
        lessThan(tester.getTopLeft(settings).dy),
      );
      expect(toggle, findsNothing);
      expect(
        find.descendant(
          of: find.byType(DwoPopupPanel),
          matching: find.text('Workstation 1'),
        ),
        findsOneWidget,
      );
      expect(controller.attempts, isEmpty);
    },
  );

  for (final count in [1, 4, 5, 9]) {
    testWidgets(
      '$count devices use at most four visible rows with pinned actions',
      (tester) async {
        await pumpMenu(tester, devices: count);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        final visible = count.clamp(0, 4);
        expect(
          tester.getSize(list).height,
          visible * DwoMetrics.shellPopupItemHeight +
              (visible - 1) * DwoMetrics.shellPopupGroupGap,
        );
        final scrollable = tester.state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)),
        );
        expect(scrollable.position.maxScrollExtent > 0, count > 4);
        final addBefore = tester.getRect(add);
        final settingsBefore = tester.getRect(settings);
        if (count > 4) {
          await tester.drag(list, const Offset(0, -600));
          await tester.pumpAndSettle();
          expect(
            find
                .byKey(ValueKey('device-menu-profile-remote-${count - 1}'))
                .hitTestable(),
            findsOneWidget,
          );
        }
        expect(tester.getRect(add), addBefore);
        expect(toggle, findsNothing);
        expect(tester.getRect(settings), settingsBefore);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('expansion replaces current row and keeps settings pinned', (
    tester,
  ) async {
    await pumpMenu(tester, devices: 7, sidebar: true);
    await tester.tap(find.byKey(const ValueKey('sidebar-current-device')));
    await tester.pumpAndSettle();
    final panel = find.byType(DwoPopupPanel);
    final start = tester.getRect(panel);
    final settingsBefore = tester.getRect(settings);
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final middle = tester.getRect(panel);
    expect(middle.height, greaterThan(start.height));
    expect(tester.getRect(settings), settingsBefore);
    expect(
      tester.widget<DwoPopupItem>(toggle).trailing,
      FLucideIcons.chevronUp,
    );
    await capture(tester, 'device-menu-animation-midpoint');
    await tester.pumpAndSettle();
    final end = tester.getRect(panel);
    expect(end.height, greaterThan(middle.height));
    expect(end.bottom, closeTo(start.bottom, 0.01));
    expect(toggle, findsNothing);
    expect(
      find.descendant(
        of: find.byType(DwoPopupPanel),
        matching: find.text('Workstation 1'),
      ),
      findsOneWidget,
    );
    expect(tester.getRect(settings), settingsBefore);
  });

  testWidgets('reduced motion replaces current row immediately', (
    tester,
  ) async {
    await pumpMenu(tester, reducedMotion: true);
    await tester.tap(toggle);
    await tester.pump();
    expect(add.hitTestable(), findsOneWidget);
    expect(list.hitTestable(), findsOneWidget);
    expect(toggle, findsNothing);
    expect(
      find.descendant(
        of: find.byType(DwoPopupPanel),
        matching: find.text('Workstation 1'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('current model row uses an upward arrow', (tester) async {
    await pumpMenu(tester, model: true);
    final currentModel = find
        .descendant(
          of: find.byType(ModelPopup),
          matching: find.byWidgetPredicate(
            (widget) => widget is DwoPopupItem && widget.marquee,
          ),
        )
        .hitTestable();
    expect(currentModel, findsOneWidget);
    expect(
      tester.widget<DwoPopupItem>(currentModel).trailing,
      FLucideIcons.chevronUp,
    );
  });

  testWidgets('selecting a device updates the current device header', (
    tester,
  ) async {
    await pumpMenu(tester);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('device-menu-profile-local')));
    await tester.pumpAndSettle();
    expect(controller.attempts, ['local']);
    expect(toggle, findsNothing);
    expect(find.text('本机'), findsOneWidget);
  });

  testWidgets('failed selection keeps current device and offers retry', (
    tester,
  ) async {
    await pumpMenu(tester);
    controller.rejected.add('local');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('device-menu-profile-local')));
    await tester.pumpAndSettle();
    expect(toggle, findsNothing);
    expect(
      find.descendant(
        of: find.byType(DwoPopupPanel),
        matching: find.text('Workstation 1'),
      ),
      findsOneWidget,
    );
    expect(find.text('重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(controller.attempts, ['local', 'local']);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'sidebar ${brightness.name} has no dot or chevron; menu owns arrow',
      (tester) async {
        await pumpMenu(
          tester,
          devices: 7,
          sidebar: true,
          brightness: brightness,
        );
        final footer = find.byKey(const ValueKey('sidebar-current-device'));
        expect(
          find.descendant(of: footer, matching: find.byType(Icon)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: footer, matching: find.text('Workstation 1')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: footer,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Container &&
                  widget.decoration is BoxDecoration &&
                  (widget.decoration! as BoxDecoration).shape ==
                      BoxShape.circle,
            ),
          ),
          findsNothing,
        );
        await tester.tap(footer);
        await tester.pumpAndSettle();
        expect(toggle, findsOneWidget);
        expect(add, findsNothing);
        await capture(tester, 'device-menu-${brightness.name}-collapsed');
        final footerBefore = tester.getRect(footer);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(tester.getRect(footer), footerBefore);
        expect(
          tester.getBottomLeft(list).dy,
          lessThan(tester.getTopLeft(add).dy),
        );
        expect(toggle, findsNothing);
        expect(
          find.descendant(
            of: find.byType(DwoPopupPanel),
            matching: find.text('Workstation 1'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await capture(tester, 'device-menu-${brightness.name}-expanded');
      },
    );
  }
}
