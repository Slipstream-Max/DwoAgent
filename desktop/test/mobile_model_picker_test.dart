import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/mobile/mobile_sheets.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart';
import 'support/memory_daemon_transport.dart';

void main() {
  testWidgets(
    'model picker and policy fit on one line with a long model name',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          ...guiFixtureOverrides,
          mobileClientProvider.overrideWithValue(true),
          mobileModelSheetOpenerProvider.overrideWithValue(
            showMobileModelSheet,
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: dwoMaterialTheme(Brightness.dark, touch: true),
            home: const Scaffold(
              body: Padding(
                padding: EdgeInsets.symmetric(horizontal: 20),
                child: Center(child: ShellComposer()),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      const longModel = 'A very long provider and model name for this phone';
      container
          .read(shellControllerProvider.notifier)
          .selectModelAndReasoning(longModel, 'xhigh');
      final modelFinder = find.byKey(
        const ValueKey('mobile-chat-model-trigger'),
      );
      final policyFinder = find.byKey(const ValueKey('mobile-composer-policy'));
      for (final width in [320.0, 360.0, 430.0]) {
        tester.view.physicalSize = Size(width, 720);
        await tester.pumpAndSettle();
        final model = tester.getRect(modelFinder);
        final policy = tester.getRect(policyFinder);
        expect(model.left, greaterThan(policy.right));
        expect(model.center.dy, policy.center.dy);
        expect(model.right, lessThanOrEqualTo(width - 20));
        expect(find.text(longModel).hitTestable(), findsOneWidget);
        expect(find.text('xHigh').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );

  test(
    'model picker commits one session.set and skips unsupported effort',
    () async {
      final transport = MemoryTransport();
      final container = ProviderContainer(
        overrides: [
          daemonConnectionProvider.overrideWith(
            (ref) => ref.watch(linkProvider),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(linkProvider.notifier).set(connection(transport));
      container.listen(shellControllerProvider, (_, _) {});
      final controller = container.read(shellControllerProvider.notifier);
      await drain();
      controller.openSessionById('root');
      await drain();

      controller.selectModelAndReasoning('mock/grok', 'medium');
      await drain();
      expect(transport.named('session.set').single['params'], {
        'sessionId': 'root',
        'model': 'mock/grok',
        'reasoning': 'medium',
      });

      controller.selectModelAndReasoning('mock/plain', 'medium');
      await drain();
      expect(transport.named('session.set').length, 2);
      expect(transport.named('session.set').last['params'], {
        'sessionId': 'root',
        'model': 'mock/plain',
      });

      controller.addTab();
      controller.selectModelAndReasoning('mock/grok', 'medium');
      final draft = container.read(shellControllerProvider).activeTab!;
      expect(draft.model, 'mock/grok');
      expect(draft.reasoning?.name, 'medium');
      expect(transport.named('session.set').length, 2);
    },
  );

  for (final width in [320.0, 360.0, 430.0]) {
    testWidgets(
      'model picker adapts effort controls, IME and long names at $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final changes = <(String, String)>[];
        const longName =
            'An unusually long model name for a narrow phone screen';
        await tester.pumpWidget(
          MaterialApp(
            theme: dwoMaterialTheme(Brightness.light, touch: true),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showMobileBottomSheet<void>(
                    context: context,
                    builder: (_) => MobileModelPickerSheet(
                      title: '模型与推理',
                      models: const [
                        {
                          'id': 'demo/a',
                          'provider': 'demo',
                          'name': 'Plain',
                          'reasoning': [],
                        },
                        {
                          'id': 'demo/b',
                          'provider': 'demo',
                          'name': longName,
                          'defaultReasoning': 'xhigh',
                          'reasoning': [
                            {'id': 'auto'},
                            {'id': 'off'},
                            {'id': 'low'},
                            {'id': 'medium'},
                            {'id': 'high'},
                            {'id': 'max'},
                            {'id': 'xhigh'},
                          ],
                        },
                        {
                          'id': 'demo/c',
                          'provider': 'demo',
                          'name': 'Other',
                          'reasoning': [
                            {'id': 'low'},
                          ],
                        },
                      ],
                      providerLabels: const {'demo': 'Test'},
                      model: 'demo/a',
                      reasoning: '',
                      onChanged: (model, effort) =>
                          changes.add((model, effort)),
                    ),
                  ),
                  child: const Text('pick'),
                ),
              ),
            ),
          ),
        );
        Future<void> tap(Finder finder) async {
          await tester.ensureVisible(finder);
          await tester.pumpAndSettle();
          await tester.tap(finder);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        final done = find.byKey(const ValueKey('mobile-model-apply'));
        await tap(find.text('pick'));
        expect(find.text('推理强度'), findsNothing);
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await tester.enterText(find.byType(TextField), 'demo/b');
        await tester.pumpAndSettle();
        await tap(find.text(longName));
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(find.text('推理强度'), findsOneWidget);
        expect(find.text('xHigh').hitTestable(), findsOneWidget);
        expect(find.text('权限策略'), findsNothing);
        await tap(done);
        expect(changes, [('demo/b', 'xhigh')]);
        await tap(find.text('pick'));
        await tap(find.text(longName));
        await tap(find.text('Other'));
        expect(find.text('xHigh'), findsNothing);
        expect(find.text('Low'), findsOneWidget);
        await tap(find.text('Plain'));
        expect(find.text('推理强度'), findsNothing);
        await tap(find.byTooltip('关闭'));
        expect(changes, hasLength(1));
      },
    );
  }
}
