import '../model/chat_models.dart';

typedef HistoryTurns = Map<String, Map<String, ShellChatTurn>>;

class ChatHistoryBudget {
  static const visibleTurnLimit = 25;
  static const backgroundTurnLimit = 5;
  static const backgroundBytes = 1024 * 1024;
  static const prefetchTurnBytes = 1024 * 1024;
  static const sharedBytes = 8 * 1024 * 1024;

  final _weights = Expando<int>();
  bool viewportOverBudget = false;

  void record(ShellChatTurn turn, int weight) => _weights[turn] = weight;

  // Estimate payload cost without encoding JSON, materializing lazy output, or
  // decoding attachments. This is an eviction weight, not a process RSS limit.
  static int estimate(List<Object?> events) => 512 + _estimateValue(events);

  static int _estimateValue(Object? value) {
    switch (value) {
      case final String text:
        return 32 + 2 * text.length;
      case final List items:
        return 64 +
            items.fold<int>(0, (sum, item) => sum + 16 + _estimateValue(item));
      case final Map fields:
        var bytes = 64;
        for (final entry in fields.entries) {
          bytes += 32 + _estimateValue(entry.key) + _estimateValue(entry.value);
        }
        if (fields case {'type': 'image', 'data': final String encoded}) {
          bytes += encoded.length * 3 ~/ 4;
        }
        return bytes;
      default:
        return 16;
    }
  }

  HistoryTurns trim(
    HistoryTurns history, {
    required bool Function(String) isVisible,
    required Map<String, Set<String>> viewport,
  }) {
    final changes = <String, Map<String, ShellChatTurn>>{};
    final candidates = <(String, String, int)>[];
    var total = 0;
    var pinnedBytes = 0;
    viewportOverBudget = false;
    for (final visible in [false, true]) {
      for (final session in history.entries) {
        final id = session.key;
        if (isVisible(id) != visible) continue;
        final pinned = visible
            ? viewport[id] ?? const <String>{}
            : const <String>{};
        final limit = visible ? visibleTurnLimit : backgroundTurnLimit;
        final keep = <String>{};
        var bytes = 0;
        // Keep the screen first, then the most recently fetched offscreen rows.
        final recent = session.value.entries.toList().reversed;
        for (final entry in recent) {
          final weight = _weights[entry.value] ?? 512;
          if (pinned.contains(entry.key)) {
            keep.add(entry.key);
            pinnedBytes += weight;
            bytes += weight;
          }
        }
        if (keep.length > limit) viewportOverBudget = true;
        for (final entry in recent) {
          if (pinned.contains(entry.key)) continue;
          final weight = _weights[entry.value] ?? 512;
          if (keep.length >= limit ||
              bytes + weight > (visible ? sharedBytes : backgroundBytes)) {
            continue;
          }
          keep.add(entry.key);
          bytes += weight;
        }
        total += bytes;
        for (final entry in session.value.entries) {
          if (keep.contains(entry.key) && !pinned.contains(entry.key)) {
            candidates.add((id, entry.key, _weights[entry.value] ?? 512));
          }
        }
        if (keep.length != session.value.length) {
          changes[id] = {
            for (final entry in session.value.entries)
              if (keep.contains(entry.key)) entry.key: entry.value,
          };
        }
      }
    }

    // Background first, then older history windows from visible panes.
    for (final (session, turn, weight) in candidates) {
      if (total <= sharedBytes) break;
      (changes[session] ??= {...history[session]!}).remove(turn);
      total -= weight;
    }
    viewportOverBudget |= pinnedBytes > sharedBytes;
    if (changes.isEmpty) return history;
    final result = {...history};
    for (final entry in changes.entries) {
      if (entry.value.isEmpty) {
        result.remove(entry.key);
      } else {
        result[entry.key] = Map.unmodifiable(entry.value);
      }
    }
    return result;
  }
}
