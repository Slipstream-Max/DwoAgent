import 'dart:math';
import 'dart:typed_data';

/// An actual uncompressed Windows-style BMP, with optional incompressible pixels.
Uint8List bitmapFixture(int width, int height, {bool noise = false}) {
  final stride = (width * 3 + 3) & ~3;
  final bytes = Uint8List(54 + stride * height);
  final header = ByteData.sublistView(bytes);
  bytes[0] = 0x42;
  bytes[1] = 0x4d;
  header.setUint32(2, bytes.length, Endian.little);
  header.setUint32(10, 54, Endian.little);
  header.setUint32(14, 40, Endian.little);
  header.setUint32(18, width, Endian.little);
  header.setUint32(22, height, Endian.little);
  header.setUint16(26, 1, Endian.little);
  header.setUint16(28, 24, Endian.little);
  header.setUint32(34, stride * height, Endian.little);
  final random = Random(2026);
  for (var i = 54; i < bytes.length; i++) {
    bytes[i] = noise ? random.nextInt(256) : 128;
  }
  return bytes;
}
