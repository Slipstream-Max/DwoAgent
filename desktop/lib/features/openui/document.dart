import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

import 'kits.dart';
import 'standard.dart';

const _children = ui.PropDef('children', ui.PropType.nodeList, required: true);
const _title = ui.PropDef('title', ui.PropType.string, required: true);
const _detail = ui.PropDef('detail', ui.PropType.string);
const _name = ui.PropDef('name', ui.PropType.string, required: true);
const _text = ui.PropDef('value', ui.PropType.string, required: true);
const _number = ui.PropDef('value', ui.PropType.number, required: true);
const _options = ui.PropDef('options', ui.PropType.list, required: true);
const _unit = ui.PropDef('unit', ui.PropType.string, required: true);

// Legacy Dwo cards used different positional arguments, in particular for
// Input, Table, LineChart and Select. Keep their renderer for saved messages.
final _library = ui.OpenUILibrary(
  root: 'Stack',
  components: const [
    ui.ComponentDef('Stack', 'Vertical layout', [
      _children,
      ui.PropDef('title', ui.PropType.string),
    ]),
    ui.ComponentDef('Notice', 'Condition', [
      _title,
      ui.PropDef('active', ui.PropType.boolean, required: true),
    ]),
    ui.ComponentDef('Panel', 'Grouped content', [_children]),
    ui.ComponentDef('Grid', 'Responsive metrics', [_children]),
    ui.ComponentDef('Heading', 'Section title and caption', [_title, _detail]),
    ui.ComponentDef('Metric', 'Numeric value', [
      _title,
      _number,
      _unit,
      ui.PropDef('icon', ui.PropType.string),
    ]),
    ui.ComponentDef('LineChart', 'Numeric series', [
      _title,
      ui.PropDef('axis', ui.PropType.string, required: true),
      _unit,
      ui.PropDef('x', ui.PropType.list, required: true),
      ui.PropDef('y', ui.PropType.list, required: true),
    ]),
    ui.ComponentDef('Table', 'Comparison', [
      ui.PropDef('headers', ui.PropType.list, required: true),
      ui.PropDef('rows', ui.PropType.list, required: true),
      ui.PropDef('selected', ui.PropType.string),
      ui.PropDef('target', ui.PropType.string),
    ]),
    ui.ComponentDef('Select', 'Single choice', [
      _title,
      _name,
      _text,
      _options,
      _detail,
    ]),
    ui.ComponentDef('RadioGroup', 'Required choice', [
      _title,
      _name,
      _text,
      _options,
    ]),
    ui.ComponentDef('Input', 'Text field', [_title, _name, _text, _detail]),
    ui.ComponentDef('Switch', 'Toggle', [
      _title,
      _name,
      ui.PropDef('value', ui.PropType.boolean, required: true),
    ]),
    ui.ComponentDef('Stepper', 'Integer input', [
      _title,
      _name,
      _number,
      ui.PropDef('min', ui.PropType.number, required: true),
      ui.PropDef('max', ui.PropType.number, required: true),
    ]),
    ui.ComponentDef('Button', 'Submit to the owning conversation', [
      _title,
      ui.PropDef('action', ui.PropType.action, required: true),
    ]),
  ],
);

