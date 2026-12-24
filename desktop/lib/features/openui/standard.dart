import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

import 'kits.dart';

/// The component signatures and expression evaluator come from the Flutter
/// port. Both renderers of one message share this controller. Parsing and
/// indexing a message never start I/O.
class _Read {
  _Read(this.request, this.key, this.period);
  final ui.QueryRequest request;
  final String key;
  final Duration? period;
  Timer? timer;
  bool pending = false;
}

class StandardUiController extends ui.OpenUIController {
  StandardUiController({
    this.kit = OpenUiKit.general,
    required this.readTool,
    this.mirrorRefresh,
    required this.writeTool,
    required this.dispatch,
    required this.edited,
    required this.report,
    required Map<String, Object?> initial,
    required Map<String, Object?> sources,
  }) : _state = {...initial, ...sources},
       super(library: kit.library);

  final OpenUiKit kit;

  final ui.OpenUIToolProvider? readTool, writeTool;
  // A separate window renders the host's snapshots. Only the host owns timers.
  final ValueChanged<String?>? mirrorRefresh;
  bool _paused = false;
  int dataRevision = 0;
  bool hasQueries = false, _canSet = false;
  bool hasTimer = false;
  bool get editable =>
      fields.isNotEmpty || _private.isNotEmpty || _canSet || modified;
  bool get modified =>
      _secrets.isNotEmpty ||
      _numberDraft.isNotEmpty ||
      _state.keys.any(_public);
  final Future<void> Function(ui.ActionEvent) dispatch;
  final VoidCallback edited;
  final ValueChanged<String> report;
  final Map<String, Object?> _state;
  final _data = <String, Object?>{};
  final _failed = <String>{};
  final _reads = <String, _Read>{};
  final _dataKeys = <String, String>{};
  final _periods = <String, Duration>{};
  final _mutating = <String>{};
  final _visible = <Object>{};
  final fields = <String, Object?>{};
  final _controlNodes = <String, ui.ElementNode>{};

  bool acceptsOverride(String key, Object? value) {
    if (!_public(key)) return false;
    final node = _controlNodes[key];
    // Expressions may own state that has no visible input, including controls
    // inside a conditional branch or options still waiting for a live query.
    if (node == null || value == null) return true;
    switch (node.component) {
      case 'Checkbox':
        return value is bool;
      case 'Input':
      case 'TextArea':
        return advanced && node.props['type'] == 'number'
            ? value is num
            : value is String;
      case 'Slider' when advanced:
        final a = node.numOf('min'), b = node.numOf('max', 100);
        return value is num &&
            (a <= b ? value >= a && value <= b : value >= b && value <= a);
      case 'Select':
      case 'RadioGroup':
      case 'SegmentedControl':
      case 'ChipFilter':
      case 'PeriodPicker':
      case 'SelectFilter':
      case 'Chips':
      case 'OptionCards':
      case 'MultiSelectFilter':
        final options = <String>{};
        void read(Object? choice) {
          if (choice is List) {
            choice.forEach(read);
          } else if (choice is Map) {
            options.add('${choice['value'] ?? choice['label']}');
          } else if (choice is ui.ElementNode) {
            options.add(choice.stringOf('value'));
          } else if (choice != null) {
            options.add('$choice');
          }
        }
        read(node.props[advanced ? 'options' : 'items']);
        if (options.isEmpty || value == '') return true;
        return value is List
            ? value.every((v) => options.contains('$v'))
            : options.contains('$value');
      default:
        return true;
    }
  }

  final labels = <String, String>{};
  String? title;
  bool hasSubmit = false;
  bool _streaming = true, _disposed = false;
  ui.OpenUIThemeData? palette;
  @override
  ui.OpenUIThemeData get effectiveTheme => palette ?? super.effectiveTheme;
  @override
  bool get isStreaming => _streaming;
  final _shownModals = <String>{};
  bool claimDialog(String key) => _active && _shownModals.add(key);
  bool get _active => !_disposed && !_streaming && _visible.isNotEmpty;
  bool get _canRead => _active && !_paused && mirrorRefresh == null;

