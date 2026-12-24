import 'package:markdown/markdown.dart' as md;

import '../model/chat_models.dart';

/// The process is time-based. Changes and deliverables belong to the entire
/// prompt, even when an agent never writes a plan.
class TrajectorySection {
  TrajectorySection({
    required this.id,
    required this.prompt,
    required this.isSteer,
    required this.startedAtMs,
  });

  final String id;
  final String prompt;
  final bool isSteer;
  final int? startedAtMs;
  final blocks = <ShellChatBlock>[];
  final slices = <TrajectorySlice>[];
  final artifacts = <String>[];

  bool matches(String query) {
    bool contains(String? value) =>
        value?.toLowerCase().contains(query) ?? false;
    if (contains(prompt) || artifacts.any(contains)) return true;
    for (final block in blocks.whereType<ShellChatToolGroup>()) {
      if (block.tools.whereType<ShellChatEdit>().any(
        (edit) => contains(edit.path),
      )) {
        return true;
      }
    }
    for (final slice in slices) {
      for (final tool in slice.steps) {
        if (tool is ShellChatParagraph && contains(tool.text)) return true;
        if (tool is ShellChatThink && contains(tool.body)) return true;
        if (tool is ShellChatRun &&
            (contains(tool.summary) || contains(tool.command))) {
          return true;
        }
        if (tool is ShellChatTerminalRef &&
            (contains(tool.summary) ||
                contains(tool.command) ||
                contains(tool.verb))) {
          return true;
        }
      }
      for (final thread in slice.threads.values) {
        if (thread.any(
          (message) => contains(message.title) || contains(message.text),
        )) {
          return true;
        }
      }
    }
    return false;
  }
}

class TrajectorySlice {
  TrajectorySlice(this.startedAtMs);
  final int? startedAtMs;
  final steps = <ShellChatStep>[];
  final threads = <String, List<ShellChatSessionMessage>>{};
}

const _intervalMs = 5 * Duration.millisecondsPerMinute;

typedef _Anchor = ({int turn, int section, int? time, String? round});
typedef _Delivery = ({_Anchor anchor, ShellChatSessionMessage message});

/// Index only collaboration messages. Terminals, edits and artifacts remain
/// local to their original turn and are projected lazily as rows come on screen.
class TrajectoryThreads {
  final _deliveries = <int, List<_Delivery>>{};
  final _details = <int, Set<int>>{};

  Iterable<int> sources(int turn) => _details[turn] ?? const <int>{};

  Iterable<ShellChatSessionMessage> messagesFor(int turn) =>
      (_deliveries[turn] ?? const <_Delivery>[]).map((event) => event.message);

  TrajectoryThreads(List<ShellChatTurn> turns) {
    final pending = <String, _Anchor>{};
    final rounds = <(String, String), _Anchor>{};
    final answered = <(String, String?), String>{};

    void add(int index, int section, ShellChatSessionMessage message) {
      if (message.kind == ShellSessionMessageKind.completed) return;
      final id = message.sessionId;
      final round = message.roundId;
      final sent = message.direction == ShellSessionMessageDirection.sent;
      final isReply = !sent && (message.isSubagent || message.isReply);
      final here = (
        turn: index,
        section: section,
        time: message.recordedAtMs,
        round: round,
      );
      var anchor = here;
      if (id.isNotEmpty && sent) {
        pending[id] = here;
        if (round != null) rounds[(id, round)] = here;
        answered.remove((id, round));
        answered.remove((id, null));
      } else if (id.isNotEmpty && isReply) {
        // An explicit A2A round wins over a newer, unrelated send to that peer.
        // For a subagent, use the latest instruction before its final reply.
        final latest = pending[id];
        final origin = round == null
            ? latest
            : rounds[(id, round)] ?? (latest?.round == null ? latest : null);
        if (origin != null) anchor = origin;
        if (message.isReply ||
            message.text.isEmpty ||
            message.text.endsWith('…') ||
            (origin != null && origin.turn != index)) {
          (_details[anchor.turn] ??= {}).add(index);
        }
        if (message.text.trim().isEmpty) return;
        // The same final answer may be observed via wait, check and a relay.
        if (answered[(id, round)] == message.text) return;
        answered[(id, round)] = message.text;
        if (origin == latest) pending.remove(id);
      }
      if (message.text.trim().isEmpty) return;
      (_deliveries[anchor.turn] ??= []).add((anchor: anchor, message: message));
    }

    for (final (index, turn) in turns.indexed) {
      var section = 0;
      for (final block in turn.blocks) {
        if (block is ShellChatUserMessage && block.labelSource == null) {
          section++;
        } else if (block is ShellChatSessionMessage) {
          add(index, section, block);
        } else if (block is ShellChatToolGroup) {
          for (final tool in block.tools) {
            if (tool is ShellChatSessionMessageTool) {
              add(index, section, tool.message);
              if (tool.reply case final reply?) add(index, section, reply);
            } else if (tool is ShellChatActivity) {
              for (final reply in tool.replies) {
                add(index, section, reply);
              }
            }
          }
        }
      }
    }
  }
}

