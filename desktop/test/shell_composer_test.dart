import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/data/composer_io.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/composer_action_button.dart';
import 'package:dwo_desktop/features/shell/widget/composer_attachments.dart';
import 'package:dwo_desktop/features/speech/local_speech.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/fake_speech.dart';
import 'support/image_fixtures.dart';
import 'support/fake_gui_host.dart'
    show FakeGuiHost, eventually, guiTestTokens;

/// 输入条这一条线：Enter 发送 / Shift+Enter 换行、粘贴（图片 / 文件）、插入文件、
/// 附件挂在正文上面那排。

/// 1×1 的透明 PNG —— 「剪贴板里有一张图」就是这个形态。
final _png = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

/// 换掉「外面那个世界」：剪贴板里有什么、系统对话框挑了什么，测试里说了算。
/// （真机上那两个都走平台通道，单测里没有实现。）
///
/// 只换**两头**（[ComposerIo.clipboardFiles] / [ComposerIo.clipboardImage]），不换
/// `clipboard()` —— 「有文件就只认文件」那条策略也得跟着被测到。
class _FakeIo extends ComposerIo {
  _FakeIo({this.image, this.files = const [], this.picked = const []});

  final Uint8List? image;
  final List<String> files;
  final List<String> picked;

  @override
  Future<Uint8List?> clipboardImage() async => image;

  @override
  Future<List<String>> clipboardFiles() async => files;

