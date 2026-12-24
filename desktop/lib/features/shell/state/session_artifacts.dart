import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../data/chat_trajectory.dart';
import '../model/chat_models.dart';
import 'chat_state.dart';

/// Paths stay in the host's syntax. Only the labels are shortened for display.
class SessionArtifacts {
  SessionArtifacts(this.paths, {this.partial = false});

  final List<String> paths;
  final bool partial;
  late final List<String> labels = _labels(paths);

  static List<String> _labels(List<String> paths) {
    List<String> parts(String path) {
      if (path.startsWith('file:///')) {
        final uri = Uri.tryParse(path);
        if (uri != null && uri.pathSegments.isNotEmpty) return uri.pathSegments;
      }
      return path.replaceAll('\\', '/').split('/');
    }

    final pieces = paths.map(parts).toList(growable: false);
    final labels = [for (final path in pieces) path.last];
    // Only extend names that collide. No local filesystem lookups, even if
    // an Android client is showing paths from a Windows workspace.
    var pending = List.generate(paths.length, (i) => i);
    for (var depth = 2; pending.isNotEmpty; depth++) {
      final counts = <String, int>{};
      for (final i in pending) {
        counts.update(labels[i], (n) => n + 1, ifAbsent: () => 1);
      }
      pending = [
        for (final i in pending)
          if (counts[labels[i]]! > 1 && pieces[i].length >= depth) i,
      ];
      for (final i in pending) {
        labels[i] = pieces[i].sublist(pieces[i].length - depth).join('/');
      }
    }
    return labels;
  }
}

// A completed edit, a new turn, a rewind or the final answer can change
// the list. Streaming text and terminal output must not trigger queries.
Object _artifactRevision(List<ShellChatTurn>? turns) {
  final turn = turns?.lastOrNull;
  if (turn == null) return ();
  final edits = turn.blocks
      .whereType<ShellChatToolGroup>()
      .expand((group) => group.tools.whereType<ShellChatEdit>())
      .where((edit) => !edit.running && !edit.failed);
  return (
    turn.id,
    turn.mergedTurnIds.lastOrNull,
    turn.completed,
    turn.completedAtMs,
    Object.hashAll(edits.map((edit) => (edit.verb, edit.path))),
  );
}

/// Only subscribed while the activity panel is visible. The host queries the
/// entire retained session independently of the chat's pagination window.
final sessionArtifactsProvider = FutureProvider.autoDispose
    .family<SessionArtifacts, String>((ref, id) async {
      final connection = ref.watch(daemonConnectionProvider);
      if (connection == null) return SessionArtifacts(const [], partial: true);
      final conversation = chatForSessionProvider(id);
      if (!connection.supports('session.artifacts')) {
        // Legacy hosts have no index. Replay loaded turns together so that a
        // later delete or move can retire a path from an earlier turn.
        ref.watch(
          conversation.select(
            (turns) => Object.hashAll(
              (turns ?? const <ShellChatTurn>[])
                  .where((turn) => turn.loaded && turn.completed)
                  .map(
                    (turn) => (
                      turn.id,
                      turn.completedAtMs,
                      turn.detailLoaded,
                      turn.mergedTurnIds.lastOrNull,
                      turn.blocks.length,
                    ),
                  ),
            ),
          ),
        );
        final loaded = ref.read(conversation) ?? const <ShellChatTurn>[];
        final blocks = loaded
            .where((turn) => turn.loaded && turn.completed)
            .expand((turn) => turn.blocks);
        return SessionArtifacts(
          chatArtifactPaths(blocks).reversed.toList(),
          partial: true,
        );
      }
      ref.watch(conversation.select(_artifactRevision));
      final paths = await connection.rpc.sessionArtifacts(id);
      return SessionArtifacts(paths);
    }, retry: (_, _) => null);
