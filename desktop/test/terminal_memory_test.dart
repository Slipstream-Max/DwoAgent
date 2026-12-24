import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dwo_desktop/protocol/acp/acp_reducer.dart';
import 'package:flutter_test/flutter_test.dart';

const limit = 64 * 1024;
Map<String, Object?> snapshot(List<int> bytes) => {
  'sessionUpdate': 'terminal_update',
  'terminalId': 't',
  'command': 'fixture',
  'output': {
    'data': base64Encode(bytes),
    '_meta': {
      'dwo': {'droppedBytes': 17, 'truncated': true},
    },
  },
};

Map<String, Object?> chunk(List<int> bytes, {int? offset}) => {
  'sessionUpdate': 'terminal_output_chunk',
  'terminalId': 't',
  'data': base64Encode(bytes),
  if (offset != null) '_meta': {'offset': offset},
};

void main() {
  test('discards base64 but preserves metadata and exact suffix', () {
    final bytes = Uint8List.fromList(
      List.generate(1024 * 1024, (i) => i % 256),
    );
    final terminal = AcpReducer()
        .apply('s', snapshot(bytes))
        .terminals['t']!;
    expect(terminal.output, bytes.sublist(bytes.length - limit));
    expect((terminal.fields['output'] as Map).containsKey('data'), isFalse);
    expect((terminal.fields['output'] as Map)['_meta'], {
      'dwo': {'droppedBytes': 17, 'truncated': true},
    });
    expect(terminal.output, isA<Uint8List>());
    expect((terminal.output as Uint8List).buffer.lengthInBytes, limit);
  });

  test(
    'metadata changes share immutable bytes without copying output again',
    () {
      final reducer = AcpReducer();
      final before = reducer
          .apply('s', snapshot(utf8.encode('one two')))
          .terminals['t']!;
      final after = reducer.apply('s', {
        'sessionUpdate': 'terminal_update',
        'terminalId': 't',
        'exitStatus': {'exitCode': 0},
      }).terminals['t']!;
      expect(identical(before.output, after.output), isTrue);
      expect(after.command, 'fixture');
      expect(before.exitStatus, isNull);
      expect(after.exitStatus?['exitCode'], 0);
      expect(after.text, 'one two');
      expect(() => after.output[0] = 0, throwsUnsupportedError);
      expect(
        () => (after.output as Uint8List).buffer.asUint8List()[0] = 0,
        throwsUnsupportedError,
      );
    },
  );

  test('authoritative empty replay clears bytes and old output metadata', () {
    final reducer = AcpReducer();
    reducer.apply('s', snapshot(List.filled(80 * 1024, 120)));
    final empty = reducer.apply('s', {
      'sessionUpdate': 'terminal_update',
      'terminalId': 't',
      'output': {
        'data': '',
        '_meta': {
          'dwo': {'droppedBytes': 12},
        },
      },
      'exitStatus': null,
    }).terminals['t']!;
    expect(empty.output, isEmpty);
    expect(empty.text, '');
    expect(empty.exitStatus, isNull);
    expect(empty.command, 'fixture');
    expect(empty.fields['output'], {
      '_meta': {
        'dwo': {'droppedBytes': 12},
      },
    });
  });

  test('UTF-8 fragments and overlapping chunks preserve old snapshots', () {
    final reducer = AcpReducer();
    final bytes = utf8.encode('编译🙂 \\\b|\b/\b-\b \bdone\r\n');
    AcpTerminal? old;
    for (var offset = 0; offset < bytes.length; offset += 2) {
      final end = min(offset + 2, bytes.length);
      final view = reducer.apply(
        's',
        chunk(bytes.sublist(offset, end), offset: offset),
      );
      old ??= view.terminals['t'];
    }
    final oldBytes = List.of(old!.output);
    final terminal = reducer
        .apply('s', chunk(bytes.sublist(6), offset: 6))
        .terminals['t']!;
    expect(terminal.output, bytes);
    expect(terminal.text, '编译🙂 done\n');
    expect(old.output, oldBytes);
    expect(identical(terminal.text, terminal.text), isTrue);
  });

  test('oversized single chunk stores only a compact immutable suffix', () {
    final bytes = Uint8List.fromList(
      List.generate(2 * 1024 * 1024, (i) => i % 251),
    );
    final terminal = AcpReducer()
        .apply('s', chunk(bytes))
        .terminals['t']!;
    expect(terminal.output, bytes.sublist(bytes.length - limit));
    expect((terminal.output as Uint8List).buffer.lengthInBytes, limit);
  });

  test('long append stream stays bounded and byte exact', () {
    final reducer = AcpReducer();
    final bytes = Uint8List.fromList(List.generate(4096, (i) => i % 251));
    for (var index = 0; index < 5120; index++) {
      reducer.apply('s', chunk(bytes));
    }
    final terminal = reducer.session('s').terminals['t']!;
    expect(terminal.output, [for (var i = 0; i < 16; i++) ...bytes]);
    expect(terminal.output.length, limit);
  });

  test('terminal state without a retained tool reference is dropped', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'terminal_update',
      'terminalId': 'orphan',
      'command': 'orphan',
      'exitStatus': {'exitCode': 0},
    });
    expect(reducer.session('s').terminals['orphan']?.command, 'orphan');
    reducer.apply('s', {'sessionUpdate': 'state_update', 'state': 'idle'});
    expect(reducer.session('s').terminals, isEmpty);
  });

  test('completed terminals follow the retained three-turn tool window', () {
    final reducer = AcpReducer();
    for (var i = 1; i <= 4; i++) {
      final id = 'term-$i';
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'run-$i',
        'title': 'run_task',
        'status': 'completed',
        'content': [
          {'type': 'terminal', 'terminalId': id},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-$i'},
        },
      });
      reducer.apply('s', {
        'sessionUpdate': 'terminal_update',
        'terminalId': id,
        'command': 'run $i',
        'exitStatus': {'exitCode': 0},
      });
    }
    final terminals = reducer.session('s').terminals;
    expect(terminals.containsKey('term-1'), isFalse);
    for (var i = 2; i <= 4; i++) {
      expect(terminals['term-$i']?.command, 'run $i');
    }
  });

  test('detached background terminal survives across more than three turns until exited', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'terminal_update',
      'terminalId': 'bg-long',
      'command': 'monitor.ps1',
      '_meta': {
        'dwo': {'summary': 'Monitor process memory'},
      },
    });
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'run-bg',
      'name': 'run_task',
      'status': 'completed',
      'content': [
        {'type': 'terminal', 'terminalId': 'bg-long'},
      ],
      'rawOutput': {'task_id': 'bg-long', 'status': 'running'},
      '_meta': {
        'dwo': {'turnId': 'turn-1'},
      },
    });
    for (var i = 2; i <= 5; i++) {
      reducer.apply('s', {
        'sessionUpdate': 'user_message',
        'messageId': 'u-$i',
        'content': [
          {'type': 'text', 'text': 'turn $i'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-$i'},
        },
      });
    }
    expect(reducer.session('s').terminals['bg-long']?.isDetachedBackground, isTrue);
    expect(reducer.session('s').terminals['bg-long']?.summary, 'Monitor process memory');

    reducer.apply('s', {
      'sessionUpdate': 'terminal_update',
      'terminalId': 'bg-long',
      'exitStatus': {'exitCode': 0},
    });
    reducer.apply('s', {'sessionUpdate': 'state_update', 'state': 'idle'});
    expect(reducer.session('s').terminals.containsKey('bg-long'), isFalse);
  });
}
