import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

import '../../app_shell/window_link.dart';
import 'document.dart';
import 'tools.dart';

/// The owning document remains the only writer to the session. An auxiliary
/// window can interact with this document, never choose another session or
/// invoke arbitrary tools. Only refreshed samples traverse the link in full.
class OpenUiWindowBinding {
  OpenUiWindowBinding(this.document, this.send) {
    document.addListener(_schedule);
    document.standard?.addListener(_schedule);
  }

  final OpenUiDocument document;
  final ValueChanged<WindowMessage> send;
  bool _queued = false, _disposed = false;
  int _dataRevision = -1, _ack = 0;

  WindowMessage snapshot() {
    final c = document.standard;
    final samples = c != null && _dataRevision != c.dataRevision;
    if (samples) _dataRevision = c.dataRevision;
    return {
      'type': 'state',
      if (document.sessionId != null) 'sessionId': document.sessionId,
      'directory': ?document.directory?.call(),
      if (document.remote) 'remote': true,
      'ack': _ack,
      'reset': document.resetVersion,
      'edits': document.overrides,
      'sources': document.sessionSources,
      'paused': document.paused,
      'submitted': document.submission?.args.firstOrNull,
      'submittedValues': document.submission?.formState,
      if (samples) ...{'data': c.queryData, 'errors': c.failures},
    };
  }

  void _schedule() {
    if (_queued || _disposed) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (!_disposed) send(snapshot());
    });
  }

  Future<void> receive(WindowMessage event) async {
    if (_disposed) return;
    switch (event['type']) {
      case 'visible':
        document.show(this, event['value'] == true);
      case 'pause':
        document.setPaused(event['value'] == true);
      case 'reset':
        document.reset();
      case 'refresh':
        document.standard?.refreshQueries(event['name'] as String?);
      case 'edit':
        // Only patch the keys touched in the window. A paired phone may
        // have edited another field since this window's previous frame.
        final edits = document.overrides;
        for (final k in event['remove'] as List) {
          edits.remove(k);
        }
        (event['set'] as Map).cast<String, Object?>().forEach((k, v) {
          if (!k.startsWith('dwo')) edits[k] = v;
        });
        _ack = event['seq'] as int;
        document.applyOverrides(edits, userEdit: true);
        _schedule();
      case 'submit':
        bool ok = false;
        try {
          await document.submitFromWindow(
            (event['args'] as List).cast<Object?>(),
            (event['keys'] as List).cast<String>(),
          );
          ok = true;
        } finally {
          if (!_disposed) send({'type': 'receipt', 'ok': ok});
        }
    }
  }

  void dispose() {
    _disposed = true;
    document.removeListener(_schedule);
    document.standard?.removeListener(_schedule);
    document.show(this, false);
  }
}

/// The second renderer keeps text input local for IME and caret stability.
/// It never reads files, polls URLs or writes a duplicate session cache.
class OpenUiWindowMirror {
  OpenUiWindowMirror(
    String source,
    WindowMessage state,
    this.send, {
    ValueChanged<String>? notice,
  }) {
    _reset = state['reset'] as int;
    document =
        OpenUiDocument(
            sessionId: state['sessionId'] as String?,
            directory: () => state['directory'] as String?,
            remote: state['remote'] == true,
            initial: state['edits'] as WindowMessage,
            sources: state['sources'] as WindowMessage,
            onEdit: _edit,
            onNotice: notice,
            onSend: _submit,
            openLink: openUiLink,
            writeTool: openUiMutation,
            mirrorRefresh: (name) => send({'type': 'refresh', 'name': name}),
          )
          ..push(source)
          ..finish();
    _previous = document.overrides;
    receive(state);
  }

  late final OpenUiDocument document;
  final ValueChanged<WindowMessage> send;
  late WindowMessage _previous;
  int _seq = 0;
  late int _reset;
  bool _applying = false;
  Completer<void>? _receipt;

  void _edit() {
    if (_applying) return;
    final next = document.overrides;
    final set = {
      for (final e in next.entries)
        if (!_previous.containsKey(e.key) ||
            !identical(e.value, _previous[e.key]))
          e.key: e.value,
    };
    final remove = _previous.keys.where((k) => !next.containsKey(k)).toList();
    _previous = next;
    if (set.isEmpty && remove.isEmpty) return;
    send({'type': 'edit', 'seq': ++_seq, 'set': set, 'remove': remove});
  }

  Future<void> _submit(ui.ActionEvent action) {
    final result = _receipt = Completer<void>();
    send({
      'type': 'submit',
      'args': action.args,
      'keys': action.formState.keys.toList(),
    });
    return result.future;
  }

  void receive(WindowMessage state) {
    if (state['type'] == 'receipt') {
      final reply = _receipt;
      _receipt = null;
      if (state['ok'] == true) {
        reply?.complete();
      } else {
        reply?.completeError(StateError('Genui submission failed'));
      }
      return;
    }
    if (state['type'] != 'state') return;
    _applying = true;
    try {
      if (state['reset'] != _reset) {
        _reset = state['reset'] as int;
        document.reset();
      }
      // Do not roll back newer keystrokes on an older acknowledgement.
      if ((state['ack'] as int) >= _seq) {
        final edits = state['edits'] as WindowMessage;
        final submitted = state['submitted'] as String?;
        if (jsonEncode(edits) != jsonEncode(_previous) ||
            (submitted == null && document.submission != null)) {
          document.applyOverrides(edits);
          _previous = document.overrides;
        }
        if (submitted != null &&
            document.submission?.args.firstOrNull != submitted) {
          document.restoreSubmission(
            submitted,
            state['submittedValues'] as WindowMessage?,
          );
        }
      }
      document.refresh(state['sources'] as WindowMessage);
      document.setPaused(state['paused'] == true);
      if (state['data'] case final WindowMessage data) {
        document.standard?.acceptSamples(
          data,
          (state['errors'] as Map).cast<String, String>(),
        );
      }
    } finally {
      _applying = false;
    }
  }

  void dispose() {
    _receipt?.completeError(StateError('Genui window closed'));
    document.dispose();
  }
}
