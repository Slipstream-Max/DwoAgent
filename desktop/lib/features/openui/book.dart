import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

import '../../storage/dwo_storage.dart';
import '../../l10n/dwo_l10n.dart';
import 'blocks.dart';
import 'document.dart';

part 'sync.dart';
part 'pages.dart';

typedef UiValues = Map<String, Object?>;
const uiMessagePrefix = '[Dwo/Genui] ';
const _previousPrefix = '[Dwo/OpenUI] ';

/// Retain the exact wire text for edits, copy and search. Show values under
/// their original field labels when displaying a complete client event.
String openUiReceipt(String text, String Function(String) tr) {
  final prefix =
      text.lastIndexOf(_previousPrefix) > text.lastIndexOf(uiMessagePrefix)
      ? _previousPrefix
      : uiMessagePrefix;
  final at = text.lastIndexOf(prefix);
  if (at < 0 || (at > 0 && text[at - 1] != '\n')) return text;
  try {
    final data = jsonDecode(text.substring(at + prefix.length)) as Map;
    final submit = data['event'] == 'submit';
    if (!submit && data['event'] != 'change') return text;
    final items = submit ? [data] : data['views'] as List;
    if (items.isEmpty) return text;
    final lines = <String>[];
    for (final item in items) {
      final title = item['title'] as String;
      final labels = item['labels'] as Map;
      final fields = item[submit ? 'values' : 'changes'] as Map;
      lines.add('${tr(submit ? '已提交' : '已更新')} · $title');
      for (final e in fields.entries) {
        final value = switch (e.value) {
          true => tr('开'),
          false => tr('关'),
          null || '' => '—',
          final v => '$v',
        };
        lines.add('${labels[e.key] ?? e.key}　$value');
      }
    }
    return text.substring(0, at) + lines.join('\n');
  } catch (_) {
    return text;
  }
}

class SessionViewEntry {
  SessionViewEntry(this.id, this.source, this.title, this.time);
  final String id, source;
  String title;
  int time;
  // The definition revision and the user's state revision are independent.
  int? pageRevision;
  bool get isPage => pageRevision != null;
  String? originId;
  String? messageId;
  int blockIndex = 0;
  int revision = -1;
  final dirty = <String>{};
  bool baselineDirty = false, receiptDirty = false;
  bool get pending => dirty.isNotEmpty || baselineDirty || receiptDirty;
  UiValues edits = {}, baseline = {}, defaults = {};
  Map<String, String> labels = {};
  String? submitted;
  UiValues? submittedValues;
  bool form = false;
  bool pauseOnAttach = false;
  OpenUiDocument? document;
  int clients = 0;
  bool inFlight = false;

  Object? _value(UiValues fields, String key) =>
      fields.containsKey(key) ? fields[key] : defaults[key];
  UiValues get changes => form
      ? {}
      : {
          for (final key in {...baseline.keys, ...edits.keys})
            if (!key.contains(':') &&
                !_same(_value(baseline, key), _value(edits, key)))
              key: _value(edits, key),
        };
  UiValues toJson() => {
    'id': id,
    'source': source,
    'title': title,
    'time': time,
    'pageRevision': ?pageRevision,
    'originId': ?originId,
    if (messageId != null) 'messageId': messageId,
    'blockIndex': blockIndex,
    'revision': revision,
    if (dirty.isNotEmpty) 'dirty': dirty.toList(),
    if (baselineDirty) 'baselineDirty': true,
    if (receiptDirty) 'receiptDirty': true,
    'edits': edits,
    'baseline': baseline,
    'defaults': defaults,
    'labels': labels,
    'form': form,
    'submitted': submitted,
    if (submittedValues != null) 'submittedValues': submittedValues,
  };
  factory SessionViewEntry.fromJson(Map raw) =>
      SessionViewEntry(
          raw['id'] as String,
          raw['source'] as String,
          raw['title'] as String,
          raw['time'] as int,
        )
        ..pageRevision = raw['pageRevision'] as int?
        ..originId = raw['originId'] as String?
        ..messageId = raw['messageId'] as String?
        ..blockIndex = raw['blockIndex'] as int? ?? 0
        ..revision = raw['revision'] as int? ?? -1
        ..dirty.addAll((raw['dirty'] as List? ?? []).whereType<String>())
        ..baselineDirty = raw['baselineDirty'] == true
        ..receiptDirty = raw['receiptDirty'] == true
        ..edits = Map.from(raw['edits'] as Map)
        ..baseline = Map.from(raw['baseline'] as Map)
        ..defaults = Map.from(raw['defaults'] as Map? ?? const {})
        ..labels = Map.from(raw['labels'] as Map? ?? const {})
        ..form = raw['form'] == true
        ..submitted = raw['submitted'] as String?
        ..submittedValues = (raw['submittedValues'] as Map?)
            ?.cast<String, Object?>();
}

