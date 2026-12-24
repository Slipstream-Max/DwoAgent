/// Render terminal output as plain text.
///
/// The backend removes styling but preserves the cursor and erase controls that
/// progress bars use to rewrite already-written text: carriage return,
/// backspace, and the CSI `A/B/C/D/E/F/G/J/K` sequences. Replaying them keeps a
/// single live progress frame instead of appending every animation frame.
/// This is not a full-screen terminal emulator.
String renderTerminalText(String raw) {
  if (!raw.contains('\r') && !raw.contains('\b') && !raw.contains('\x1b')) {
    return raw;
  }

  final runes = raw.runes.toList(growable: false);
  final lines = <List<int>>[<int>[]];
  var row = 0;
  var column = 0;

  void ensureRow(int target) {
    while (lines.length <= target) {
      lines.add(<int>[]);
    }
  }

  void write(int rune) {
    final line = lines[row];
    if (column < line.length) {
      line[column] = rune;
    } else {
      while (line.length < column) {
        line.add(0x20);
      }
      line.add(rune);
    }
    column++;
  }

  void eraseLine(int mode) {
    final line = lines[row];
    if (mode == 2) {
      line.clear();
      return;
    }
    if (mode == 1) {
      final end = column + 1 < line.length ? column + 1 : line.length;
      for (var i = 0; i < end; i++) {
        line[i] = 0x20;
      }
      return;
    }
    if (column < line.length) {
      line.removeRange(column, line.length);
    }
  }

  void eraseDisplay(int mode) {
    if (mode == 2) {
      for (final line in lines) {
        line.clear();
      }
      row = 0;
      column = 0;
      return;
    }
    if (mode == 1) {
      for (var i = 0; i < row; i++) {
        lines[i].clear();
      }
      eraseLine(1);
      return;
    }
    eraseLine(0);
    if (row + 1 < lines.length) {
      lines.removeRange(row + 1, lines.length);
    }
  }

  var index = 0;
  while (index < runes.length) {
    final rune = runes[index++];
    switch (rune) {
      case 10: // LF
        row++;
        column = 0;
        ensureRow(row);
      case 13: // CR
        column = 0;
      case 8: // BS
        if (column > 0) column--;
      case 0x1b:
        if (index >= runes.length) break;
        final kind = runes[index];
        if (kind == 0x5b) {
          // CSI: parameters followed by a final byte in 0x40..0x7e.
          index++;
          final start = index;
          while (index < runes.length &&
              (runes[index] < 0x40 || runes[index] > 0x7e)) {
            index++;
          }
          if (index >= runes.length) break;
          final finalByte = runes[index++];
          final end = index - 1;

          int? parameter(int fallback) {
            var value = 0;
            var digits = 0;
            for (var i = start; i < end; i++) {
              final code = runes[i];
              if (code == 0x3b) break; // only the first parameter matters
              if (code < 0x30 || code > 0x39) return null;
              value = value * 10 + code - 0x30;
              if (++digits > 6) return null;
            }
            return digits == 0 ? fallback : value;
          }

          if (finalByte == 0x41) {
            // A: cursor up.
            final count = parameter(1);
            if (count != null) {
              row -= count < 1 ? 1 : count;
              if (row < 0) row = 0;
            }
          } else if (finalByte == 0x42) {
            // B: cursor down.
            final count = parameter(1);
            if (count != null) {
              row += count < 1 ? 1 : count;
              ensureRow(row);
            }
          } else if (finalByte == 0x43) {
            // C: cursor right.
            final count = parameter(1);
            if (count != null) column += count < 1 ? 1 : count;
          } else if (finalByte == 0x44) {
            // D: cursor left.
            final count = parameter(1);
            if (count != null) {
              column -= count < 1 ? 1 : count;
              if (column < 0) column = 0;
            }
          } else if (finalByte == 0x45) {
            // E: next line.
            final count = parameter(1);
            if (count != null) {
              row += count < 1 ? 1 : count;
              column = 0;
              ensureRow(row);
            }
          } else if (finalByte == 0x46) {
            // F: previous line.
            final count = parameter(1);
            if (count != null) {
              row -= count < 1 ? 1 : count;
              if (row < 0) row = 0;
              column = 0;
            }
          } else if (finalByte == 0x47) {
            // G: absolute column.
            final count = parameter(1);
            if (count != null) column = (count < 1 ? 1 : count) - 1;
          } else if (finalByte == 0x4a) {
            // J: erase display.
            final mode = parameter(0);
            if (mode != null) eraseDisplay(mode);
          } else if (finalByte == 0x4b) {
            // K: erase line.
            final mode = parameter(0);
            if (mode != null) eraseLine(mode);
          }
        } else if (kind == 0x5d) {
          // OSC: skip to BEL or ST.
          index++;
          while (index < runes.length) {
            if (runes[index] == 0x07) {
              index++;
              break;
            }
            if (runes[index] == 0x1b &&
                index + 1 < runes.length &&
                runes[index + 1] == 0x5c) {
              index += 2;
              break;
            }
            index++;
          }
        } else if (kind >= 0x20 && kind <= 0x2f) {
          // ESC with intermediate bytes, e.g. the `ESC ( B` charset
          // designation: skip the intermediates and the final byte.
          index++;
          while (index < runes.length &&
              runes[index] >= 0x20 &&
              runes[index] <= 0x2f) {
            index++;
          }
          if (index < runes.length) index++;
        } else {
          index++;
        }
      default:
        if (rune == 9 || (rune >= 32 && rune != 127)) {
          write(rune);
        }
    }
  }

  var lastContent = -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].isNotEmpty) lastContent = i;
  }
  final end = lastContent > row ? lastContent : row;
  final output = StringBuffer();
  for (var i = 0; i <= end; i++) {
    if (i > 0) output.write('\n');
    output.write(String.fromCharCodes(lines[i]));
  }
  return output.toString();
}
