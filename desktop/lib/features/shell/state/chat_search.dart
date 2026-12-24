import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown/markdown.dart' as md;

import '../model/chat_models.dart';

/// Maximum number of matches indexed per search to keep regex queries such as
/// `.` responsive even on very long transcripts.
const int chatSearchMaxMatches = 5000;

/// Immutable search query configuration for in-session search.
@immutable
class ChatSearchQuery {
  const ChatSearchQuery({
    this.text = '',
    this.matchCase = false,
    this.wholeWord = false,
    this.useRegex = false,
  });

  final String text;
  final bool matchCase;
  final bool wholeWord;
  final bool useRegex;

  bool get isEmpty => text.isEmpty;

  ChatSearchQuery copyWith({
    String? text,
    bool? matchCase,
    bool? wholeWord,
    bool? useRegex,
  }) => ChatSearchQuery(
    text: text ?? this.text,
    matchCase: matchCase ?? this.matchCase,
    wholeWord: wholeWord ?? this.wholeWord,
    useRegex: useRegex ?? this.useRegex,
  );

  /// Compiles this query into a [RegExp].
  ///
  /// Returns `(null, false)` for an empty query and `(null, true)` when
  /// [useRegex] is enabled and [text] is not a valid regular expression.
  (RegExp? matcher, bool invalidRegex) compile() {
    if (text.isEmpty) return (null, false);
    final raw = useRegex ? text : RegExp.escape(text);
    final String pattern;
    if (!wholeWord) {
      pattern = raw;
    } else if (useRegex) {
      pattern = r'\b(?:' + raw + r')\b';
    } else {
      final startsWord = _isAsciiWord(text.codeUnitAt(0));
      final endsWord = _isAsciiWord(text.codeUnitAt(text.length - 1));
      final prefix = startsWord ? r'(?<![A-Za-z0-9_])' : '';
      final suffix = endsWord ? r'(?![A-Za-z0-9_])' : '';
      pattern = '$prefix$raw$suffix';
    }
    try {
      return (RegExp(pattern, caseSensitive: matchCase), false);
    } on FormatException {
      return (null, true);
    }
  }

  static bool _isAsciiWord(int codeUnit) =>
      (codeUnit >= 0x30 && codeUnit <= 0x39) ||
      (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
      (codeUnit >= 0x61 && codeUnit <= 0x7A) ||
      codeUnit == 0x5F;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatSearchQuery &&
          other.text == text &&
          other.matchCase == matchCase &&
          other.wholeWord == wholeWord &&
          other.useRegex == useRegex;

  @override
  int get hashCode => Object.hash(text, matchCase, wholeWord, useRegex);
}

/// Result returned by backend `session.search` RPC.
@immutable
class ChatSessionSearchResult {
  const ChatSessionSearchResult({
    this.invalidRegex = false,
    this.truncated = false,
    this.totalMatches = 0,
    this.turnMatchCounts = const {},
  });

  static const empty = ChatSessionSearchResult();

  final bool invalidRegex;
  final bool truncated;
  final int totalMatches;
  final Map<String, int> turnMatchCounts;
}

/// A single indexed search hit within a session transcript.
@immutable
class ChatSearchMatch {
  const ChatSearchMatch({
    required this.globalIndex,
    required this.turnIndex,
    this.turnId,
    required this.turnIdentity,
    required this.targetId,
    required this.localIndex,
    required this.inCompletedProcess,
    this.toolGroupId,
    this.turnMatchIndex = 0,
    this.unloaded = false,
    this.truncatedOverflow = false,
  });

  final int globalIndex;
  final int turnIndex;
  final String? turnId;
  final String turnIdentity;
  final String targetId;
  final int localIndex;

  /// True when the match lives inside a completed turn's collapsible `工作过程`.
  final bool inCompletedProcess;

  /// Non-null when the match is a terminal summary inside a multi-tool group
  /// that may be collapsed.
  final String? toolGroupId;

  /// 0-based index of this match within its turn; used to preserve exact
  /// position when an unloaded historical turn hydrates into live widgets.
  final int turnMatchIndex;

  /// True for matches belonging to an unloaded historical turn returned by
  /// backend `session.search` prior to on-demand turn hydration.
  final bool unloaded;

