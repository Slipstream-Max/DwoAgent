import 'dart:convert';

import 'package:dwo_desktop/protocol/acp/acp_reducer.dart';
import 'package:dwo_desktop/protocol/acp/terminal_text.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Flutter spinner overwrites one position and keeps diagnostics', () {
    final frames = List.filled(1000, '\\\b|\b/\b-\b').join();
    expect(
      renderTerminalText(
        'Building Windows application... $frames \bdone\r\n'
        'ERROR: preserve this message\r\n',
      ),
      'Building Windows application... done\n'
      'ERROR: preserve this message\n',
    );
  });

  test('carriage return updates progress without losing completed lines', () {
    expect(
      renderTerminalText('first\r\n10%\r20%\r90%\nlast line'),
      'first\n90%\nlast line',
    );
    // Erase-in-line is what multi-line progress bars use when a shorter frame
    // replaces a longer one, so stale characters must not survive the redraw.
    expect(renderTerminalText('10%\r20%\r\x1b[2K90%'), '90%');
    // Backspace moves the cursor; it does not erase an existing character.
    expect(renderTerminalText('abc\bd'), 'abd');
    expect(renderTerminalText('abc\b'), 'abc');
    expect(renderTerminalText('abc\rx'), 'xbc');
  });

  test('cursor-up and erase-line replay a multi-line progress frame', () {
    expect(
      renderTerminalText(
        'Downloading 1\nDownloading 2\n'
        '\x1b[2A\x1b[2KDownloading 2\n'
        '\x1b[2KDownloading 3\n',
      ),
      'Downloading 2\nDownloading 3\n',
    );
    // A frame that shrinks must drop the old tail, not append the new text.
    expect(
      renderTerminalText(
        'Prepared 12 packages\n\x1b[1A\x1b[2KPrepared 1 package',
      ),
      'Prepared 1 package',
    );
  });

  test('paths, pipes, tabs and Unicode remain intact', () {
    const text = 'path/to/file --flag | C:\\work\\file\n\t中文🙂';
    expect(renderTerminalText(text), text);
    expect(renderTerminalText('中文🙂\b好\r\nnext'), '中文好\nnext');
    expect(renderTerminalText('first\n\b\bnext'), 'first\nnext');
    // Charset designation is an escape sequence, not printable text.
    expect(renderTerminalText('\x1b(B中文'), '中文');
  });

  test(
    'chunk replay and snapshots agree without changing raw byte offsets',
    () {
      final reducer = AcpReducer();
      final bytes = utf8.encode('编译🙂 \\\b|\b/\b-\b \bdone\r\n');
      var offset = 0;
      AcpTerminal? old;
      String? oldText;
      // Split UTF-8 code points, CRLF and backspace frames across wire chunks.
      while (offset < bytes.length) {
        final end = (offset + 2).clamp(0, bytes.length);
        final view = reducer.apply('s', {
          'sessionUpdate': 'terminal_output_chunk',
          'terminalId': 't',
          'data': base64Encode(bytes.sublist(offset, end)),
          '_meta': {'offset': offset},
        });
        final terminal = view.terminals['t']!;
        if (old == null && end > 10) {
          old = terminal;
          oldText = terminal.text;
        }
        offset = end;
      }
      final streamed = reducer.session('s').terminals['t']!;
      expect(streamed.text, '编译🙂 done\n');
      expect(streamed.output, bytes);
      expect(identical(streamed.text, streamed.text), isTrue);
      expect(old!.text, oldText);

      final replay = reducer.apply('s', {
        'sessionUpdate': 'terminal_update',
        'terminalId': 't',
        'output': {'data': base64Encode(bytes)},
      }).terminals['t']!;
      expect(replay.text, streamed.text);
      final overlapping = reducer.apply('s', {
        'sessionUpdate': 'terminal_output_chunk',
        'terminalId': 't',
        'data': base64Encode(bytes.sublist(6)),
        '_meta': {'offset': 6},
      }).terminals['t']!;
      expect(overlapping.text, streamed.text);
      expect(overlapping.output, bytes);
    },
  );

  test('chunked ANSI progress redraw renders only the final frame', () {
    final reducer = AcpReducer();
    final bytes = utf8.encode(
      'Resolved 2 packages\nPrepared 1 package\n'
      '\x1b[2A\x1b[2KResolved 2 packages\n'
      '\x1b[2KPrepared 2 packages\n',
    );
    for (var offset = 0; offset < bytes.length; offset += 3) {
      final end = (offset + 3).clamp(0, bytes.length);
      reducer.apply('s', {
        'sessionUpdate': 'terminal_output_chunk',
        'terminalId': 't',
        'data': base64Encode(bytes.sublist(offset, end)),
        '_meta': {'offset': offset},
      });
    }
    expect(
      reducer.session('s').terminals['t']!.text,
      'Resolved 2 packages\nPrepared 2 packages\n',
    );
  });
}
