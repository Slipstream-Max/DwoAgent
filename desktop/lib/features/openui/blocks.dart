import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Only assistant paragraphs enter this splitter. Keep the exact Markdown
/// span so a rejected or unfinished program can be displayed verbatim.
class UiBlock {
  const UiBlock(this.raw, {this.source, this.index = 0, this.complete = true});
  final String raw;
  final String? source;
  final int index;
  final bool complete;

  String keyFor(String message) =>
      sha256.convert(utf8.encode(jsonEncode([message, index]))).toString();
}

final _fence = RegExp(r'^( {0,3})(\x60{3,}|~{3,})(.*)$');
final _raw = RegExp(r'^\s*root\s*=\s*(?:Stack|Dashboard|Col)\s*\(');

List<UiBlock>? splitOpenUi(String text, {bool streaming = false}) {
  if (_raw.hasMatch(text)) {
    return [UiBlock(text, source: text.trim(), complete: !streaming)];
  }
  if (!text.toLowerCase().contains('openui')) return null;
  final blocks = <UiBlock>[];
  String? fence;
  int? start;
  var body = 0, offset = 0, consumed = 0, index = 0;
  for (final line in const LineSplitter().convert(text)) {
    final end = offset + line.length;
    final next =
        end +
        (text.startsWith('\r\n', end)
            ? 2
            : end < text.length
            ? 1
            : 0);
    final m = _fence.firstMatch(line);
    if (m != null) {
      final mark = m.group(2)!;
      final info = m.group(3)!.trim();
      if (fence == null) {
        fence = mark;
        if (const {'openui', 'openui-lang'}.contains(info.toLowerCase())) {
          if (offset > consumed) {
            blocks.add(UiBlock(text.substring(consumed, offset)));
          }
          start = offset;
          body = next;
        }
      } else if (mark.startsWith(fence) && info.isEmpty) {
        if (start != null) {
          blocks.add(
            UiBlock(
              text.substring(start, next),
              source: text.substring(body, offset),
              index: index++,
            ),
          );
          consumed = next;
        }
        start = null;
        fence = null;
      }
    }
    offset = next;
  }
  if (start != null) {
    final raw = text.substring(start);
    blocks.add(
      streaming
          ? UiBlock(
              raw,
              source: text.substring(body),
              index: index,
              complete: false,
            )
          : UiBlock(raw),
    );
  } else if (consumed < text.length) {
    blocks.add(UiBlock(text.substring(consumed)));
  }
  return blocks.any((b) => b.source != null) ? blocks : null;
}