  /// True for matches beyond the 16KB Spine prose cap returned by backend
  /// `session.search` prior to single-turn detail hydration (`radius = 0`).
  final bool truncatedOverflow;
}

/// Complete search result snapshot shared across a single `ChatSurface`.
@immutable
class ChatSearchSnapshot {
  const ChatSearchSnapshot({
    required this.open,
    required this.query,
    required this.matcher,
    required this.invalidRegex,
    required this.matches,
    required this.activeIndex,
    required this.truncated,
    required this.matchCountsByTarget,
    this.indexing = false,
  });

  static const closed = ChatSearchSnapshot(
    open: false,
    query: ChatSearchQuery(),
    matcher: null,
    invalidRegex: false,
    matches: [],
    activeIndex: -1,
    truncated: false,
    matchCountsByTarget: {},
    indexing: false,
  );

  final bool open;
  final ChatSearchQuery query;
  final RegExp? matcher;
  final bool invalidRegex;
  final List<ChatSearchMatch> matches;
  final int activeIndex;
  final bool truncated;
  final Map<String, int> matchCountsByTarget;

  /// True while unloaded historical turns are still being indexed in the
  /// background for full-session search.
  final bool indexing;

  bool get isActive => open && matcher != null && !invalidRegex;

  ChatSearchMatch? get activeMatch =>
      activeIndex >= 0 && activeIndex < matches.length
      ? matches[activeIndex]
      : null;

  int? activeLocalIndexFor(String targetId) {
    final active = activeMatch;
    if (active == null || active.targetId != targetId) return null;
    return active.localIndex;
  }

  bool hasMatchesInTarget(String targetId) =>
      (matchCountsByTarget[targetId] ?? 0) > 0;

  ChatSearchSnapshot withActiveIndex(int nextIndex) {
    if (matches.isEmpty) {
      return ChatSearchSnapshot(
        open: open,
        query: query,
        matcher: matcher,
        invalidRegex: invalidRegex,
        matches: matches,
        activeIndex: -1,
        truncated: truncated,
        matchCountsByTarget: matchCountsByTarget,
        indexing: indexing,
      );
    }
    final normalized =
        ((nextIndex % matches.length) + matches.length) % matches.length;
    return ChatSearchSnapshot(
      open: open,
      query: query,
      matcher: matcher,
      invalidRegex: invalidRegex,
      matches: matches,
      activeIndex: normalized,
      truncated: truncated,
      matchCountsByTarget: matchCountsByTarget,
      indexing: indexing,
    );
  }
}

/// Mutable carrier updated during build with the UTF-16 character start offset
/// of the active match inside the `RenderParagraph` anchored by
/// [ChatSearchScope.activeAnchorKey].
class ChatSearchActiveCaret {
  int? charOffset;
  int? plainLength;

  void reset() {
    charOffset = null;
    plainLength = null;
  }

  void set(int offset, int length) {
    charOffset = offset;
    plainLength = length;
  }
}

/// Provides live in-session search state down the `ChatBody` subtree without
/// passing highlight parameters through every intermediate layout widget.
class ChatSearchScope extends InheritedWidget {
  const ChatSearchScope({
    super.key,
    required this.snapshot,
    required this.activeAnchorKey,
    required this.activeCaret,
    required super.child,
  });

  final ChatSearchSnapshot snapshot;
  final GlobalKey activeAnchorKey;
  final ChatSearchActiveCaret activeCaret;

  static ChatSearchScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatSearchScope>();

  @override
  bool updateShouldNotify(covariant ChatSearchScope oldWidget) =>
      oldWidget.snapshot != snapshot ||
      oldWidget.activeAnchorKey != activeAnchorKey;
}

/// Target id helpers shared between the search indexer and `ChatBody` widgets.
abstract final class ChatSearchTargetIds {
  static String question(String turnIdentity) => '$turnIdentity:question';

  static String userMessage(String turnIdentity, String messageId, int index) =>
      '$turnIdentity:user:$messageId:$index';

  static String paragraph(String turnIdentity, int blockIndex) =>
      '$turnIdentity:paragraph:$blockIndex';

  static String toolGroup(String turnIdentity, int blockIndex) =>
      '$turnIdentity:group:$blockIndex';

