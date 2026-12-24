import 'dart:async';
import 'dart:io';

import 'package:dwo_speech/dwo_speech.dart';
import 'package:dwo_speech/src/model_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.llfbandit.record/messages');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late XAsrStore store;
  late LocalSpeech speech;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('dwo-speech-test-');
    store = XAsrStore(Directory(p.join(root.path, 'speech')));
    speech = LocalSpeech(supportDirectory: () async => root);
  });
  tearDown(() async {
    speech.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    await root.delete(recursive: true);
  });

  Future<void> placeholderFiles() async {
    await store.directory.create(recursive: true);
    for (final entry in XAsrStore.files.entries) {
      final file = await File(p.join(store.directory.path, entry.key))
          .open(mode: FileMode.write);
      await file.truncate(entry.value);
      await file.close();
    }
  }

  test('a missing or truncated model never opens the microphone', () async {
    expect(speech.phase, ModelPhase.unknown);
    await speech.check();
    expect(speech.phase, ModelPhase.missing);
    expect(await store.root.exists(), isFalse);
    expect(speech.start(), isNull);
    await placeholderFiles();
    await File(p.join(store.directory.path, 'tokens.txt'))
        .writeAsString('incomplete');
    await speech.check();
    expect(speech.phase, ModelPhase.missing);
    expect(speech.start(), isNull);
  });

  test('an incomplete download cannot replace the installed model', () async {
    await placeholderFiles();
    final temp = await root.createTemp();
    await expectLater(
      store.installFrom(
        Stream.value([1, 2, 3]),
        temp,
        progress: (_) {},
        installing: () => fail('unverified data'),
        cancelled: () => false,
      ),
      throwsFormatException,
    );
    expect(await store.installed(), isTrue);
    final unrelated = await File(p.join(store.root.path, 'other')).create();
    await speech.check();
    expect(speech.phase, ModelPhase.ready);
    await speech.remove();
    expect(speech.phase, ModelPhase.missing);
    expect(await store.installed(), isFalse);
    expect(await unrelated.exists(), isTrue);
  });

  test(
    'a cancelled, incomplete or wrong import never starts a download',
    () async {
      await speech.check();
      await speech.importModel([], archive: true);
      expect(speech.phase, ModelPhase.missing);
      final bad = await File(p.join(root.path, 'other.tar.bz2'))
          .writeAsString('invalid');
      await speech.importModel([bad], archive: true);
      expect(speech.issue, ModelIssue.archive);
      expect(speech.canInstall, isTrue);
      await speech.importFolder(root);
      expect(speech.issue, ModelIssue.files);
      expect(await store.installed(), isFalse);
      expect(await store.root.list().isEmpty, isTrue);
      expect(await bad.readAsString(), 'invalid');
    },
  );

  test(
    'local actions cannot replace a ready model or race a pending import',
    () async {
      await speech.check();
      final bad = await File(p.join(root.path, 'other.tar.bz2'))
          .writeAsString('invalid');
      final pending = speech.importModel([bad], archive: true);
      expect(speech.phase, ModelPhase.importing);
      expect(speech.canInstall, isFalse);
      await speech.check();
      await speech.remove();
      expect(speech.start(), isNull);
      await pending;
      await placeholderFiles();
      await speech.check();
      await speech.importModel([bad], archive: true);
      expect(speech.phase, ModelPhase.ready);
      expect(await store.installed(), isTrue);
    },
  );

  // Optional integration run with real pinned assets, never the user's install.
  final archivePath = Platform.environment['DWO_XASR_TEST_ARCHIVE'];
  if (archivePath != null) {
    test(
      'install the real archive, then reimport its extracted files offline',
      () async {
        final archive = File(archivePath);
        await speech.importModel([archive], archive: true);
        expect(speech.phase, ModelPhase.ready);
        final original = await store.directory.rename(
          p.join(root.path, 'original'),
        );
        await speech.check();
        expect(speech.phase, ModelPhase.missing);
        await speech.importFolder(original);
        expect(speech.phase, ModelPhase.ready);
        expect(await store.installed(), isTrue);
        await speech.remove();
        expect(await archive.length(), XAsrStore.bytes);
        final files = [
          for (final name in LocalSpeech.fileNames.reversed)
            File(p.join(original.path, name)),
        ];
        await speech.importModel(files, archive: false);
        expect(speech.phase, ModelPhase.ready);
        await speech.remove();
        final tokens = File(p.join(original.path, 'tokens.txt'));
        final bytes = await tokens.readAsBytes();
        bytes[0] ^= 1;
        await tokens.writeAsBytes(bytes);
        await speech.importModel(files, archive: false);
        expect(speech.issue, ModelIssue.files);
        expect(await store.installed(), isFalse);
        expect(await store.root.list().isEmpty, isTrue);
      },
      timeout: const Timeout(Duration(minutes: 4)),
    );
  }

  for (final (code, details, devices, expected) in [
    ('record', '0x80070005', null, SpeechError.permission),
    ('record', '0x80070490', null, SpeechError.noMicrophone),
    ('no_input_device', null, null, SpeechError.noMicrophone),
    ('record', null, const [], SpeechError.noMicrophone),
    (
      'record',
      null,
      const [
        {'id': 'usb', 'label': 'USB'},
      ],
      SpeechError.microphone,
    ),
  ]) {
    test(
      'mic open failure $code $details with $devices gives $expected',
      () async {
        await placeholderFiles();
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'create') {
            final events = MethodChannel(
              'com.llfbandit.record/events/${call.arguments['recorderId']}',
            );
            messenger.setMockMethodCallHandler(events, (_) async => null);
            addTearDown(() => messenger.setMockMethodCallHandler(events, null));
          }
          if (call.method == 'hasPermission') return true;
          if (call.method == 'startStream') {
            expect(call.arguments['device'], isNull);
            throw PlatformException(code: code, details: details);
          }
          if (call.method == 'listInputDevices') return devices;
          return null;
        });
        await speech.check();
        final session = speech.start()!;
        expect(await session.result, isEmpty);
        expect(session.error, expected);
        expect(calls.contains('listInputDevices'), devices != null);
        expect(calls.last, 'dispose');
        expect(speech.busy, isFalse);
      },
    );
  }

  for (final cancel in [true, false]) {
    test(
      cancel
          ? 'cancelling a pending permission request never starts capture'
          : 'permission denial releases the microphone without loading ONNX',
      () async {
        await placeholderFiles();
        final calls = <String>[];
        final permission = Completer<bool>();
        final requested = Completer<void>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'hasPermission') {
            requested.complete();
            return permission.future;
          }
          return null;
        });
        await speech.check();
        expect(calls, isEmpty);
        final session = speech.start()!;
        await requested.future;
        expect(speech.start(), isNull);
        await speech.remove();
        expect(await store.installed(), isTrue);
        if (cancel) session.cancel();
        permission.complete(cancel);
        expect(await session.result, isEmpty);
        expect(session.cancelled, cancel);
        expect(session.error, cancel ? isNull : SpeechError.permission);
        expect(calls, isNot(contains('startStream')));
        expect(calls, contains('dispose'));
        expect(speech.busy, isFalse);
      },
    );
  }
}
