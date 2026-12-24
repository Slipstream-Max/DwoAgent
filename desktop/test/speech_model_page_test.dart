import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/page/settings_page.dart';
import 'package:dwo_desktop/features/speech/local_speech.dart';
import 'package:dwo_desktop/features/speech/speech_model_picker.dart';
import 'package:dwo_speech/dwo_speech.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/fake_speech.dart';

class _Picker extends SpeechModelPicker {
  final requests = <(bool, bool)>[];
  bool fail = false;

  @override
  Future<void> pick(
    LocalSpeech speech, {
    required bool archive,
    required bool mobile,
  }) async {
    requests.add((archive, mobile));
    if (fail) throw const FormatException();
    final fake = speech as FakeSpeech;
    fake.installed = true;
  }
}

void main() {
  setUpAll(loadDwoFonts);

  for (final phone in [true, false]) {
    testWidgets('model management on ${phone ? 'phone' : 'desktop'}', (
      tester,
    ) async {
      final speech = FakeSpeech(installed: false);
      final picker = _Picker();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = phone
          ? const Size(320, 640)
          : const Size(920, 720);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localSpeechProvider.overrideWithValue(speech),
            speechModelPickerProvider.overrideWithValue(picker),
          ],
          child: MaterialApp(
            theme: dwoMaterialTheme(phone ? Brightness.dark : Brightness.light),
            home: Scaffold(
              body: SettingsPage(
                section: SettingsSection.speech,
                mobile: phone,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String key) async {
        final button = find.byKey(ValueKey(key));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      expect(find.text('X-ASR 480 ms'), findsOneWidget);
      for (final name in LocalSpeech.fileNames) {
        expect(find.text(name), findsOneWidget);
      }
      expect(speech.downloads, 0);
      expect(speech.take, isNull);
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tap('speech-copy-url');
      expect(copied, LocalSpeech.downloadUrl.toString());
      expect(copied, endsWith('int8-2026-06-05.tar.bz2'));
      await tester.pump(const Duration(seconds: 3));
      picker.fail = true;
      await tap('speech-import-archive');
      expect(find.textContaining('压缩包校验失败').hitTestable(), findsOneWidget);
      picker.fail = false;
      await tap('speech-import-files');
      expect(picker.requests, [(true, phone), (false, phone)]);
      expect(speech.downloads, 0);
      expect(find.textContaining('已安装').hitTestable(), findsOneWidget);
      expect(find.textContaining('压缩包校验失败'), findsNothing);
      await tap('speech-remove');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(speech.installed, isTrue);
      await tap('speech-remove');
      await tap('speech-remove-confirm');
      expect(speech.installed, isFalse);
      await tap('speech-download');
      expect(speech.downloads, 1);
      expect(find.textContaining('已安装'), findsOneWidget);
    });
  }
}