/// Each view owns one streaming parser and its overrides. Defaults are
/// resolved by OpenUI Lang, so an untouched control is part of a submission.
class OpenUiDocument extends ChangeNotifier {
  OpenUiDocument({
    this.sessionId,
    this.directory,
    this.remote = false,
    this.readTool,
    this.mirrorRefresh,
    this.writeTool,
    this.openLink,
    this.onSubmit,
    this.onSend,
    this.onEdit,
    this.onNotice,
    Map<String, Object?> initial = const {},
    Map<String, Object?> sources = const {},
  }) {
    _edits.addAll(initial);
    _state.addAll(sources);
  }
  final String? sessionId;
  final String? Function()? directory;
  final bool remote;
  final ui.OpenUIToolProvider? readTool, writeTool;
  final ValueChanged<String?>? mirrorRefresh;
  final Future<void> Function(String)? openLink;
  StandardUiController? _standard;
  StandardUiController? get standard => _standard;
  final Future<void> Function(ui.ActionEvent event)? onSend;
  final VoidCallback? onEdit;
  final ValueChanged<String>? onNotice;
  final _conditions = <String, bool>{};
  final _nextConditions = <String, bool>{};
  bool _disposed = false;
  bool sending = false, sendFailed = false, hasButton = false;
  String _source = '';
  int _nodes = 0;
  String? get title =>
      _standard?.title ??
      _root?.props['title'] as String? ??
      _root
              ?.nodesOf('children')
              .where((n) => n.component == 'Heading')
              .firstOrNull
              ?.props['title']
          as String?;
  // The public field key is used on disk and on the wire. Its OpenUI
  // variable is case-sensitive and may have a different spelling.
  final _edits = <String, Object?>{};
  final _variables = <String, String>{};
  Map<String, Object?> get overrides => _standard?.formState ?? Map.of(_edits);
  Object? fieldValue(ui.ElementNode node) =>
      _edits[node.props['name']] ?? node.props['value'];

  // Old receipts stored only an action. An aliased draft differing from
  // the old rendered default was never included in that submission.
  bool matchesLegacyReceipt(Map<String, Object?> defaults) => _edits.entries
      .every((e) => _variables[e.key] == e.key || e.value == defaults[e.key]);

  bool _liveVariables = false, _paused = false;
  // One sampler per document. A chat can opt in until it loses focus.
  // Monitors request samples for as long as they remain on display.
  final _monitors = <Object>{};
  Object? _playingChat;
  bool _userPaused = false, _started = false;
  Map<String, Object?>? _deferred;
  bool get paused => _paused;
  bool get userPaused => _userPaused;
  bool get waitingToStart => _paused && !_started && !_userPaused;
  bool get live => _liveVariables || (_standard?.hasQueries ?? false);
  bool get editable => _standard?.editable ?? _fields.isNotEmpty;
  bool get modified => _standard?.modified ?? _edits.isNotEmpty;
  Map<String, Object?> get sessionSources => {
    for (final e in _state.entries)
      if (e.key.startsWith('dwo')) e.key: e.value,
  };

  /// Visibility lets the form handle actions. Only a monitoring surface or
  /// a play gesture grants permission to read and schedule the next sample.
  void show(Object client, bool visible, {bool inline = false}) {
    if (_disposed || !ready) return;
    if (visible && !inline) {
      _monitors.add(client);
    } else if (!visible) {
      final lostMonitor = _monitors.remove(client);
      if ((lostMonitor || inline) && _monitors.isEmpty) {
        _standard?.pauseTimers();
      }
      if (identical(_playingChat, client)) _playingChat = null;
    }
    if (live) {
      _updatePause(_userPaused || (_monitors.isEmpty && _playingChat == null));
    }
    _standard?.show(client, visible);
  }

  void unfocusChat(Object client) {
    if (_disposed) return;
    if (_monitors.isEmpty) _standard?.pauseTimers();
    if (!identical(_playingChat, client)) return;
    _playingChat = null;
    if (_monitors.isEmpty) _updatePause(true);
  }

  void setPaused(bool value, {Object? inline}) {
    if (_disposed || !ready || !live) return;
    _userPaused = value;
    _playingChat = value ? null : inline;
    _updatePause(value);
  }

  void _updatePause(bool value) {
    if (!value) _started = true;
    if (value == _paused) return;
    _paused = value;
    if (!value && _deferred != null) {
      final latest = _deferred!;
      _deferred = null;
      // Apply the newest session snapshot while polling is still stopped.
      refresh(latest, invalidateSession: true);
    }
    _standard?.pauseReads(value);
    // An inline sliver or a pane may have just unmounted during a build.
    // Cancel reads immediately, but update the other toolbars after the frame.
    scheduleMicrotask(() {
      if (!_disposed) notifyListeners();
    });
  }

