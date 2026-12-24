import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../../daemon/daemon_connection.dart';
import 'prompt_image.dart';

typedef TransferProgress = void Function(int received, int? total);

class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

class PreviewTooLarge implements Exception {
  const PreviewTooLarge();
}

class DownloadFailed implements Exception {
  const DownloadFailed(this.message);
  final String message;
}

/// Bind the download to the original authenticated socket and session. A
/// reconnect or a host switch must never redirect the remaining ranges.
class RemoteChatFile {
  const RemoteChatFile(this.host, this.sessionId, this.path);

  final DaemonConnection host;
  final String? sessionId;
  final String path;

  static const _chunk = 512 * 1024;

  Future<String> transfer({
    required FutureOr<void> Function(Uint8List data) write,
    required bool Function() cancelled,
    TransferProgress? progress,
    int? maxBytes,
  }) async {
    final id = sessionId;
    if (id == null || id.isEmpty) {
      throw const DownloadFailed('请重新打开话题后再下载');
    }
    if (!host.supports('workspace.read')) {
      throw const DownloadFailed('当前连接不支持下载，请更新电脑端并使用配对连接');
    }
    void check() {
      if (cancelled()) throw const DownloadCancelled();
    }

    Future<Map<String, Object?>> read(int offset, String? version) {
      check();
      return host.rpc.workspaceRead(
        sessionId: id,
        path: path,
        offset: offset,
        length: _chunk,
        version: version,
      );
    }

    final first = await read(0, null);
    check();
    final size = first['size'];
    final version = first['version'];
    if (size is! int || size < 0 || version is! String || version.isEmpty) {
      throw const FormatException('Invalid file metadata');
    }
    if (maxBytes != null && size > maxBytes) throw const PreviewTooLarge();
    var offset = 0;
    Future<void> accept(Map<String, Object?> part) async {
      check();
      final expected = math.min(_chunk, size - offset);
      final encoded = part['data'];
      if (part['offset'] != offset ||
          part['version'] != version ||
          part['size'] != size ||
          part['eof'] != (offset + expected == size) ||
          encoded is! String ||
          encoded.length != ((expected + 2) ~/ 3) * 4) {
        throw const DownloadFailed('文件已变化或下载不完整，请重试');
      }
      final bytes = base64Decode(encoded);
      if (bytes.length != expected) {
        throw const FormatException('Invalid range');
      }
      await write(bytes);
      offset += bytes.length;
      progress?.call(offset, size);
    }

    await accept(first);
    // At most two outstanding reads. Avoid serial RTTs on relays, but bound
    // memory, cancellation latency and contention with live chat frames.
    while (offset < size) {
      final batch = await Future.wait([
        read(offset, version),
        if (size - offset > _chunk) read(offset + _chunk, version),
      ], eagerError: true);
      for (final part in batch) {
        await accept(part);
      }
    }
    return first['name'] as String;
  }

  Future<Uint8List> preview(bool Function() cancelled) async {
    final buffer = BytesBuilder(copy: false);
    await transfer(
      write: buffer.add,
      cancelled: cancelled,
      maxBytes: 20 * 1024 * 1024,
    );
    return buffer.takeBytes();
  }
}

/// Public URLs are fetched directly by the client. Never attach pairing
/// credentials or ask the daemon to fetch an arbitrary URL.
Future<String?> fetchWebDownload(
  Uri uri,
  File file,
  TransferProgress progress,
  bool Function() cancelled,
) async {
  if (!{'https', 'http'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw const FormatException('Unsupported URL');
  }
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final request = await client.getUrl(uri);
    final response = await request.close().timeout(const Duration(seconds: 20));
    if (response.statusCode != HttpStatus.ok) {
      throw const DownloadFailed('无法下载链接中的文件');
    }
    final length = response.contentLength;
    final known =
        length >= 0 &&
        response.compressionState !=
            HttpClientResponseCompressionState.decompressed;
    final output = await file.open(mode: FileMode.write);
    var received = 0;
    try {
      await for (final bytes in response.timeout(const Duration(seconds: 30))) {
        if (cancelled()) throw const DownloadCancelled();
        await output.writeFrom(bytes);
        received += bytes.length;
        progress(received, known ? length : null);
      }
      if (known && received != length) {
        throw const DownloadFailed('文件已变化或下载不完整，请重试');
      }
    } finally {
      await output.close();
    }
    return response.headers.contentType?.mimeType;
  } finally {
    client.close(force: true);
  }
}

String downloadFileName(String? name, {String? mimeType, Uint8List? bytes}) {
  var base = (name ?? '')
      .split(RegExp(r'[/\\]'))
      .last
      .replaceAll(
        RegExp(r'[\x00-\x1f\x7f<>:"|?*\u202a-\u202e\u2066-\u2069]'),
        '_',
      )
      .trim()
      .replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  final mime =
      (bytes == null ? null : detectPromptImageMime(bytes)) ?? mimeType;
  final ext = switch (mime) {
    'image/svg+xml' => 'svg',
    'image/bmp' => 'bmp',
    'image/png' ||
    'image/jpeg' ||
    'image/webp' ||
    'image/gif' => promptImageExtensionForMime(mime),
    'image/avif' => 'avif',
    'text/plain' => 'txt',
    'application/pdf' => 'pdf',
    'application/json' => 'json',
    _ => null,
  };
  if (base.isEmpty) {
    base = mime?.startsWith('image/') == true ? 'image' : 'download';
  }
  if (RegExp(
    r'^(con|prn|aux|nul|com\d|lpt\d)(\.|$)',
    caseSensitive: false,
  ).hasMatch(base)) {
    base = '_$base';
  }
  if (!base.contains('.') && ext != null) base += '.$ext';
  // Leave room for a native picker to append a duplicate counter.
  if (utf8.encode(base).length > 220) {
    final dot = base.lastIndexOf('.');
    final suffix = dot >= 0 && base.length - dot <= 16
        ? base.substring(dot)
        : '';
    base = String.fromCharCodes(base.runes.take(40)) + suffix;
  }
  return base;
}

String codeFileName(String language) {
  final lang = language.trim().toLowerCase();
  final ext = switch (lang) {
    'javascript' => 'js',
    'typescript' => 'ts',
    'python' => 'py',
    'rust' => 'rs',
    'markdown' => 'md',
    'c++' => 'cpp',
    'c#' => 'cs',
    'shell' || 'bash' || 'zsh' => 'sh',
    'powershell' => 'ps1',
    'kotlin' => 'kt',
    'ruby' => 'rb',
    'plaintext' || 'text' => 'txt',
    'mermaid' => 'mmd',
    _ => RegExp(r'^[a-z][a-z0-9]{0,11}$').hasMatch(lang) ? lang : 'txt',
  };
  return 'snippet.$ext';
}
