import 'dart:io';

import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_read_image.dart';
import 'package:dwo_desktop/daemon/native_session_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';
import 'support/image_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets(
    'image read decodes only when expanded and stays a bounded thumbnail',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('dwo-chat-read-image-'),
      );
      if (directory == null) fail('Missing image fixture directory');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/preview.BMP');
      await tester.runAsync(() => file.writeAsBytes(bitmapFixture(800, 500)));
      await tester.pumpWidget(
        harness(
          ChatBody(
            conversation: [
              ShellChatTurn(
                blocks: [
                  ShellChatToolGroup([
                    ShellChatRead(file.path, mimeType: 'image/bmp'),
                  ]),
                ],
              ),
            ],
          ),
        ),
      );
      expect(find.text('preview.BMP'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(ChatReadImage), findsNothing);
      await tester.tap(find.text('读取'));
      await tester.pump();
      expect(find.byType(ChatReadImage), findsOneWidget);
      final image = tester.widget<Image>(find.byType(Image));
      for (var frame = 0; frame < 30; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (tester.widget<RawImage>(find.byType(RawImage)).image != null) {
          break;
        }
      }
      await tester.pump();
      expect(find.text('无法预览图片'), findsNothing);
      expect(tester.getSize(find.byType(Image)).width, lessThanOrEqualTo(420));
      expect(tester.getSize(find.byType(Image)).height, lessThanOrEqualTo(240));
      final resize = image.image as ResizeImage;
      expect(resize.policy, ResizeImagePolicy.fit);
      expect(resize.width, lessThanOrEqualTo(404));
      await tester.tap(find.text('读取'));
      await tester.pump();
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'metadata-only read loads its local file lazily without backend image bytes',
    (tester) async {
      final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('dwo-chat-metadata-'),
      );
      if (directory == null) fail('Missing image fixture directory');
      addTearDown(() => directory.deleteSync(recursive: true));
      // The MIME metadata must enable the preview even without an image suffix.
      final file = File('${directory.path}/preview.asset');
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'read-image',
        'title': 'read_file',
        'status': 'completed',
        'rawInput': {'path': 'preview.asset'},
        'rawOutput': {
          'image': {'path': file.path, 'mime_type': 'image/bmp'},
        },
      });
      await tester.pumpWidget(
        harness(
          ChatBody(conversation: presentConversation(reducer.session('s'))),
        ),
      );
      expect(find.text('preview.asset'), findsOneWidget);
      expect(find.byType(ChatReadImage), findsNothing);
      expect(find.byType(Image), findsNothing);
      // Creating the file after the collapsed row mounts also exercises that
      // no early failed load was retained before the user opened the preview.
      await tester.runAsync(() => file.writeAsBytes(bitmapFixture(120, 80)));
      await tester.tap(find.text('读取'));
      await tester.pump();
      final provider = tester.widget<Image>(find.byType(Image)).image;
      expect((provider as ResizeImage).imageProvider, isA<FileImage>());
      for (var frame = 0; frame < 30; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (tester.widget<RawImage>(find.byType(RawImage)).image != null) break;
      }
      await tester.pumpAndSettle();
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
      expect(find.text('无法预览图片'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'local image preview resolves relative paths against the session folder',
    (tester) async {
      final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('dwo-chat-read-'),
      );
      if (directory == null) {
        fail('Unable to create the image fixture directory');
      }
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File(
        '${directory.path}${Platform.pathSeparator}preview.bmp',
      );
      await tester.runAsync(() => file.writeAsBytes(bitmapFixture(120, 80)));
      await tester.pumpWidget(
        harness(
          Center(
            child: ChatReadImage(
              path: 'preview.bmp',
              directory: directory.path,
            ),
          ),
        ),
      );
      final image = tester.widget<Image>(find.byType(Image));
      expect(
        ((image.image as ResizeImage).imageProvider as FileImage).file.path,
        file.path,
      );
      // File IO and codec callbacks cross the widget test's fake clock. Let
      // both the real IO loop and queued layout callbacks advance.
      for (var frame = 0; frame < 20; frame++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (tester.widget<RawImage>(find.byType(RawImage)).image != null) break;
      }
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
      expect(find.text('无法预览图片'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('missing image paths do not break the transcript', (
    tester,
  ) async {
    final missing = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'dwo-missing-preview${Platform.pathSeparator}preview.png',
    ).path;
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: [
            ShellChatTurn(
              blocks: [
                ShellChatToolGroup([ShellChatRead(missing)]),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.text('读取'));
    for (var frame = 0; frame < 20; frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (find.text('无法预览图片').evaluate().isNotEmpty) break;
    }
    expect(find.text('无法预览图片'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
