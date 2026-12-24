import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/app_shell/toast.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/mobile/mobile_settings.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:dwo_desktop/features/speech/local_speech.dart';
import 'package:dwo_speech/dwo_speech.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/fake_speech.dart';
import 'support/gui_fixtures.dart';

void main() {
  setUpAll(loadDwoFonts);
  final mic = find.byKey(const ValueKey('composer-mic'));
  final finish = find.byKey(const ValueKey('dictation-finish'));
  final cancel = find.byKey(const ValueKey('dictation-cancel'));
  final field = find.byType(TextField);

  Future<ProviderContainer> pump(
    WidgetTester tester,
    FakeSpeech speech, {
    bool phone = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(phone ? 320 : 760, 600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...guiFixtureOverrides,
          mobileClientProvider.overrideWithValue(phone),
          if (phone)
            mobileSpeechSettingsOpenerProvider.overrideWithValue(
              showMobileSpeechSettings,
            ),
          localSpeechProvider.overrideWithValue(speech),
        ],
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: const Material(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ShellComposer(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(field));
  }

  testWidgets(
    'first-use import opens phone settings and returns to the same draft',
    (tester) async {
      final speech = FakeSpeech(installed: false);
      final container = await pump(tester, speech, phone: true);
      await tester.enterText(field, '写到一半的草稿');
      await tester.tap(mic);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('speech-manage')));
      await tester.pumpAndSettle();
      expect(find.text('选择四个文件'), findsOneWidget);
      expect(speech.downloads, 0);
      expect(speech.take, isNull);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(container.read(composerProvider).text, '写到一半的草稿');
      expect(mic, findsOneWidget);
    },
  );

  testWidgets(
    'first-use import opens desktop speech settings without a download',
    (tester) async {
      final speech = FakeSpeech(installed: false);
      final container = await pump(tester, speech);
      await tester.tap(mic);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('speech-manage')));
      await tester.pumpAndSettle();
      expect(
        container.read(shellControllerProvider).settingsSection,
        SettingsSection.speech,
      );
      expect(speech.downloads, 0);
      expect(speech.take, isNull);
    },
  );

  for (final phone in [true, false]) {
    final device = phone ? 'phone' : 'desktop';
    testWidgets(
      '$device reports missing microphone without changing the draft',
      (tester) async {
        final speech = FakeSpeech();
        final container = await pump(tester, speech, phone: phone);
        await tester.enterText(field, '保留的草稿');
        await tester.tap(mic);
        await tester.pumpAndSettle();
        speech.take!
          ..error = SpeechError.noMicrophone
          ..finish();
        await tester.pumpAndSettle();
        expect(container.read(toastProvider)?.text, contains('未找到可用的麦克风'));
        expect(container.read(composerProvider).text, '保留的草稿');
        expect(mic, findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
      },
    );
    testWidgets(
      '$device first use waits for download consent and a second mic tap',
      (tester) async {
        final speech = FakeSpeech(installed: false);
        await pump(tester, speech, phone: phone);
        expect(speech.checks, 0);
        await tester.tap(mic);
        await tester.pumpAndSettle();
        expect(find.textContaining('134 MB'), findsOneWidget);
        expect(speech.take, isNull);
        expect(speech.downloads, 0);
        await tester.tap(find.byKey(const ValueKey('speech-download')));
        await tester.pumpAndSettle();
        expect(speech.downloads, 1);
        expect(speech.take, isNull);
        await tester.tap(find.text('完成'));
        await tester.pumpAndSettle();
        await tester.tap(mic);
        await tester.pumpAndSettle();
        expect(speech.take, isNotNull);
        await tester.tap(cancel);
        await tester.pumpAndSettle();
        expect(speech.take!.cancelled, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '$device stop inserts at the selection without an extra row, cancel keeps draft',
      (tester) async {
        final speech = FakeSpeech();
        final container = await pump(tester, speech, phone: phone);
        await tester.enterText(field, '检查这个配置');
        final editor = tester.widget<TextField>(field).controller!;
        const range = TextSelection(baseOffset: 2, extentOffset: 4);
        editor.selection = range;
        await tester.pumpAndSettle();
        final micPosition = tester.getCenter(mic);
        final composer = find.byType(ShellComposer);
        final singleLineHeight = tester.getSize(composer).height;
        if (phone) expect(tester.getSize(mic).width, greaterThanOrEqualTo(48));
        await tester.tap(mic);
        await tester.pumpAndSettle();
        expect(tester.getCenter(finish), micPosition);
        expect(tester.getSize(composer).height, singleLineHeight);
        expect(find.text('00:08'), findsOneWidget);
        expect(container.read(composerProvider).text, '检查这个配置');
        speech.take!.transcript = 'Dwo';
        await tester.tap(finish);
        await tester.pumpAndSettle();
        expect(container.read(composerProvider).text, '检查Dwo配置');
        expect(tester.getSize(composer).height, singleLineHeight);
        expect(find.text('撤销听写'), findsNothing);
        await tester.tap(mic);
        await tester.pumpAndSettle();
        await tester.tap(cancel);
        await tester.pumpAndSettle();
        expect(editor.text, '检查Dwo配置');
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Ctrl+M starts, Esc cancels, Enter keeps text for review', (
    tester,
  ) async {
    final speech = FakeSpeech();
    final container = await pump(tester, speech);
    await tester.enterText(field, '试试');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(cancel, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(speech.take!.cancelled, isTrue);
    await tester.tap(mic);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(container.read(composerProvider).text, '试试GitHub Actions');
    expect(find.text('撤销听写'), findsNothing);
  });

  testWidgets('background and external draft changes discard pending results', (
    tester,
  ) async {
    final speech = FakeSpeech();
    final container = await pump(tester, speech);
    await tester.enterText(field, 'before');
    await tester.tap(mic);
    await tester.pumpAndSettle();
    container.read(composerProvider.notifier).setText('after');
    await tester.pumpAndSettle();
    expect(speech.take!.cancelled, isTrue);
    expect(container.read(composerProvider).text, 'after');
    await tester.tap(mic);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pumpAndSettle();
    expect(speech.take!.cancelled, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(container.read(composerProvider).text, 'after');
  });
}
