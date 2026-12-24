import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/data/chat_image_clipboard.dart';
import 'package:dwo_desktop/features/shell/data/workspace_opener.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown_image.dart';
import 'package:dwo_desktop/features/shell/widget/composer_attachments.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';
import 'support/image_fixtures.dart';

class _RecordingOpener extends WorkspaceOpener {
  String? revealed;

  @override
  Future<void> reveal(String path) async {
    revealed = path;
  }
}

class _RecordingClipboard extends ChatImageClipboard {
  _RecordingClipboard({this.rejectOriginal = false});

  final bool rejectOriginal;
  final writes = <Uint8List>[];

  @override
  Future<void> write(Uint8List bytes) async {
    writes.add(bytes);
    if (rejectOriginal && writes.length == 1) {
      throw UnsupportedError('Unsupported clipboard image');
    }
  }
}

const _svg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100">'
    '<rect width="200" height="100" fill="#55aaee"/></svg>';

Future<void> _pumpMarkdown(
  WidgetTester tester,
  String data, {
  String? directory,
  List<Override> overrides = const [],
}) async {
  Widget child = Center(
    child: SizedBox(
      width: 520,
      child: ChatMarkdown(data: data, directory: directory),
    ),
  );
  if (overrides.isNotEmpty) {
    child = ProviderScope(overrides: overrides, child: child);
  }
  await tester.pumpWidget(harness(child));
  await tester.pump();
}

Future<void> _finishDecoding(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (find
        .descendant(
          of: _viewport.evaluate().isEmpty ? _thumbnail : _viewport,
          matching: find.byType(RawImage),
        )
        .evaluate()
        .any((element) => (element.widget as RawImage).image != null)) {
      return;
    }
  }
}

final _thumbnail = find.byKey(const ValueKey('chat-media-thumbnail'));
final _viewport = find.byType(InteractiveViewer);
final _copyCode = find.byTooltip('复制源码，右键复制渲染图');

Future<void> _open(WidgetTester tester) async {
  await tester.tap(_thumbnail);
  await tester.pumpAndSettle();
  expect(_viewport, findsOneWidget);
}