  late ui.StreamingParser _parser = _newParser();
  ui.StreamingParser _newParser() => ui.StreamingParser(
    library,
    state: _state,
    queryData: _data,
    failedQueries: _failed,
  );
  ui.ParseResult _result = const ui.ParseResult(
    root: null,
    errors: [],
    unresolved: [],
  );
  String _program = '';
  @override
  ui.ParseResult parseCurrent() => _result;
  @override
  Map<String, Object?> get formState => {
    for (final e in _state.entries)
      if (_public(e.key)) e.key: e.value,
  };
  @override
  Object? formValue(String key) =>
      _private.contains(_key(key)) ? _secrets[_key(key)] : _state[_key(key)];
  @override
  bool hasFormValue(String key) => _private.contains(_key(key))
      ? _secrets.containsKey(_key(key))
      : _state.containsKey(_key(key));
  @override
  Map<String, Object?> get queryData => Map.unmodifiable(_data);
  @override
  ui.QueryRequest? getQueryCall(String statementId) =>
      _reads[statementId]?.request;

  String _raw = '';
  @override
  void push(String chunk) {
    _raw += chunk;
    final prepared = kit.prepare(_raw);
    if (prepared.startsWith(_program)) {
      _result = _parser.push(prepared.substring(_program.length));
    } else {
      // A partial name such as "Card" only becomes a call on the next chunk.
      _parser = _newParser();
      _result = _parser.push(prepared);
    }
    _program = prepared;
  }

  // This port records Mutation requests but returns null for the result.
  // Map result fields to private state, leaving @Run(ref) untouched.
  static final _tokens = RegExp(
    r'"(?:[^"\\]|\\.)*"|(?<![\w$.])([a-zA-Z_]\w*)(?=\s*\.\s*(?:status|error|data)\b)',
  );
  void _bindMutationResults(String source, Iterable<String> names) {
    if (names.isEmpty) return;
    for (final name in names) {
      _state['dwoMutation_$name'] = {
        'status': 'idle',
        'data': null,
        'error': null,
      };
    }
    final code = source.replaceAllMapped(_tokens, (match) {
      final name = match[1];
      return name != null && names.contains(name)
          ? '\$dwoMutation_$name'
          : match[0]!;
    });
    _program = code;
    if (code != source) {
      _parser = _newParser()..push(code);
      _result = _parser.finish();
    }
  }

  ui.ParseResult complete(String source) {
    _program = kit.prepare(source);
    _raw = '';
    _result = _parser.finish();
    final expressions = ui.parsedProgramOf(_result)?.statements ?? {};
    final mutations = <String>{};
    for (final e in expressions.entries) {
      _bind(e.value);
      if (e.value case ui.QueryExpr(:final isMutation, :final args)) {
        if (isMutation) {
          mutations.add(e.key);
        } else {
          hasQueries = true;
        }
        if (!isMutation &&
            args.length > 3 &&
            args[3] is ui.LiteralExpr &&
            (args[3] as ui.LiteralExpr).value is num) {
          final seconds = (args[3] as ui.LiteralExpr).value as num;
          if (seconds.isFinite && seconds > 0) {
            _periods[e.key] = Duration(
              milliseconds: (seconds * 1000).clamp(1000, 86400000).round(),
            );
          }
        }
      }
    }
    _bindMutationResults(_program, mutations);
    _inspect();
    return _result;
  }

  // An inline surface may already be visible when the final chunk arrives.
  // Start reads only after the document has accepted the completed program.
  void markReady() {
    _streaming = false;
    if (_canRead) _sync();
  }

  static const controls = {
    'Input',
    'TextArea',
    'Select',
    'DatePicker',
    'Slider',
    'CheckBoxGroup',
    'RadioGroup',
    'SwitchGroup',
    'OptionCards',
    'Chips',
    'EditableTable',
  };
  final _private = <String>{};
  final _secrets = <String, Object?>{};
  final _actions = <ui.ElementNode, ui.ActionValue>{};
  Object? buttonAction(ui.ElementNode node) =>
      node.props['action'] ?? _actions[node];
  final _rules = <String, Object?>{};
  final _bindings = <String, String>{};
  final _variablesByCall = <String, String>{};
  String fieldKey(ui.ElementNode n) {
    final id = n.componentId ?? n.statementId;
    return _variablesByCall[id] ?? id;
  }

