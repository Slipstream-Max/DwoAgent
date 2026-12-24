import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

/// Open edited/read files with the operating system's associated editor.
/// Relative tool paths resolve against the session's directory, never the
/// desktop cwd. Windows canonical `\\?\` prefixes are stripped before building
/// `file:` URIs, and on Windows files with no registered extension handler fall
/// back to revealing the file in Explorer.
class ChatFileOpener {
  const ChatFileOpener();

  /// Only read a local, bounded text file in response to a line click.
  Future<List<String>?> readLines(String path, {String? directory}) async {
    try {
      final uri = resolve(path, directory: directory);
      if (uri == null || uri.scheme != 'file' || uri.host.isNotEmpty) {
        return null;
      }
      final file = File.fromUri(uri);
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size > 4 * 1024 * 1024) {
        return null;
      }
      return await file.readAsLines();
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  Future<bool> open(String path, {String? directory}) async {
    final uri = resolve(path, directory: directory);
    if (uri == null) return false;
    if (uri.scheme == 'file') {
      final localPath = uri.toFilePath(windows: Platform.isWindows);
      final isFile = await File(localPath).exists();
      final isDir = !isFile && await Directory(localPath).exists();
      if (!isFile && !isDir) return false;
      try {
        if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
          return true;
        }
      } catch (_) {
        // Fall through to OS reveal fallback when no default app is bound.
      }
      if (Platform.isWindows) {
        final args = isFile ? ['/select,$localPath'] : [localPath];
        await Process.run('explorer.exe', args);
        return true;
      }
      return false;
    }
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  static Uri? resolve(String path, {String? directory}) {
    final value = path.trim();
    if (value.isEmpty) return null;
    final parsed = Uri.tryParse(value);
    if (parsed?.scheme == 'file') {
      var fileUri = parsed!;
      if (fileUri.hasFragment &&
          RegExp(
            r'^L\d+(?:C\d+)?$',
            caseSensitive: false,
          ).hasMatch(fileUri.fragment)) {
        fileUri = Uri.parse(fileUri.toString().split('#').first);
      }
      final withoutLine = _withoutLineSuffix(fileUri.toString());
      return withoutLine == fileUri.toString()
          ? fileUri
          : Uri.tryParse(withoutLine);
    }

    var localValue = _stripWindowsExtendedPrefix(_withoutLineSuffix(value));
    if (RegExp(r'^/[a-zA-Z]:[\\/]').hasMatch(localValue)) {
      localValue = localValue.substring(1);
    }

    final windows = _isWindowsPath(localValue);
    if (windows || localValue.startsWith('/')) {
      return Uri.file(_decodePath(localValue), windows: windows);
    }
    final localUri = Uri.tryParse(localValue);
    if (localUri?.hasScheme ?? false) return null;
    if (directory == null || directory.trim().isEmpty) return null;
    final cleanDirectory = _stripWindowsExtendedPrefix(directory.trim());
    final relativePath = _decodePath(localUri?.path ?? localValue);
    if (relativePath.isEmpty) return null;
    final windowsDirectory = _isWindowsPath(cleanDirectory);
    return Uri.directory(
      cleanDirectory,
      windows: windowsDirectory,
    ).resolveUri(Uri.file(relativePath, windows: windowsDirectory));
  }

  static String _stripWindowsExtendedPrefix(String path) {
    final normalized = path.replaceAll('/', '\\');
    if (normalized.startsWith(r'\\?\UNC\')) {
      return r'\\' + normalized.substring(8);
    }
    if (normalized.startsWith(r'\\?\')) {
      return normalized.substring(4);
    }
    return path;
  }

  static String _withoutLineSuffix(String path) =>
      RegExp(r'^(.*):\d+(?::\d+)?$').firstMatch(path)?.group(1) ?? path;

  static bool _isWindowsPath(String path) =>
      RegExp(r'^(?:[a-zA-Z]:[\\/]|\\\\)').hasMatch(path);

  static String _decodePath(String path) {
    try {
      return Uri.decodeComponent(path);
    } on FormatException {
      return path;
    }
  }
}

final chatFileOpenerProvider = Provider<ChatFileOpener>(
  (ref) => const ChatFileOpener(),
);