/// One catalog per host and owning session. Inline views use the original
/// message, saved pages their latest definition. Only mounted views run.
class OpenUiBook extends ChangeNotifier {
  OpenUiBook({
    required this.storage,
    required this.key,
    required this.send,
    required this.notify,
    required this.sources,
    this.sessionId,
    this.directory,
    this.remote = false,
    this.readTool,
    this.writeTool,
    this.openLink,
  }) {
    loaded = _load();
  }
  final String? sessionId;
  final String? Function()? directory;
  final bool remote;
  final ui.OpenUIToolProvider? readTool, writeTool;
  final Future<void> Function(String url)? openLink;
  final DwoStorage storage;
  final String key;
  final Future<void> Function(String) send;
  final ValueChanged<String> notify;
  UiValues sources;
  late final Future<void> loaded;
  bool ready = false, _closed = false, _notifying = false;
  final _entries = <String, SessionViewEntry>{};
  Timer? _save;
  _UiSync? _sync;
  bool get syncing => _sync?.loading ?? false;

  // One queue per host/session across every rendered copy.
  Future<void> connect(OpenUiCall? call, {bool pages = false}) async {
    _sync?.stop();
    _sync = call == null ? null : _UiSync(this, call, pages);
    await _sync?.pull();
  }

  Future<void> reload({String? message}) async => _sync?.pull(message: message);
  Future<void> syncNow() async => _sync?.push();
  void invalidate(Map<String, Object?> data) {
    if (data['pageId'] case final String pageId) {
      final page = _entries[pageId];
      if (data['deleted'] != true &&
          page != null &&
          page.pageRevision == data['revision'] &&
          (data['stateRevision'] == null ||
              page.revision == data['stateRevision'])) {
        return;
      }
      unawaited(_sync?.pullPage(pageId));
      return;
    }
    final message = data['messageId'] as String?;
    final block = data['blockIndex'] as int?;
    if (message != null && block != null) {
      final id = UiBlock('', index: block).keyFor(message);
      final entry = _entries[id];
      if (entry != null &&
          data['revision'] is int &&
          entry.revision >= (data['revision'] as int)) {
        return;
      }
    }
    unawaited(reload(message: message));
  }

  List<SessionViewEntry> get entries =>
      _entries.values.toList()..sort((a, b) => b.time.compareTo(a.time));
  SessionViewEntry? operator [](String id) => _entries[id];

  Future<void> _load() async {
    try {
      final rows = await storage.read(key);
      if (rows is List) {
        for (final row in rows.whereType<Map>()) {
          try {
            final entry = SessionViewEntry.fromJson(row);
            if (!entry.isPage && entry.title == 'OpenUI') {
              entry.title = DwoL10n.translate('生成 UI');
            }
            _entries[entry.id] = entry;
          } catch (_) {
            /* An obsolete record must not hide the others. */
          }
        }
      }
    } catch (_) {
      if (!_closed) notify('生成 UI 加载失败');
    } finally {
      ready = true;
      if (!_closed) notifyListeners();
    }
  }