  void refresh(Map<String, Object?> sources, {bool invalidateSession = false}) {
    if (_disposed) return;
    if (_paused) {
      _deferred = {...?_deferred, ...sources};
      return;
    }
    if (!ready ||
        (!(invalidateSession && _standard != null) &&
            sources.entries.every((e) => _state[e.key] == e.value))) {
      return;
    }
    _state.addAll(sources);
    if (_standard case final controller?) {
      controller.refreshSources(sources);
    } else {
      _read(_parser.finish);
    }
  }

  void restoreSubmission(String action, [Map<String, Object?>? sent]) {
    if (_disposed) return;
    _submission = ui.ActionEvent('toAssistant', [
      action,
    ], Map.unmodifiable(sent ?? values));
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _monitors.clear();
    _playingChat = null;
    _standard?.dispose();
    super.dispose();
  }

  final ValueChanged<ui.ActionEvent>? onSubmit;
  final _state = <String, Object?>{};
  late final _parser = ui.StreamingParser(_library, state: _state);
  final _fields = <String, ui.ElementNode>{};
  ui.ElementNode? _root;
  bool _finished = false;
  bool _failed = false;
  bool _showErrors = false;
  ui.ActionEvent? _submission;

  ui.ElementNode? get root =>
      _failed ? null : (_standard?.parseCurrent().root ?? _root);
  bool get failed => _failed;
  bool get ready => _finished && !_failed;
  ui.ActionEvent? get submission => _submission;
  Map<String, Object?> get values =>
      _standard?.values ??
      {for (final e in _fields.entries) e.key: fieldValue(e.value)};
  String fieldLabel(String name) =>
      _standard?.labels[name] ??
      _fields[name]?.props['title'] as String? ??
      name;
  bool missing(String name) => _showErrors && _required(name);
  bool _required(String name) =>
      _fields[name]?.component == 'RadioGroup' &&
      fieldValue(_fields[name]!) == '';

  void push(String chunk) {
    if (_finished || _failed) return;
    if (_source.length + chunk.length > 32768 || !_safe(_source += chunk)) {
      _failed = true;
      _root = null;
      notifyListeners();
      return;
    }
    final kit = OpenUiKit.detect(_source);
    if (kit != OpenUiKit.general || _usesStandard(_source)) {
      _readStandard(chunk, kit);
    } else {
      final switching = _standard != null;
      _standard?.dispose();
      _standard = null;
      _read(() => _parser.push(switching ? _source : chunk));
    }
  }

  void finish() {
    if (_finished || _failed) return;
    _finished = true;
    _liveVariables = _tokens
        .allMatches(_source)
        .any(
          (m) =>
              m.start > 0 &&
              _source[m.start - 1] == r'$' &&
              const {
                'dwoTasks',
                'dwoCompleted',
                'dwoRunning',
                'dwoTerminals',
                'dwoAgents',
              }.contains(m[0]),
        );
    if (_standard != null) {
      _readStandard('', _standard!.kit);
      return;
    }
    _read(() {
      final parsed = _parser.finish();
      final program = ui.parsedProgramOf(parsed);
      if (program == null) return parsed;
      for (final expr in program.statements.values) {
        _bind(expr);
      }
      if (_edits.isEmpty) return parsed;
      for (final e in _edits.entries) {
        _state[_variables[e.key] ?? e.key] = e.value;
      }
      return _parser.finish();
    });
  }

