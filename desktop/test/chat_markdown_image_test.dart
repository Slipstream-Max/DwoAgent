import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';
import 'support/image_fixtures.dart';

const _svg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100">'
    '<rect width="200" height="100" fill="#55aaee"/></svg>';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<void> pumpMarkdown(
    WidgetTester tester,
    String data, {
    String? directory,
  }) async {
    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 520,
            child: ChatMarkdown(data: data, directory: directory),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> finishDecoding(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (find
          .byType(RawImage)
          .evaluate()
          .any((element) => (element.widget as RawImage).image != null)) {
        return;
      }
    }
  }

  testWidgets(
    'Markdown data images render within chat bounds and retain their decode',
    (tester) async {
      final data = base64Encode(bitmapFixture(900, 600));
      final markdown = '![preview](data:image/bmp;base64,$data)';
      await pumpMarkdown(tester, markdown);
      await finishDecoding(tester);
      final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
      final rect = tester.getRect(find.byType(ChatMarkdownImage));
      expect(rect.width, lessThanOrEqualTo(520));
      expect(rect.height, lessThanOrEqualTo(420));
      expect(
        image.width,
        lessThanOrEqualTo(520 * tester.view.devicePixelRatio),
      );
      final provider = tester.widget<Image>(find.byType(Image)).image;
      await pumpMarkdown(tester, '$markdown\n\nmore text');
      await tester.pump();
      expect(
        await tester
            .widget<Image>(find.byType(Image))
            .image
            .obtainKey(ImageConfiguration.empty),
        await provider.obtainKey(ImageConfiguration.empty),
      );
      expect(
        tester.widget<RawImage>(find.byType(RawImage)).image!.isCloneOf(image),
        isTrue,
        reason: 'Reuse the decoded image even when Flutter clones its handle',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('local raster and SVG resolve relative to the session folder', (
    tester,
  ) async {
    final directory = await tester.runAsync(
      () => Directory.systemTemp.createTemp('dwo-md-media-'),
    );
    if (directory == null) fail('Missing fixture directory');
    addTearDown(() => directory.deleteSync(recursive: true));
    await tester.runAsync(() async {
      await File('${directory.path}/preview.bmp')
          .writeAsBytes(bitmapFixture(120, 80));
      await File('${directory.path}/diagram.svg').writeAsString(_svg);
    });
    await pumpMarkdown(
      tester,
      '![local](preview.bmp)',
      directory: directory.path,
    );
    await finishDecoding(tester);
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    await pumpMarkdown(
      tester,
      '![diagram](diagram.svg)',
      directory: directory.path,
    );
    final vector = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(
      (vector.bytesLoader as SvgFileLoader).file.path,
      '${directory.path}\\diagram.svg',
    );
    await tester.runAsync(() => vector.bytesLoader.loadBytes(null));
    await tester.pumpAndSettle();
    expect(find.text('无法加载图片'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat-media-thumbnail')));
    await tester.pumpAndSettle();
    expect(find.byTooltip('打开路径'), findsOneWidget);
    expect(find.byTooltip('复制源码，右键复制渲染图'), findsOneWidget);
    await tester.tapAt(const Offset(8, 90));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(find.byType(SvgPicture), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('SVG data images and raw SVG markup render', (tester) async {
    final data = Uri.dataFromString(_svg, mimeType: 'image/svg+xml').toString();
    await pumpMarkdown(tester, '![diagram]($data)');
    var vector = tester.widget<SvgPicture>(find.byType(SvgPicture));
    await tester.runAsync(() => vector.bytesLoader.loadBytes(null));
    await tester.pumpAndSettle();
    expect(find.text('无法加载图片'), findsNothing);
    await pumpMarkdown(tester, _svg);
    vector = tester.widget<SvgPicture>(find.byType(SvgPicture));
    await tester.runAsync(() => vector.bytesLoader.loadBytes(null));
    await tester.pumpAndSettle();
    expect(find.byType(SvgPicture), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Complete SVG fences render immediately and copy their source', (
    tester,
  ) async {
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await pumpMarkdown(tester, '```svg\n$_svg');
    expect(find.byType(SvgPicture), findsNothing);
    await pumpMarkdown(tester, '```svg\n$_svg\n```');
    expect(find.text(_svg), findsNothing);
    final vector = tester.widget<SvgPicture>(find.byType(SvgPicture));
    await tester.runAsync(() => vector.bytesLoader.loadBytes(null));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-media-thumbnail')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('复制源码，右键复制渲染图'));
    await tester.pump();
    expect(clipboard, _svg);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(SvgPicture), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'HTTP bitmap and SVG images load without duplicate streaming requests',
    (tester) async {
      final requests = <String, int>{};
      final bitmap = bitmapFixture(120, 80);
      final server = await tester.runAsync(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) async {
          final path = request.uri.path;
          requests.update(path, (count) => count + 1, ifAbsent: () => 1);
          request.response.persistentConnection = false;
          request.response.headers.contentType = path.endsWith('.svg')
              ? ContentType('image', 'svg+xml')
              : ContentType('image', 'bmp');
          request.response.add(
            path.endsWith('.svg') ? utf8.encode(_svg) : bitmap,
          );
          await request.response.close();
        });
        return server;
      });
      if (server == null) fail('Missing local image server');
      addTearDown(() => server.close(force: true));
      await HttpOverrides.runZoned(
        () async {
          final base = 'http://127.0.0.1:${server.port}';
          final markdown =
              '![bitmap]($base/preview.bmp)\n\n![vector]($base/diagram.svg)';
          await pumpMarkdown(tester, markdown);
          await finishDecoding(tester);
          final vector = tester.widget<SvgPicture>(find.byType(SvgPicture));
          // Use the widget's SVG theme so waiting for its load shares the same
          // cache entry instead of starting an extra request with a null theme.
          await tester.runAsync(
            () => vector.bytesLoader.loadBytes(
              tester.element(find.byType(SvgPicture)),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.widget<RawImage>(find.byType(RawImage)).image,
            isNotNull,
          );
          expect(find.text('无法加载图片'), findsNothing);
          expect(requests, {'/preview.bmp': 1, '/diagram.svg': 1});
          await pumpMarkdown(tester, '$markdown\n\ncontinued answer');
          await tester.pumpAndSettle();
          expect(requests, {'/preview.bmp': 1, '/diagram.svg': 1});
          expect(tester.takeException(), isNull);
        },
        createHttpClient: (context) =>
            _RealHttpOverrides().createHttpClient(context),
      );
    },
  );

  testWidgets('malformed and inaccessible images leave the reply readable', (
    tester,
  ) async {
    await pumpMarkdown(
      tester,
      '![broken](data:image/png;base64,broken!)\n\nafter image',
    );
    await tester.pumpAndSettle();
    expect(find.text('无法加载图片'), findsOneWidget);
    expect(find.text('after image'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
