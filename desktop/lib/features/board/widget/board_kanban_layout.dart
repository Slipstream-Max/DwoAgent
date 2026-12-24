part of 'board_kanban.dart';

/// The outer page owns vertical scrolling, and the board owns horizontal
/// scrolling. Publish a padded window in board coordinates, in coarse steps.
/// A scroll inside the same window only moves the existing paint layers.
class _BoardWindow extends InheritedModel<int> {
  const _BoardWindow({required this.area, required super.child});

  final Rect area;

  static Rect? of(BuildContext context, {int? column}) {
    final window = InheritedModel.inheritFrom<_BoardWindow>(
      context,
      aspect: column,
    );
    return column == null ? window?.area : window?._slice(column);
  }

  // Keep two viewports of cards per visible column. Stagger the boundaries
  // so columns don't all have to mount a batch of cards on the same frame.
  Rect _slice(int column) {
    final x = column * _columnStride;
    if (x + DwoMetrics.boardColumnWidth < area.left || x >= area.right) {
      return Rect.zero;
    }
    final height = area.height;
    final step = math.max(1.0, math.min(220.0, height / 4));
    final phase = column % 4 * step / 4;
    final start = math.max(0.0, area.top - height / 2 + phase);
    final top = (start / step).floor() * step;
    return Rect.fromLTWH(x, top, DwoMetrics.boardColumnWidth, 2 * height);
  }

  @override
  bool updateShouldNotify(_BoardWindow oldWidget) => area != oldWidget.area;

  @override
  bool updateShouldNotifyDependent(
    _BoardWindow oldWidget,
    Set<int> dependencies,
  ) => dependencies.any((column) => _slice(column) != oldWidget._slice(column));
}

const _columnStride = DwoMetrics.boardColumnWidth + DwoMetrics.boardColumnGap;
const _cardGap = DwoMetrics.boardColumnInnerGap;

class _CardDrag {
  String? id;
  double extent = 0;
}

typedef _TextMetrics = ({
  TextStyle style,
  TextScaler scaler,
  TextDirection direction,
  Locale? locale,
});

_TextMetrics _titleMetrics(BuildContext context) {
  var style = DefaultTextStyle.of(context).style.merge(DwoText.boardCardTitle);
  if (MediaQuery.boldTextOf(context)) {
    style = style.copyWith(fontWeight: FontWeight.bold);
  }
  return (
    style: style,
    scaler: MediaQuery.textScalerOf(context),
    direction: Directionality.of(context),
    locale: Localizations.maybeLocaleOf(context),
  );
}

/// Only text wrapping and the agent tag change the height of a card. Cache the
/// text height separately so moving cards or toggling a subtree can reuse it.
class _TitleHeights {
  _TitleHeights(this.metrics);

  final _TextMetrics metrics;
  final _heights = Expando<double>();

  double height(ShellSession session) {
    final cached = _heights[session];
    if (cached != null) return cached;
    var width =
        DwoMetrics.boardColumnWidth -
        DwoMetrics.boardColumnPadding.horizontal -
        DwoMetrics.boardCardPadding.horizontal;
    if (session.agent) {
      width -= DwoMetrics.boardCardLead + DwoMetrics.boardCardGap;
    }
    if (session.running || session.unread) {
      width -=
          DwoMetrics.boardCardGap +
          (session.running
              ? DwoMetrics.boardCardStateIcon
              : DwoMetrics.boardCardNewDot);
    }
    final painter = TextPainter(
      text: TextSpan(text: session.title, style: metrics.style),
      textDirection: metrics.direction,
      textScaler: metrics.scaler,
      locale: metrics.locale,
    )..layout(maxWidth: width);
    final titleHeight = painter.height;
    painter.dispose();
    _heights[session] = titleHeight;
    return titleHeight;
  }
}

typedef _Placement = ({
  ShellSession session,
  int root,
  double top,
  double height,
});

/// Each root and its expanded descendants form one drop target. Keep row
/// offsets independent of the transient gaps animated during a drag.
class _ColumnLayout {
  _ColumnLayout(this.sessions, this.titles) {
    for (var i = 0; i < sessions.length; i++) {
      roots.add(cards.length);
      _append(sessions[i], i);
    }
    roots.add(cards.length);
  }

  final List<ShellSession> sessions;
  final _TitleHeights titles;
  final cards = <_Placement>[];
  final roots = <int>[];
  final _expandedExtents = <int, double>{};
  double footer = DwoMetrics.boardColumnHeadHeight + _cardGap;

  void _append(ShellSession session, int root) {
    var height = titles.height(session);
    if (session.agent || session.running) {
      height = math.max(height, DwoMetrics.boardCardStateIcon);
    } else if (session.unread) {
      height = math.max(height, DwoMetrics.boardCardNewDot);
    }
    height += DwoMetrics.boardCardPadding.vertical;
    if (session.children.isNotEmpty) {
      height += DwoMetrics.boardCardTagGap + DwoMetrics.boardCardTagHeight;
    }
    final index = cards.length;
    cards.add((session: session, root: root, top: footer, height: height));
    footer += height + _cardGap;
    if (session.boardExpanded) {
      for (final child in session.children) {
        _append(child, root);
      }
      _expandedExtents[index] = footer - cards[index].top;
    }
  }

  double topOfRoot(int index) =>
      index == sessions.length ? footer : cards[roots[index]].top;

  double extentOf(int index) =>
      _expandedExtents[index] ?? cards[index].height + _cardGap;

  int firstVisible(double y, double Function(int) shift) {
    var lo = 0;
    var hi = cards.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      final card = cards[mid];
      if (card.top + card.height + shift(card.root) < y) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  int gapAt(double y, double Function(int) shift) {
    var lo = 0;
    var hi = sessions.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      final center = (topOfRoot(mid) + topOfRoot(mid + 1) - _cardGap) / 2;
      if (center + shift(mid) < y) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }
}