Matrix4 _matrix(WidgetTester tester) =>
    tester.widget<InteractiveViewer>(_viewport).transformationController!.value;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  for (final brightness in Brightness.values) {
    testWidgets('大图使用设置弹窗的单层遮罩，背景不模糊 ${brightness.name}', (tester) async {
      await tester.pumpWidget(
        harness(
          const Center(child: ChatMarkdown(data: _svg)),
          brightness: brightness,
        ),
      );
      await tester.pumpAndSettle();
      final colors = tester.element(_thumbnail).dwo;
      await _open(tester);
      final barriers = find.byWidgetPredicate(
        (widget) => widget is ModalBarrier && (widget.color?.a ?? 0) > 0,
      );
      expect(barriers, findsOneWidget);
      expect(tester.widget<ModalBarrier>(barriers).color, colors.scrim);
      expect(find.byType(BackdropFilter), findsNothing);
      final style = tester
          .widget<IconButton>(find.byType(IconButton).first)
          .style!;
      expect(style.backgroundColor?.resolve({}), colors.menu);
      expect(style.foregroundColor?.resolve({}), colors.textPrimary);
      await tester.tapAt(const Offset(4, 64));
      await tester.pumpAndSettle();
      expect(_viewport, findsNothing);
    });
  }

  testWidgets('聊天只显示缩略图，放大后只有四个按钮，内嵌图片没有原路径', (tester) async {
    final bitmap = base64Encode(bitmapFixture(900, 600));
    await _pumpMarkdown(tester, '![preview](data:image/bmp;base64,$bitmap)');
    await _finishDecoding(tester);
    final thumbRect = tester.getRect(_thumbnail);
    expect(thumbRect.width, lessThanOrEqualTo(248));
    expect(thumbRect.height, lessThanOrEqualTo(180));
    expect(_viewport, findsNothing);
    expect(find.byTooltip('复制图片'), findsNothing);
    await _open(tester);
    await _finishDecoding(tester);
    expect(find.byType(IconButton), findsNWidgets(4));
    final buttons = ['重置视图', '复制图片', '下载图片', '关闭'];
    var x = 0.0;
    for (final label in buttons) {
      final center = tester.getCenter(find.byTooltip(label));
      expect(center.dx, greaterThan(x));
      expect(center.dy, lessThan(60));
      x = center.dx;
    }
    expect(
      tester.widget<IconButton>(find.byType(IconButton).at(2)).onPressed,
      isNotNull,
    );
    final full = find.descendant(
      of: _viewport,
      matching: find.byType(ChatMarkdownImage),
    );
    expect(tester.widget<ChatMarkdownImage>(full).fullSize, isTrue);
    expect(
      tester.getTopRight(full).dx - tester.getTopLeft(full).dx,
      greaterThan(thumbRect.width * 2),
    );
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(_viewport, findsNothing);
    expect(tester.getRect(_thumbnail), thumbRect);
    expect(tester.takeException(), isNull);
  });

  testWidgets('缩略图上的滚轮滚动聊天，打开大图后滚轮只缩放', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 500);
    addTearDown(tester.view.reset);

    final bitmap = base64Encode(bitmapFixture(300, 180));
    await tester.pumpWidget(
      harness(
        ListView(
          children: [
            const SizedBox(height: 40, child: Text('top')),
            ChatMarkdown(data: '![preview](data:image/bmp;base64,$bitmap)'),
            const SizedBox(height: 1200, child: Text('bottom')),
          ],
        ),
      ),
    );
    await tester.pump();
    await _finishDecoding(tester);

    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    final wheel = TestPointer(11, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(wheel.hover(tester.getCenter(_thumbnail)));
    await tester.sendEventToBinding(wheel.scroll(const Offset(0, 35)));
    await tester.pumpAndSettle();
    final listBefore = scrollable.position.pixels;
    expect(listBefore, greaterThan(0));
    await _open(tester);
    final scaleBefore = _matrix(tester).getMaxScaleOnAxis();
    final center = tester.getCenter(_viewport);
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(center));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -240)));
    await tester.pumpAndSettle();

    expect(
      _matrix(tester).getMaxScaleOnAxis(),
      greaterThan(scaleBefore),
      reason: '滚轮应当放大图片',
    );
    expect(
      scrollable.position.pixels,
      closeTo(listBefore, 0.5),
      reason: '聊天列表不能被同一个滚轮滚动',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('鼠标拖拽可以上下左右平移大图', (tester) async {
    final bitmap = base64Encode(bitmapFixture(300, 180));
    await _pumpMarkdown(tester, '![preview](data:image/bmp;base64,$bitmap)');
    await _finishDecoding(tester);

    await _open(tester);
    final before = _matrix(tester).getTranslation();
    final gesture = await tester.startGesture(
      tester.getCenter(_viewport),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(-60, -40));
    await gesture.moveBy(const Offset(-30, -20));
    await gesture.up();
    await tester.pumpAndSettle();

    final after = _matrix(tester).getTranslation();
    expect((after.x - before.x).abs(), greaterThan(1), reason: '左右可平移');
    expect((after.y - before.y).abs(), greaterThan(1), reason: '上下可平移');
    expect(tester.takeException(), isNull);
  });

  testWidgets('重置视图回到初始大小和位置', (tester) async {
    final bitmap = base64Encode(bitmapFixture(300, 180));
    await _pumpMarkdown(tester, '![preview](data:image/bmp;base64,$bitmap)');
    await _finishDecoding(tester);
    await _open(tester);
    final initial = _matrix(tester).clone();
    final center = tester.getCenter(_viewport);

    final drag = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(-50, -30));
    await drag.up();
    await tester.pumpAndSettle();

    final mouse = TestPointer(2, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(center));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -200)));
    await tester.pumpAndSettle();
    expect(_matrix(tester).getMaxScaleOnAxis(), isNot(1.0));

    await tester.tap(find.byTooltip('重置视图'));
    await tester.pumpAndSettle();

    final restored = _matrix(tester);
    for (var i = 0; i < 16; i++) {
      expect(
        restored.storage[i],
        moreOrLessEquals(initial.storage[i], epsilon: 0.01),
        reason: '还原后矩阵第 $i 项应回到初始值',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('复制按钮把位图原图放进剪贴板', (tester) async {
    final clipboard = _RecordingClipboard();
    final bytes = bitmapFixture(300, 180);
    await _pumpMarkdown(
      tester,
      '![preview](data:image/bmp;base64,${base64Encode(bytes)})',
      overrides: [chatImageClipboardProvider.overrideWithValue(clipboard)],
    );
    await _finishDecoding(tester);
    await _open(tester);
    await _finishDecoding(tester);
    await tester.tap(find.byTooltip('复制图片'));
    await tester.pumpAndSettle();

    expect(clipboard.writes, hasLength(1));
    expect(clipboard.writes.single, bytes);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('unsupported clipboard formats fall back to the image boundary', (
    tester,
  ) async {
    final clipboard = _RecordingClipboard(rejectOriginal: true);
    final bytes = bitmapFixture(300, 180);
    await _pumpMarkdown(
      tester,
      '![preview](data:image/bmp;base64,${base64Encode(bytes)})',
      overrides: [chatImageClipboardProvider.overrideWithValue(clipboard)],
    );
    await _finishDecoding(tester);
    await _open(tester);
    await _finishDecoding(tester);
    await tester.tap(find.byTooltip('复制图片'));
    for (var i = 0; i < 50 && clipboard.writes.length < 2; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(clipboard.writes.first, bytes);
    expect(clipboard.writes, hasLength(2));
    expect(clipboard.writes.last.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('复制 SVG 把源码放进剪贴板', (tester) async {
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

    final svg = Uri.dataFromString(_svg, mimeType: 'image/svg+xml').toString();
    await _pumpMarkdown(tester, '![diagram]($svg)');
    await _open(tester);
    await tester.tap(_copyCode);
    await tester.pumpAndSettle();

    expect(clipboard, _svg);
    await tester.pump(const Duration(seconds: 2));
  });

  for (final entry in {
    'SVG': _svg,
    'Mermaid': '```mermaid\ngraph TD\n  A --> B\n```',
  }.entries) {
    testWidgets('${entry.key} 右键复制完整渲染图，Esc 回到缩略图', (tester) async {
      final clipboard = _RecordingClipboard();
      await _pumpMarkdown(
        tester,
        entry.value,
        overrides: [chatImageClipboardProvider.overrideWithValue(clipboard)],
      );
      await tester.pumpAndSettle();
      await _open(tester);
      expect(find.byTooltip('下载图片'), findsOneWidget);
      await tester.tap(_copyCode, buttons: kSecondaryMouseButton);
      for (var i = 0; i < 50 && clipboard.writes.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(clipboard.writes.single.take(8), [
        137,
        80,
        78,
        71,
        13,
        10,
        26,
        10,
      ]);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_viewport, findsNothing);
      expect(_thumbnail, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('SVG 围栏预览支持滚轮缩放、拖拽和重置视图', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 500);
    addTearDown(tester.view.reset);

    await _pumpMarkdown(tester, '```svg\n$_svg\n```');

    final vector = tester.widget<SvgPicture>(find.byType(SvgPicture));
    await tester.runAsync(() => vector.bytesLoader.loadBytes(null));
    await tester.pumpAndSettle();

    await _open(tester);
    expect(_matrix(tester).getMaxScaleOnAxis(), closeTo(1, 0.001));

    final center = tester.getCenter(_viewport);
    final mouse = TestPointer(3, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(center));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -240)));
    await tester.pumpAndSettle();
    expect(_matrix(tester).getMaxScaleOnAxis(), greaterThan(1));

    final drag = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(-40, -30));
    await drag.up();
    await tester.pumpAndSettle();
    expect(_matrix(tester).getTranslation().x, isNot(closeTo(0, 0.5)));

    await tester.tap(find.byTooltip('重置视图'));
    await tester.pumpAndSettle();
    final reset = _matrix(tester);
    expect(reset.getMaxScaleOnAxis(), closeTo(1, 0.001));
    expect(reset.getTranslation().x, closeTo(0, 0.001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('已发送的粘贴图片可以放大，关闭后缩略图大小不变', (tester) async {
    final item = ShellAttachment(
      id: 'one',
      kind: ShellAttachmentKind.image,
      name: 'pasted.bmp',
      bytes: bitmapFixture(600, 400),
    );
    await tester.pumpWidget(
      harness(Center(child: ComposerAttachmentStrip(attachments: [item]))),
    );
    await _finishDecoding(tester);
    final thumbSize = tester.getSize(_thumbnail);
    // The 56px attachment reserves one pixel on each edge for its border.
    expect(thumbSize, const Size.square(54));
    await _open(tester);
    await _finishDecoding(tester);
    expect(find.byTooltip('下载图片'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(tester.getSize(_thumbnail), thumbSize);
    expect(tester.takeException(), isNull);
  });

  testWidgets('打开路径把本地图片交给文件浏览器', (tester) async {
    final directory = await tester.runAsync(
      () => Directory.systemTemp.createTemp('dwo-md-image-'),
    );
    if (directory == null) fail('Missing fixture directory');
    addTearDown(() => directory.deleteSync(recursive: true));
    await tester.runAsync(() async {
      await File('${directory.path}/preview.bmp')
          .writeAsBytes(bitmapFixture(120, 80));
    });

    final opener = _RecordingOpener();
    await _pumpMarkdown(
      tester,
      '![local](preview.bmp)',
      directory: directory.path,
      overrides: [workspaceOpenerProvider.overrideWithValue(opener)],
    );
    await _finishDecoding(tester);

    await _open(tester);
    await tester.tap(find.byTooltip('打开路径'));
    await tester.pumpAndSettle();
    expect(opener.revealed, endsWith('preview.bmp'));
    expect(tester.takeException(), isNull);
  });
}