  final _changes = <String, Object?>{};
  Object? changeActionFor(String key) => _changes[key];
  bool compare = false;
  String compareLabel = '';
  bool get advanced => kit != OpenUiKit.general;
  // Incomplete numeric input, e.g. '-' or '2e', is only an editing draft.
  // Never send it to another device, a query or an assistant action.
  final _numberDraft = <String, String>{};
  final _invalidNumber = <String>{};
  static final _decimal = RegExp(
    r'^[+-]?(?:(?:\d+|\d{1,3}(?:,\d{3})+|\d{1,2}(?:,\d\d)+,\d{3})(?:\.\d*)?|\.\d+)(?:[Ee][+-]?\d+)?$',
  );
  String? numberDraft(String key) => _numberDraft[key];

  void editNumber(String key, String text) {
    if (_disposed || _streaming || key.startsWith('dwo')) return;
    final s = text.trim();
    final value = _decimal.hasMatch(s)
        ? num.tryParse(s.replaceAll(',', ''))
        : null;
    _numberDraft[key] = text;
    if (s.isNotEmpty && (value == null || !value.isFinite)) {
      _invalidNumber.add(key);
      _touched.remove(key);
      _update();
      return;
    }
    _invalidNumber.remove(key);
    _touched.add(key);
    _state[_key(key)] = value;
    _update();
    edited();
  }

  final _touched = <String>{};
  final _scope = <Object, Set<String>>{};
  final _errors = <String, String>{};
  final _failures = <String, String>{};
  Map<String, String> get failures => Map.unmodifiable(_failures);
  bool busy = false;
  Map<String, Object?> get values => {
    for (final e in formState.entries)
      if (!_bindings.containsValue(e.key) && !e.key.contains(':'))
        e.key: e.value,
    ...fields,
  };
  Map<String, Object?> get defaults => {
    for (final e in fields.entries) _key(e.key): e.value,
  };
  Object? valueOf(ui.ElementNode node) {
    if (advanced) {
      final name = fieldKey(node);
      if (hasFormValue(name)) return formValue(name);
      return node.props[boundProps[node.component]] ??
          switch (node.component) {
            'Checkbox' => false,
            'CompareToggle' =>
              node.props['defaultOn'] == true
                  ? (node.props['options'] is List
                        ? ((node.props['options'] as List)
                                  .whereType<Map>()
                                  .firstOrNull?['value'] ??
                              'previous')
                        : 'previous')
                  : 'off',
            'MultiSelectFilter' => const [],
            'Timer' || 'Slider' => 0,
            _ => '',
          };
    }
    final key = node.stringOf('name');
    if (hasFormValue(key)) return formValue(key);
    final value = node.props['value'] ?? node.props['defaultValue'];
    if (value != null) return value;
    return switch (node.component) {
      'Slider' => [node.numOf('min')],
      'SwitchGroup' || 'CheckBoxGroup' => {
        for (final item in node.nodesOf('items'))
          item.stringOf('name'): item.props['defaultChecked'] == true,
      },
      'Chips' || 'OptionCards' =>
        node.stringOf(
                  'type',
                  node.component == 'Chips' ? 'multiple' : 'single',
                ) ==
                'multiple'
            ? const <String>[]
            : '',
      'EditableTable' => node.props['data'],
      _ => '',
    };
  }

  String? errorFor(String key) => _touched.contains(key) ? _errors[key] : null;
  String _key(String name) => _bindings[name] ?? name;
  bool _public(String key) => !key.startsWith('dwo') && !_private.contains(key);

