import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/features/shell/data/composer_io.dart';
import 'package:dwo_desktop/features/shell/data/prompt_blocks.dart';
import 'package:dwo_desktop/features/shell/data/remote_attachment_uploader.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/app_shell/toast.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';
import 'support/shell_fixtures.dart';

class _ClipboardBitmapIo extends ComposerIo {
  _ClipboardBitmapIo(this.image);
  final Uint8List image;
  @override
  Future<Uint8List?> clipboardImage() async => image;
  @override
  Future<List<String>> clipboardFiles() async => const [];
}

class _FakeUploader extends RemoteAttachmentUploader {
  final gate = Completer<UploadedAttachment?>();
  int calls = 0;
  int byteCalls = 0;
  bool failFirst = false;
  bool Function()? isCancelled;

  @override
  Future<UploadedAttachment?> upload({
    required DaemonConnection connection,
    required String owner,
    required String path,
    required String name,
    required int size,
    required void Function(double progress) onProgress,
    required bool Function() cancelled,
  }) async {
    calls++;
    isCancelled = cancelled;
    if (failFirst && calls == 1) {
      throw StateError('network down');
    }
    onProgress(0.4);
    return gate.future;
  }

  @override
  Future<UploadedAttachment?> uploadBytes({
    required DaemonConnection connection,
    required String owner,
    required Uint8List bytes,
    required String name,
    required void Function(double progress) onProgress,
    required bool Function() cancelled,
  }) async {
    byteCalls++;
    isCancelled = cancelled;
    onProgress(0.5);
    return UploadedAttachment(
      path: '/attachments/$owner/$byteCalls-$name',
      uri: 'file:///attachments/$owner/$byteCalls-$name',
    );
  }
}

class _TabShell extends ShellController {
  _TabShell() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    tabs: [
      for (var i = 0; i < 2; i++)
        ShellTab(
          id: 'tab$i',
          kind: ShellTabKind.session,
          sessionId: 's$i',
          title: 'Session $i',
        ),
    ],
    activeTabId: 'tab0',
  );
}

class _RemoteConnection {
  _RemoteConnection() {
    connection = DaemonConnection(
      profile: const ConnectionProfile(
        id: 'remote-test',
        name: 'Remote test',
        address: 'ws://127.0.0.1:9',
        kind: ConnectionKind.remote,
      ),
      rpc: DwoRpcClient(
        DwoConnection.fromMessages(
          _messages.stream,
          (frame) async {},
          () async {},
        ),
      ),
      capabilities: const DwoCapabilities(
        protocolVersion: 4,
        requestIds: true,
        structuredErrors: true,
        eventCursor: true,
        methods: [
          'attachment.begin',
          'attachment.chunk',
          'attachment.finish',
          'attachment.abort',
        ],
        methodSpecs: [],
        events: [],
      ),
    );
  }

  final _messages = StreamController<JsonObject>.broadcast();
  late final DaemonConnection connection;

  Future<void> close() async {
    await connection.close();
    await _messages.close();
  }
}