  void _changed({bool immediate = false}) {
    if (_closed) return;
    _save?.cancel();
    _save = Timer(
      immediate ? Duration.zero : const Duration(milliseconds: 160),
      flush,
    );
    if (_notifying) return;
    _notifying = true;
    scheduleMicrotask(() {
      _notifying = false;
      if (!_closed) notifyListeners();
    });
  }

  Future<void> flush() async {
    _save?.cancel();
    _save = null;
    try {
      await storage.write(key, [for (final e in _entries.values) e.toJson()]);
    } catch (e) {
      if (!_closed) notify('生成 UI 保存失败');
    }
  }

  SessionViewEntry? register(
    UiBlock block,
    String message, {
    int? recordedAtMs,
  }) {
    if (!ready || !block.complete || block.source == null || _closed) {
      return null;
    }
    final id = block.keyFor(message);
    final source = block.source!;
    final previous = _entries[id];
    if (previous != null && previous.source == source) {
      previous.messageId = message;
      previous.blockIndex = block.index;
      return previous;
    }
    final entry = _parseEntry(id, source, recordedAtMs: recordedAtMs);
    if (entry == null) return null;
    entry.messageId = message;
    entry.blockIndex = block.index;
    _entries[id] = entry;
    _changed();
    return entry;
  }

  SessionViewEntry? _parseEntry(
    String id,
    String source, {
    int? recordedAtMs,
    void Function(OpenUiDocument)? inspect,
  }) {
    final doc = OpenUiDocument(sources: sources)
      ..push(source)
      ..finish();
    try {
      if (!doc.ready ||
          (doc.root!.nodesOf('children').isEmpty && doc.standard == null)) {
        return null;
      }
      final label = doc.title?.trim().replaceAll(RegExp(r'\s+'), ' ');
      final entry =
          SessionViewEntry(
              id,
              source,
              label == null || label.isEmpty
                  ? DwoL10n.translate('生成 UI')
                  : label,
              recordedAtMs ?? DateTime.now().millisecondsSinceEpoch,
            )
            ..form =
                doc.hasButton ||
                RegExp(r'\bForm\s*\(|@ToAssistant\s*\(').hasMatch(source)
            ..defaults = doc.standard?.defaults ?? doc.values
            ..labels = {
              for (final k in doc.values.keys) k: doc.fieldLabel(k),
              ...?doc.standard?.labels,
            };
      inspect?.call(doc);
      return entry;
    } finally {
      doc.dispose();
    }
  }

  OpenUiDocument attach(SessionViewEntry entry) {
    entry.clients++;
    return entry.document ??= _build(entry);
  }

  OpenUiDocument _build(SessionViewEntry entry) {
    late final OpenUiDocument doc;
    doc =
        OpenUiDocument(
            sessionId: sessionId,
            directory: directory,
            remote: remote,
            initial: entry.edits,
            readTool: readTool,
            writeTool: writeTool,
            openLink: openLink,
            sources: sources,
            onEdit: () {
              if (_closed || _entries[entry.id] != entry) return;
              final next = doc.overrides;
              for (final key in {...entry.edits.keys, ...next.keys}) {
                if (!_same(entry.edits[key], next[key]) ||
                    entry.edits.containsKey(key) != next.containsKey(key)) {
                  entry.dirty.add(key);
                }
              }
              entry.edits = next;
              entry.receiptDirty = false;
              _sync?.schedule(
                entry.dirty.any((k) => next[k] is String || next[k] is List),
              );
              entry.labels.addAll(doc.standard?.labels ?? const {});
              entry.submitted = null;
              entry.submittedValues = null;
              _changed();
            },
            onNotice: (s) => scheduleMicrotask(() {
              if (!_closed && entry.clients > 0) notify(s);
            }),
            onSend: (event) => _submit(entry, event),
          )
          ..push(entry.source)
          ..finish();
    if (entry.pauseOnAttach) {
      doc.setPaused(true);
      entry.pauseOnAttach = false;
    }
    if (entry.submitted case final action?) {
      final sent = entry.submittedValues;
      if (sent == null
          ? doc.matchesLegacyReceipt(entry.defaults)
          : sent.entries.every(
              (e) =>
                  doc.values.containsKey(e.key) &&
                  _same(doc.values[e.key], e.value),
            )) {
        doc.restoreSubmission(action, sent);
      } else {
        // Recover the local draft. Only an explicit click may send it.
        entry.submitted = null;
        entry.submittedValues = null;
        _changed();
      }
    }
    return doc;
  }