  // Stock programs can share names with the old vocabulary. Only route an
  // ambiguous program to the legacy parser if it uses an old signature.
  static final _legacySignature = RegExp(
    r'\b(Heading|Grid|Metric|Panel|Stepper|Switch|Notice)\s*\('
    r'|\b(?:Select|RadioGroup)\s*\(\s*"(?:[^"\\]|\\.)*"\s*,\s*"'
    r'|\bInput\s*\(\s*"(?:[^"\\]|\\.)*"\s*,\s*"(?:[^"\\]|\\.)*"\s*,\s*\$'
    r'|\bLineChart\s*\(\s*"|\bTable\s*\(\s*\[\s*"',
  );
  static final _dialectTokens = RegExp(
    r'"(?:[^"\\]|\\.)*(?:"|$)|(?:' + _legacySignature.pattern + r')',
  );
  static bool _usesStandard(String s) {
    // Text and CodeBlock can themselves describe an old component.
    // A quoted example must never switch the surrounding program's grammar.
    return !_dialectTokens.allMatches(s).any((m) => !m[0]!.startsWith('"'));
  }

  void _readStandard(String chunk, OpenUiKit kit) {
    try {
      if (_standard != null && _standard!.kit != kit) {
        _standard!.dispose();
        _standard = null;
      }
      final first = _standard == null;
      final controller = _standard ??= StandardUiController(
        kit: kit,
        initial: _edits,
        sources: _state,
        readTool: readTool,
        mirrorRefresh: mirrorRefresh,
        writeTool: writeTool,
        edited: () {
          _submission = null;
          onEdit?.call();
        },
        report: (s) => onNotice?.call(s),
        dispatch: _dispatchStandard,
      );
      if (!_finished) {
        controller.push(first ? _source : chunk);
      }
      final result = _finished
          ? controller.complete(_source)
          : controller.parseCurrent();
      _root = result.root;
      if (_finished) {
        hasButton = controller.hasSubmit;
        _failed =
            _root == null ||
            _root!.component != kit.root ||
            (_root!.nodesOf('children').isEmpty && result.queries.isEmpty) ||
            result.errors.any(
              (e) =>
                  !e.warning &&
                  const {
                    'inline-reserved',
                    'cycle',
                    'query-cycle',
                  }.contains(e.code),
            );
        if (!_failed) controller.markReady();
      }
    } catch (_) {
      _failed = _finished;
      _root = null;
    }
    if (_failed) _root = null;
    notifyListeners();
  }

  Future<void> _dispatchStandard(ui.ActionEvent event) async {
    if (!ready || _disposed || sending) {
      throw StateError('Inactive Genui action');
    }
    if (event.type == 'openUrl') {
      final url = event.args.firstOrNull;
      if (url is! String || openLink == null) {
        throw StateError('No URL handler');
      }
      await openLink!(url);
      return;
    }
    if (event.type != 'toAssistant') throw UnsupportedError(event.type);
    sending = true;
    sendFailed = false;
    notifyListeners();
    try {
      await onSend?.call(event);
      if (_disposed) return;
      _submission = event;
      onSubmit?.call(event);
    } catch (_) {
      sendFailed = true;
      rethrow;
    } finally {
      sending = false;
      if (!_disposed) notifyListeners();
    }
  }

  // The detached renderer validates its form before forwarding a submission.
  // Keep dispatch, receipts and the conversation binding on the owner.
  Future<void> submitFromWindow(List<Object?> args, Iterable<String> keys) {
    if (!(_standard?.hasSubmit ?? hasButton) ||
        args.firstOrNull is! String ||
        (_standard == null && _submission != null)) {
      throw StateError('No matching Genui submission');
    }
    final current = values;
    return _dispatchStandard(
      ui.ActionEvent('toAssistant', args, {
        for (final key in keys)
          if (current.containsKey(key)) key: current[key],
      }),
    );
  }

  void applyOverrides(Map<String, Object?> next, {bool userEdit = false}) {
    if (!ready || _disposed) return;
    _edits
      ..clear()
      ..addAll(next);
    _submission = null;
    if (_standard case final controller?) {
      controller.replaceEdits(next);
      notifyListeners();
    } else {
      _state.removeWhere((key, _) => !key.startsWith('dwo'));
      for (final e in next.entries) {
        _state[_variables[e.key] ?? e.key] = e.value;
      }
      _read(_parser.finish);
    }
    if (userEdit) onEdit?.call();
  }

