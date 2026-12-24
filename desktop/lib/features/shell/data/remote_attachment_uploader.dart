import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';

/// Remote uploads and staged pasted images are capped per file. There is
/// deliberately no per-message or per-session quota: a prompt only carries
/// lightweight daemon-side links/URIs.
const remoteAttachmentMaxBytes = 50 * 1024 * 1024;

/// The daemon returns its own chunk size, but never let a server response make
/// the client allocate an unbounded JSON frame.
const _maxChunkBytes = 4 * 1024 * 1024;

class UploadedAttachment {
  const UploadedAttachment({required this.path, required this.uri});

  final String path;
  final String uri;
}

/// Streaming chunked uploader for attachments (both remote files and pasted
/// clipboard images on local/remote connections).
///
/// Never base64s an entire attachment into one JSON frame: reads/slices at most
/// one chunk at a time. [cancelled] is checked between chunks so removing a
/// chip aborts the daemon-side temp file promptly.
class RemoteAttachmentUploader {
  const RemoteAttachmentUploader();

  Future<UploadedAttachment?> upload({
    required DaemonConnection connection,
    required String owner,
    required String path,
    required String name,
    required int size,
    required void Function(double progress) onProgress,
    required bool Function() cancelled,
  }) async {
    final file = await File(path).open();
    try {
      return await _uploadChunks(
        connection: connection,
        owner: owner,
        name: name,
        size: size,
        readChunk: (offset, length) async {
          await file.setPosition(offset);
          final bytes = await file.read(length);
          if (bytes.length != length) {
            throw StateError('file changed while it was being uploaded');
          }
          return bytes;
        },
        onProgress: onProgress,
        cancelled: cancelled,
      );
    } finally {
      await file.close();
    }
  }

  Future<UploadedAttachment?> uploadBytes({
    required DaemonConnection connection,
    required String owner,
    required Uint8List bytes,
    required String name,
    required void Function(double progress) onProgress,
    required bool Function() cancelled,
  }) => _uploadChunks(
    connection: connection,
    owner: owner,
    name: name,
    size: bytes.length,
    readChunk: (offset, length) async =>
        Uint8List.sublistView(bytes, offset, offset + length),
    onProgress: onProgress,
    cancelled: cancelled,
  );

  Future<UploadedAttachment?> _uploadChunks({
    required DaemonConnection connection,
    required String owner,
    required String name,
    required int size,
    required Future<Uint8List> Function(int offset, int length) readChunk,
    required void Function(double progress) onProgress,
    required bool Function() cancelled,
  }) async {
    final rpc = connection.rpc;
    final begin = await rpc.attachmentBegin(
      owner: owner,
      name: name,
      size: size,
    );
    final uploadId = begin['uploadId'] as String?;
    if (uploadId == null || uploadId.isEmpty) {
      throw StateError('daemon did not return an upload id');
    }
    final requestedChunk = (begin['chunkSize'] as num?)?.toInt();
    final chunkSize = math.min(
      requestedChunk == null || requestedChunk <= 0
          ? 512 * 1024
          : requestedChunk,
      _maxChunkBytes,
    );

    try {
      if (cancelled()) {
        await _abort(rpc, uploadId);
        return null;
      }
      var offset = 0;
      while (offset < size) {
        if (cancelled()) {
          await _abort(rpc, uploadId);
          return null;
        }
        final length = math.min(chunkSize, size - offset);
        final chunk = await readChunk(offset, length);
        await rpc.attachmentChunk(
          uploadId: uploadId,
          offset: offset,
          data: base64Encode(chunk),
        );
        offset += chunk.length;
        onProgress(size == 0 ? 1 : offset / size);
      }
      final finished = await rpc.attachmentFinish(uploadId);
      final remotePath = finished['path'] as String?;
      final remoteUri = finished['uri'] as String?;
      if (remotePath == null ||
          remotePath.isEmpty ||
          remoteUri == null ||
          remoteUri.isEmpty) {
        throw StateError('daemon did not return the uploaded path');
      }
      onProgress(1);
      return UploadedAttachment(path: remotePath, uri: remoteUri);
    } catch (_) {
      await _abort(rpc, uploadId);
      rethrow;
    }
  }

  Future<void> _abort(DwoRpcClient rpc, String uploadId) async {
    try {
      await rpc.attachmentAbort(uploadId);
    } catch (_) {
      // The original upload error is the one worth surfacing.
    }
  }
}

final remoteAttachmentUploaderProvider = Provider<RemoteAttachmentUploader>(
  (ref) => const RemoteAttachmentUploader(),
);