String trajectoryTurnId(ShellChatTurn turn, int index) =>
    turn.id ?? turn.questionId ?? 'turn-$index';

List<TrajectorySection> trajectorySections(
  ShellChatTurn turn, {
  int? indexedStart,
  int index = 0,
  TrajectoryThreads? threads,
  bool includeEdits = false,
}) {
  final turnKey = trajectoryTurnId(turn, index);
  var current = TrajectorySection(
    id: turnKey,
    prompt: turn.question ?? '',
    isSteer: false,
    startedAtMs: turn.startedAtMs ?? indexedStart,
  );
  final sections = [current];
  final runIds = <String>{};
  for (final block in turn.blocks) {
    if (block is ShellChatUserMessage && block.labelSource == null) {
      current = TrajectorySection(
        id: '$turnKey:${block.id}',
        prompt: block.text,
        isSteer: true,
        startedAtMs: block.recordedAtMs,
      );
      sections.add(current);
    } else {
      current.blocks.add(block);
      if (block is ShellChatToolGroup) {
        for (final run in block.tools.whereType<ShellChatRun>()) {
          if (run.terminalId case final id?) runIds.add(id);
        }
      }
    }
  }

  final buckets = {
    for (final section in sections) section: <int, TrajectorySlice>{},
  };
  TrajectorySlice bucket(TrajectorySection section, int? time) {
    // A tool can be placed at its start step, while its asynchronous reply
    // actually arrived after the next steer.
    if (time != null && sections.length > 1) {
      for (final candidate in sections.reversed) {
        if (candidate == section) break;
        final start = candidate.startedAtMs;
        if (start != null && time >= start) {
          section = candidate;
          break;
        }
      }
    }
    final base = section.startedAtMs;
    final offset = base == null || time == null || time < base
        ? 0
        : (time - base) ~/ _intervalMs;
    return buckets[section]!.putIfAbsent(
      offset,
      () => TrajectorySlice(base == null ? null : base + offset * _intervalMs),
    );
  }

  final indexData = threads ?? TrajectoryThreads([turn]);
  for (final event
      in indexData._deliveries[threads == null ? 0 : index] ??
          const <_Delivery>[]) {
    final item = event.message;
    final thread = item.sessionId.isEmpty ? item.title : item.sessionId;
    final slice = bucket(sections[event.anchor.section], event.anchor.time);
    final messages = slice.threads[thread] ??= [];
    // Synchronous subagent calls place the result next to the request in
    // the transcript. Intervening messages still belong before that result.
    var at = messages.length;
    final time = item.recordedAtMs;
    if (time != null) {
      while (at > 0 && (messages[at - 1].recordedAtMs ?? time) > time) {
        at--;
      }
    }
    messages.insert(at, item);
  }

  for (final section in sections) {
    section.artifacts.addAll(chatArtifactPaths(section.blocks));

    // Older transcripts sometimes omit message times. Keep untimed entries
    // with the preceding command instead of moving them to the first marker.
    int? cursor;
    void append(ShellChatStep step) {
      cursor = step.recordedAtMs ?? cursor;
      bucket(section, cursor).steps.add(step);
    }

    for (final block in section.blocks) {
      if (block is ShellChatParagraph) {
        if (block.text.isNotEmpty) append(block);
      } else if (block is ShellChatToolGroup) {
        for (final tool in block.tools) {
          switch (tool) {
            // Only the single-column timeline interleaves edits with commands.
            case ShellChatEdit()
                when includeEdits && !tool.failed && tool.path.isNotEmpty:
              append(tool);
            case ShellChatRun():
              append(tool);
            case ShellChatTerminalRef():
              append(tool);
            case ShellChatThink() when tool.running || tool.hasBody:
              append(tool);
            default:
              break;
          }
        }
      }
    }
  }
  for (final run in turn.backgroundRuns) {
    if (run.terminalId != null && runIds.contains(run.terminalId)) continue;
    bucket(
      run.recordedAtMs == null ? sections.last : sections.first,
      run.recordedAtMs,
    ).steps.add(run);
  }
  for (final section in sections) {
    final map = buckets[section]!;
    for (final key in map.keys.toList()..sort()) {
      section.slices.add(map[key]!);
    }
  }
  return sections;
}

