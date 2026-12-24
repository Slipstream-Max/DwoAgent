import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_field.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../data/chat_image_clipboard.dart';
import '../data/chat_file_opener.dart';
import '../data/chat_file_transfer.dart';
import '../data/workspace_opener.dart';
import 'chat_download.dart';
import 'chat_markdown_image.dart';

/// Inline media never owns the scroll wheel. Only mount the full resolution
/// renderer (and its gestures) while the viewer is open.
class ChatMediaPreview extends ConsumerWidget {
  const ChatMediaPreview({
    super.key,
    required this.child,
    required this.enlarged,
    this.source,
    this.fileName,
    this.directory,
    this.bytes,
    this.code,
    this.isSvg = false,
    this.compact = false,
  });

  static const bounds = BoxConstraints(maxWidth: 248, maxHeight: 180);
  final Widget child;
  final Widget enlarged;
  final String? source;
  final String? fileName;
  final String? directory;
  final Uint8List? bytes;
  final String? code;
  final bool isSvg;
  final bool compact;
  bool get hasCode => code != null || isSvg;

  void _open(BuildContext context, RemoteChatFile? remote) {
    final scope = ProviderScope.containerOf(context, listen: false);
    showDwoDialog<void>(
      context: context,
      builder: (_) => UncontrolledProviderScope(
        container: scope,
        child: _ChatMediaViewer(media: this, remote: remote),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final raw = source?.trim() ?? '';
    final hostPath =
        bytes == null &&
        code == null &&
        raw.isNotEmpty &&
        !RegExp(r'^(?:https?:|data:)', caseSensitive: false).hasMatch(raw);
    final origin = ChatMediaOrigin.maybeOf(context);
    final host = hostPath ? ref.watch(daemonConnectionProvider) : null;
    final unavailable =
        hostPath &&
        ((origin?.remote == true && host?.profile.isLocal != false) ||
            (host == null &&
                (Platform.isAndroid ||
                    Platform.isIOS ||
                    ref.watch(
                          daemonControllerProvider.select(
                            (state) => state.phase,
                          ),
                        ) ==
                        DaemonConnectionPhase.reconnecting)));
    final remote = host != null && !host.profile.isLocal
        ? remoteChatFile(context, raw, sessionId: origin?.sessionId)
        : null;
    // Never stat an identically named local file or download every image in
    // a long remote transcript just because it scrolled into the viewport.
    final thumb = remote == null && !unavailable
        ? child
        : Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(FLucideIcons.image, size: 18, color: context.dwo.accent),
                  if (!compact) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        context.tr(unavailable ? '请先连接电脑' : '点按查看原图'),
                        style: TextStyle(
                          fontSize: 13,
                          color: context.dwo.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
    final radius = BorderRadius.circular(9);
    final preview = Align(
      alignment: Alignment.centerLeft,
      heightFactor: 1,
      widthFactor: 1,
      child: Semantics(
        button: true,
        label: context.tr('查看大图'),
        child: MouseRegion(
          cursor: SystemMouseCursors.zoomIn,
          child: GestureDetector(
            key: const ValueKey('chat-media-thumbnail'),
            behavior: HitTestBehavior.opaque,
            onTap: unavailable ? null : () => _open(context, remote),
            child: compact
                ? thumb
                : ConstrainedBox(
                    constraints: bounds,
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        border: Border.all(color: context.dwo.borderSoft),
                      ),
                      child: ClipRRect(borderRadius: radius, child: thumb),
                    ),
                  ),
          ),
        ),
      ),
    );
    return compact
        ? preview
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: preview,
          );
  }
}

/// Views can outlive the chat that produced their relative file paths.
class ChatMediaOrigin extends InheritedWidget {
  const ChatMediaOrigin({
    super.key,
    required this.remote,
    this.sessionId,
    required super.child,
  });
  final String? sessionId;
  final bool remote;
  static ChatMediaOrigin? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatMediaOrigin>();
  @override
  bool updateShouldNotify(ChatMediaOrigin oldWidget) =>
      oldWidget.sessionId != sessionId || oldWidget.remote != remote;
}