  void detach(SessionViewEntry entry) {
    entry.clients--;
    _release(entry);
  }

  void _release(SessionViewEntry entry) {
    if (entry.clients == 0 && !entry.inFlight) {
      entry.document?.dispose();
      entry.document = null;
    }
  }

  void refresh(UiValues next, {bool invalidateSession = false}) {
    if (_closed || (!invalidateSession && mapEquals(next, sources))) return;
    sources = next;
    for (final item in _entries.values) {
      item.document?.refresh(next, invalidateSession: invalidateSession);
    }
  }

  Future<void> _submit(SessionViewEntry entry, ui.ActionEvent event) async {
    if (_closed ||
        _entries[entry.id] != entry ||
        entry.inFlight ||
        (entry.submitted != null && entry.document?.standard == null)) {
      throw StateError('Stale Genui view');
    }
    entry.inFlight = true;
    try {
      final action = event.args.first as String;
      final sentEdits = Map.of(entry.edits);
      await syncNow();
      if (_closed || _entries[entry.id] != entry) {
        throw StateError('Page changed during submission');
      }
      await send(
        uiMessagePrefix +
            jsonEncode({
              'event': 'submit',
              'view': entry.id,
              if (entry.isPage) 'pageId': entry.id,
              'title': entry.title,
              'action': action,
              if (event.args.length > 1) 'context': event.args[1],
              'values': event.formState,
              'labels': entry.labels,
            }),
      );
      if (_same(sentEdits, entry.edits)) {
        entry.submitted = action;
        entry.submittedValues = Map.of(event.formState);
        entry.receiptDirty = true;
        await syncNow();
      }
      _changed(immediate: true);
    } finally {
      entry.inFlight = false;
      _release(entry);
    }
  }

  /// Take a snapshot, not a reference to editable fields. Edits made while
  /// the RPC is pending belong in the following turn. Failed sends retry on
  /// the next ordinary message. Form drafts never participate.
  Future<T> withChanges<T>(Future<T> Function(String suffix) transmit) async {
    await loaded;
    if (_closed) throw StateError('Genui session closed');
    final batch = <SessionViewEntry, UiValues>{
      for (final e in _entries.values)
        if (!e.inFlight && e.changes.isNotEmpty) e: Map.of(e.edits),
    };
    if (batch.isEmpty) return transmit('');
    final payload = jsonEncode({
      'event': 'change',
      'views': [
        for (final e in batch.keys)
          {
            'view': e.id,
            if (e.isPage) 'pageId': e.id,
            'title': e.title,
            'changes': e.changes,
            'labels': {for (final k in e.changes.keys) k: e.labels[k]},
          },
      ],
    });
    final suffix = '\n\n$uiMessagePrefix$payload';
    for (final e in batch.keys) {
      e.inFlight = true;
    }
    try {
      final result = await transmit(suffix);
      for (final e in batch.entries) {
        e.key.baseline = e.value;
        e.key.baselineDirty = true;
      }
      _changed(immediate: true);
      unawaited(syncNow());
      return result;
    } finally {
      for (final e in batch.keys) {
        e.inFlight = false;
        _release(e);
      }
    }
  }

  Future<void> forget() async {
    await loaded;
    _save?.cancel();
    _save = null;
    _sync?.stop();
    _entries.clear();
    if (!_closed) notifyListeners();
    try {
      await storage.write(key, null);
    } catch (_) {
      if (!_closed) notify('生成 UI 清理失败');
    }
  }

  @override
  void dispose() {
    _closed = true;
    _sync?.stop();
    if (_save != null) unawaited(flush());
    super.dispose();
  }
}
