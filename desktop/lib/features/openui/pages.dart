part of 'book.dart';

/// Explicitly saved pages and ordinary chat views share the renderer and
/// transport. Only saved pages belong in the workspace library.
extension SessionPages on OpenUiBook {
  List<SessionViewEntry> get pages =>
      _entries.values.where((e) => e.isPage).toList()
        ..sort((a, b) => b.time.compareTo(a.time));

  SessionViewEntry? savedFor(SessionViewEntry entry) => entry.isPage
      ? entry
      : _entries.values.where((e) => e.originId == entry.id).firstOrNull;

  bool get listedPages => _sync?.listedPages ?? false;
  bool get canSave => _sync?.supportsPages == true;
  bool saving(SessionViewEntry entry) =>
      _sync?._saving.contains(entry.id) ?? false;

  Future<SessionViewEntry?> savePage(SessionViewEntry entry) async {
    final existing = savedFor(entry);
    if (existing != null) return existing;
    final sync = _sync;
    if (sync == null ||
        !sync.supportsPages ||
        entry.messageId == null ||
        _entries[entry.id] != entry ||
        !sync._saving.add(entry.id)) {
      return null;
    }
    _changed();
    try {
      return await sync.manage(entry, {
        'action': 'save',
        'messageId': entry.messageId,
        'blockIndex': entry.blockIndex,
        'title': String.fromCharCodes(entry.title.runes.take(120)),
      });
    } finally {
      sync._saving.remove(entry.id);
      _changed();
    }
  }

  Future<bool> renamePage(SessionViewEntry page, String title) async {
    final name = title.trim();
    if (!page.isPage || name.isEmpty || name.runes.length > 120) return false;
    return await _sync?.manage(page, {
          'action': 'rename',
          'pageId': page.id,
          'expectedRevision': page.pageRevision,
          'title': name,
        }) !=
        null;
  }

  Future<bool> deletePage(SessionViewEntry page) async {
    if (!page.isPage) return false;
    return await _sync?.manage(page, {
          'action': 'delete',
          'pageId': page.id,
          'expectedRevision': page.pageRevision,
        }) !=
        null;
  }
}

extension _PageSync on _UiSync {
  Future<SessionViewEntry?> manage(
    SessionViewEntry entry,
    UiValues command,
  ) async {
    if (!supportsPages) return null;
    SessionViewEntry? result;
    await _queue(
      () async {
        if (book[entry.id] != entry) return;
        // Save the actual overrides present at the time of the click, even
        // while the text field's debounce timer is still pending.
        if (command['action'] == 'save' && entry.pending) await _flush();
        if (stopped || book[entry.id] != entry) return;
        final response = await call('session.genui.manage', {
          'command': command,
        });
        if (stopped) return;
        if (response['deleted'] == true) {
          result = book._entries.remove(entry.id);
        } else {
          final page = _acceptPage(response['page'] as Map);
          if (response['applied'] == true) {
            result = page;
          } else {
            book.notify('页面已更新，请重新操作');
          }
        }
        book._changed(immediate: true);
      },
      error: switch (command['action']) {
        'delete' => '删除页面失败',
        'rename' => '重命名页面失败',
        _ => '保存页面失败',
      },
    );
    return result;
  }

  Future<void> pullPage(String id) {
    if (!supportsPages || !_queuedPages.add(id)) return _tail;
    return _queue(() async {
      _queuedPages.remove(id);
      await _readPages(id);
    });
  }

  Future<void> _readPages([String? id]) async {
    final missing = {
      for (final entry in book._entries.values)
        if (entry.isPage && (id == null || id == entry.id)) entry.id,
    };
    int? before;
    do {
      final result = await call('session.genui.list', {
        'pageId': ?id,
        'before': ?before,
      });
      if (stopped) return;
      for (final raw in (result['pages'] as List).whereType<Map>()) {
        missing.remove(raw['pageId']);
        _acceptPage(raw);
      }
      before = result['next'] as int?;
    } while (before != null && id == null);
    if (id == null) listedPages = true;
    for (final key in missing) {
      book._entries.remove(key);
    }
  }

  SessionViewEntry? _acceptPage(Map raw) {
    final id = raw['pageId'] as String;
    final revision = raw['revision'] as int;
    final source = raw['source'] as String;
    final current = book[id];
    if (current != null && (current.pageRevision ?? 0) > revision) {
      return current;
    }
    final replacing = current == null || current.source != source;
    final invalidEdits = <String>{};
    final invalidBaseline = <String>{};
    final invalidPending = <String>{};
    SessionViewEntry? entry = current;
    if (replacing) {
      // Atomically swap only after a successful parse. Attached renderers
      // release the previous document when they rebuild with the same page ID.
      entry = book._parseEntry(
        id,
        source,
        inspect: (doc) {
          void validate(Map values, Set<String> invalid) {
            for (final key in values.keys.whereType<String>()) {
              if (!doc.acceptsOverride(key, values[key])) invalid.add(key);
            }
          }

          validate(raw['overrides'] as Map, invalidEdits);
          validate(raw['baseline'] as Map, invalidBaseline);
          if (current != null) validate(current.edits, invalidPending);
        },
      );
      if (entry == null) {
        book.notify('无法显示此页面，请检查页面内容');
        return null;
      }
      if (current != null) {
        entry.pauseOnAttach = current.document?.userPaused == true;
        for (final key in current.dirty) {
          if (!entry.defaults.containsKey(key) && !source.contains('\$$key')) {
            continue;
          }
          if (invalidPending.contains(key)) continue;
          // A valid local input wins over an obsolete value from the server.
          invalidEdits.remove(key);
          entry.dirty.add(key);
          if (current.edits.containsKey(key)) {
            entry.edits[key] = current.edits[key];
          }
        }
      }
    }
    if (entry == null) return null;
    entry.title = raw['title'] as String;
    entry.time = raw['updatedAtMs'] as int;
    entry.pageRevision = revision;
    if (raw['originMessageId'] case final String message) {
      entry.originId = UiBlock(
        '',
        index: raw['originBlockIndex'] as int,
      ).keyFor(message);
    }
    _merge(entry, raw);
    for (final key in invalidEdits) {
      entry.edits.remove(key);
      entry.dirty.add(key);
    }
    for (final key in invalidBaseline) {
      entry.baseline.remove(key);
      entry.baselineDirty = true;
    }
    book._entries[id] = entry;
    if (entry.pending) schedule(false);
    return entry;
  }
}
