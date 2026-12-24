import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app_shell/toast.dart';
import '../../daemon/daemon_connection.dart';
import '../../l10n/dwo_l10n.dart';
import '../../storage/app_paths.dart';
import '../../storage/dwo_storage.dart';
import '../../storage/storage_providers.dart';
import '../shell/state/chat_runtime.dart';
import 'book.dart';
import 'tools.dart';

typedef SessionStats = ({
  int tasks,
  int done,
  int terminals,
  int agents,
  bool running,
});

SessionStats sessionStats(AcpSessionView? session) {
  final entries = session?.plan?['entries'];
  final tasks = entries is List ? entries.whereType<Map>() : const <Map>[];
  return (
    tasks: tasks.length,
    done: tasks.where((e) => e['status'] == 'completed').length,
    terminals:
        session?.terminals.values.where((e) => e.exitStatus == null).length ??
        0,
    agents: session?.subagents.length ?? 0,
    running: session?.isRunning ?? false,
  );
}

UiValues uiSources(SessionStats stats) => {
  'dwoTasks': stats.tasks,
  'dwoCompleted': stats.done,
  'dwoTerminals': stats.terminals,
  'dwoAgents': stats.agents,
  'dwoRunning': stats.running,
};

String? _identity(DaemonConnection? connection) {
  final p = connection?.profile;
  return p == null
      ? null
      : '${p.id}|${p.pairingHostId ?? p.endpoint ?? 'local'}';
}

final openUiBookProvider = Provider.family<OpenUiBook, String>((ref, id) {
  final host = ref.watch(daemonConnectionProvider.select(_identity));
  final hash = sha256.convert(utf8.encode(jsonEncode([host, id]))).toString();
  final storage = ref.watch(storageProvider);
  // Keep UI payloads out of the shared preferences file. Paired LAN and
  // public connections share the same host key as the session workspace.
  final paths = AppPaths.current;
  final disk = host != null && paths != null && storage is JsonFileStorage;
  DaemonConnection? current() {
    if (!ref.mounted) return null;
    final connection = ref.read(daemonConnectionProvider);
    return _identity(connection) == host ? connection : null;
  }

  final tools = OpenUiTools(
    id,
    () => ref.mounted ? ref.read(acpSessionProvider(id)) : null,
    current,
  );
  final book = OpenUiBook(
    sessionId: id,
    directory: () => ref.mounted
        ? ref.read(acpSessionProvider(id))?.info['cwd'] as String?
        : null,
    remote: current()?.profile.isLocal == false,
    readTool: tools.query,
    writeTool: tools.mutate,
    openLink: openUiLink,
    key: 'openui.v1.$hash',
    storage: disk
        ? JsonFileStorage(File('${paths.clientPath}/openui/$hash.json'))
        : storage,
    sources: uiSources(sessionStats(null)),
    notify: (text) {
      if (ref.mounted) {
        ref.read(toastProvider.notifier).show(DwoL10n.translate(text));
      }
    },
    send: (text) async {
      if (!ref.mounted ||
          _identity(ref.read(daemonConnectionProvider)) != host) {
        throw StateError('Genui connection changed');
      }
      await ref.read(chatRuntimeProvider.notifier).send(id, text);
    },
  );
  ref.onDispose(book.dispose);
  if (host != null) {
    ref.onResume(() {
      if (ref.mounted && !book.syncing) unawaited(book.reload());
    });
    ref.listen(daemonConnectionProvider, (_, connection) {
      if (connection == null ||
          _identity(connection) != host ||
          !connection.supports('session.openui.list') ||
          !connection.supports('session.openui.update')) {
        unawaited(book.connect(null));
        return;
      }
      unawaited(
        book.connect(
          (method, params) {
            if (current() != connection) {
              throw StateError('Genui connection changed');
            }
            return connection.rpc.call(
              method,
              params: {'sessionId': id, ...params},
            );
          },
          pages:
              connection.supports('session.genui.list') &&
              connection.supports('session.genui.manage'),
        ),
      );
    }, fireImmediately: true);
    ref.listen(daemonEventsProvider, (_, next) {
      next.whenData((event) {
        if (current() == null) return;
        if (event.name == 'session.resync' ||
            ((event.name == 'session.openui.changed' ||
                    event.name == 'session.genui.changed') &&
                event.params['sessionId'] == id)) {
          book.invalidate(event.params);
        }
      });
    });
  }
  return book;
});

// Live data is subscribed only while the session has a visible renderer.
// The prompt path can read the outbox without subscribing to its own runtime.
final liveUiBookProvider = Provider.autoDispose.family<OpenUiBook, String>((
  ref,
  id,
) {
  final book = ref.watch(openUiBookProvider(id));
  ref.listen(
    acpSessionProvider(id).select(
      (s) => (
        sessionStats(s),
        s?.state,
        s?.usage,
        s?.plan,
        s?.subagents,
        s?.terminals,
      ),
    ),
    (previous, next) {
      book.refresh(uiSources(next.$1), invalidateSession: true);
      // Reconcile newly completed messages even when the inline answer
      // is outside the virtualized chat viewport.
      if (previous?.$1.running == true && !next.$1.running) {
        unawaited(book.reload());
      }
    },
    fireImmediately: true,
  );
  return book;
});