class _ChatMediaViewer extends ConsumerStatefulWidget {
  const _ChatMediaViewer({required this.media, this.remote});

  final ChatMediaPreview media;
  final RemoteChatFile? remote;

  @override
  ConsumerState<_ChatMediaViewer> createState() => _ChatMediaViewerState();
}

enum _ImageFeedback { none, copied, failed }

class _ChatMediaViewerState extends ConsumerState<_ChatMediaViewer> {
  final _viewer = TransformationController();
  final _capture = GlobalKey();
  Timer? _feedbackTimer;
  _ImageFeedback _feedback = _ImageFeedback.none;
  bool _copying = false;
  bool _saving = false;
  Uint8List? _remoteBytes;
  String? _previewError;
  bool get _loading =>
      widget.remote != null && _remoteBytes == null && _previewError == null;

  @override
  void initState() {
    super.initState();
    if (widget.remote case final file?) unawaited(_loadRemote(file));
  }

  Future<void> _loadRemote(RemoteChatFile file) async {
    try {
      final data = await file.preview(() => !mounted);
      if (mounted) setState(() => _remoteBytes = data);
    } catch (error) {
      if (mounted) {
        setState(() {
          _previewError = error is PreviewTooLarge ? '图片较大，请下载后查看' : '无法预览图片';
        });
      }
    }
  }