  // Name and variable may differ. Widgets use the component name, whereas
  // Set, Reset, expressions and query parameters use the bound variable.
  void _bind(ui.Expr expr) {
    switch (expr) {
      case ui.CallExpr(:final name, :final args):
        if (advanced &&
            boundProps.containsKey(name) &&
            expr.componentId != null) {
          final props = library.byName[name]?.props;
          final pos =
              props?.indexWhere((p) => p.name == boundProps[name]) ?? -1;
          if (pos >= 0 && pos < args.length && args[pos] is ui.VarExpr) {
            _variablesByCall[expr.componentId!] =
                (args[pos] as ui.VarExpr).name;
          }
        }
        if ((!advanced && controls.contains(name), args.firstOrNull) case (
          true,
          ui.LiteralExpr(value: final String field),
        )) {
          final props = library.byName[name]?.props;
          final pos = props?.indexWhere((p) => p.name == 'value') ?? -1;
          if (pos >= 0 && pos < args.length && args[pos] is ui.VarExpr) {
            final key = (args[pos] as ui.VarExpr).name;
            if (!key.startsWith('dwo')) _bindings[field] = key;
          }
        }
        args.forEach(_bind);
      case ui.ListExpr(:final items):
        items.forEach(_bind);
      case ui.ObjectExpr(:final entries):
        for (final e in entries) {
          _bind(e.value);
        }
      case ui.BinaryExpr(:final left, :final right):
        _bind(left);
        _bind(right);
      case ui.TernaryExpr(:final cond, :final thenExpr, :final elseExpr):
        _bind(cond);
        _bind(thenExpr);
        _bind(elseExpr);
      case ui.AtCallExpr(:final args):
        args.forEach(_bind);
    }
  }

  void _inspect() {
    fields.clear();
    _controlNodes.clear();
    labels.clear();
    _rules.clear();
    _scope.clear();
    _actions.clear();
    _errors.clear();
    _changes.clear();
    compare = false;
    compareLabel = '';
    String? fallbackTitle;
    var budget = 8192;
    void visit(Object? value, int depth, Set<String>? scope) {
      if (--budget < 0 || depth > 64) {
        throw const FormatException('Genui view is too large');
      }
      if (value is ui.ElementNode) {
        if (advanced) {
          if (value.component == 'Timer') hasTimer = true;
          if (value.component == 'Title' || value.component == 'Section') {
            final heading = value
                .stringOf('text', value.stringOf('title'))
                .trim();
            if (heading.isNotEmpty) title ??= heading;
          } else if (value.component == 'KitCard' &&
              value.stringOf('title').isNotEmpty) {
            fallbackTitle ??= value.stringOf('title');
          } else if (value.component == 'CompareToggle') {
            final choice = valueOf(value);
            compare = choice != 'off' && choice != '' && choice != false;
            compareLabel = value.stringOf('label');
            if (value.props['options'] case final List options) {
              for (final option in options.whereType<Map>()) {
                if (option['value'] == choice) {
                  compareLabel = option['label']?.toString() ?? compareLabel;
                }
              }
            }
          }
        }
        if (value.component == 'TextContent' ||
            value.component == 'Text' ||
            value.component == 'Markdown') {
          final text = value.stringOf('text').trim();
          if (text.isNotEmpty) fallbackTitle ??= text.split('\n').first;
        }
        if (value.component == 'CardHeader' ||
            value.component == 'InlineHeader') {
          final heading = value
              .stringOf('title', value.stringOf('heading'))
              .trim();
          if (heading.isNotEmpty) title ??= heading;
        }
        if (value.component == 'Form' || value.component == 'KitForm') {
          scope = <String>{};
        }
        if (value.component == 'Button' && value.props['action'] == null) {
          final action = ui.ActionValue('ToAssistant', [
            value.stringOf('label'),
          ]);
          _actions[value] = action;
          hasSubmit = true;
          if (scope != null) _scope[action] = scope;
        }
        if (value.component == 'FormControl') {
          final key = value.nodeOf('input')?.stringOf('name');
          if (key != null && key.isNotEmpty) {
            labels[_key(key)] = labels[key] = value.stringOf('label', key);
          }
        }
        final name = advanced ? fieldKey(value) : value.stringOf('name');
        final control = advanced
            ? boundProps.containsKey(value.component)
            : controls.contains(value.component);
        if (name.isNotEmpty && control) {
          if (advanced && value.props['onChange'] != null) {
            _changes[name] = value.props['onChange'];
          }
          if (advanced && value.stringOf('label').isNotEmpty) {
            labels[name] = value.stringOf('label');
          }
          if (name.startsWith('dwo')) {
            throw const FormatException('Reserved field');
          }
          if (value.stringOf('type') == 'password') {
            _private.add(_key(name));
            _state.remove(_key(name));
          }
          _controlNodes[_key(name)] = value;
          final field = valueOf(value);
          if (_public(_key(name))) fields[name] = field;
          scope?.add(name);
          final rules = value.props['rules'];
          if (_invalidNumber.contains(name)) {
            _rules[name] = rules;
            _errors[name] = 'Enter a number.';
          } else if (rules != null) {
            _rules[name] = rules;
            final checked =
                _numberDraft[name]?.trim().replaceAll(',', '') ?? field;
            final error = ui.validateRules(rules, checked);
            if (error != null) _errors[name] = error;
          }
        }
        for (final child in value.props.values) {
          visit(child, depth + 1, scope);
        }
      } else if (value is List) {
        if (scope != null) _scope[value] = scope;
        for (final item in value) {
          visit(item, depth + 1, scope);
        }
      } else if (value is ui.ActionValue) {
        if (scope != null) _scope[value] = scope;
        if (value.name == 'ToAssistant') hasSubmit = true;
        if (value.name == 'Set') _canSet = true;
      }
    }

    visit(_result.root, 0, null);
    title ??= fallbackTitle;
  }