  @override
  Future<List<String>> pickPaths({bool allowFolders = true}) async => picked;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<ProviderContainer> pumpShell(
    WidgetTester tester, {
    ComposerIo io = const ComposerIo(),
    FakeGuiHost? host,
    FakeSpeech? speech,
  }) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (host == null)
            ...guiFixtureOverrides
          else
            ...guiModelFixtureOverrides,
          composerIoProvider.overrideWithValue(io),
          if (speech != null) localSpeechProvider.overrideWithValue(speech),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    if (host != null) {
      await tester.runAsync(() async {
        await host.start();
        await container
            .read(daemonControllerProvider.notifier)
            .connect(host.profile(), guiTestTokens);
        await eventually(
          () => container.read(chatRuntimeProvider).connected,
          'ACP connected',
        );
        await container.read(shellControllerProvider.notifier).refresh();
      });
      addTearDown(() async {
        await host.stop();
        expect(host.unexpected, isEmpty);
      });
      await tester.pumpAndSettle();
    }
    return container;
  }

  Future<void> finishSubmission(
    WidgetTester tester,
    ProviderContainer container,
    FakeGuiHost host, {
    int promptCount = 1,
  }) async {
    // Socket replies run on the real event loop; the widget continuation also
    // needs a pumped frame after each management/ACP response.
    for (
      var i = 0;
      i < 120 &&
          (host.calls('session.prompt').length < promptCount ||
              container.read(composerProvider).sending);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(
      host.calls('session.prompt'),
      isNotEmpty,
      reason:
          'Requests: ${host.requests.map((request) => request.method).toList()}; '
          'tab: ${container.read(shellControllerProvider).activeTab?.sessionId}; '
          'unexpected: ${host.unexpected}',
    );
    expect(container.read(composerProvider).sending, isFalse);
    // The initial empty turn and earlier prompts may already be visible.
    int delivered() => container.read(activeChatProvider)
        ?.where((turn) => turn.question != null).length ?? 0;
    for (var i = 0; i < 120 && delivered() < promptCount; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(
      container.read(activeChatProvider)?.lastOrNull?.question,
      isNotNull,
      reason:
          'ACP user message was not delivered after prompt; '
          'tab: ${container.read(shellControllerProvider).activeTab?.sessionId}; '
          'sessions: ${container.read(chatRuntimeProvider).sessions.keys.toList()}',
    );
    await tester.pumpAndSettle();
  }

  Future<void> disconnectHost(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    await tester.runAsync(() async {
      await container.read(daemonControllerProvider.notifier).disconnect();
      await eventually(
        () => !container.read(chatRuntimeProvider).connected,
        'ACP detach',
      );
    });
    await tester.pumpAndSettle();
  }

  /// 按组合键（`Ctrl/Cmd + V` 这种）。
  Future<void> chord(
    WidgetTester tester,
    LogicalKeyboardKey modifier,
    LogicalKeyboardKey key,
  ) async {
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(modifier);
  }

  /// 图片进输入条之前要先解码、缩放、再编码（编码还在 worker isolate 里）。
  /// 这些真异步回调 fake-async 的 `pumpAndSettle` 推不动，得 pump 一次假时钟、
  /// `runAsync` 放一次真时间，交替着来，直到条件满足（或兜底 10s）。
  Future<void> settleImages(WidgetTester tester, bool Function() done) async {
    final clock = Stopwatch()..start();
    while (!done()) {
      if (clock.elapsed > const Duration(seconds: 10)) {
        fail('图片没在 10s 里准备好');
      }
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    await tester.pumpAndSettle();
  }

  testWidgets('听写箭头发送完整草稿，空结果不发，音频不交给主机', (tester) async {
    final host = FakeGuiHost();
    final speech = FakeSpeech();
    final container = await pumpShell(tester, host: host, speech: speech);
    await tester.enterText(find.byType(TextField), '帮我检查');
    final mic = find.byKey(const ValueKey('composer-mic'));
    final send = find.byKey(const ValueKey('dictation-send'));
    await tester.tap(mic);
    await tester.pumpAndSettle();
    speech.take!.transcript = '';
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(host.calls('session.prompt'), isEmpty);
    expect(container.read(composerProvider).text, '帮我检查');
    await tester.tap(mic);
    await tester.pumpAndSettle();
    await tester.tap(send);
    await finishSubmission(tester, container, host);
    expect(host.calls('session.prompt').single.params['message'], [
      {'type': 'text', 'text': '帮我检查GitHub Actions'},
    ]);
    await disconnectHost(tester, container);
  });

  testWidgets('Enter 发送（这会才建会话），Shift+Enter 换行', (tester) async {
    final host = FakeGuiHost();
    final container = await pumpShell(tester, host: host);

    await tester.enterText(find.byType(TextField), '把这条消息发出去');
    await tester.pump();
    expect(container.read(composerProvider).text, '把这条消息发出去');

    // Shift+Enter：正文多一行，**不发**。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
    await tester.pumpAndSettle();
    expect(container.read(composerProvider).text, '把这条消息发出去\n');
    expect(container.read(chatConversationProvider), isEmpty);
    expect(host.calls('session.add'), isEmpty);
    expect(host.calls('session.prompt'), isEmpty);
    expect(container.read(shellControllerProvider).activeTab, isNull);

    // Enter：发出去。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await finishSubmission(tester, container, host);

    final shell = container.read(shellControllerProvider);
    // 输入条清干净了。
    expect(container.read(composerProvider).isEmpty, isTrue);
    // This host has no projects: the first send creates a real unassigned
    // session (it lands in the sidebar's「会话」group).
    expect(shell.scope, ShellScope.sessions);
    // The first prompt creates the session in the same round trip.
    expect(host.calls('session.add'), isEmpty);
    expect(shell.activeTab!.sessionId, 'created-1');
    final prompt = host.calls('session.prompt').single.params;
    expect(prompt.containsKey('title'), isFalse);
    expect(prompt.containsKey('sessionId'), isFalse);
    expect(prompt['endpointId'], isA<String>());
    expect(prompt['message'], [
      {'type': 'text', 'text': '把这条消息发出去'},
    ]);
    expect(shell.activeTab!.kind, ShellTabKind.session);
    expect(shell.activeTab!.hasConversation, isTrue);
    // 这句话挂进了对话，工作区也从空态换成了对话。
    expect(container.read(activeChatProvider)!.last.question, '把这条消息发出去');
    expect(
      find.descendant(
        of: find.byType(ChatBody),
        matching: find.text('把这条消息发出去'),
      ),
      findsOneWidget,
    );
    // 刚发完、助手还没回：尾部不能冒出一个假的「正在加载历史消息」占位。
    expect(find.textContaining('正在加载历史消息'), findsNothing);
    expect(
      container.read(activeChatProvider)!.every((turn) => turn.loaded),
      isTrue,
    );
    await disconnectHost(tester, container);
  });

  testWidgets('带附件切换到轨迹页，Enter 在原会话继续发送并停留在轨迹', (tester) async {
    final host = FakeGuiHost();
    final container = await pumpShell(
      tester,
      io: _FakeIo(image: _png),
      host: host,
    );
    final field = find.byType(TextField);
    await tester.enterText(field, '查看修改');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await finishSubmission(tester, container, host);
    final id = container.read(shellControllerProvider).activeTab!.sessionId;
    final pane = ProviderScope.containerOf(
      tester.element(field),
      listen: false,
    );
    await tester.showKeyboard(field);
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await settleImages(tester, () {
      final draft = pane.read(composerProvider);
      return draft.attachments.isNotEmpty && draft.uploadsReady;
    });
    await tester.tap(find.text('活动详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('会话时间线'));
    await tester.pumpAndSettle();
    expect(pane.read(composerProvider).attachments, hasLength(1));
    await tester.enterText(field, '再看这张图 ${markerFor(0)}');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await finishSubmission(tester, container, host, promptCount: 2);
    expect(host.calls('session.add'), isEmpty);
    expect(host.calls('session.prompt'), hasLength(2));
    expect(host.calls('session.prompt').last.params['sessionId'], id);
    final blocks = host.calls('session.prompt').last.params['message'] as List;
    expect(blocks.where((block) => block['type'] == 'image'), hasLength(1));
    expect(pane.read(composerProvider).isEmpty, isTrue);
    final turn = container.read(activeChatProvider)!.last;
    expect(turn.question, '再看这张图');
    expect(turn.attachments, hasLength(1));
    expect(find.byKey(const ValueKey('chat-trajectory-page')), findsOneWidget);
    expect(find.text('再看这张图'), findsWidgets);
    await disconnectHost(tester, container);
  });

  testWidgets('粘贴图片：图就画在正文里（不再另开一排）', (tester) async {
    final container = await pumpShell(tester, io: _FakeIo(image: _png));

    // 粘贴得先让输入框拿到焦点（跟真人先点一下输入框再按 Ctrl+V 一样）。
    await tester.showKeyboard(find.byType(TextField));
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await settleImages(
      tester,
      () => container.read(composerProvider).attachments.isNotEmpty,
    );

    // 正文里是一格不可见的占位字符加自动空格，输入框里也是同一段（光标停在空格后）。
    expect(container.read(composerProvider).text, '${markerFor(0)} ');
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '${markerFor(0)} ');
    expect(field.controller!.selection.extentOffset, 2);
    final items = container.read(composerProvider).attachments;
    expect(items, hasLength(1));
    expect(items.single.kind, ShellAttachmentKind.image);
    // 剪贴板不给名字，就一个字都不显示（附件名留空）。
    expect(items.single.name, isEmpty);
    expect(items.single.marker, markerFor(0));
    // 图**画在正文里**（`WidgetSpan`），不是另开一排。
    expect(find.byType(ComposerInlineAttachment), findsOneWidget);
    // 不再另占一块地方。
    expect(find.byType(ComposerAttachmentStrip), findsNothing);
  });

  testWidgets('退格删掉那一格，附件跟着没', (tester) async {
    final container = await pumpShell(tester, io: _FakeIo(image: _png));

    await tester.showKeyboard(find.byType(TextField));
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await settleImages(
      tester,
      () => container.read(composerProvider).attachments.isNotEmpty,
    );
    expect(container.read(composerProvider).attachments, hasLength(1));

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(container.read(composerProvider).attachments, isEmpty);
    expect(container.read(composerProvider).isEmpty, isTrue);
  });

  testWidgets('自己打出来的占位字符不算附件（只有真粘进来的才认）', (tester) async {
    final container = await pumpShell(tester, io: _FakeIo());

    await tester.enterText(find.byType(TextField), '看这个 ${markerFor(5)}');
    await tester.pump();

    expect(container.read(composerProvider).text, '看这个 ${markerFor(5)}');
    expect(container.read(composerProvider).attachments, isEmpty);
  });

  testWidgets('粘贴文件：正文里插一格（文件 chip 就画在那儿）', (tester) async {
    final container = await pumpShell(
      tester,
      io: _FakeIo(files: [r'C:\tmp\报告.pdf']),
    );

    await tester.showKeyboard(find.byType(TextField));
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await tester.pumpAndSettle();

    expect(container.read(composerProvider).text, '${markerFor(0)} ');
    final items = container.read(composerProvider).attachments;
    expect(items, hasLength(1));
    expect(items.single.kind, ShellAttachmentKind.file);
    expect(items.single.name, '报告.pdf');
    expect(find.byType(ComposerInlineAttachment), findsOneWidget);
  });

  testWidgets('从资源管理器复制粘贴的图片文件：仍然是路径附件', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dwo-paste-image');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}图.png')
      ..writeAsBytesSync(_png);

    final container = await pumpShell(tester, io: _FakeIo(files: [file.path]));

    await tester.showKeyboard(find.byType(TextField));
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await tester.pumpAndSettle();

    final items = container.read(composerProvider).attachments;
    expect(items, hasLength(1));
    // 图片文件按后缀仍然画缩略图，但字节没进内存 —— 发出去时只发路径，
    // 跟剪贴板位图（`_pastedImage` 有 bytes、没有 path）不是一回事。
    expect(items.single.kind, ShellAttachmentKind.image);
    expect(items.single.path, file.path);
    expect(items.single.bytes, isNull);
  });

  testWidgets('剪贴板里图和文件都在：只认文件（Windows 复制文件会带一张预览位图）', (tester) async {
    final container = await pumpShell(
      tester,
      io: _FakeIo(image: _png, files: [r'C:\tmp\报告.pdf']),
    );

    await tester.showKeyboard(find.byType(TextField));
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await tester.pumpAndSettle();

    expect(container.read(composerProvider).text, '${markerFor(0)} ');
    final items = container.read(composerProvider).attachments;
    expect(items, hasLength(1));
    expect(items.single.kind, ShellAttachmentKind.file);
    expect(items.single.name, '报告.pdf');
  });

  testWidgets('插入文件：走系统对话框，那一格接在正文末尾，大小也量了', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dwo-composer');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}报告.pdf')
      ..writeAsStringSync('x' * 2048);

    final container = await pumpShell(tester, io: _FakeIo(picked: [file.path]));

    await tester.tap(find.byIcon(FLucideIcons.paperclip));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-add-file')));
    await tester.pumpAndSettle();

    // 在当前光标处插入文件块并自动带尾随空格。
    expect(container.read(composerProvider).text, '${markerFor(0)} ');
    final items = container.read(composerProvider).attachments;
    expect(items, hasLength(1));
    expect(items.single.name, '报告.pdf');
    expect(items.single.size, 2048);
    expect(items.single.sizeLabel, '2 KB');
  });

  testWidgets('选区含有附件时听写保留附件和原草稿', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dwo-voice');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}报告.pdf')
      ..writeAsStringSync('draft');
    final container = await pumpShell(
      tester,
      io: _FakeIo(picked: [file.path]),
      speech: FakeSpeech(),
    );
    await tester.tap(find.byIcon(FLucideIcons.paperclip));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-add-file')));
    await tester.pumpAndSettle();
    final editor = tester.widget<TextField>(find.byType(TextField)).controller!;
    final original = editor.text;
    editor.selection = TextSelection(baseOffset: 0, extentOffset: original.length);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('composer-mic')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dictation-finish')));
    await tester.pumpAndSettle();
    expect(container.read(composerProvider).attachments.single.name, '报告.pdf');
    expect(editor.text, '${original}GitHub Actions');
  });

  testWidgets('插入文件夹：同一个选择器也能挂文件夹', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dwo-composer-folder');
    addTearDown(() => dir.deleteSync(recursive: true));

    final container = await pumpShell(tester, io: _FakeIo(picked: [dir.path]));

    await tester.tap(find.byIcon(FLucideIcons.paperclip));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-add-file')));
    await tester.pumpAndSettle();

    expect(container.read(composerProvider).text, '${markerFor(0)} ');
    final items = container.read(composerProvider).attachments;
    expect(items, hasLength(1));
    expect(items.single.kind, ShellAttachmentKind.folder);
    expect(items.single.path, dir.path);
    expect(items.single.size, 0);
  });

  testWidgets('剪贴板里只有文本时，Ctrl+V 照常粘文本', (tester) async {
    // 剪贴板里没有图片 / 文件那一支（假的 IO 直接说「什么都没有」；真去碰
    // `pasteboard` 那条平台通道，测试里没人应答，会一直挂着）。
    final container = await pumpShell(tester, io: _FakeIo());
    // `Clipboard.getData` 也是平台通道；测试里自己回一段。
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async =>
          call.method == 'Clipboard.getData' ? {'text': '粘进来的字'} : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.enterText(find.byType(TextField), '前面');
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await tester.pumpAndSettle();

    expect(container.read(composerProvider).attachments, isEmpty);
    expect(container.read(composerProvider).text, '前面粘进来的字');
  });

  testWidgets('拖进来（走 attachPaths 那条）也是接在正文末尾', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dwo-drop');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}图.png')
      ..writeAsBytesSync(_png);

    final container = await pumpShell(tester, io: _FakeIo());
    container.read(composerProvider.notifier).attachPaths([file.path]);
    await tester.pumpAndSettle();

    expect(container.read(composerProvider).text, '${markerFor(0)} ');
    final items = container.read(composerProvider).attachments;
    expect(items, hasLength(1));
    // 按后缀认成图片：拖进来的图跟粘进来的图一个待遇（正文里那格是小缩略图）。
    expect(items.single.kind, ShellAttachmentKind.image);
    expect(items.single.path, file.path);
    expect(items.single.size, _png.length);
  });

  testWidgets('会话预览延迟出现，快速移出不弹卡，移除组件时关闭预览', (tester) async {
    const chip = ComposerSessionChip(
      session: ComposerSessionRef(id: 'session-hover', title: 'Hover'),
    );
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: dwoMaterialTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: ValueListenableBuilder(
              valueListenable: visible,
              builder: (_, show, _) => show ? chip : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    const outside = Offset(5, 5);
    final inside = tester.getCenter(find.byType(ComposerSessionChip));
    await mouse.addPointer(location: outside);
    await mouse.moveTo(inside);
    await tester.pump(const Duration(milliseconds: 100));
    await mouse.moveTo(outside);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('session-hover'), findsNothing);
    await mouse.moveTo(inside);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('session-hover'), findsOneWidget);
    visible.value = false;
    await tester.pumpAndSettle();
    expect(find.text('session-hover'), findsNothing);
    await mouse.removePointer();
  });

  testWidgets('鼠标停在附件上浮出那张卡：文件给完整路径', (tester) async {
    await pumpShell(tester, io: _FakeIo(files: [r'C:\tmp\报告.pdf']));
    await tester.showKeyboard(find.byType(TextField));
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await tester.pumpAndSettle();

    final chip = find.byType(ComposerInlineAttachment);
    expect(chip, findsOneWidget);
    expect(find.text(r'C:\tmp\报告.pdf'), findsNothing);

    // 停在那一格上：过了那 180ms 才弹卡。
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(5, 5));
    await mouse.moveTo(tester.getCenter(chip));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text(r'C:\tmp\报告.pdf'), findsOneWidget);

    // 卡片得贴着那一格（上下都行，就是不能飘到窗口另一头去），也不许越出窗口。
    final card = tester.getRect(find.text(r'C:\tmp\报告.pdf'));
    final chipRect = tester.getRect(chip);
    final window = tester.getSize(find.byType(ShellPage));
    expect(card.top, greaterThanOrEqualTo(0));
    expect(card.left, greaterThanOrEqualTo(0));
    expect(card.right, lessThanOrEqualTo(window.width));
    expect(card.bottom, lessThanOrEqualTo(window.height));
    expect(
      card.bottom <= chipRect.top
          ? chipRect.top - card.bottom
          : card.top - chipRect.bottom,
      lessThan(40),
    );

    // 挪开就收。
    await mouse.moveTo(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text(r'C:\tmp\报告.pdf'), findsNothing);
  });

  testWidgets('图卡的预览：贴底时翻到那一格上面，也不越出窗口', (tester) async {
    await pumpShell(tester, io: _FakeIo(image: _png));
    await tester.showKeyboard(find.byType(TextField));
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await settleImages(
      tester,
      () => find.byType(ComposerInlineAttachment).evaluate().isNotEmpty,
    );

    final chip = find.byType(ComposerInlineAttachment);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(5, 5));
    await mouse.moveTo(tester.getCenter(chip));
    await tester.pump(const Duration(milliseconds: 250));

    // 粘进来的图**不写名字**：卡片里只有图，一个字都没有。
    final cardFinder = find.byKey(hoverCardKey);
    expect(
      find.descendant(of: cardFinder, matching: find.byType(Text)),
      findsNothing,
    );

    // 图卡的估计高度大（250），输入条贴着窗口底就一定翻到上面去 —— 这一条钉的就是
    // 「卡片跑到窗口顶上」那个 bug。
    final card = tester.getRect(cardFinder);
    final chipRect = tester.getRect(chip);
    final window = tester.getSize(find.byType(ShellPage));
    expect(card.bottom, lessThanOrEqualTo(chipRect.top));
    expect(card.top, greaterThanOrEqualTo(0));
    expect(card.left, greaterThanOrEqualTo(0));
    expect(card.right, lessThanOrEqualTo(window.width));
  });

  testWidgets('Ctrl+V 大位图自动压缩后可以通过发送按钮发出', (tester) async {
    final host = FakeGuiHost();
    final bitmap = bitmapFixture(1200, 900);
    expect(bitmap.length, greaterThan(2 * 1024 * 1024));
    final container = await pumpShell(
      tester,
      io: _FakeIo(image: bitmap),
      host: host,
    );
    await tester.showKeyboard(find.byType(TextField));
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await settleImages(
      tester,
      () =>
          container.read(composerProvider).attachments.isNotEmpty &&
          container.read(composerProvider).uploadsReady,
    );
    final attachment = container.read(composerProvider).attachments.single;
    // 剪贴板大位图在注册前就压成了 PNG 并通过 attachment.* 分片上传。
    expect(attachment.bytes!.take(4), [0x89, 0x50, 0x4e, 0x47]);
    expect(attachment.size, lessThan(2 * 1024 * 1024));
    expect(attachment.remoteUri, startsWith('file://'));
    expect(host.calls('attachment.begin'), hasLength(1));
    expect(host.calls('attachment.chunk'), isNotEmpty);
    expect(host.calls('attachment.finish'), hasLength(1));
    await tester.tap(find.byKey(ComposerActionButton.surfaceKey));
    await finishSubmission(tester, container, host);
    final blocks = host.calls('session.prompt').single.params['message'] as List;
    final imageBlock = blocks.single as Map;
    expect(imageBlock['type'], 'image');
    expect(imageBlock['mimeType'], 'image/png');
    expect(imageBlock['data'], '');
    expect(imageBlock['uri'], attachment.remoteUri);
    expect(container.read(composerProvider).isEmpty, isTrue);
    expect(container.read(activeChatProvider)!.last.attachments, hasLength(1));
    await disconnectHost(tester, container);
  });

  testWidgets('发送：附件跟着进用户气泡，不会丢', (tester) async {
    final host = FakeGuiHost();
    final container = await pumpShell(
      tester,
      io: _FakeIo(image: _png),
      host: host,
    );

    await tester.showKeyboard(find.byType(TextField));
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await settleImages(
      tester,
      () =>
          container.read(composerProvider).attachments.isNotEmpty &&
          container.read(composerProvider).uploadsReady,
    );
    // 接着往里打字：占位字符还在正文里（它本来就是正文的一部分）。
    await tester.enterText(find.byType(TextField), '看这张图 ${markerFor(0)}');
    await tester.pump();
    await tester.tap(find.byKey(ComposerActionButton.surfaceKey));
    await finishSubmission(tester, container, host);

    expect(container.read(composerProvider).isEmpty, isTrue);
    final turn = container.read(activeChatProvider)!.last;
    // 发出去的正文把占位字符摘掉了（附件单独交给对话那条）。
    expect(turn.question, '看这张图');
    expect(turn.attachments, hasLength(1));
    // 气泡里那排跟输入条上那排是同一个东西（发出去之后还在）。
    expect(
      find.descendant(
        of: find.byType(ChatBody),
        matching: find.byType(ComposerAttachmentStrip),
      ),
      findsOneWidget,
    );
    await disconnectHost(tester, container);
  });

  test('editing a prompt restores the previous draft when cancelled', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.listen(composerProvider, (_, _) {});
    final composer = container.read(composerProvider.notifier);

    composer.setText('还没发出去的草稿');
    composer.beginEdit(
      sessionId: 'session-1',
      turnId: 'turn-1',
      messageId: 'message-2',
      text: '第二轮 steer',
      attachments: const [],
      confirmRewind: true,
      laterTurnCount: 2,
    );
    final editing = container.read(composerProvider);
    expect(editing.text, '第二轮 steer');
    expect(editing.edit?.sessionId, 'session-1');
    expect(editing.edit?.turnId, 'turn-1');
    expect(editing.edit?.messageId, 'message-2');
    expect(editing.edit?.confirmRewind, isTrue);
    expect(editing.edit?.laterTurnCount, 2);

    composer.cancelEdit();
    final restored = container.read(composerProvider);
    expect(restored.text, '还没发出去的草稿');
    expect(restored.edit, isNull);
  });

  test('editing a prompt carries its attachments into the composer', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.listen(composerProvider, (_, _) {});
    final composer = container.read(composerProvider.notifier);

    composer.beginEdit(
      sessionId: 'session-1',
      turnId: 'turn-1',
      messageId: 'message-2',
      text: '带附件的消息',
      attachments: const [
        ShellAttachment(
          id: 'attachment-1',
          kind: ShellAttachmentKind.file,
          name: 'notes.txt',
          path: r'C:\work\notes.txt',
        ),
      ],
      confirmRewind: false,
      laterTurnCount: 0,
    );
    final editing = container.read(composerProvider);
    expect(editing.text, '带附件的消息 ${markerFor(0)}');
    expect(editing.attachments, hasLength(1));
    expect(editing.attachments.single.name, 'notes.txt');
    expect(editing.attachments.single.marker, markerFor(0));
  });

  testWidgets('editing a prompt focuses the composer at the end', (
    tester,
  ) async {
    final container = await pumpShell(tester);
    final composer = container.read(composerProvider.notifier);

    composer.beginEdit(
      sessionId: 'session-1',
      turnId: 'turn-1',
      messageId: 'message-2',
      text: '第二轮 steer',
      attachments: const [],
      confirmRewind: false,
      laterTurnCount: 0,
    );
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '第二轮 steer');
    expect(field.focusNode?.hasFocus, isTrue);
    expect(field.controller!.selection.baseOffset, '第二轮 steer'.length);
    expect(find.text('正在编辑消息，发送后从这里继续'), findsOneWidget);
  });

  testWidgets('editing a visible tail prompts for daemon-required rewind', (
    tester,
  ) async {
    final host = FakeGuiHost()
      ..addSession('s1', phase: 'idle')
      ..editRewindTurns = 2;
    host.histories['s1'] = [
      {
        'sessionUpdate': 'user_message',
        'messageId': 'user-edit',
        '_meta': {
          'dwo': {'turnId': 'turn-edit'},
        },
        'content': [
          {'type': 'text', 'text': 'original message'},
        ],
      },
    ];
    final container = await pumpShell(tester, host: host);
    await tester.runAsync(() async {
      container.read(shellControllerProvider.notifier).openSessionById('s1');
      await container.read(chatRuntimeProvider.notifier).ensureLoaded('s1');
    });
    await tester.pumpAndSettle();

    Future<void> waitFor(bool Function() done) async {
      for (var i = 0; i < 120 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(done(), isTrue);
      await tester.pumpAndSettle();
    }

    final pane = ProviderScope.containerOf(
      tester.element(find.byType(TextField)),
      listen: false,
    );
    final composer = pane.read(composerProvider.notifier);
    composer.beginEdit(
      sessionId: 's1',
      turnId: 'turn-edit',
      messageId: 'user-edit',
      text: 'original message',
      attachments: const [],
      confirmRewind: false,
      laterTurnCount: 0,
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'edited message');
    await tester.pump();

    final confirmation = find.text('将回退 2 轮，并重新执行这条消息。');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await waitFor(() => confirmation.evaluate().isNotEmpty);
    expect(
      host.calls('session.prompt.edit').single.params['confirmRewind'],
      isFalse,
    );
    await tester.tap(find.widgetWithText(DwoButton, '取消'));
    await tester.pumpAndSettle();

    expect(host.calls('session.prompt.edit'), hasLength(1));
    expect(
      container.read(activeChatProvider)!.last.question,
      'original message',
    );
    expect(pane.read(composerProvider).text, 'edited message');
    expect(pane.read(composerProvider).canSend, isTrue);

    await tester.tap(find.byKey(ComposerActionButton.surfaceKey));
    await waitFor(() => confirmation.evaluate().isNotEmpty);
    expect(host.calls('session.prompt.edit'), hasLength(2));
    await tester.tap(find.text('仍然编辑'));
    await waitFor(() => pane.read(composerProvider).edit == null);

    final calls = host.calls('session.prompt.edit');
    expect(calls.map((call) => call.params['confirmRewind']), [
      false,
      false,
      true,
    ]);
    expect(calls.last.params['message'], calls.first.params['message']);
    expect(container.read(activeChatProvider)!.last.question, 'edited message');
    expect(pane.read(composerProvider).isEmpty, isTrue);
    await disconnectHost(tester, container);
  });

  testWidgets('在文字中间光标处粘贴与点回形针插入文件：带自动空格且打字位置零错位', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dwo-cursor-insert');
    addTearDown(() => dir.deleteSync(recursive: true));
    final jsFile = File('${dir.path}${Platform.pathSeparator}Script.js')
      ..writeAsStringSync('console.log(1);');
    final yamlFile = File('${dir.path}${Platform.pathSeparator}config.yaml')
      ..writeAsStringSync('a: 1');

    final container = await pumpShell(
      tester,
      io: _FakeIo(files: [jsFile.path], picked: [yamlFile.path]),
    );

    final fieldFinder = find.byType(TextField);
    await tester.showKeyboard(fieldFinder);
    final controller = tester.widget<TextField>(fieldFinder).controller!;
    controller.value = const TextEditingValue(
      text: '我是希望的',
      selection: TextSelection.collapsed(offset: 2), // 光标在「我是|希望的」中间
    );
    container.read(composerProvider.notifier).setText('我是希望的');
    await tester.pump();

    // 1. Ctrl+V 粘贴 Script.js：插在「我是」后、自动补空格，光标停在空格后（「希望的」前）。
    await chord(tester, LogicalKeyboardKey.control, LogicalKeyboardKey.keyV);
    await tester.pumpAndSettle();

    expect(
      container.read(composerProvider).text,
      '我是${markerFor(0)} 希望的',
    );
    expect(controller.selection.extentOffset, 4);
    expect(find.text('JS'), findsOneWidget);
    expect(find.text('Script.js'), findsOneWidget);

    // 2. 把光标移到末尾再点回形针插入 config.yaml：同样插在光标处并自动带空格。
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
    await tester.pump();
    await tester.tap(find.byIcon(FLucideIcons.paperclip));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('composer-add-file')));
    await tester.pumpAndSettle();

    expect(
      container.read(composerProvider).text,
      '我是${markerFor(0)} 希望的${markerFor(1)} ',
    );
    expect(find.text('Y'), findsOneWidget);
    expect(find.text('config.yaml'), findsOneWidget);

    // 3. 铁律校验：RenderEditable 渲染的 TextSpan 字符数与 controller.text 完全 1:1 对齐！
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    final spanPlain = editable.renderEditable.text!.toPlainText(
      includeSemanticsLabels: false,
    );
    expect(spanPlain.length, controller.text.length);
  });
}
