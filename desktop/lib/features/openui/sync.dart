part of 'book.dart';

typedef OpenUiCall = Future<UiValues> Function(String method, UiValues params);

// JSON arrays and records compare by value across process boundaries.
bool _same(Object? a, Object? b) {
  if (identical(a, b) || a == b) return true;
  if (a is List && b is List) {
    return a.length == b.length && a.indexed.every((e) => _same(e.$2, b[e.$1]));
  }
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.entries.every(
          (e) => b.containsKey(e.key) && _same(e.value, b[e.key]),
        );
  }
  return false;
}

class _UiSync {
  _UiSync(this.book, this.call, this.supportsPages);
  final bool supportsPages;
  bool listedPages = false;
  final _queuedPages = <String>{};
  final _saving = <String>{};
  final OpenUiBook book;
  final OpenUiCall call;
  bool stopped = false, loading = true;
  Future<void> _tail = Future.value();
  Timer? _save;
  bool _warned = false;
  final _queued = <String?>{};

  void stop() {
    stopped = true;
    _save?.cancel();
  }

  Future<void> _queue(Future<void> Function() fn, {String? error}) {
    _tail = _tail.then((_) async {
      await book.loaded;
      if (stopped) return;
      try {
        await fn();
        _warned = false;
      } catch (_) {
        if (!stopped && (error != null || !_warned)) {
          _warned = true;
          book.notify(error ?? '生成 UI 同步失败，修改已保留在本机');
        }
      } finally {
        if (!stopped) {
          loading = false;
          book._changed();
        }
      }
    });
    return _tail;
  }

  Future<void> pull({String? message}) {
    if (!_queued.add(message)) return _tail;
    return _queue(() async {
      _queued.remove(message);
      if (message == null && supportsPages) await _readPages();
      if (stopped) return;
      final seen = <String>{};
      final previous = book._entries.keys.toSet();
      List? before;
      do {
        final page = await call('session.openui.list', {
          'messageId': ?message,
          'before': ?before,
        });
        if (stopped) return;
        for (final raw in (page['views'] as List).whereType<Map>()) {
          final source = raw['source'] as String;
          final key = raw['messageId'] as String;
          final block = UiBlock(
            '',
            source: source,
            index: raw['blockIndex'] as int,
          );
          final id = block.keyFor(key);
          seen.add(id);
          final entry = book.register(
            block,
            key,
            recordedAtMs: raw['recordedAtMs'] as int?,
          );
          if (entry == null) continue;
          final revision = raw['revision'] as int;
          if (entry.revision < 0 && revision == 0) {
            // Upgrade a local-only draft exactly once. Never overwrite a
            // newer remote edit with a stale, previously synchronized cache.
            entry.dirty.addAll(entry.edits.keys);
            entry.baselineDirty = entry.baseline.isNotEmpty;
            entry.receiptDirty = entry.submitted != null;
          }
          _merge(entry, raw);
        }
        before = page['next'] as List?;
      } while (before != null);
      if (stopped) return;
      // A rewind removes only views from the cut suffix. Never remove an
      // entry discovered by the still-streaming transcript during this read.
      for (final id in previous.difference(seen)) {
        final e = book._entries[id];
        if (e != null &&
            !e.isPage &&
            (message == null || e.messageId == message) &&
            e.revision >= 0) {
          book._entries.remove(id);
        }
      }
      await _flush();
    });
  }

  void _merge(SessionViewEntry e, Map raw) {
    final revision = raw[e.isPage ? 'stateRevision' : 'revision'] as int;
    if (revision < e.revision) return;
    final edits = UiValues.from(raw['overrides'] as Map);
    for (final key in e.dirty) {
      if (e.edits.containsKey(key)) {
        edits[key] = e.edits[key];
      } else {
        edits.remove(key);
      }
    }
    final different = !_same(edits, e.edits);
    if (different) e.edits = edits;
    if (!e.baselineDirty) e.baseline = UiValues.from(raw['baseline'] as Map);
    if (!e.receiptDirty && e.dirty.isEmpty) {
      e.submitted = raw['submitted'] as String?;
      e.submittedValues = (raw['submittedValues'] as Map?)
          ?.cast<String, Object?>();
    }
    e.revision = revision;
    if (different) e.document?.applyOverrides(edits);
    if (e.submitted case final action?) {
      e.document?.restoreSubmission(action, e.submittedValues);
    }
  }

  void schedule(bool debounce) {
    _save?.cancel();
    if (stopped) return;
    _save = Timer(
      debounce ? const Duration(milliseconds: 180) : Duration.zero,
      push,
    );
  }

  Future<void> push() {
    _save?.cancel();
    return _queue(_flush);
  }

  Future<void> _flush() async {
    for (final e in book._entries.values.where((e) => e.pending).toList()) {
      if (e.isPage ? !supportsPages : e.messageId == null) continue;
      // Optimistic concurrency. A stale writer fetches the latest snapshot
      // with the rejection and reapplies only locally dirty keys.
      for (var attempt = 0; attempt < 5; attempt++) {
        if (stopped || book[e.id] != e || !e.pending) break;
        final snapshot = Map.of(e.edits);
        final keys = Set.of(e.dirty);
        final baseline = e.baselineDirty ? e.baseline : null;
        final receipt = e.receiptDirty ? e.submittedValues : null;
        final patch = <String, Object?>{
          if (!e.isPage) ...{
            'messageId': e.messageId,
            'blockIndex': e.blockIndex,
          },
          'expectedRevision': e.revision < 0 ? 0 : e.revision,
          'set': {
            for (final k in keys)
              if (snapshot.containsKey(k)) k: snapshot[k],
          },
          'remove': [
            for (final k in keys)
              if (!snapshot.containsKey(k)) k,
          ],
          'baseline': ?baseline,
          if (receipt != null) ...{
            'submitted': e.submitted,
            'submittedValues': receipt,
          },
        };
        final response = e.isPage
            ? await call('session.genui.manage', {
                'command': {
                  'action': 'edit',
                  'pageId': e.id,
                  'expectedRevision': e.pageRevision,
                  'patch': patch,
                },
              })
            : await call('session.openui.update', {'patch': patch});
        if (stopped || book[e.id] != e) return;
        final raw = e.isPage ? response['page'] as Map : response;
        if (response['applied'] == true) {
          // A newer keystroke or submit while awaiting the RPC is still dirty.
          for (final k in keys) {
            if (snapshot.containsKey(k) == e.edits.containsKey(k) &&
                _same(snapshot[k], e.edits[k])) {
              e.dirty.remove(k);
            }
          }
          if (identical(baseline, e.baseline)) e.baselineDirty = false;
          if (identical(receipt, e.submittedValues)) e.receiptDirty = false;
        } else if (receipt != null && !_same(raw['overrides'], snapshot)) {
          // The submission describes an older form. Don't mark a newly edited
          // form as already answered.
          e.receiptDirty = false;
        }
        if (e.isPage && e.pageRevision != raw['revision']) {
          final next = _acceptPage(raw);
          if (!identical(e, next)) {
            if (next?.pending == true) schedule(false);
            break;
          }
        } else {
          _merge(e, raw);
        }
        if (response['applied'] == true) break;
        if (attempt == 4) throw StateError('Concurrent Genui edits');
      }
    }
  }
}