  ChatMediaPreview get media => widget.media;
  late final String _source = media.source?.trim() ?? '';
  late final Uri? _uri = Uri.tryParse(_source);
  late final bool _web =
      (_uri?.scheme == 'https' || _uri?.scheme == 'http') &&
      _uri!.host.isNotEmpty;
  late final Uri? _file = _web || _uri?.scheme == 'data'
      ? null
      : ChatFileOpener.resolve(_source, directory: media.directory);

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    _viewer.dispose();
    super.dispose();
  }

  void _flash(_ImageFeedback feedback) {
    if (!mounted) return;
    _feedbackTimer?.cancel();
    setState(() => _feedback = feedback);
    _feedbackTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _feedback = _ImageFeedback.none);
    });
  }

  void _reset() => _viewer.value = Matrix4.identity();

  void _close() => Navigator.of(context).pop();

  Future<Uint8List?> _originalBytes() async {
    if (widget.remote != null) return _remoteBytes;
    if (media.bytes != null) return media.bytes;
    if (_uri?.scheme == 'data') return _uri!.data?.contentAsBytes();
    if (_web) {
      final client = HttpClient();
      try {
        final request = await client
            .getUrl(_uri!)
            .timeout(const Duration(seconds: 10));
        final response = await request.close().timeout(
          const Duration(seconds: 10),
        );
        if (response.statusCode != HttpStatus.ok) return null;
        final bytes = await consolidateHttpClientResponseBytes(response)
            .timeout(const Duration(seconds: 10));
        return bytes.isEmpty ? null : bytes;
      } catch (_) {
        return null;
      } finally {
        client.close(force: true);
      }
    }

    final file = _file;
    if (file == null) return null;
    try {
      final bytes = await File.fromUri(file).readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  Future<void> _save({bool sourceCode = false}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final code = media.code;
      if (code != null) {
        final svg = media.isSvg;
        final original = svg || sourceCode;
        final bytes = original ? utf8.encode(code) : await _capturePng();
        if (!mounted) return;
        if (bytes == null) throw StateError('Missing diagram');
        await saveChatContent(
          context,
          bytes: bytes,
          name: svg
              ? 'diagram.svg'
              : original
              ? 'diagram.mmd'
              : 'diagram.png',
          mimeType: svg
              ? 'image/svg+xml'
              : original
              ? 'text/plain'
              : 'image/png',
        );
      } else {
        await saveChatContent(
          context,
          source: _source,
          directory: media.directory,
          name: media.fileName,
          bytes: media.bytes ?? _remoteBytes,
          remote: widget.remote,
          mimeType: media.isSvg ? 'image/svg+xml' : null,
        );
      }
    } catch (_) {
      if (mounted) showDwoToast(context, context.tr('下载失败'), isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<Uint8List?> _capturePng() async {
    final boundary = _capture.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    if (boundary.size.isEmpty) return null;
    final ratio = math.min(2.0, 4096 / boundary.size.longestSide);
    final image = await boundary.toImage(pixelRatio: ratio);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  Future<void> _copy({bool rendered = false}) async {
    if (_copying) return;
    final clipboard = ref.read(chatImageClipboardProvider);
    setState(() => _copying = true);
    try {
      if (media.hasCode && !rendered) {
        final code =
            media.code ?? utf8.decode(await _originalBytes() ?? const []);
        if (code.isEmpty) throw StateError('missing source');
        await copyToClipboard(code);
        _flash(_ImageFeedback.copied);
        return;
      }
      final original = rendered ? null : await _originalBytes();
      if (original != null) {
        try {
          await clipboard.write(original);
          _flash(_ImageFeedback.copied);
          return;
        } catch (_) {
          // GDI+ 不认的格式（比如 WebP）落到当前渲染结果。
        }
      }
      final captured = await _capturePng();
      if (captured == null) throw StateError('image capture failed');
      await clipboard.write(captured);
      _flash(_ImageFeedback.copied);
    } catch (error) {
      _flash(_ImageFeedback.failed);
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('复制失败，请重试'), isError: true);
      }
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  Future<void> _openPath() async {
    final l10n = DwoL10n.of(context);
    final toast = ref.read(toastProvider.notifier);
    if (_web) {
      try {
        final opened = await launchUrl(
          _uri!,
          mode: LaunchMode.externalApplication,
        );
        if (!opened) throw StateError('open failed');
      } catch (_) {
        toast.show(l10n.t('无法打开链接'), isError: true);
      }
      return;
    }
    // 远程会话的路径不在本机，explorer 打开的是个不存在的目录。
    final connection = ref.read(daemonConnectionProvider);
    if (connection != null && !connection.profile.isLocal) {
      toast.show(l10n.t('远程连接无法打开本机文件浏览器'));
      return;
    }
    final file = _file;
    if (file == null) return;
    try {
      await ref.read(workspaceOpenerProvider).reveal(file.toFilePath());
    } on StateError catch (error) {
      toast.show(error.message, isError: true);
    } catch (error) {
      toast.show(error.toString(), isError: true);
    }
  }

  Widget _button(
    String label,
    IconData icon,
    VoidCallback? action, {
    VoidCallback? secondary,
  }) => Tooltip(
    message: label,
    child: GestureDetector(
      onSecondaryTap: secondary,
      onLongPress: secondary,
      child: IconButton(
        style: IconButton.styleFrom(
          fixedSize: const Size.square(38),
          minimumSize: const Size.square(38),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: context.dwo.menu,
          disabledBackgroundColor: context.dwo.menu,
          foregroundColor: context.dwo.textPrimary,
          disabledForegroundColor: context.dwo.textDisabled,
          hoverColor: context.dwo.textPrimary.withValues(alpha: .08),
          side: BorderSide(
            color: context.dwo.menuBorder,
            width: DwoMetrics.hairlineOf(context),
          ),
          shape: const CircleBorder(),
        ),
        icon: Icon(icon, size: 19),
        onPressed: action,
      ),
    ),
  );

  Widget _actions(BuildContext context) {
    final canOpen = _web || (_file != null && widget.remote == null);
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        _button(context.tr('重置视图'), FLucideIcons.rotateCcw, _reset),
        _button(
          media.hasCode ? context.tr('复制源码，右键复制渲染图') : context.tr('复制图片'),
          switch (_feedback) {
            _ImageFeedback.copied => FLucideIcons.check,
            _ImageFeedback.failed => FLucideIcons.triangleAlert,
            _ImageFeedback.none =>
              _copying ? FLucideIcons.loaderCircle : FLucideIcons.copy,
          },
          _copying || _loading || _previewError != null ? null : _copy,
          secondary: media.hasCode && !_copying
              ? () => _copy(rendered: true)
              : null,
        ),
        _button(
          context.tr('下载图片'),
          FLucideIcons.download,
          _saving || _loading ? null : _save,
        ),
        if (media.code != null && !media.isSvg)
          _button(
            context.tr('下载源码'),
            FLucideIcons.fileCode,
            _saving ? null : () => _save(sourceCode: true),
          ),
        if (canOpen)
          _button(context.tr('打开路径'), FLucideIcons.folderOpen, _openPath),
        _button(context.tr('关闭'), FLucideIcons.x, _close),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: SafeArea(
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _close,
            child: _loading
                ? const Center(child: CircularProgressIndicator.adaptive())
                : _previewError != null
                ? Center(
                    child: Text(
                      context.tr(_previewError!),
                      style: const TextStyle(color: Colors.white),
                    ),
                  )
                : InteractiveViewer(
                    transformationController: _viewer,
                    // Keep the cursor as the focal point, even on narrow diagrams
                    // and Windows trackpads with pan drift during pinch.
                    boundaryMargin: const EdgeInsets.all(double.infinity),
                    trackpadScrollCausesScale: true,
                    minScale: 0.25,
                    maxScale: 8,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 58,
                      ),
                      child: LayoutBuilder(builder: _fullImage),
                    ),
                  ),
          ),
          Positioned(top: 10, right: 12, child: _actions(context)),
        ],
      ),
    ),
  );

  Widget _fullImage(BuildContext context, BoxConstraints constraints) =>
      SizedBox.expand(
        child: FittedBox(
          fit: BoxFit.contain,
          child: MouseRegion(
            cursor: SystemMouseCursors.grab,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // Consume taps on the image, leaving the backdrop dismissible.
              onTap: () {},
              child: CustomPaint(
                painter: _FittedShadow(constraints.biggest),
                child: ClipRRect(
                  clipper: _FittedCorners(constraints.biggest),
                  child: ColoredBox(
                    color: context.dwo.surface,
                    child: RepaintBoundary(
                      key: _capture,
                      child: _remoteBytes == null
                          ? media.enlarged
                          : ChatMarkdownImage(
                              source: _source,
                              bytes: _remoteBytes,
                              fullSize: true,
                              isSvg: media.isSvg,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

/// Keep a constant display radius even when fitting a small SVG to the window.
class _FittedCorners extends CustomClipper<RRect> {
  const _FittedCorners(this.viewport);
  final Size viewport;

  @override
  RRect getClip(Size size) {
    final fitted = applyBoxFit(BoxFit.contain, size, viewport).destination;
    final radius = fitted.isEmpty
        ? 0.0
        : DwoMetrics.shellDialogRadius * size.width / fitted.width;
    return RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
  }

  @override
  bool shouldReclip(_FittedCorners oldClipper) =>
      viewport != oldClipper.viewport;
}

/// Paint the popup shadow in display pixels so fitting a small image to the
/// window doesn't magnify the blur. Keep it outside the clipboard boundary.
class _FittedShadow extends CustomPainter {
  const _FittedShadow(this.viewport);
  final Size viewport;

  @override
  void paint(Canvas canvas, Size size) {
    final fitted = applyBoxFit(BoxFit.contain, size, viewport).destination;
    if (fitted.isEmpty) return;
    canvas.save();
    canvas.scale(size.width / fitted.width);
    final rect = RRect.fromRectAndRadius(
      Offset.zero & fitted,
      const Radius.circular(DwoMetrics.shellDialogRadius),
    );
    for (final shadow in DwoMetrics.shellPopupShadow) {
      canvas.drawRRect(
        rect.shift(shadow.offset).inflate(shadow.spreadRadius),
        shadow.toPaint(),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FittedShadow oldDelegate) =>
      viewport != oldDelegate.viewport;
}
