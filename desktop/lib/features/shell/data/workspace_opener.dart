import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/dwo_l10n.dart';

/// Opens a session workspace in the OS file browser.
///
/// Daemon paths are canonicalized (`\\?\C:\…`); Explorer does not understand
/// that prefix, so normalize it before handing the path to the OS.
class WorkspaceOpener {
  const WorkspaceOpener();

  Future<void> open(String path) async {
    final local = localPath(path);
    if (local.isEmpty) throw StateError(DwoL10n.translate('工作区路径不可用'));
    if (!await Directory(local).exists()) {
      throw StateError(DwoL10n.translate('工作区不存在'));
    }
    final result = await Process.run(
      Platform.isWindows
          ? 'explorer.exe'
          : Platform.isMacOS
          ? 'open'
          : 'xdg-open',
      [local],
    );
    // explorer.exe commonly exits with 1 even when it opened the folder.
    if (!Platform.isWindows && result.exitCode != 0) {
      throw StateError(DwoL10n.translate('无法打开工作区'));
    }
  }

  /// 在系统文件浏览器里选中 [path]（图片的“打开路径”）。
  Future<void> reveal(String path) async {
    final local = localPath(path);
    if (local.isEmpty) throw StateError(DwoL10n.translate('工作区路径不可用'));
    if (!await File(local).exists()) {
      throw StateError(DwoL10n.translate('文件不存在'));
    }
    final result = await Process.run(
      Platform.isWindows
          ? 'explorer.exe'
          : Platform.isMacOS
          ? 'open'
          : 'xdg-open',
      Platform.isWindows
          ? ['/select,$local']
          : Platform.isMacOS
          ? ['-R', local]
          : [File(local).parent.path],
    );
    // explorer.exe commonly exits with 1 even when it opened the folder.
    if (!Platform.isWindows && result.exitCode != 0) {
      throw StateError(DwoL10n.translate('无法打开文件'));
    }
  }

  /// Display/open form without the Windows canonical prefix.
  static String localPath(String path) {
    var value = path.trim();
    if (value.isEmpty) return value;
    if (value.startsWith('file:')) {
      try {
        value = Uri.parse(value).toFilePath();
      } on FormatException {
        return value;
      }
    }
    final windows = RegExp(r'^(?:[a-zA-Z]:[\\/]|\\\\)').hasMatch(value);
    if (windows) {
      value = value.replaceAll('/', '\\');
      if (value.startsWith('\\\\?\\UNC\\')) {
        return '\\\\${value.substring(8)}';
      }
      if (value.startsWith('\\\\?\\')) return value.substring(4);
    }
    return value;
  }
}

final workspaceOpenerProvider = Provider<WorkspaceOpener>(
  (ref) => const WorkspaceOpener(),
);
