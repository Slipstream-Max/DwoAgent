import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../data/chat_file_opener.dart';
import 'chat_media_viewer.dart';

// A streaming paragraph can move from the parser's live tail to a settled
// segment. Retain small data images across that remount without decoding the
// same bytes again. Bound the cache, including the encoded source strings.
final _inlineData = <String, Uint8List>{};
var _inlineDataBytes = 0;
Uint8List _dataBytes(String source, UriData data) {
  final cached = _inlineData.remove(source);
  if (cached != null) {
    _inlineData[source] = cached;
    return cached;
  }
  final bytes = data.contentAsBytes();
  final size = bytes.length + source.length * 2;
  const limit = 8 * 1024 * 1024;
  if (size <= limit) {
    while (_inlineDataBytes + size > limit && _inlineData.isNotEmpty) {
      final key = _inlineData.keys.first;
      _inlineDataBytes -= _inlineData.remove(key)!.length + key.length * 2;
    }
    _inlineData[source] = bytes;
    _inlineDataBytes += size;
  }
  return bytes;
}

/// An image in a Markdown reply. Sources survive unrelated text updates; raster
/// decoding is bounded by the visible size, and SVG uses flutter_svg's cache.
class ChatMarkdownImage extends StatefulWidget {
  const ChatMarkdownImage({
    super.key,
    required this.source,
    this.directory,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.fullSize = false,
    this.isSvg = false,
    this.errorLabel,
    this.bytes,
  });

  final String source;
  final String? directory;
  final double? width;
  final double? height;
  final BoxFit fit;
  final bool fullSize;
  final bool isSvg;
  final String? errorLabel;
  final Uint8List? bytes;

  @override
  State<ChatMarkdownImage> createState() => _ChatMarkdownImageState();
}

class _ChatMarkdownImageState extends State<ChatMarkdownImage> {
  ImageProvider? _raster;
  BytesLoader? _vector;
  BytesLoader? _vectorFallback;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant ChatMarkdownImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.directory != widget.directory ||
        oldWidget.bytes != widget.bytes ||
        oldWidget.isSvg != widget.isSvg) {
      _resolve();
    }
  }

  void _resolve() {
    _raster = null;
    _vector = null;
    _vectorFallback = null;
    final source = widget.source.trim();
    final uri = Uri.tryParse(source);
    try {
      if (widget.bytes case final bytes?) {
        if (widget.isSvg) {
          _vector = SvgBytesLoader(bytes);
        } else {
          _raster = MemoryImage(bytes);
        }
        return;
      }
      if (uri?.scheme == 'data') {
        final data = uri!.data!;
        if (!data.mimeType.startsWith('image/')) return;
        final bytes = _dataBytes(source, data);
        if (data.mimeType == 'image/svg+xml') {
          _vector = SvgBytesLoader(bytes);
        } else {
          _raster = MemoryImage(bytes);
        }
        return;
      }
      final svg = widget.isSvg;
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty) {
        if (svg) {
          _vector = SvgNetworkLoader(source);
        } else {
          _raster = NetworkImage(source);
          // Image endpoints and badges may serve SVG without a .svg suffix.
          _vectorFallback = SvgNetworkLoader(source);
        }
        return;
      }
      final fileUri = uri?.scheme == 'file'
          ? uri
          : ChatFileOpener.resolve(source, directory: widget.directory);
      if (fileUri == null) return;
      final file = File.fromUri(fileUri);
      if (svg) {
        _vector = SvgFileLoader(file);
      } else {
        _raster = FileImage(file);
      }
    } on FormatException {
      // Broken/incomplete data URLs must not interrupt the reply.
    } on ArgumentError {
      // Unsupported URI schemes are shown as unavailable images.
    }
  }

  Widget _placeholder(BuildContext context, {bool failed = false}) => SizedBox(
    height: 96,
    child: Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          Icon(FLucideIcons.image, size: 18, color: context.dwo.textSecondary),
          Flexible(
            child: Text(
              failed
                  ? widget.errorLabel ?? context.tr('无法加载图片')
                  : context.tr('加载图片…'),
              style: DwoText.shellChatTool.copyWith(
                color: context.dwo.textSecondary,
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _svg(BuildContext context, BytesLoader loader) => DefaultSvgTheme(
    theme: SvgTheme(currentColor: context.dwo.textPrimary),
    child: SvgPicture(
      loader,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      placeholderBuilder: (context) => _placeholder(context),
      errorBuilder: (context, error, stack) =>
          _placeholder(context, failed: true),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final raster = _raster;
    final vector = _vector;
    if (vector != null) return _svg(context, vector);
    if (raster == null) return _placeholder(context, failed: true);
    const bounds = ChatMediaPreview.bounds;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return Image(
      image: ResizeImage(
        raster,
        width: widget.fullSize ? 4096 : (bounds.maxWidth * ratio).ceil(),
        height: widget.fullSize ? 4096 : (bounds.maxHeight * ratio).ceil(),
        policy: ResizeImagePolicy.fit,
      ),
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      frameBuilder: (context, child, frame, synchronous) =>
          frame != null || synchronous
          ? child
          : Stack(
              alignment: Alignment.center,
              children: [child, _placeholder(context)],
            ),
      errorBuilder: (context, error, stack) {
        final fallback = _vectorFallback;
        if (fallback != null &&
            error is! NetworkImageLoadException &&
            error is! SocketException) {
          return _svg(context, fallback);
        }
        return _placeholder(context, failed: true);
      },
    );
  }
}

/// Image dimensions in Markdown apply to the thumbnail only.
class ChatInlineImage extends StatelessWidget {
  const ChatInlineImage({
    super.key,
    required this.source,
    this.directory,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.compact = false,
    this.forceSvg = false,
    this.errorLabel,
    this.bytes,
  });

  final String source;
  final String? directory;
  final double? width;
  final double? height;
  final BoxFit fit;
  final bool compact;
  final bool forceSvg;
  final String? errorLabel;
  final Uint8List? bytes;

  @override
  Widget build(BuildContext context) {
    final value = source.trim();
    final svg =
        forceSvg ||
        value.startsWith('data:image/svg+xml') ||
        (!value.startsWith('data:') &&
            (Uri.tryParse(value)?.path ?? value).toLowerCase().endsWith(
              '.svg',
            ));
    Widget image({required bool fullSize}) => ChatMarkdownImage(
      source: source,
      directory: directory,
      width: fullSize ? null : width,
      height: fullSize ? null : height,
      fullSize: fullSize,
      fit: fullSize ? BoxFit.contain : fit,
      isSvg: svg,
      errorLabel: errorLabel,
      bytes: bytes,
    );
    return ChatMediaPreview(
      compact: compact,
      source: source,
      directory: directory,
      isSvg: svg,
      bytes: bytes,
      enlarged: image(fullSize: true),
      child: image(fullSize: false),
    );
  }
}
