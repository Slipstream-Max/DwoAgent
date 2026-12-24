import 'dart:convert';
import 'dart:io';

import '../model/composer_models.dart';
import '../../../l10n/dwo_l10n.dart';
import 'prompt_image.dart';

/// 一条 prompt 的字节上限（`dwo-server::MAX_MESSAGE_BYTES` 为 16 MiB）。
/// 剪贴板图片已通过 `attachment.*` 分片上传给 daemon，这里只传轻量 `uri` 引用，
/// 不会把多张大图挤进单条 prompt 帧；daemon 会读盘并统一压成 WebP q90。
const promptPayloadMaxBytes = 12 * 1024 * 1024;

/// Local path references stay paths (the daemon runs on this machine).
/// Clipboard bitmaps are uploaded in chunks via `attachment.*` on both local
/// and remote connections, then referenced by lightweight `image` blocks with
/// `uri` so multiple images never crowd a single prompt frame; files, folders,
/// and image files (including files copied from Explorer) are sent as resource
/// links.
Future<List<Map<String, Object?>>> promptBlocks(
  String text,
  List<ShellAttachment> attachments, {
  required bool remote,
}) async {
  final blocks = <Map<String, Object?>>[
    if (text.isNotEmpty) {'type': 'text', 'text': text},
  ];
  for (final attachment in attachments) {
    final path = attachment.path;
    final pastedImage = attachment.isImage && attachment.bytes != null;
    if (pastedImage) {
      final uploadedUri = attachment.remoteUri;
      if (uploadedUri == null || uploadedUri.isEmpty) {
        throw StateError(
          DwoL10n.current.attachmentNotUploaded(
            attachment.name.isEmpty ? 'image' : attachment.name,
          ),
        );
      }
      blocks.add({
        'type': 'image',
        'data': '',
        'mimeType':
            attachment.mimeType ??
            detectPromptImageMime(attachment.bytes!) ??
            'image/png',
        'uri': uploadedUri,
      });
      continue;
    }
    if (!remote && path != null) {
      blocks.add({
        'type': 'resource_link',
        'name': attachment.name,
        'uri': (attachment.isFolder ? Directory(path) : File(path)).absolute.uri
            .toString(),
        // URI 是编码过的；description 给模型一条原样的 Windows 路径。
        'description': path,
        if (attachment.size > 0) 'size': attachment.size,
      });
      continue;
    }
    if (remote) {
      final remotePath = attachment.remotePath;
      final remoteUri = attachment.remoteUri;
      if (remotePath != null && remoteUri != null) {
        blocks.add({
          'type': 'resource_link',
          'name': attachment.name,
          'uri': remoteUri,
          'description': remotePath,
          if (attachment.size > 0) 'size': attachment.size,
        });
        continue;
      }
      if (attachment.isFolder) {
        throw StateError(
          DwoL10n.current.remoteFolderUnsupported(attachment.name),
        );
      }
      if (path != null) {
        throw StateError(
          DwoL10n.current.attachmentNotUploaded(attachment.name),
        );
      }
    }
    if (attachment.isFolder) {
      throw StateError(
        DwoL10n.current.remoteFolderUnsupported(attachment.name),
      );
    }
    if (attachment.bytes == null && path == null) {
      throw StateError(DwoL10n.current.attachmentUnreadable(attachment.name));
    }
    if (!attachment.isImage &&
        attachment.bytes == null &&
        await File(path!).length() > 2 * 1024 * 1024) {
      throw StateError(DwoL10n.current.attachmentTooLarge(attachment.name));
    }
    final bytes = attachment.bytes ?? await File(path!).readAsBytes();
    if (!attachment.isImage && bytes.length > 2 * 1024 * 1024) {
      throw StateError(DwoL10n.current.attachmentTooLarge(attachment.name));
    }
    if (attachment.isImage) {
      throw StateError(
        DwoL10n.current.attachmentNotUploaded(
          attachment.name.isEmpty ? 'image' : attachment.name,
        ),
      );
    }
    String content;
    try {
      content = utf8.decode(bytes);
      if (content.contains('\u0000')) throw const FormatException('binary');
    } on FormatException {
      throw StateError(
        DwoL10n.current.remoteAttachmentNotUtf8(attachment.name),
      );
    }
    blocks.add({
      'type': 'resource',
      'resource': {
        'uri': 'attachment://desktop/${Uri.encodeComponent(attachment.name)}',
        'mimeType': 'text/plain',
        'text': content,
      },
    });
  }
  if (utf8.encode(jsonEncode(blocks)).length > promptPayloadMaxBytes) {
    throw StateError(DwoL10n.current.messageTooLarge);
  }
  return blocks;
}