void main() {
  test('tab switch keeps its upload; closing that tab cancels it', () async {
    final dir = Directory.systemTemp.createTempSync('dwo-upload-lifetime');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/report.pdf')..writeAsStringSync('report');
    final uploader = _FakeUploader();
    final remote = _RemoteConnection();
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        ...shellFixtures(controller: _TabShell.new),
        daemonConnectionProvider.overrideWithValue(remote.connection),
        remoteAttachmentUploaderProvider.overrideWithValue(uploader),
      ],
    );
    addTearDown(container.dispose);
    container.read(composerProvider.notifier).attachPaths([file.path]);
    await container.pump();
    expect(uploader.calls, 1);
    final shell = container.read(shellControllerProvider.notifier);
    shell.selectTab('tab1');
    await container.pump();
    expect(uploader.isCancelled!(), isFalse);
    shell.closeTab('tab0');
    await container.pump();
    expect(uploader.isCancelled!(), isTrue);
    uploader.gate.complete(null);
    await container.pump();
    expect(container.read(composerProvider).attachments, isEmpty);
  });

  test(
    'remote files upload before send and use the daemon-side path',
    () async {
      final dir = Directory.systemTemp.createTempSync('dwo-remote-upload');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/report.pdf')..writeAsStringSync('report');
      final fake = _FakeUploader();
      final remote = _RemoteConnection();
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          ...shellFixtureOverrides,
          daemonConnectionProvider.overrideWithValue(remote.connection),
          remoteAttachmentUploaderProvider.overrideWithValue(fake),
        ],
      );
      addTearDown(container.dispose);
      final composer = container.read(composerProvider.notifier);

      composer.attachPaths([file.path]);
      await Future<void>.delayed(const Duration(milliseconds: 1));

      var state = container.read(composerProvider);
      expect(state.attachments, hasLength(1));
      expect(
        state.attachments.single.uploadState,
        ShellAttachmentUpload.uploading,
      );
      expect(state.attachments.single.uploadProgress, closeTo(0.4, 0.001));
      expect(state.canSend, isFalse);

      fake.gate.complete(
        const UploadedAttachment(
          path: '/remote/attachments/report.pdf',
          uri: 'file:///remote/attachments/report.pdf',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 1));

      state = container.read(composerProvider);
      expect(state.attachments.single.uploadState, ShellAttachmentUpload.ready);
      expect(
        state.attachments.single.remotePath,
        '/remote/attachments/report.pdf',
      );
      expect(state.canSend, isTrue);

      final blocks = await promptBlocks('', state.attachments, remote: true);
      expect(blocks.single['type'], 'resource_link');
      expect(blocks.single['uri'], 'file:///remote/attachments/report.pdf');
      expect(blocks.single['description'], '/remote/attachments/report.pdf');
    },
  );

  test('remote connections reject folders before uploading', () async {
    final dir = Directory.systemTemp.createTempSync('dwo-remote-folder');
    addTearDown(() => dir.deleteSync(recursive: true));
    final fake = _FakeUploader();
    final remote = _RemoteConnection();
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        ...shellFixtureOverrides,
        daemonConnectionProvider.overrideWithValue(remote.connection),
        remoteAttachmentUploaderProvider.overrideWithValue(fake),
      ],
    );
    addTearDown(container.dispose);

    container.read(composerProvider.notifier).attachPaths([dir.path]);
    await Future<void>.delayed(const Duration(milliseconds: 1));

    expect(container.read(composerProvider).attachments, isEmpty);
    expect(container.read(toastProvider)?.text, contains('文件夹'));
    expect(fake.calls, 0);
  });

  test(
    'remote files over 50 MB are shown as failed and never uploaded',
    () async {
      final dir = Directory.systemTemp.createTempSync('dwo-remote-large');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/large.bin');
      final raf = file.openSync(mode: FileMode.write);
      raf.truncateSync(remoteAttachmentMaxBytes + 1);
      raf.closeSync();
      final fake = _FakeUploader();
      final remote = _RemoteConnection();
      addTearDown(remote.close);
      final container = ProviderContainer(
        overrides: [
          ...shellFixtureOverrides,
          daemonConnectionProvider.overrideWithValue(remote.connection),
          remoteAttachmentUploaderProvider.overrideWithValue(fake),
        ],
      );
      addTearDown(container.dispose);

      container.read(composerProvider.notifier).attachPaths([file.path]);
      await Future<void>.delayed(const Duration(milliseconds: 1));

      final item = container.read(composerProvider).attachments.single;
      expect(item.uploadState, ShellAttachmentUpload.failed);
      expect(item.uploadError, contains('50 MB'));
      expect(container.read(composerProvider).canSend, isFalse);
      expect(fake.calls, 0);
    },
  );

  test('a failed remote upload can be retried in place', () async {
    final dir = Directory.systemTemp.createTempSync('dwo-remote-retry');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/report.pdf')..writeAsStringSync('report');
    final fake = _FakeUploader()..failFirst = true;
    final remote = _RemoteConnection();
    addTearDown(remote.close);
    final container = ProviderContainer(
      overrides: [
        ...shellFixtureOverrides,
        daemonConnectionProvider.overrideWithValue(remote.connection),
        remoteAttachmentUploaderProvider.overrideWithValue(fake),
      ],
    );
    addTearDown(container.dispose);
    final composer = container.read(composerProvider.notifier);

    composer.attachPaths([file.path]);
    await Future<void>.delayed(const Duration(milliseconds: 1));

    var state = container.read(composerProvider);
    expect(state.attachments.single.uploadState, ShellAttachmentUpload.failed);
    expect(state.canSend, isFalse);

    composer.retryUpload(state.attachments.single.id);
    await Future<void>.delayed(const Duration(milliseconds: 1));

    state = container.read(composerProvider);
    expect(
      state.attachments.single.uploadState,
      ShellAttachmentUpload.uploading,
    );
    expect(state.attachments.single.uploadError, isNull);
    expect(fake.calls, 2);

    fake.gate.complete(
      const UploadedAttachment(
        path: '/remote/attachments/report.pdf',
        uri: 'file:///remote/attachments/report.pdf',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 1));
    expect(
      container.read(composerProvider).attachments.single.uploadState,
      ShellAttachmentUpload.ready,
    );
  });

  test(
    'multiple pasted clipboard images upload independently via chunked upload even on local connections',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final uploader = _FakeUploader();
      final messages = StreamController<JsonObject>.broadcast();
      final local = DaemonConnection(
        profile: const ConnectionProfile.local(),
        rpc: DwoRpcClient(
          DwoConnection.fromMessages(
            messages.stream,
            (frame) async {},
            () async {},
          ),
        ),
        capabilities: const DwoCapabilities(
          protocolVersion: 4,
          requestIds: true,
          structuredErrors: true,
          eventCursor: true,
          methods: [
            'attachment.begin',
            'attachment.chunk',
            'attachment.finish',
            'attachment.abort',
          ],
          methodSpecs: [],
          events: [],
        ),
      );
      addTearDown(() async {
        await local.close();
        await messages.close();
      });
      final container = ProviderContainer(
        overrides: [
          ...shellFixtureOverrides,
          daemonConnectionProvider.overrideWithValue(local),
          remoteAttachmentUploaderProvider.overrideWithValue(uploader),
          composerIoProvider.overrideWithValue(
            _ClipboardBitmapIo(bitmapFixture(400, 300)),
          ),
        ],
      );
      addTearDown(container.dispose);
      final composer = container.read(composerProvider.notifier);

      final m1 = await composer.paste();
      composer.setText('$m1 ');
      final m2 = await composer.paste();
      composer.setText('$m1 $m2 ');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final state = container.read(composerProvider);
      expect(uploader.byteCalls, 2);
      expect(state.attachments, hasLength(2));
      expect(state.uploadsReady, isTrue);

      final blocks = await promptBlocks('compare', state.attachments, remote: false);
      expect(blocks, hasLength(3));
      expect(blocks[1]['type'], 'image');
      expect(blocks[1]['data'], '');
      expect(blocks[1]['uri'], contains('/1-pasted.png'));
      expect(blocks[2]['type'], 'image');
      expect(blocks[2]['data'], '');
      expect(blocks[2]['uri'], contains('/2-pasted.png'));
    },
  );
}
