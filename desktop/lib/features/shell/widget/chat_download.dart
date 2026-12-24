import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../data/chat_file_opener.dart';
import '../data/chat_file_transfer.dart';
import '../data/save_downloaded_file.dart';
import '../state/composer_state.dart';
import '../state/shell_controller.dart';

/// Capture the pane's session before pushing a dialog on the root navigator.
/// Never resolve a relative host path against the receiving device's cwd.
RemoteChatFile? remoteChatFile(
  BuildContext context,
  String source, {
  String? sessionId,
}) {
  final scope = ProviderScope.containerOf(context, listen: false);
  final host = scope.read(daemonConnectionProvider);
  if (host == null || host.profile.isLocal) return null;
  if (sessionId == null) {
    final target = scope.read(composerTargetTabProvider);
    final shell = scope.read(shellControllerProvider);
    final tab = shell.tabs.where((tab) => tab.id == target).firstOrNull;
    sessionId = tab?.sessionId ?? shell.activeTab?.sessionId;
  }
  return RemoteChatFile(host, sessionId, source);
}

Future<void> downloadChatFile(
  BuildContext context,
  WidgetRef ref,
  String path, {
  String? directory,
  String? sessionId,
}) async {
  if (ref.read(daemonConnectionProvider) == null) {
    showDwoToast(context, context.tr('请先连接电脑'), isError: true);
    return;
  }
  await saveChatContent(
    context,
    source: path,
    directory: directory,
    remote: remoteChatFile(context, path, sessionId: sessionId),
  );
}

String _errorLabel(Object error) {
  if (error is DownloadFailed) return error.message;
  if (error is DwoRpcException) {
    return switch (error.code) {
      'permission_denied' => '只能下载当前话题的工作区文件和附件',
      'not_found' => '文件不存在或已移动',
      'conflict' => '文件已变化或下载不完整，请重试',
      _ => '无法下载文件，请检查文件和连接',
    };
  }
  if (error is FileSystemException) return '无法读写文件，请检查权限和剩余空间';
  return '无法下载文件，请检查文件和连接';
}

typedef _Prepare = Future<String> Function(
  File file,
  TransferProgress progress,
  bool Function() cancelled,
);

/// All destinations are chosen on the receiving device. Only complete,
/// validated files ever reach the system's save picker.
Future<void> saveChatContent(
  BuildContext context, {
  String? source,
  String? directory,
  String? name,
  String? mimeType,
  Uint8List? bytes,
  RemoteChatFile? remote,
}) async {
  final raw = source?.trim() ?? '';
  final uri = Uri.tryParse(raw);
  final web = uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
  final inline = bytes != null || uri?.scheme == 'data';
  final hint = name != null && name.isNotEmpty
      ? name
      : uri?.scheme == 'data'
      ? null
      : uri?.pathSegments.lastOrNull ?? raw;
  final label = downloadFileName(hint, mimeType: mimeType, bytes: bytes);

  Future<String> prepare(
    File file,
    TransferProgress progress,
    bool Function() cancelled,
  ) async {
    if (inline) {
      final data = bytes == null ? uri!.data : null;
      final value = bytes ?? data!.contentAsBytes();
      mimeType ??= data?.mimeType;
      await file.writeAsBytes(value);
      return downloadFileName(hint, mimeType: mimeType, bytes: value);
    }
    if (remote != null) {
      final output = await file.open(mode: FileMode.write);
      try {
        final actual = await remote.transfer(
          write: (chunk) async {
            await output.writeFrom(chunk);
          },
          cancelled: cancelled,
          progress: progress,
        );
        return downloadFileName(
          name?.isNotEmpty == true ? name : actual,
          mimeType: mimeType,
        );
      } finally {
        await output.close();
      }
    }
    if (web) {
      final type = await fetchWebDownload(uri, file, progress, cancelled);
      mimeType ??= type;
      return downloadFileName(hint, mimeType: mimeType);
    }
    final local = ChatFileOpener.resolve(raw, directory: directory);
    if (local == null ||
        local.host.isNotEmpty ||
        ProviderScope.containerOf(
              context,
              listen: false,
            ).read(daemonConnectionProvider)?.profile.isLocal !=
            true) {
      throw const DownloadFailed('请先连接电脑');
    }
    await File.fromUri(local).copy(file.path);
    return label;
  }

  try {
    final saved = inline || (!web && remote == null)
        ? await _export(
            prepare,
            () => mimeType,
            (_, _) {},
            () => !context.mounted,
          )
        : await showDwoDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _DownloadDialog(
              name: label,
              prepare: prepare,
              mime: () => mimeType,
            ),
          );
    if (context.mounted && saved == true) {
      showDwoToast(context, context.tr('文件已保存'));
    }
  } catch (error) {
    if (context.mounted) {
      showDwoToast(context, context.tr(_errorLabel(error)), isError: true);
    }
  }
}

