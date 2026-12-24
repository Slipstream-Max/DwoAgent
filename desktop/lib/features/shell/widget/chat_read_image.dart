import 'package:flutter/material.dart';

import '../../../l10n/dwo_l10n.dart';
import 'chat_markdown_image.dart';

/// Mounted only when an image read is expanded. Decode at thumbnail resolution
/// and retain the provider across unrelated streaming updates.
class ChatReadImage extends StatelessWidget {
  const ChatReadImage({
    super.key,
    required this.path,
    this.mimeType,
    this.directory,
  });

  final String path;
  final String? mimeType;
  final String? directory;

  @override
  Widget build(BuildContext context) {
    final unavailable = context.tr('无法预览图片');
    return ChatInlineImage(
      source: path,
      directory: directory,
      forceSvg: mimeType == 'image/svg+xml',
      errorLabel: unavailable,
    );
  }
}