  // One ticker per document even if a view is mounted in several panes.
  // A hidden view never starts a timer simply by being parsed or restored.
  Timer? _clock;
  final _counting = <String>{};
  bool ticking(String key) => _counting.contains(key);
  void toggleTimer(String key, {bool reset = false}) {
    if (!_active) return;
    if (reset) {
      _counting.remove(key);
      if (_counting.isEmpty) _stopClock();
      _state.remove(key);
      _update();
      edited();
      return;
    }
    if (!_counting.remove(key) &&
        fields[key] is num &&
        (fields[key] as num) > 0) {
      _counting.add(key);
    }
    if (_counting.isEmpty) {
      _stopClock();
    } else {
      _clock ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_active) {
          _stopClock();
          return;
        }
        var changed = false;
        for (final k in [..._counting]) {
          final left = fields[k];
          if (left is! num || !left.isFinite || left <= 0) {
            _counting.remove(k);
            continue;
          }
          _state[k] = (left - 1).clamp(0, left);
          if (left <= 1) _counting.remove(k);
          changed = true;
        }
        if (_counting.isEmpty) _stopClock();
        _update();
        if (changed) edited();
      });
    }
    notifyListeners();
  }

  void _stopClock() {
    _clock?.cancel();
    _clock = null;
    _counting.clear();
  }

  void pauseTimers() {
    if (_disposed || _clock == null) return;
    _stopClock();
    scheduleMicrotask(() {
      if (!_disposed) notifyListeners();
    });
  }

  void resetEdits() {
    _stopClock();
    _secrets.clear();
    _touched.clear();
    replaceEdits(const {});
  }

  void pauseReads(bool pause) {
    if (_paused == pause || _disposed) return;
    _paused = pause;
    // Drop the request identities too. An already dispatched provider can
    // complete after pause/resume and must not overwrite the new sample.
    if (pause) {
      _cancel();
    } else if (_canRead) {
      _sync();
    }
  }

  void acceptSamples(Map<String, Object?> values, Map<String, String> errors) {
    if (mirrorRefresh == null || _disposed) return;
    _data
      ..clear()
      ..addAll(values);
    _failed
      ..clear()
      ..addAll(errors.keys);
    _failures
      ..clear()
      ..addAll(errors);
    _update();
  }

  void replaceEdits(Map<String, Object?> edits) {
    _numberDraft.clear();
    _invalidNumber.clear();
    _state.removeWhere((k, _) => _public(k));
    for (final e in edits.entries) {
      if (_public(e.key)) _state[e.key] = e.value;
    }
    _update();
  }

  void show(Object client, bool visible) {
    if (_disposed) return;
    final wasActive = _active;
    if (visible) {
      _visible.add(client);
    } else {
      _visible.remove(client);
    }
    if (!wasActive && _canRead) _sync();
    if (wasActive && !_active) _cancel();
  }

  void _cancel() {
    _stopClock();
    for (final read in _reads.values) {
      read.timer?.cancel();
    }
    _reads.clear();
  }

  void _update() {
    if (_disposed || _streaming) return;
    try {
      // A touched field need not have an expression dependency. Give the
      // renderer fresh nodes after an edit, including validation-only updates.
      _result = ui.parseOpenUI(
        _program,
        library,
        state: _state,
        queryData: _data,
        failedQueries: _failed,
      );
      _inspect();
      if (_canRead) _sync();
    } catch (_) {
      _cancel();
      _result = const ui.ParseResult(root: null, errors: [], unresolved: []);
      report('无法显示此视图');
    }
    notifyListeners();
  }

  void refreshSources(Map<String, Object?> values) {
    if (values.entries.any((e) => _state[e.key] != e.value)) {
      _state.addAll(values);
      _update();
    }
    if (!_canRead) return;
    for (final e in _reads.entries) {
      if (e.value.request.tool.startsWith('session_')) {
        _schedule(e.key, e.value);
      }
    }
  }

  @override
  void setFormValue(String key, Object? value) {
    if (_disposed || _streaming || key.startsWith('dwo')) return;
    _numberDraft.remove(key);
    _invalidNumber.remove(key);
    _touched.add(key);
    if (_private.contains(_key(key))) {
      _secrets[_key(key)] = value;
    } else {
      _state[_key(key)] = value;
    }
    _update();
    if (_public(_key(key))) edited();
  }

  void saveTable(String name, List<Object?> rows, Iterable<String> cells) {
    if (_disposed || _streaming || name.startsWith('dwo')) return;
    for (final key in cells) {
      _state.remove(key);
    }
    setFormValue(name, rows);
  }

  void _sync() {
    final wanted = <String>{};
    for (final req in _result.queries) {
      final name = req.statementName;
      wanted.add(name);
      String key;
      try {
        key = jsonEncode([req.tool, req.params]);
      } catch (_) {
        _reads.remove(name)?.timer?.cancel();
        _failures[name] = req.tool;
        continue;
      }
      final old = _reads[name];
      if (old?.key == key) continue;
      old?.timer?.cancel();
      // Never present a prior result as if it belonged to the new source.
      // Re-evaluate dependants before dispatching any of their requests.
      if (_dataKeys[name] != null && _dataKeys[name] != key) {
        dataRevision++;
        _dataKeys.remove(name);
        _data.remove(name);
        _failed.remove(name);
        _failures.remove(name);
        _update();
        return;
      }
      final read = _Read(req, key, _periods[name]);
      _reads[name] = read;
      _schedule(name, read);
    }
    _reads.removeWhere((name, read) {
      if (wanted.contains(name)) return false;
      read.timer?.cancel();
      dataRevision++;
      _data.remove(name);
      _dataKeys.remove(name);
      _failed.remove(name);
      _failures.remove(name);
      return true;
    });
  }

  void _schedule(String name, _Read read) {
    if (read.pending || !_canRead) return;
    read.timer?.cancel();
    read.pending = true;
    // Never call a provider during the Flutter build that mounted the pane.
    scheduleMicrotask(() async {
      bool current() => _canRead && identical(read, _reads[name]);
      if (!current()) return;
      final req = read.request;
      try {
        final provider = readTool;
        if (provider == null) throw UnsupportedError(req.tool);
        final data = await provider(req.tool, req.params);
        if (!current()) return;
        _data[name] = data;
        _failed.remove(name);
        _failures.remove(name);
      } catch (_) {
        if (!current()) return;
        _failed.add(name);
        _failures[name] = req.tool;
      }
      if (!current()) return;
      read.pending = false;
      dataRevision++;
      _dataKeys[name] = read.key;
      _update();
      if (current() && read.period != null) {
        read.timer = Timer(read.period!, () => _schedule(name, read));
      }
    });
  }

  Future<bool> _run(String name) async {
    if ((_paused || mirrorRefresh != null) &&
        _result.queries.any((q) => q.statementName == name)) {
      if (!_paused) mirrorRefresh?.call(name);
      return true;
    }
    final read = _reads[name];
    if (read != null) {
      _schedule(name, read);
      return true;
    }
    final mutation = _result.mutations
        .where((m) => m.statementName == name)
        .firstOrNull;
    final provider = writeTool;
    if (mutation == null || provider == null || !_mutating.add(name)) {
      return false;
    }
    void result(String status, {Object? data, String? error}) {
      _state['dwoMutation_$name'] = {
        'status': status,
        'data': data,
        'error': error,
      };
      _update();
    }

    result('loading');
    try {
      final data = await provider(mutation.tool, mutation.params);
      if (_disposed) return false;
      result('success', data: data);
      refreshQueries();
      return true;
    } catch (_) {
      if (!_disposed) result('error', error: '操作失败');
      return false;
    } finally {
      _mutating.remove(name);
    }
  }

  void refreshQueries([String? name]) {
    if (!_active || _paused) return;
    if (mirrorRefresh != null) {
      mirrorRefresh!(name);
      return;
    }
    for (final e in _reads.entries) {
      if (name == null || name == e.key) _schedule(e.key, e.value);
    }
  }

  @override
  Future<bool> runAction(Object? action) async {
    if (!_active || busy) return false;
    final steps = action is List ? action : [action];
    final scope = _scope[action];
    if (steps.whereType<ui.ActionValue>().any(
      (step) =>
          step.name == 'ToAssistant' ||
          (step.name == 'Run' &&
              _result.mutations.any(
                (m) => m.statementName == step.args.firstOrNull,
              )),
    )) {
      _touched.addAll(scope ?? _rules.keys);
      if (_errors.keys.any((key) => scope == null || scope.contains(key))) {
        _update();
        return false;
      }
    }
    busy = true;
    notifyListeners();
    try {
      for (final step in steps) {
        if (!_active || !await _step(step, scope)) return false;
      }
      return true;
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> _step(Object? action, Set<String>? scope) async {
    if (action is! ui.ActionValue) return false;
    final args = action.args;
    final first = args.firstOrNull;
    try {
      switch (action.name) {
        case 'Run':
          if (first is! String || !await _run(first)) {
            if (!_disposed) report('生成 UI 操作失败');
            return false;
          }
        case 'Set':
          if (first is! String || args.length < 2 || first.startsWith('dwo')) {
            return false;
          }
          setFormValue(first, args[1]);
        case 'Reset':
          for (final key in args.whereType<String>()) {
            if (!key.startsWith('dwo')) _state.remove(_key(key));
            _numberDraft.remove(key);
            _invalidNumber.remove(key);
            _secrets.remove(_key(key));
            _touched.remove(key);
          }
          _update();
          edited();
        case 'ToAssistant':
        case 'OpenUrl':
          await dispatch(
            ui.ActionEvent(
              action.name == 'OpenUrl' ? 'openUrl' : 'toAssistant',
              args,
              Map.unmodifiable(
                scope == null
                    ? values
                    : {
                        for (final name in scope)
                          if (fields.containsKey(name)) name: fields[name],
                      },
              ),
            ),
          );
        default:
          return false;
      }
      return true;
    } catch (_) {
      if (!_disposed) report('生成 UI 操作失败');
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancel();
    _visible.clear();
    _shownModals.clear();
    _secrets.clear();
    super.dispose();
  }
}
