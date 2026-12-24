import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dwo_desktop/features/shell/data/composer_io.dart';
import 'package:dwo_desktop/features/shell/data/prompt_blocks.dart';
import 'package:dwo_desktop/features/shell/data/prompt_image.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';
import 'support/shell_fixtures.dart';

class _BitmapClipboard extends ComposerIo {
  _BitmapClipboard(this.bytes);
  final Uint8List bytes;
  @override
  Future<Uint8List?> clipboardImage() async => bytes;
  @override
  Future<List<String>> clipboardFiles() async => [];
}

Future<(int, int)> dimensions(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  try {
    return (descriptor.width, descriptor.height);
  } finally {
    descriptor.dispose();
    buffer.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Ctrl+V keeps a small PNG instead of a multi-megabyte BMP and sends a staged image URI',
    () async {
      final bitmap = bitmapFixture(1200, 900);
      expect(bitmap.length, greaterThan(2 * 1024 * 1024));
      final container = ProviderContainer(
        overrides: [
          ...shellFixtureOverrides,
          composerIoProvider.overrideWithValue(_BitmapClipboard(bitmap)),
        ],
      );
      addTearDown(container.dispose);
      final composer = container.read(composerProvider.notifier);
      final marker = await composer.paste();
      expect(marker, isNotEmpty);
      composer.setText(marker!);
      final attachment = container
          .read(composerProvider)
          .attachments
          .single
          .copyWith(
            remotePath: '/attachments/draft-1/pasted.png',
            remoteUri: 'file:///attachments/draft-1/pasted.png',
            uploadState: ShellAttachmentUpload.ready,
          );
      expect(attachment.bytes!.take(4), [0x89, 0x50, 0x4e, 0x47]);
      expect(attachment.size, lessThan(20000));
      expect(await dimensions(attachment.bytes!), (1200, 900));
      final blocks = await promptBlocks('', [attachment], remote: true);
      expect(blocks.single['type'], 'image');
      expect(blocks.single['mimeType'], 'image/png');
      expect(blocks.single['data'], '');
      expect(blocks.single['uri'], 'file:///attachments/draft-1/pasted.png');
      expect(blocks.single.containsKey('_meta'), isFalse);
      final again = await preparePromptImage(attachment.bytes!);
      expect(
        again.bytes,
        same(attachment.bytes),
        reason: 'No re-encode of an already prepared image',
      );
    },
  );

  test(
    'large images scale into the 1300x1300 pixel budget and stay under the byte ceiling',
    () async {
      final prepared = await preparePromptImage(bitmapFixture(2400, 1200));
      final (width, height) = await dimensions(prepared.bytes);
      expect(width * height, lessThanOrEqualTo(promptImageMaxPixels));
      expect(width / height, closeTo(2, .01));
      expect(prepared.bytes.length, lessThanOrEqualTo(promptImageMaxBytes));
      expect(prepared.mimeType, 'image/png');

      await expectLater(
        promptBlocks('look', [
          ShellAttachment(
            id: 'file',
            kind: ShellAttachmentKind.image,
            name: '',
            bytes: prepared.bytes,
            mimeType: prepared.mimeType,
            size: prepared.bytes.length,
          ),
        ], remote: false),
        throwsStateError,
      );
    },
  );

  test(
    'image files from drag, picker or Explorer paste stay path references',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'dwo-image-link-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/photo.png');
      await file.writeAsBytes([1, 2, 3]);

      final blocks = await promptBlocks('look', [
        ShellAttachment(
          id: 'dragged',
          kind: ShellAttachmentKind.image,
          name: 'photo.png',
          path: file.path,
          size: 3,
        ),
      ], remote: false);

      expect(blocks, hasLength(2));
      expect(blocks.last['type'], 'resource_link');
      expect(blocks.last['uri'], file.absolute.uri.toString());
      expect(blocks.last['description'], file.path);
      expect(blocks.last['size'], 3);
      expect(blocks.last.containsKey('data'), isFalse);
    },
  );

  test(
    'folders are resource links locally and rejected for remote sessions',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'dwo-folder-link-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final folder = ShellAttachment(
        id: 'folder',
        kind: ShellAttachmentKind.folder,
        name: 'repo',
        path: directory.path,
      );

      final blocks = await promptBlocks('', [folder], remote: false);
      expect(blocks.single['type'], 'resource_link');
      expect(
        blocks.single['uri'],
        Directory(directory.path).absolute.uri.toString(),
      );
      expect(blocks.single['description'], directory.path);
      expect(blocks.single.containsKey('size'), isFalse);

      await expectLater(
        promptBlocks('', [folder], remote: true),
        throwsStateError,
      );
    },
  );

  test('noisy bitmap still lands within the byte budget', () async {
    final prepared = await preparePromptImage(
      bitmapFixture(1300, 1300, noise: true),
    );
    final (width, height) = await dimensions(prepared.bytes);
    expect(width, lessThanOrEqualTo(1300));
    expect(height, width);
    expect(prepared.bytes.length, lessThanOrEqualTo(promptImageMaxBytes));
    expect(prepared.mimeType, 'image/png');
  });

  test('invalid image is rejected and non-image limits still apply', () async {
    await expectLater(
      preparePromptImage(Uint8List.fromList([1, 2, 3])),
      throwsFormatException,
    );
    await expectLater(
      promptBlocks('', [
        ShellAttachment(
          id: 'text',
          kind: ShellAttachmentKind.file,
          name: 'large.txt',
          bytes: Uint8List(promptImageMaxBytes + 1),
        ),
      ], remote: true),
      throwsStateError,
    );
  });
}
