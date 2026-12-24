import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pasteboard/pasteboard.dart';

/// Writes an image to the system clipboard.
///
/// Kept behind a provider so widget tests can record the bytes without going
/// through the platform plugin (and its temporary-file round trip).
class ChatImageClipboard {
  const ChatImageClipboard();

  Future<void> write(Uint8List bytes) => Pasteboard.writeImage(bytes);
}

final chatImageClipboardProvider = Provider<ChatImageClipboard>(
  (ref) => const ChatImageClipboard(),
);