Future<bool> _export(
  _Prepare prepare,
  String? Function() mime,
  TransferProgress progress,
  bool Function() cancelled, {
  VoidCallback? onReady,
}) async {
  final base = Platform.isAndroid || Platform.isIOS
      ? await getTemporaryDirectory()
      : Directory.systemTemp;
  final dir = await base.createTemp('dwo-download-');
  final file = File('${dir.path}${Platform.pathSeparator}payload');
  try {
    if (cancelled()) return false;
    final name = await prepare(file, progress, cancelled);
    if (cancelled()) return false;
    onReady?.call();
    return await saveDownloadedFile(file, name, mimeType: mime());
  } finally {
    try {
      if (await file.exists()) await file.delete();
      await dir.delete();
    } on FileSystemException {
      // A platform picker may still hold a handle in the OS temp directory.
    }
  }
}

class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({
    required this.name,
    required this.prepare,
    required this.mime,
  });
  final String name;
  final _Prepare prepare;
  final String? Function() mime;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  int _received = 0;
  int? _total;
  bool _saving = false;
  bool _cancelled = false;
  String? _error;
  final _updates = Stopwatch()..start();

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    try {
      final result = await _export(
        widget.prepare,
        widget.mime,
        (value, total) {
          if (!mounted ||
              _cancelled ||
              (_updates.elapsedMilliseconds < 80 && value != total)) {
            return;
          }
          _updates.reset();
          setState(() {
            _received = value;
            _total = total;
          });
        },
        () => _cancelled || !mounted,
        onReady: () => setState(() => _saving = true),
      );
      if (mounted && !_cancelled) Navigator.of(context).pop(result);
    } catch (error) {
      if (mounted && !_cancelled) {
        setState(() {
          _saving = false;
          _error = _errorLabel(error);
        });
      }
    }
  }

  void _cancel() {
    if (_saving || _cancelled) return;
    _cancelled = true;
    Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    final total = _total;
    final progress = total == null || total == 0 ? null : _received / total;
    return PopScope(
      canPop: !_saving,
      onPopInvokedWithResult: (popped, _) {
        if (popped) _cancelled = true;
      },
      child: DwoDialogShell(
        title: context.tr(
          _error != null
              ? '下载失败'
              : _saving
              ? '正在保存…'
              : '正在下载…',
        ),
        onClose: _cancel,
        children: [
          Text(
            widget.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: DwoText.body.copyWith(color: context.dwo.textPrimary),
          ),
          if (_error != null)
            Text(
              context.tr(_error!),
              style: DwoText.body.copyWith(color: context.dwo.textSecondary),
            )
          else
            Row(
              children: [
                Expanded(
                  child: LinearProgressIndicator(
                    value: _saving ? 1 : progress,
                    color: context.dwo.accent,
                    backgroundColor: context.dwo.borderSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                if (progress != null) ...[
                  const SizedBox(width: 12),
                  Text(
                    '${(progress * 100).round()}%',
                    style: DwoText.body.copyWith(
                      color: context.dwo.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }
}