  // Read the actual value argument, including for nested controls. Never
  // case-fold the document: $foo and $Foo can be two independent variables.
  void _bind(ui.Expr expr) {
    switch (expr) {
      case ui.CallExpr(:final name, :final args):
        if (args
            case [
              _,
              ui.LiteralExpr(value: final String key),
              ui.VarExpr(name: final variable),
              ...,
            ]
            when _library.byName[name]?.props.contains(_name) == true) {
          if (!variable.startsWith('dwo')) _variables[key] = variable;
        }
        args.forEach(_bind);
      case ui.ListExpr(:final items):
        items.forEach(_bind);
      case ui.TernaryExpr(:final thenExpr, :final elseExpr):
        _bind(thenExpr);
        _bind(elseExpr);
      case ui.BinaryExpr(:final left, :final right):
        _bind(left);
        _bind(right);
    }
  }

  // The parser also has built-in query and iteration primitives. Bound the
  // input before evaluating it, even when a fragment ends within a string.
  static final _tokens = RegExp(
    r'"(?:[^"\\]|\\.)*(?:"|$)|[()[\]{}]|@?\w+|[+*/?-]',
  );
  static bool _safe(String source) {
    int depth = 0, ops = 0, tokens = 0;
    if (source.contains('\x00')) return false;
    for (final m in _tokens.allMatches(source)) {
      if (++tokens > 4096) return false;
      final s = m[0]!;
      if (s.startsWith('"')) continue;
      if ('([{'.contains(s) && ++depth > 32) return false;
      if (')]}'.contains(s)) depth--;
      // An unfinished stream may still contain any of the standard actions.
      // Tool calls are only scheduled by a visible, completed standard view.
      if ('+*/?-'.contains(s) && ++ops > 128) return false;
    }
    return true;
  }

  void _read(ui.ParseResult Function() parse) {
    try {
      final result = parse();
      final node = result.root;
      _fields.clear();
      _nodes = 0;
      hasButton = false;
      _nextConditions.clear();
      final valid =
          node != null &&
          node.component == 'Stack' &&
          result.queries.isEmpty &&
          result.mutations.isEmpty &&
          (!_finished ||
              (result.unresolved.isEmpty &&
                  !result.errors.any((e) => !e.warning))) &&
          _check(node, 0);
      if (valid) {
        _root = node;
        if (_finished) {
          for (final e in _nextConditions.entries) {
            if (e.value && _conditions[e.key] == false) onNotice?.call(e.key);
          }
          _conditions
            ..clear()
            ..addAll(_nextConditions);
        }
      } else if (_finished) {
        _failed = true;
      }
    } catch (_) {
      _failed = _finished;
    }
    if (_failed) _root = null;
    notifyListeners();
  }

