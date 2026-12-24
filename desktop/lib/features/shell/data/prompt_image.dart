import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../../l10n/dwo_l10n.dart';

/// Safety ceiling per prepared clipboard image. Because pasted images upload
/// in 512 KiB chunks via `attachment.*`, 8 MiB covers even worst-case
/// incompressible 1300×1300 RGBA PNG (~6.5 MiB) without forcing downscaling.
const promptImageMaxBytes = 8 * 1024 * 1024;
// Match dwo-tools/src/images.rs: preserve aspect ratio within the model budget.
const promptImageMaxPixels = 1300 * 1300;

String? detectPromptImageMime(Uint8List bytes) {
  if (bytes.length >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50) {
    return 'image/png';
  }
  if (bytes.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8) {
    return 'image/jpeg';
  }
  if (bytes.length >= 3 && bytes[0] == 0x47 && bytes[1] == 0x49) {
    return 'image/gif';
  }
  if (bytes.length >= 12 &&
      String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
    return 'image/webp';
  }
  if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4d) {
    return 'image/bmp';
  }
  return null;
}

String promptImageExtensionForMime(String? mime) => switch (mime) {
  'image/jpeg' => 'jpg',
  'image/webp' => 'webp',
  'image/gif' => 'gif',
  _ => 'png',
};

/// Normalize before retaining clipboard data and uploading via `attachment.*`.
/// Native `dart:ui` codecs resize into the `1300×1300` pixel budget and encode
/// lossless PNG (or pass already-compact images straight through); the Rust
/// daemon (`dwo-tools/src/images.rs`) performs the single lossy WebP q90 pass.
Future<({Uint8List bytes, String mimeType})> preparePromptImage(
  Uint8List bytes,
) async {
  const maxBytes = promptImageMaxBytes;
  final mime = detectPromptImageMime(bytes);
  if (mime == null) {
    throw FormatException(DwoL10n.current.unknownImageFormat);
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final pixels = descriptor.width * descriptor.height;
    if (mime != 'image/bmp' &&
        pixels <= promptImageMaxPixels &&
        bytes.length <= maxBytes) {
      return (bytes: bytes, mimeType: mime);
    }
    var scale = math.min(1.0, math.sqrt(promptImageMaxPixels / pixels));
    while (true) {
      final width = math.max(1, (descriptor.width * scale).floor());
      final height = math.max(1, (descriptor.height * scale).floor());
      final codec = await descriptor.instantiateCodec(
        targetWidth: width,
        targetHeight: height,
      );
      late Uint8List encoded;
      try {
        final image = (await codec.getNextFrame()).image;
        try {
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data == null) {
            throw FormatException(DwoL10n.current.imageEncodeFailed);
          }
          encoded = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
        } finally {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
      if (encoded.length <= maxBytes) {
        return (bytes: encoded, mimeType: 'image/png');
      }
      if (width == 1 && height == 1) {
        throw FormatException(DwoL10n.current.imageTooLarge);
      }
      // Noisy screenshots can still exceed the byte budget after encoding.
      scale *= math.min(0.85, math.sqrt(maxBytes / encoded.length) * 0.95);
    }
  } finally {
    descriptor?.dispose();
    buffer.dispose();
  }
}
