import 'dart:collection';

/// Immutable append-only blocks. Appending copies at most 64 references rather
/// than copying every previous token's content list on every delta.
class ChunkList<T> extends ListBase<T> {
  ChunkList._(this._previous, this._tail, this.length);
  final ChunkList<T>? _previous;
  final List<T> _tail;
  @override
  final int length;

  static List<T> append<T>(List<T> values, T value) {
    final current = values is ChunkList<T>
        ? values
        : ChunkList<T>._(null, List.unmodifiable(values), values.length);
    return current._tail.length < 64
        ? ChunkList<T>._(
            current._previous,
            List.unmodifiable([...current._tail, value]),
            current.length + 1,
          )
        : ChunkList<T>._(
            current,
            List.unmodifiable([value]),
            current.length + 1,
          );
  }

  @override
  T operator [](int index) {
    RangeError.checkValidIndex(index, this);
    var block = this;
    while (index < block.length - block._tail.length) {
      block = block._previous!;
    }
    return block._tail[index - (block.length - block._tail.length)];
  }

  Iterable<T> _items() sync* {
    final blocks = <ChunkList<T>>[];
    for (ChunkList<T>? block = this; block != null; block = block._previous) {
      blocks.add(block);
    }
    for (final block in blocks.reversed) {
      yield* block._tail;
    }
  }

  @override
  Iterator<T> get iterator => _items().iterator;
  // ListBase.map/toList use indexed access. A linked chunk list must walk its
  // pages once; otherwise joining a long stream becomes quadratic again.
  @override
  Iterable<R> map<R>(R Function(T) f) => _items().map(f);
  @override
  Iterable<T> where(bool Function(T) test) => _items().where(test);
  @override
  List<T> toList({bool growable = true}) => _items().toList(growable: growable);
  @override
  void forEach(void Function(T) action) => _items().forEach(action);
  @override
  set length(int value) => throw UnsupportedError('Immutable stream content');
  @override
  void operator []=(int index, T value) =>
      throw UnsupportedError('Immutable stream content');
}

/// Persistent pages for an append-only text stream such as agent reasoning.
///
/// Appending a small delta only copies the unfinished tail and the current
/// 64-entry page of page references. Previously completed pages stay shared,
/// and the UI can request just the pages that enter its scroll cache.
class AcpTextDocument {
  AcpTextDocument._(
    this._pages,
    this._tail,
    this.length,
    this.hasHeadingJoin,
    this._suffix,
  );

  static const pageSize = 512;
  static final empty = AcpTextDocument._(const [], '', 0, false, '');

  /// A fenced code block must stay on one page: the viewport renders every
  /// page as an independent Markdown document, so a fence split across pages
  /// would turn the tail into a paragraph followed by an unterminated fence.
  /// Extend the page to the closing fence, but keep a hard cap so one runaway
  /// block cannot make the tail unbounded.
  static const _maxPageSize = pageSize * 32;
  static final _fenceOpen = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
  static final _fenceClose = RegExp(r'^ {0,3}(`{3,}|~{3,})[ \t]*$');

  final List<String> _pages;
  final String _tail;
  final int length;

  /// `formatThoughtSummary` only rewrites adjacent bold headings. Track its
  /// sentinel incrementally so normal streaming never has to flatten the text.
  final bool hasHeadingJoin;
  final String _suffix;

  factory AcpTextDocument.fromText(String text) => empty.append(text);

  int get pageCount => _pages.length + (_tail.isEmpty ? 0 : 1);

  String pageAt(int index) {
    RangeError.checkValidIndex(index, this, 'index', pageCount);
    return index < _pages.length ? _pages[index] : _tail;
  }

  String get text => [..._pages, if (_tail.isNotEmpty) _tail].join();