  static String terminalRun(
    String turnIdentity,
    int blockIndex,
    int toolIndex,
  ) => '$turnIdentity:run:$blockIndex:$toolIndex';
}

/// Mirrors `_finalAnswerIndex` in `chat_body.dart` so indexing knows which
/// completed-turn blocks live inside the collapsible `工作过程` section.
int finalAnswerIndexOf(List<ShellChatBlock> blocks) {
  final lastNonNotice = blocks.lastIndexWhere(
    (block) => block is! ShellChatNotice,
  );
  return lastNonNotice >= 0 && blocks[lastNonNotice] is ShellChatParagraph
      ? lastNonNotice
      : -1;
}

/// Indexes all searchable text across the full session:
/// - Loaded turns in [conversation] are scanned directly (live streaming text,
///   user prompts, rendered Markdown answers, and terminal summary titles).
/// - Unloaded historical turns (`loaded == false`) use per-turn match counts
///   returned by the backend `session.search` RPC without pulling full history
///   text into memory.
///
/// Other tool processes (thoughts, reads, diffs, terminal output, activities)
/// are intentionally excluded.
ChatSearchSnapshot buildChatSearchSnapshot({
  required bool open,
  required ChatSearchQuery query,
  required List<ShellChatTurn> conversation,
  required List<String> Function(String markdown) extractMarkdownSegments,
  ChatSessionSearchResult? remoteResult,
  List<ShellChatTurnIndexItem> rawTurnIndex = const [],
  bool indexing = false,
  int preferredActiveIndex = 0,
  ChatSearchMatch? preserveMatch,
}) {
  if (!open) return ChatSearchSnapshot.closed;
  final (matcher, localInvalidRegex) = query.compile();
  final invalidRegex =
      localInvalidRegex || (remoteResult?.invalidRegex ?? false);
  if (matcher == null || invalidRegex) {
    return ChatSearchSnapshot(
      open: true,
      query: query,
      matcher: null,
      invalidRegex: invalidRegex,
      matches: const [],
      activeIndex: -1,
      truncated: false,
      matchCountsByTarget: const {},
      indexing: indexing,
    );
  }

  // Attribute backend per-turn hit counts to unloaded slots in `conversation`.
  // Unloaded internal continuation turns omitted by `chat_state.dart` fold
  // onto their preceding unloaded logical turn slot so counts stay 1:1.
  final unloadedCountsBySlotId = <String, int>{};
  final remoteCounts = remoteResult?.turnMatchCounts ?? const <String, int>{};
  if (remoteCounts.isNotEmpty) {
    final loadedOwnedIds = <String>{
      for (final slot in conversation)
        if (slot.loaded) ...[
          if (slot.id != null) slot.id!,
          ...slot.mergedTurnIds,
        ],
    };
    final unloadedSlotIds = <String>{
      for (final slot in conversation)
        if (!slot.loaded && slot.id != null) slot.id!,
    };
    final visitedRawIds = <String>{};
    String? lastUnloadedSlotId;
    for (final item in rawTurnIndex) {
      visitedRawIds.add(item.id);
      if (loadedOwnedIds.contains(item.id)) {
        lastUnloadedSlotId = null;
        continue;
      }
      if (unloadedSlotIds.contains(item.id)) {
        lastUnloadedSlotId = item.id;
      }
      final count = remoteCounts[item.id] ?? 0;
      if (count > 0 && lastUnloadedSlotId != null) {
        unloadedCountsBySlotId[lastUnloadedSlotId] =
            (unloadedCountsBySlotId[lastUnloadedSlotId] ?? 0) + count;
      }
    }
    for (final entry in remoteCounts.entries) {
      if (visitedRawIds.contains(entry.key) ||
          loadedOwnedIds.contains(entry.key) ||
          !unloadedSlotIds.contains(entry.key) ||
          entry.value <= 0) {
        continue;
      }
      unloadedCountsBySlotId[entry.key] =
          (unloadedCountsBySlotId[entry.key] ?? 0) + entry.value;
    }
  }

  final matches = <ChatSearchMatch>[];
  final countsByTarget = <String, int>{};
  var truncated = remoteResult?.truncated ?? false;

  for (var turnIndex = 0; turnIndex < conversation.length; turnIndex++) {
    if (matches.length >= chatSearchMaxMatches) {
      truncated = true;
      break;
    }
    final slot = conversation[turnIndex];
    final turnId = slot.id;
    final identity = turnId ?? '$turnIndex';

    if (!slot.loaded) {
      final count = turnId == null ? 0 : (unloadedCountsBySlotId[turnId] ?? 0);
      for (var i = 0; i < count; i++) {
        if (matches.length >= chatSearchMaxMatches) {
          truncated = true;
          break;
        }
        matches.add(
          ChatSearchMatch(
            globalIndex: matches.length,
            turnIndex: turnIndex,
            turnId: turnId,
            turnIdentity: identity,
            targetId: '$identity:unloaded:$i',
            localIndex: 0,
            inCompletedProcess: false,
            turnMatchIndex: i,
            unloaded: true,
          ),
        );
      }
      continue;
    }

    var turnMatchCursor = 0;

    void scanSegments({
      required String targetId,
      required Iterable<String> segments,
      required bool inCompletedProcess,
      String? toolGroupId,
    }) {
      var localIndex = 0;
      for (final segment in segments) {
        if (segment.isEmpty) continue;
        for (final match in matcher.allMatches(segment)) {
          if (match.end <= match.start) continue;
          if (matches.length >= chatSearchMaxMatches) {
            truncated = true;
            break;
          }
          matches.add(
            ChatSearchMatch(
              globalIndex: matches.length,
              turnIndex: turnIndex,
              turnId: turnId,
              turnIdentity: identity,
              targetId: targetId,
              localIndex: localIndex++,
              inCompletedProcess: inCompletedProcess,
              toolGroupId: toolGroupId,
              turnMatchIndex: turnMatchCursor++,
            ),
          );
        }
        if (truncated) break;
      }
      if (localIndex > 0) {
        countsByTarget[targetId] = localIndex;
      }
    }

    if (slot.question case final question? when question.isNotEmpty) {
      scanSegments(
        targetId: ChatSearchTargetIds.question(identity),
        segments: [question],
        inCompletedProcess: false,
      );
      if (truncated) break;
    }

    final answerIndex = slot.completed ? finalAnswerIndexOf(slot.blocks) : -1;

    for (var blockIndex = 0; blockIndex < slot.blocks.length; blockIndex++) {
      if (truncated) break;
      final block = slot.blocks[blockIndex];
      final inProcess = answerIndex >= 0 && blockIndex < answerIndex;
      switch (block) {
        case ShellChatUserMessage(:final id, :final text):
          if (text.isEmpty) break;
          // Steering prompts stay visible outside `工作过程` even when folded.
          scanSegments(
            targetId: ChatSearchTargetIds.userMessage(identity, id, blockIndex),
            segments: [text],
            inCompletedProcess: false,
          );
        case ShellChatSessionMessage(:final title, :final text):
          scanSegments(
            targetId: ChatSearchTargetIds.paragraph(identity, blockIndex),
            segments: [title, if (text.isNotEmpty) text],
            inCompletedProcess: false,
          );
        case ShellChatParagraph(:final text):
          if (text.isEmpty) break;
          scanSegments(
            targetId: ChatSearchTargetIds.paragraph(identity, blockIndex),
            segments: extractMarkdownSegments(text),
            inCompletedProcess: inProcess,
          );
        case ShellChatToolGroup(:final tools):
          final groupId = tools.length > 1
              ? ChatSearchTargetIds.toolGroup(identity, blockIndex)
              : null;
          for (var toolIndex = 0; toolIndex < tools.length; toolIndex++) {
            if (truncated) break;
            final tool = tools[toolIndex];
            if (tool is! ShellChatRun) continue;
            final title = tool.displayTitle;
            if (title.isEmpty) continue;
            scanSegments(
              targetId: ChatSearchTargetIds.terminalRun(
                identity,
                blockIndex,
                toolIndex,
              ),
              segments: [title],
              inCompletedProcess: inProcess,
              toolGroupId: groupId,
            );
          }
        case ShellChatPageLink():
        case ShellChatNotice():
          break;
      }
    }

    if (!truncated &&
        slot.spineTruncated &&
        !slot.detailLoaded &&
        remoteCounts.isNotEmpty) {
      var remoteTotal = turnId == null ? 0 : (remoteCounts[turnId] ?? 0);
      for (final mergedId in slot.mergedTurnIds) {
        remoteTotal += remoteCounts[mergedId] ?? 0;
      }
      final extra = remoteTotal - turnMatchCursor;
      for (var i = 0; i < extra; i++) {
        if (matches.length >= chatSearchMaxMatches) {
          truncated = true;
          break;
        }
        matches.add(
          ChatSearchMatch(
            globalIndex: matches.length,
            turnIndex: turnIndex,
            turnId: turnId,
            turnIdentity: identity,
            targetId: '$identity:truncated:$i',
            localIndex: i,
            inCompletedProcess: false,
            turnMatchIndex: turnMatchCursor++,
            truncatedOverflow: true,
          ),
        );
      }
    }
  }

  var activeIndex = -1;
  if (matches.isNotEmpty) {
    if (preserveMatch != null) {
      activeIndex = matches.indexWhere(
        (m) =>
            m.turnIdentity == preserveMatch.turnIdentity &&
            m.targetId == preserveMatch.targetId &&
            m.localIndex == preserveMatch.localIndex,
      );
      // When an unloaded historical turn hydrates (or merges with a neighbor),
      // preserve the exact within-turn match offset.
      if (activeIndex < 0 && preserveMatch.turnId != null) {
        final targetTurnId = preserveMatch.turnId!;
        final turnMatchIndices = <int>[
          for (var i = 0; i < matches.length; i++)
            if (matches[i].turnId == targetTurnId ||
                conversation[matches[i].turnIndex].ownsTurnId(targetTurnId))
              i,
        ];
        if (turnMatchIndices.isNotEmpty) {
          final clamped = preserveMatch.turnMatchIndex.clamp(
            0,
            turnMatchIndices.length - 1,
          );
          activeIndex = turnMatchIndices[clamped];
        }
      }
    }
    if (activeIndex < 0) {
      activeIndex = preferredActiveIndex.clamp(0, matches.length - 1);
    }
  }

  return ChatSearchSnapshot(
    open: true,
    query: query,
    matcher: matcher,
    invalidRegex: false,
    matches: matches,
    activeIndex: activeIndex,
    truncated: truncated,
    matchCountsByTarget: countsByTarget,
    indexing: indexing,
  );
}

/// Extracts the exact ordered plain-text segments that `MarkdownBuilder`
/// produces as searchable `Text.rich` / `_CodeBlock` nodes for [data].
///
/// Inline `WidgetSpan` nodes (inline LaTeX, inline SVG) are represented by
/// `'\uFFFC'` (`PlaceholderSpan.placeholderCodeUnit`), matching Flutter's
/// `RenderParagraph` text layout 1:1.
List<String> extractMarkdownSearchSegments(
  String data, {
  required List<md.BlockSyntax> blockSyntaxes,
  required List<md.InlineSyntax> inlineSyntaxes,
  bool softLineBreak = false,
}) {
  if (data.isEmpty) return const [];
  final document = md.Document(
    blockSyntaxes: blockSyntaxes,
    inlineSyntaxes: inlineSyntaxes,
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  final lines = const LineSplitter().convert(data);
  final nodes = document.parseLines(lines);
  final collector = _MarkdownSegmentCollector(softLineBreak: softLineBreak);
  for (final node in nodes) {
    node.accept(collector);
  }
  collector.flush();
  return collector.segments;
}

class _MarkdownSegmentCollector implements md.NodeVisitor {
  _MarkdownSegmentCollector({required this.softLineBreak});

  static const _blockTags = <String>{
    'p',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'li',
    'blockquote',
    'pre',
    'ol',
    'ul',
    'hr',
    'table',
    'thead',
    'tbody',
    'tr',
    'th',
    'td',
    'section',
    'mermaid',
    'svg',
    'svg-markup',
  };
  static const _skipBlockTags = <String>{'mermaid', 'svg', 'svg-markup'};
  static const _leadingSpaceTags = <String>{'ul', 'ol', 'li', 'p', 'br'};
  static final _leadingSpaces = RegExp(r'^ *');
  static final _softBreak = RegExp(r' ?\n *');

  final bool softLineBreak;
  final List<String> segments = <String>[];
  final StringBuffer _inline = StringBuffer();
  String? _lastVisitedTag;
  int _blockDepth = 0;

  void flush() {
    if (_inline.isNotEmpty) {
      segments.add(_inline.toString());
      _inline.clear();
    }
  }

  @override
  bool visitElementBefore(md.Element element) {
    final tag = element.tag;
    _lastVisitedTag = tag;

    if (tag == 'pre') {
      flush();
      var code = element.textContent;
      if (code.endsWith('\n')) code = code.substring(0, code.length - 1);
      if (code.isNotEmpty) segments.add(code);
      return false;
    }

    if (_skipBlockTags.contains(tag)) {
      flush();
      return false;
    }

    if (tag == 'latex') {
      if (element.attributes['MathStyle'] == 'display') {
        flush();
      } else if (element.textContent.trim().isNotEmpty) {
        _inline.write('\uFFFC');
      }
      return false;
    }

    if (tag == 'svg-markup-inline') {
      if (element.textContent.trim().isNotEmpty) {
        _inline.write('\uFFFC');
      }
      return false;
    }

    if (tag == 'img') {
      flush();
      return false;
    }

    if (tag == 'br') {
      _inline.write('\n');
      return false;
    }

    if (tag == 'a') {
      final hasContent = _hasLinkContent(element);
      if (!hasContent) return false;
    }

    if (_blockTags.contains(tag)) {
      flush();
      _blockDepth++;
    }
    return true;
  }

  bool _hasLinkContent(md.Node node) {
    if (node is md.Text) return true;
    if (node is md.Element) {
      if (node.children != null && node.children!.isNotEmpty) {
        return node.children!.any(_hasLinkContent);
      }
      return node.attributes.containsKey('alt');
    }
    return false;
  }

  @override
  void visitText(md.Text text) {
    if (_blockDepth == 0) return;
    var value = text.text;
    if (_leadingSpaceTags.contains(_lastVisitedTag)) {
      value = value.replaceAll(_leadingSpaces, '');
    }
    if (!softLineBreak) {
      value = value.replaceAll(_softBreak, ' ');
    }
    _inline.write(value);
    _lastVisitedTag = null;
  }

  @override
  void visitElementAfter(md.Element element) {
    final tag = element.tag;
    if (_blockTags.contains(tag)) {
      flush();
      if (_blockDepth > 0) _blockDepth--;
    }
    _lastVisitedTag = tag;
  }
}

/// Result of decorating a [TextSpan] or plain string with search highlights.
class HighlightSpanResult {
  const HighlightSpanResult({
    required this.span,
    required this.matchCount,
    this.activeCharOffset,
    this.plainLength = 0,
  });

  final TextSpan span;
  final int matchCount;
  final int? activeCharOffset;
  final int plainLength;
}

/// Highlights matches of [matcher] in a plain string [text].
HighlightSpanResult highlightPlainText({
  required String text,
  required TextStyle style,
  required RegExp matcher,
  required Color matchColor,
  required Color activeMatchColor,
  required int startMatchIndex,
  required int? activeLocalIndex,
}) => highlightInlineSpan(
  root: TextSpan(text: text, style: style),
  matcher: matcher,
  matchColor: matchColor,
  activeMatchColor: activeMatchColor,
  startMatchIndex: startMatchIndex,
  activeLocalIndex: activeLocalIndex,
);

/// Highlights matches of [matcher] across an arbitrary nested [InlineSpan] tree
/// while preserving styles, gesture recognizers, semantics, and [WidgetSpan]s.
HighlightSpanResult highlightInlineSpan({
  required InlineSpan root,
  required RegExp matcher,
  required Color matchColor,
  required Color activeMatchColor,
  required int startMatchIndex,
  required int? activeLocalIndex,
}) {
  final leaves = <_SpanLeaf>[];
  final buffer = StringBuffer();

  void collect(
    InlineSpan span,
    TextStyle? inheritedStyle,
    GestureRecognizer? inheritedRec,
  ) {
    if (span is TextSpan) {
      final resolvedStyle = inheritedStyle != null
          ? inheritedStyle.merge(span.style)
          : span.style;
      final resolvedRec = span.recognizer ?? inheritedRec;
      if (span.text case final text? when text.isNotEmpty) {
        final start = buffer.length;
        buffer.write(text);
        leaves.add(
          _SpanLeaf.text(
            start: start,
            end: buffer.length,
            text: text,
            style: resolvedStyle,
            recognizer: resolvedRec,
            semanticsLabel: span.semanticsLabel,
            mouseCursor: span.mouseCursor,
          ),
        );
      }
      if (span.children case final children?) {
        for (final child in children) {
          collect(child, resolvedStyle, resolvedRec);
        }
      }
    } else if (span is WidgetSpan) {
      final start = buffer.length;
      buffer.write('\uFFFC');
      leaves.add(
        _SpanLeaf.widget(start: start, end: buffer.length, span: span),
      );
    } else {
      final start = buffer.length;
      buffer.write('\uFFFC');
      leaves.add(_SpanLeaf.other(start: start, end: buffer.length, span: span));
    }
  }

  collect(root, null, null);
  final plain = buffer.toString();
  if (plain.isEmpty) {
    return HighlightSpanResult(
      span: root is TextSpan ? root : TextSpan(children: [root]),
      matchCount: 0,
      plainLength: 0,
    );
  }

  final hits = <(int start, int end, int localIndex)>[];
  var cursor = startMatchIndex;
  int? activeOffset;
  for (final match in matcher.allMatches(plain)) {
    if (match.end <= match.start) continue;
    final idx = cursor++;
    hits.add((match.start, match.end, idx));
    if (activeLocalIndex != null && idx == activeLocalIndex) {
      activeOffset = match.start;
    }
  }

  if (hits.isEmpty) {
    return HighlightSpanResult(
      span: root is TextSpan ? root : TextSpan(children: [root]),
      matchCount: 0,
      plainLength: plain.length,
    );
  }

  final rebuilt = <InlineSpan>[];
  var hitIdx = 0;

  for (final leaf in leaves) {
    if (leaf.span != null) {
      rebuilt.add(leaf.span!);
      continue;
    }
    while (hitIdx < hits.length && hits[hitIdx].$2 <= leaf.start) {
      hitIdx++;
    }
    var pos = leaf.start;
    var scan = hitIdx;
    while (scan < hits.length && hits[scan].$1 < leaf.end) {
      final (mStart, mEnd, localIdx) = hits[scan];
      final segStart = mStart > pos ? mStart : pos;
      final segEnd = mEnd < leaf.end ? mEnd : leaf.end;

      if (segStart > pos) {
        rebuilt.add(
          TextSpan(
            text: leaf.text!.substring(pos - leaf.start, segStart - leaf.start),
            style: leaf.style,
            recognizer: leaf.recognizer,
            semanticsLabel: leaf.semanticsLabel,
            mouseCursor: leaf.mouseCursor,
          ),
        );
      }
      if (segEnd > segStart) {
        final isActive =
            activeLocalIndex != null && localIdx == activeLocalIndex;
        final highlightBg = isActive ? activeMatchColor : matchColor;
        rebuilt.add(
          TextSpan(
            text: leaf.text!.substring(
              segStart - leaf.start,
              segEnd - leaf.start,
            ),
            style: (leaf.style ?? const TextStyle()).copyWith(
              backgroundColor: highlightBg,
            ),
            recognizer: leaf.recognizer,
            semanticsLabel: leaf.semanticsLabel,
            mouseCursor: leaf.mouseCursor,
          ),
        );
      }
      pos = segEnd;
      if (mEnd <= leaf.end) {
        scan++;
      } else {
        break;
      }
    }
    if (pos < leaf.end) {
      rebuilt.add(
        TextSpan(
          text: leaf.text!.substring(pos - leaf.start),
          style: leaf.style,
          recognizer: leaf.recognizer,
          semanticsLabel: leaf.semanticsLabel,
          mouseCursor: leaf.mouseCursor,
        ),
      );
    }
    hitIdx = scan;
  }

  return HighlightSpanResult(
    span: TextSpan(children: rebuilt),
    matchCount: hits.length,
    activeCharOffset: activeOffset,
    plainLength: plain.length,
  );
}

class _SpanLeaf {
  const _SpanLeaf.text({
    required this.start,
    required this.end,
    required this.text,
    required this.style,
    required this.recognizer,
    required this.semanticsLabel,
    required this.mouseCursor,
  }) : span = null;

  const _SpanLeaf.widget({
    required this.start,
    required this.end,
    required WidgetSpan this.span,
  }) : text = null,
       style = null,
       recognizer = null,
       semanticsLabel = null,
       mouseCursor = null;

  const _SpanLeaf.other({
    required this.start,
    required this.end,
    required InlineSpan this.span,
  }) : text = null,
       style = null,
       recognizer = null,
       semanticsLabel = null,
       mouseCursor = null;

  final int start;
  final int end;
  final String? text;
  final TextStyle? style;
  final GestureRecognizer? recognizer;
  final String? semanticsLabel;
  final MouseCursor? mouseCursor;
  final InlineSpan? span;
}