  bool _check(ui.ElementNode node, int depth) {
    if (++_nodes > 200 ||
        depth > 12 ||
        !_library.byName.containsKey(node.component)) {
      return false;
    }
    final p = node.props;
    if (p['name'] case final String name) {
      if (name.startsWith('dwo') ||
          !RegExp(r'^[a-zA-Z_][a-zA-Z_0-9]{0,63}$').hasMatch(name) ||
          _fields.containsKey(name)) {
        return false;
      }
      _fields[name] = node;
    }
    switch (node.component) {
      case 'Metric':
        return (p['value'] as num).isFinite;
      case 'Notice':
        _nextConditions[p['title'] as String] = p['active'] as bool;
        return true;
      case 'Button':
        if (hasButton) return false;
        hasButton = true;
        final action = p['action'];
        return action is ui.ActionValue &&
            action.name == 'ToAssistant' &&
            action.args.length == 1 &&
            action.args.first is String &&
            RegExp(r'^[A-Za-z0-9_-]{1,64}$')
                .hasMatch(action.args.first as String);
      case 'Table':
        final headers = p['headers'] as List;
        final rows = p['rows'] as List;
        return headers.isNotEmpty &&
            headers.length <= 12 &&
            rows.length <= 200 &&
            headers.every((h) => h is String) &&
            rows.every(
              (row) =>
                  row is List &&
                  row.length == headers.length &&
                  row.every((v) => v is num || v is String),
            );
      case 'LineChart':
        final x = p['x'] as List;
        final y = p['y'] as List;
        if (x.length < 2 || x.length > 512 || x.length != y.length) {
          return false;
        }
        for (var i = 0; i < x.length; i++) {
          final a = x[i], b = y[i];
          if (a is! num ||
              b is! num ||
              !a.isFinite ||
              !b.isFinite ||
              b < 0 ||
              (i > 0 && a <= x[i - 1])) {
            return false;
          }
        }
        return true;
      case 'Stepper':
        return [p['min'], p['max'], p['value']].every((v) => v is int) &&
            (p['min'] as int) <= (p['value'] as int) &&
            (p['value'] as int) <= (p['max'] as int);
      case 'RadioGroup':
      case 'Select':
        final options = p['options'] as List;
        return options.isNotEmpty &&
            options.every((s) => s is String && s.isNotEmpty) &&
            (options.contains(p['value']) ||
                node.component == 'RadioGroup' && p['value'] == '');
      default:
        return node.nodesOf('children').every((n) => _check(n, depth + 1));
    }
  }

  /// Validate persisted inputs against the new definition before applying
  /// them. An obsolete choice can otherwise invalidate an entire Stack.
  bool acceptsOverride(String name, Object? value) {
    if (_standard case final controller?) {
      return controller.acceptsOverride(name, value);
    }
    final field = _fields[name];
    if (field == null) return false;
    final p = field.props;
    return switch (field.component) {
      'Select' || 'RadioGroup' => (p['options'] as List).contains(value),
      'Input' => value is String,
      'Stepper' =>
        value is int &&
            value >= (p['min'] as int) &&
            value <= (p['max'] as int),
      'Switch' => value is bool,
      _ => false,
    };
  }

  void change(String name, Object value) {
    final field = _fields[name];
    if (!ready ||
        sending ||
        field == null ||
        fieldValue(field) == value ||
        !acceptsOverride(name, value)) {
      return;
    }
    _edits[name] = value;
    _state[_variables[name] ?? name] = value;
    _submission = null;
    sendFailed = false;
    _read(_parser.finish);
    onEdit?.call();
  }

  int _resetVersion = 0;
  int get resetVersion => _resetVersion;

  void reset() {
    if (!ready || _disposed || sending || (_standard?.busy ?? false)) return;
    _resetVersion++;
    _edits.clear();
    _state.removeWhere((k, _) => !k.startsWith('dwo'));
    _showErrors = false;
    _submission = null;
    sendFailed = false;
    if (_standard case final controller?) {
      controller.resetEdits();
      notifyListeners();
    } else {
      _read(_parser.finish);
    }
    onEdit?.call();
  }

  Future<void> submit(ui.ActionValue action) async {
    if (!ready ||
        sending ||
        action.name != 'ToAssistant' ||
        _submission != null) {
      return;
    }
    _showErrors = true;
    if (!_fields.keys.any(_required)) {
      final event = ui.ActionEvent(
        'toAssistant',
        action.args,
        Map.unmodifiable(values),
      );
      if (onSend != null) {
        sending = true;
        sendFailed = false;
        notifyListeners();
        try {
          await onSend!(event);
        } catch (_) {
          sendFailed = true;
        } finally {
          sending = false;
        }
        if (_disposed) return;
        if (sendFailed) {
          notifyListeners();
          return;
        }
      }
      _submission = event;
      onSubmit?.call(event);
    }
    notifyListeners();
  }
}