final _deliverable = RegExp(
  r'\.(?:md|markdown|txt|rtf|pdf|docx?|xlsx?|pptx?|odt|ods|odp|csv|tsv|html?|'
  r'jsonl?|ya?ml|toml|xml|sql|log|py|ipynb|dart|[cm]?[jt]sx?|css|scss|rs|'
  r'c|cpp|h|hpp|go|java|kt|swift|sh|ps1|diff|patch|'
  r'png|jpe?g|gif|webp|svg|avif|bmp|mp4|mov|webm|mp3|m4a|wav|ogg|'
  r'zip|7z|rar|tar|tgz|gz|xz)$',
  caseSensitive: false,
);
final _windowsDrive = RegExp(r'^[A-Za-z]:[\\/]');
final _linkSuffix = RegExp(r'(?::\d+(?::\d+)?)?[#?].*$|:\d+(?::\d+)?$');

/// Distinguish bare file names in replies from domain names. The daemon
/// separately enforces which paths belong to the requesting session.
bool isChatDeliverablePath(String path) =>
    _artifactKey(path.trim().replaceFirst(_linkSuffix, '')) != null;

/// Markdown encodes spaces and non-ASCII path components. File URIs are
/// decoded by the host, while plain paths must arrive already decoded.
String chatLinkPath(String href) {
  var path = href.trim().replaceFirst(_linkSuffix, '');
  if (path.startsWith('file:')) return path;
  try {
    path = Uri.decodeComponent(path);
  } on FormatException {
    // A literal percent sign in a file name is valid.
  }
  if (RegExp(r'^/[a-zA-Z]:[\\/]').hasMatch(path)) path = path.substring(1);
  return path;
}

String? _artifactKey(String local) {
  if (!_deliverable.hasMatch(local) ||
      local.startsWith('//') ||
      local.startsWith(r'\\')) {
    return null;
  }
  final uri = Uri.tryParse(local.replaceAll('\\', '/'));
  if (uri == null || uri.host.isNotEmpty) return null;
  if (uri.hasScheme && uri.scheme != 'file' && !_windowsDrive.hasMatch(local)) {
    return null;
  }
  return uri.normalizePath().toString();
}

/// Share the artifact list with mobile without constructing the trajectory's
/// time slices, terminal steps or thread index. Ignore prompts and fenced code.
List<String> chatArtifactPaths(Iterable<ShellChatBlock> blocks) {
  final files = <String, String>{};
  void add(String path) {
    final key = _artifactKey(path);
    if (key != null) files.putIfAbsent(key, () => path);
  }

  void link(String path) {
    if (path.startsWith('data:')) return;
    add(chatLinkPath(path));
  }

  for (final block in blocks) {
    if (block is ShellChatParagraph && block.text.contains('](')) {
      _visitLinks(md.Document().parseLines(block.text.split('\n')), link);
    } else if (block is ShellChatToolGroup) {
      for (final edit in block.tools.whereType<ShellChatEdit>()) {
        if (edit.failed || edit.running) continue;
        if (edit.verb == '新建') {
          add(edit.path.trim());
        } else if (edit.verb == '删除') {
          files.remove(_artifactKey(edit.path.trim()));
        } else if (edit.verb == '移动') {
          final parts = edit.path.split(' → ');
          if (files.remove(_artifactKey(parts.first.trim())) != null) {
            add(parts.last.trim());
          }
        }
      }
    }
  }
  return files.values.toList(growable: false);
}

void _visitLinks(List<md.Node> nodes, void Function(String) emit) {
  for (final node in nodes.whereType<md.Element>()) {
    if (node.tag == 'pre' || node.tag == 'code') continue;
    final link = node.attributes['href'] ?? node.attributes['src'];
    if (link != null) emit(link);
    if (node.children case final children?) _visitLinks(children, emit);
  }
}