  AcpTextDocument append(String delta) {
    if (delta.isEmpty) return this;
    // `_tail` is normally bounded by [pageSize]; an open fenced block may
    // retain more until its closing line arrives. Most deltas are tiny.
    final pending = '$_tail$delta';
    var pages = _pages;
    var offset = 0;
    while (pending.length - offset >= pageSize) {
      final end = _pageEnd(pending, offset);
      if (end == null) break;
      pages = ChunkList.append<String>(pages, pending.substring(offset, end));
      offset = end;
    }
    final tail = pending.substring(offset);
    final suffixAndDelta = '$_suffix$delta';
    return AcpTextDocument._(
      pages,
      tail,
      length + delta.length,
      hasHeadingJoin ||
          pending.contains('****') ||
          suffixAndDelta.contains('****'),
      suffixAndDelta.length <= 3
          ? suffixAndDelta
          : suffixAndDelta.substring(suffixAndDelta.length - 3),
    );
  }

  /// Split near [pageSize], preferring a blank line and then a line boundary.
  ///
  /// Splitting on a line is what lets the Markdown viewport parse a page on its
  /// own: inline syntax and fenced blocks rarely cross a hard newline. A fence
  /// that is open at the target extends the page through its closing marker.
  /// If an oversized fence is still open at [_maxPageSize], fall back to a
  /// fixed cut so a pathological block cannot stall paging forever.
  static int? _pageEnd(String text, int offset) {
    final target = offset + pageSize;
    final minEnd = offset + pageSize ~/ 2;
    final hitCap = text.length >= offset + _maxPageSize;
    final scanLimit = text.length < offset + _maxPageSize
        ? text.length
        : offset + _maxPageSize;
    var pos = offset;
    String? fence;
    var fenceLength = 0;
    int? blankEnd;
    int? lineEnd;
    while (pos < scanLimit) {
      final newline = text.indexOf('\n', pos);
      final complete = newline >= 0 && newline < scanLimit;
      final contentEnd = complete ? newline : scanLimit;
      final end = complete ? newline + 1 : scanLimit;
      var line = text.substring(pos, contentEnd);
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      final wasInFence = fence != null;
      if (wasInFence) {
        final match = _fenceClose.firstMatch(line);
        if (match != null &&
            match.group(1)![0] == fence &&
            match.group(1)!.length >= fenceLength) {
          fence = null;
          fenceLength = 0;
        }
      } else {
        final match = _fenceOpen.firstMatch(line);
        if (match != null &&
            !(match.group(1)!.startsWith('`') &&
                match.group(2)!.contains('`'))) {
          fence = match.group(1)![0];
          fenceLength = match.group(1)!.length;
        }
      }
      if (end <= target) {
        if (fence == null) {
          lineEnd = end;
          if (line.trim().isEmpty) blankEnd = end;
        }
      } else if (wasInFence && fence == null) {
        // The target landed inside a fenced block; its closing line is the
        // first safe page boundary after the target.
        return _guardEnd(text, end);
      } else if (!wasInFence && fence == null) {
        // The target was already outside a fence; later fences belong to the
        // next page and must not extend this one.
        break;
      }
      if (!complete) break;
      pos = end;
    }
    if (fence != null) {
      if (hitCap) {
        // An oversized fence must not stall paging forever. Give up on
        // keeping it on one page, but keep the page size bounded.
        return _guardEnd(text, target);
      }
      // The closing fence has not arrived yet. Seal the text before the
      // opener, then wait for the closing line instead of splitting the
      // fence into a paragraph followed by a stray backtick block.
      final safe = lineEnd ?? blankEnd;
      return safe != null && safe >= minEnd ? safe : null;
    }
    if (blankEnd != null && blankEnd >= minEnd) return blankEnd;
    if (lineEnd != null && lineEnd >= minEnd) return lineEnd;
    return _guardEnd(text, target);
  }

  static int _guardEnd(String text, int end) {
    if (end >= text.length) return text.length;
    if (end > 0 &&
        _isHighSurrogate(text.codeUnitAt(end - 1)) &&
        _isLowSurrogate(text.codeUnitAt(end))) {
      return end - 1;
    }
    return end;
  }
}

bool _isHighSurrogate(int value) => value >= 0xd800 && value <= 0xdbff;
bool _isLowSurrogate(int value) => value >= 0xdc00 && value <= 0xdfff;
