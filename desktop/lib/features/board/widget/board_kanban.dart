import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../shell/model/shell_models.dart';
import '../../shell/state/shell_controller.dart';

part 'board_kanban_layout.dart';

/// 看板那一屏：项目下按分区排的那几列。
///
/// 一列 = 列头（色点 + 名字 + 计数 + 铅笔）+ 这个分区里的会话卡片 + 列尾那颗
/// 「新建会话」；列宽 248（稿子 220，用下来窄了点加到 248）、列距 16。
///
/// **列宽不跟着窗口压**：就排 248，四列 + 三个 16 的列距是 1040。我们默认窗口
/// 1192（侧栏 252 + 左右各 70）只剩 800，装不下就**横向滚**（看板都这个规矩），
/// 而不是把每列压窄：列一窄，卡片标题又开始折行、计数和铅笔也挤。窗口拉到
/// 1432（252 + 140 + 1040）以上，四列就全露出来了。
///
/// 竖着那一层是页面自己的滚动视图（见 `ProjectBoardPage`）；这一屏自己那条横向
/// 滚动**吃竖向滚轮**（见 `_onScroll`），不然第四列在默认窗口里够不着；装不下
/// 时两边还会压一层渐隐（见 `_EdgeFade`），别让列硬切在边缘上。
class BoardKanban extends ConsumerStatefulWidget {
  const BoardKanban({super.key, required this.project});

  static Widget sliver({required ShellProject project}) {
    final board = dwoSliverBox(BoardKanban(project: project));
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        return _BoardWindow(
          area: Rect.fromLTWH(
            0,
            constraints.scrollOffset,
            constraints.crossAxisExtent,
            constraints.viewportMainAxisExtent,
          ),
          child: board,
        );
      },
    );
  }

  final ShellProject project;

  @override
  ConsumerState<BoardKanban> createState() => _BoardKanbanState();
}

class _BoardKanbanState extends ConsumerState<BoardKanban> {
  final _scroll = ScrollController();

  /// 每一列一个 key —— 拖分区时量各列的真实矩形、算落点。
  final _columnKeys = <String, GlobalKey>{};

  final _drag = _CardDrag();
  _TitleHeights? _titles;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final metrics = _titleMetrics(context);
    if (_titles?.metrics != metrics) _titles = _TitleHeights(metrics);
  }

  @override
  void didUpdateWidget(BoardKanban oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project.sections != widget.project.sections) {
      final ids = widget.project.sections.map((s) => s.id).toSet();
      _columnKeys.removeWhere((id, _) => !ids.contains(id));
    }
  }

  /// 拖拽时**指针**在哪儿（全局坐标）。
  ///
  /// 别用 `DragTargetDetails.offset` —— 那是跟手那层（feedback）的左上角、不是
  /// 指针：卡片按抓着的那一点跟手，两者差一截抓点。指针的真值从板子这层
  /// `Listener` 拿（拖拽期间指针事件照常发给按下去那条路径上的 widget）。
  final _pointer = ValueNotifier<Offset?>(null);
  final _metricsTick = ValueNotifier<int>(0);

  /// 正拖着分区时的落点：插到第几列之前（`0..分区数`）。
  int? _sectionGap;

  /// 正拖着的那一列（`onWillAcceptWithDetails` 给的）。
  String? _draggedSectionId;

  /// 松手落位这一刻：让位口**不补动画**，直接换过去 —— 让出来的宽度本来就是一列
  /// （16 + 248），和落下来要占的一模一样，谁也不用再动。
  bool _snapSectionGap = false;

  /// 刚挪走那一列原来那块地方：留一个往回收的空位，摆在前一个「老邻居」（原来
  /// 排在它后面那一列）前面 —— 松手那一帧后面的列一动不动，再一起前移 / 后移。
  String? _drainBefore;

  GlobalKey _columnKey(String id) => _columnKeys.putIfAbsent(id, GlobalKey.new);

  /// 拖起那一列在项目里的位置（`null` = 量不着）。
  int? get _draggedSectionIndex {
    final id = _draggedSectionId;
    if (id == null) return null;
    final index = widget.project.sections.indexWhere(
      (section) => section.id == id,
    );
    return index < 0 ? null : index;
  }

  /// 这个落点画不画空槽：拖到**自己上下那两格** = 原地不动（松手顺序不变），
  /// 那两格什么都不画 —— 还在自家地盘上，再让出一块蓝色的就是噪音。
  bool _showsSectionSlot(int gap) {
    final own = _draggedSectionIndex;
    return own == null || (gap != own && gap != own + 1);
  }

  @override
  void dispose() {
    _pointer.dispose();
    _metricsTick.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 拖分区时算落点：量各列的真实矩形 —— 中线在指针前面的有几列，就插在第几
  /// 列**之前**（和卡片落点同一个口径）；空槽就插在那一格，后面的列自然往右
  /// 让（手机桌面那种到哪儿哪儿让位）。
  void _updateSectionGap() {
    final pointer = _pointer.value;
    if (pointer == null) return;

    final sections = widget.project.sections;
    var gap = 0;
    var end = sections.length;
    while (gap < end) {
      final mid = (gap + end) ~/ 2;
      final rect = _globalRect(_columnKey(sections[mid].id));
      if (rect == null) return;
      if (rect.center.dx < pointer.dx) {
        gap = mid + 1;
      } else {
        end = mid;
      }
    }
    if (gap != _sectionGap) setState(() => _sectionGap = gap);
  }

  void _clearSectionGap() {
    if (_sectionGap == null) return;
    setState(() => _sectionGap = null);
  }

  void _clearSectionDrain() {
    if (_drainBefore == null) return;
    setState(() => _drainBefore = null);
  }

  /// 竖向滚轮 → 横着滚。
  ///
  /// `Scrollable` 对横轴只认 `scrollDelta.dx`，普通鼠标滚轮给的只有 `dy` ——
  /// 摆不下的时候（默认窗口 800 装不下 1040）最后一列就只看得到半张、还够不着。
  /// 触摸板横滑（`dx != 0`）不动它，交给 `Scrollable` 自己。
  void _onScroll(PointerScrollEvent event) {
    if (event.scrollDelta.dx != 0 || !_scroll.hasClients) return;
    // 第一帧还没量完（`maxScrollExtent` 要是 null），这会儿别动。
    if (!_scroll.position.hasContentDimensions) return;
    final max = _scroll.position.maxScrollExtent;
    final next = (_scroll.offset + event.scrollDelta.dy).clamp(0.0, max);
    if (next != _scroll.offset) _scroll.jumpTo(next);
  }

  @override
  Widget build(BuildContext context) {
    final project = widget.project;

    if (project.sections.isEmpty) {
      // 理论上到不了这儿：新建项目时 Host 会补一个默认分区。真落到这儿了也
      // 得说一句，别留一片空白让人以为卡住了。
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text(
          context.tr('这个项目还没有分区'),
          style: DwoText.boardRowDesc.copyWith(
            color: context.dwo.textSecondary,
          ),
        ),
      );
    }

    if (_snapSectionGap) {
      // 这一帧过后就恢复（只有落位那一下要"直接放"）。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _snapSectionGap = false;
      });
    }

    // DragTarget updates its candidate list even for card drags. Retain the
    // board subtree when the order and the section gap have not changed.
    final board = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis == Axis.horizontal) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _metricsTick.value++;
          });
        }
        return false;
      },
      child: Stack(
        // `passthrough`：把父级的宽度原样交给那条横向滚动视图 —— 默认的
        // `loose` 会让它按内容的宽度（四列 1040）自己撑开，滚不动也裁不掉。
        fit: StackFit.passthrough,
        children: [
          Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent) _onScroll(event);
            },
            child: ListenableBuilder(
              listenable: _scroll,
              builder: (context, child) {
                final bounds = _BoardWindow.of(context);
                if (bounds == null) return child!;
                final left = _scroll.hasClients ? _scroll.offset : 0.0;
                final x = (left / _columnStride).floor() * _columnStride;
                return _BoardWindow(
                  area: Rect.fromLTRB(
                    x - _columnStride,
                    bounds.top,
                    x + bounds.width + 2 * _columnStride,
                    bounds.bottom,
                  ),
                  child: child!,
                );
              },
              child: dwoScrollView(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 列距也走"让位口"：不拖的时候它就是一格 16 的间距（首尾
                    // 是 0），拖到这儿时**动画**长到一列大小 —— 后面的列滑过去。
                    for (
                      var index = 0;
                      index <= project.sections.length;
                      index++
                    ) ...[
                      _ColumnBoundary(
                        active:
                            _sectionGap == index && _showsSectionSlot(index),
                        snap: _snapSectionGap,
                        leading: index == 0,
                        trailing: index == project.sections.length,
                      ),
                      if (index < project.sections.length) ...[
                        if (project.sections[index].id == _drainBefore)
                          _ColumnDrain(onDone: _clearSectionDrain),
                        RepaintBoundary(
                          key: ValueKey(project.sections[index].id),
                          child: _Column(
                            key: _columnKey(project.sections[index].id),
                            index: index,
                            projectId: project.id,
                            section: project.sections[index],
                            pointer: _pointer,
                            drag: _drag,
                            titles: _titles!,
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ),
          // 两边渐隐：哪边还有内容哪边才出现（`AnimatedOpacity` 淡入淡出）。
          // 盖在列上但不吃指针 —— 卡片照拖、滚轮照滚。
          Positioned.fill(
            child: IgnorePointer(
              child: _EdgeFades(controller: _scroll, metricsTick: _metricsTick),
            ),
          ),
        ],
      ),
    );
    // 板子这层盯指针的真位置（见 `_pointer` 的注释）：卡片和分区的落点都按它算。
    return Listener(
      onPointerDown: (event) => _pointer.value = event.position,
      onPointerMove: (event) => _pointer.value = event.position,
      // 整块看板也是分区（列）的投放区：拖着列头到哪儿，哪儿就空出一列的位置
      // —— 松手把整列挪过去（`ShellController.moveSection`）。
      child: DragTarget<ShellSection>(
        onWillAcceptWithDetails: (details) {
          // 记下拖的是哪一列（自己上下那两格不算落点）。
          _draggedSectionId = details.data.id;
          return true;
        },
        onMove: (_) => _updateSectionGap(),
        onLeave: (_) => _clearSectionGap(),
        onAcceptWithDetails: (details) {
          // 落点按**松手时**的指针再算一遍（这一格才是用户看到的）。
          _updateSectionGap();
          final before = _sectionGap;
          // 落下来就直接放：让位口这帧不补动画。
          _snapSectionGap = true;
          _clearSectionGap();
          if (before == null) return;

          // 原来那格也要收回去（真挪了位才收；落回自己上下两格 = 原地不动，不
          // 用）：空位摆到前一个「老邻居」前面，松手那一帧后面的列一步不动。
          final oldIndex = _draggedSectionIndex;
          final sections = widget.project.sections;
          if (oldIndex != null &&
              before != oldIndex &&
              before != oldIndex + 1 &&
              oldIndex + 1 < sections.length) {
            _drainBefore = sections[oldIndex + 1].id;
          }

          ref
              .read(shellControllerProvider.notifier)
              .moveSection(sectionId: details.data.id, before: before);
        },
        builder: (context, _, _) => board,
      ),
    );
  }
}

/// 看板两边那层渐隐：左边滚出内容了才淡、右边还有内容才淡。
///
/// 两件事（滚到哪儿 / 两边还剩多少）都要**布局完**才知道：`_scroll` 管前一件，
/// `ScrollMetricsNotification`（量完、尺寸变了都会发）管后一件。
class _EdgeFades extends StatefulWidget {
  const _EdgeFades({required this.controller, required this.metricsTick});

  final ScrollController controller;
  final ValueNotifier<int> metricsTick;

  @override
  State<_EdgeFades> createState() => _EdgeFadesState();
}

class _EdgeFadesState extends State<_EdgeFades> {
  @override
  void initState() {
    super.initState();
    // 第一帧只负责量：量完（`maxScrollExtent` 有了）再画一遍，两边的判断才对。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([widget.controller, widget.metricsTick]),
      builder: (context, _) {
        final controller = widget.controller;
        final position = controller.hasClients ? controller.position : null;
        // 还没量完就两边都不淡。
        final ready = position?.hasContentDimensions ?? false;
        final atStart = !ready || position!.pixels <= 0;
        final atEnd = !ready || position!.pixels >= position.maxScrollExtent;

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _EdgeFade(visible: !atStart, fromLeft: true),
            const Spacer(),
            _EdgeFade(visible: !atEnd, fromLeft: false),
          ],
        );
      },
    );
  }
}

/// 一条边缘渐隐：宽 [DwoMetrics.boardEdgeFade]，从页面底色淡到透明。
class _EdgeFade extends StatelessWidget {
  const _EdgeFade({required this.visible, required this.fromLeft});

  final bool visible;
  final bool fromLeft;

  @override
  Widget build(BuildContext context) {
    final surface = context.dwo.surface;

    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: const Duration(milliseconds: 150),
      child: SizedBox(
        width: DwoMetrics.boardEdgeFade,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: fromLeft ? Alignment.centerLeft : Alignment.centerRight,
              end: fromLeft ? Alignment.centerRight : Alignment.centerLeft,
              colors: [surface, surface.withValues(alpha: 0)],
            ),
          ),
        ),
      ),
    );
  }
}

/// A column keeps its full height even when most cards are outside the page.
/// Card moves only animate offsets in the affected column.
class _Column extends ConsumerStatefulWidget {
  const _Column({
    super.key,
    required this.projectId,
    required this.index,
    required this.section,
    required this.pointer,
    required this.drag,
    required this.titles,
  });

  final String projectId;
  final int index;
  final ShellSection section;
  final ValueNotifier<Offset?> pointer;
  final _CardDrag drag;
  final _TitleHeights titles;

  @override
  ConsumerState<_Column> createState() => _ColumnState();
}

class _ColumnState extends ConsumerState<_Column>
    with SingleTickerProviderStateMixin {
  late _ColumnLayout _layout = _ColumnLayout(
    widget.section.sessions,
    widget.titles,
  );
  final _cards = <int, Widget>{};
  int? _origin;
  int? _ownRoot;
  double _slotExtent = 0;

  // One clock for the opening slot and any gaps still closing. Rapid changes
  // start from the current positions, including a partially opened gap.
  late final _motion = AnimationController(
    vsync: this,
    duration: DwoMetrics.boardDropYield,
    value: 1,
  );
  Map<int, double> _closing = {};
  int? _opening;
  double _openingHeight = 0;

  double get _progress => Curves.easeOutCubic.transform(_motion.value);

  double _shift(int root) {
    if (_opening == null && _closing.isEmpty) return 0;
    final t = _progress;
    var offset = _opening != null && _opening! <= root
        ? t * _openingHeight
        : 0.0;
    if (t < 1) {
      for (final slot in _closing.entries) {
        if (slot.key <= root) offset += (1 - t) * slot.value;
      }
    }
    return offset;
  }

  void _moveGap(int? gap) {
    if (gap == _opening) return;
    final t = _progress;
    final remaining = <int, double>{
      for (final slot in _closing.entries)
        if (slot.value * (1 - t) > 0.1) slot.key: slot.value * (1 - t),
    };
    final previous = _opening;
    if (previous != null) {
      remaining[previous] = (remaining[previous] ?? 0) + _openingHeight * t;
    }
    _closing = remaining;
    _opening = gap;
    _openingHeight = _slotExtent;
    _motion.forward(from: 0);
  }

  void _startDrag(int index) {
    final card = _layout.cards[index];
    _origin = index;
    _ownRoot = _layout.roots[card.root] == index ? card.root : null;
    _slotExtent = _layout.extentOf(index);
    widget.drag
      ..id = card.session.id
      ..extent = _slotExtent;
  }

  void _endDrag(DraggableDetails details) {
    widget.drag.id = null;
    _origin = null;
    if (!details.wasAccepted) _ownRoot = null;
    if (mounted) setState(() {});
  }

  int? _gapAtPointer() {
    final point = widget.pointer.value;
    final box = context.findRenderObject() as RenderBox?;
    if (point == null || box == null || !box.hasSize) return null;
    final y = box.globalToLocal(point).dy - DwoMetrics.boardColumnPadding.top;
    return _layout.gapAt(y, _shift);
  }

  void _updateDrop() {
    final gap = _gapAtPointer();
    if (gap == null) return;
    final own = _ownRoot;
    _moveGap(own != null && (gap == own || gap == own + 1) ? null : gap);
  }

  @override
  void didUpdateWidget(covariant _Column oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sessions = widget.section.sessions;
    if (identical(sessions, oldWidget.section.sessions) &&
        widget.titles == oldWidget.titles) {
      return;
    }
    final previous = _layout;
    _layout = _ColumnLayout(sessions, widget.titles);
    _cards.clear();

    // On a cross-column drop keep the old block's space for the first frame,
    // then collapse it. Do not scan every pair of old and new sessions.
    final own = _ownRoot;
    if (own != null &&
        own < previous.sessions.length &&
        sessions.length < previous.sessions.length &&
        !sessions.any((s) => s.id == previous.sessions[own].id)) {
      _opening = null;
      _closing = {
        math.min(own, sessions.length): previous.extentOf(previous.roots[own]),
      };
      _motion.forward(from: 0);
    }
    if (widget.drag.id == null) {
      _ownRoot = null;
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  Widget _card(int index) {
    final session = _layout.cards[index].session;
    final controller = ref.read(shellControllerProvider.notifier);
    return RepaintBoundary(
      child: _Card(
        session: session,
        width:
            DwoMetrics.boardColumnWidth -
            DwoMetrics.boardColumnPadding.horizontal,
        onPressed: () => controller.openSession(session),
        onToggle: () => controller.toggleBoardSession(session.id),
        onDragStarted: () => _startDrag(index),
        onDragEnd: _endDrag,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final section = widget.section;
    final controller = ref.read(shellControllerProvider.notifier);
    final radius = BorderRadius.circular(DwoMetrics.boardColumnRadius);
    final head = _ColumnHead(section: section);
    final footer = _NewSession(
      onPressed: () => controller.newSessionInSection(
        projectId: widget.projectId,
        sectionId: section.id,
      ),
    );
    final body = AnimatedBuilder(
      animation: _motion,
      builder: (context, _) {
        final bottom = _layout.footer + _shift(_layout.sessions.length);
        const padding = DwoMetrics.boardColumnPadding;
        final height =
            padding.vertical + bottom + DwoMetrics.boardNewSessionHeight;
        final area = _BoardWindow.of(context, column: widget.index);
        final inView = area == null || !area.isEmpty;
        if (!inView && _origin == null) {
          _cards.clear();
          return SizedBox(width: DwoMetrics.boardColumnWidth, height: height);
        }

        final rows = _layout.cards;
        final start = area == null
            ? 0
            : _layout.firstVisible(area.top - padding.top, _shift);
        var end = start;
        if (inView) {
          while (end < rows.length &&
              (area == null ||
                  rows[end].top + padding.top + _shift(rows[end].root) <
                      area.bottom)) {
            end++;
          }
        }
        // Keep the source draggable alive when scrolling during a drag.
        final pinned = _origin;
        _cards.removeWhere(
          (index, _) => index != pinned && (index < start || index >= end),
        );
        Widget positionedCard(int index) {
          final card = rows[index];
          return Positioned(
            key: ValueKey(card.session.id),
            left: 0,
            right: 0,
            top: card.top + _shift(card.root),
            child: _cards.putIfAbsent(index, () => _card(index)),
          );
        }

        return Container(
          width: DwoMetrics.boardColumnWidth,
          height: height,
          padding: padding,
          decoration: BoxDecoration(
            color: section.color.withValues(alpha: DwoMetrics.boardColumnTint),
            borderRadius: radius,
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(top: 0, left: 0, right: 0, child: head),
              if (pinned != null &&
                  pinned < rows.length &&
                  (pinned < start || pinned >= end))
                positionedCard(pinned),
              for (var i = start; i < end; i++) positionedCard(i),
              Positioned(top: bottom, left: 0, right: 0, child: footer),
            ],
          ),
        );
      },
    );

    return DragTarget<ShellSession>(
      onWillAcceptWithDetails: (details) {
        final id = details.data.id;
        if (widget.drag.id == id) {
          if (_origin == null) _ownRoot = null;
          _slotExtent = widget.drag.extent;
        } else {
          // Flutter may hit-test the source before calling onDragStarted.
          final own = section.sessions.indexWhere((s) => s.id == id);
          _ownRoot = own < 0 ? null : own;
          _slotExtent = DwoMetrics.boardCardDropHeight + _cardGap;
        }
        return true;
      },
      onMove: (_) => _updateDrop(),
      onLeave: (_) => _moveGap(null),
      onAcceptWithDetails: (details) {
        final before = _gapAtPointer();
        _opening = null;
        _closing = {};
        _motion.value = 1;
        controller.moveSession(
          sessionId: details.data.id,
          sectionId: section.id,
          before: before,
        );
      },
      builder: (context, candidates, _) => Stack(
        children: [
          body,
          if (candidates.isNotEmpty)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    border: Border.all(color: dwo.accent),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

bool _hasRunningAgent(ShellSession session) =>
    session.children.any((child) => child.running || _hasRunningAgent(child));

/// 列头：色点 + 名字 + 计数 + 铅笔（稿子 `Col Head`，高 26）。
class _ColumnHead extends ConsumerWidget {
  const _ColumnHead({required this.section});

  final ShellSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;

    final head = SizedBox(
      height: DwoMetrics.boardColumnHeadHeight,
      child: Row(
        spacing: DwoMetrics.boardColumnHeadGap,
        children: [
          SizedBox(
            width: DwoMetrics.boardColumnDotSlot,
            height: DwoMetrics.boardColumnDotSlot,
            child: Center(
              child: Container(
                width: DwoMetrics.boardColumnDot,
                height: DwoMetrics.boardColumnDot,
                decoration: BoxDecoration(
                  color: section.color,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
          // 「名字 + 计数」占住中间那一格，铅笔钉在列头右缘。
          //
          // 名字 + 计数**不能**直接摆在 `Spacer()` 旁边：`Spacer` 也是 flex 1，
          // 两个一起分那份空档，名字只拿到一半、正常两个字的分区名都会被截成
          // 「进…」。包进 `Expanded` 之后，里面那对按各自的内容排，剩下的都归
          // 铅笔。
          Expanded(
            child: Row(
              spacing: DwoMetrics.boardColumnHeadGap,
              children: [
                Flexible(
                  child: Text(
                    section.name,
                    style: DwoText.boardColumnTitle.copyWith(
                      color: dwo.textPrimary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  '${section.count}',
                  style: DwoText.boardColumnCount.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          _EditSection(section: section),
        ],
      ),
    );

    // 列头就是这一列（分区）的抓手：拖着它换列序 —— 松手落在哪条缝里，由
    // `_BoardKanbanState` 按各列的真实矩形算。里面的铅笔照常点（拖拽要动起来
    // 才抢手势，单击还是它的）。
    return Draggable<ShellSection>(
      data: section,
      // 胶囊落在指针右下一点：指针大概按在它的左中上。
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedbackOffset: const Offset(-22, -12),
      feedback: _SectionDragChip(section: section),
      childWhenDragging: Opacity(
        opacity: DwoMetrics.boardCardGhostOpacity,
        child: head,
      ),
      child: MouseRegion(cursor: SystemMouseCursors.grab, child: head),
    );
  }
}

/// 列头那颗铅笔：开「分区设置」（稿子 `Popup · Section Settings`）。
class _EditSection extends ConsumerStatefulWidget {
  const _EditSection({required this.section});

  final ShellSection section;

  @override
  ConsumerState<_EditSection> createState() => _EditSectionState();
}

class _EditSectionState extends ConsumerState<_EditSection> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref
            .read(shellControllerProvider.notifier)
            .editSection(widget.section.id),
        child: Container(
          width: DwoMetrics.boardColumnEdit,
          height: DwoMetrics.boardColumnEdit,
          decoration: BoxDecoration(
            color: _hovered ? dwo.hover : null,
            borderRadius: BorderRadius.circular(
              DwoMetrics.boardColumnEditRadius,
            ),
          ),
          child: Center(
            child: Icon(
              FLucideIcons.pencil,
              size: DwoMetrics.boardColumnEditIcon,
              color: dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// 一张会话卡片：标题 + 右边那颗状态；底下有子 agent 的再挂一颗 `N agent`
/// 的 tag（点它摊开 / 收起 —— 看板自己的开关，不动侧栏）。
///
/// 卡片还能**拖**：拖起来那一层是同一张卡（`Overlay` 里没人给宽度，所以按
/// [width] 自己撑）加影子、歪一点放大一点，原位留一张淡下去的；落点由列
/// 那边按根会话的位置计算。
///
/// 行尾那颗：有子会话 → 收起 / 展开（收起指右、展开指上，和侧栏一个口径）；
/// 子 agent（Agent 跑的）→ `bot`；都没有就空着 —— 和会话那屏的行首一个道理。
class _Card extends StatelessWidget {
  const _Card({
    required this.onDragStarted,
    required this.onDragEnd,
    required this.session,
    required this.width,
    required this.onPressed,
    required this.onToggle,
  });

  final ShellSession session;
  final VoidCallback onDragStarted;
  final ValueChanged<DraggableDetails> onDragEnd;

  /// 卡片宽度 = 列宽扣掉列自己的左右内边距（跟手浮起来的那层也按它排）。
  final double width;

  final VoidCallback onPressed;

  /// 行尾那颗起作用（收起 / 展开子会话）。
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final radius = BorderRadius.circular(DwoMetrics.boardCardRadius);

    // 状态那颗：跑着是转圈（`$accent`），有新消息是 8×8 的 `$accent` 圆点；
    // 都不是就不画（稿子里大部分卡片右边是空的）。
    final Widget? state = session.running
        ? DwoStepSpinner(size: DwoMetrics.boardCardStateIcon, color: dwo.accent)
        : session.unread
        ? Container(
            width: DwoMetrics.boardCardNewDot,
            height: DwoMetrics.boardCardNewDot,
            decoration: BoxDecoration(
              color: dwo.accent,
              shape: BoxShape.circle,
            ),
          )
        : null;

    // 行尾那颗：子 agent（Agent 跑的）画 `bot`，别的不画。
    final Widget? lead = session.agent
        ? Icon(
            FLucideIcons.bot,
            size: DwoMetrics.boardCardLead,
            color: dwo.textSecondary,
          )
        : null;

    // 普通卡只有标题。需要图标或子会话标签时才添加横排和纵排布局。
    Widget content = Text(
      session.title,
      style: DwoText.boardCardTitle.copyWith(color: dwo.textPrimary),
    );
    if (lead != null || state != null) {
      content = Row(
        spacing: DwoMetrics.boardCardGap,
        children: [
          Expanded(child: content),
          ?lead,
          ?state,
        ],
      );
    }
    if (session.children.isNotEmpty) {
      final agents = session.totalCount - 1;
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: DwoMetrics.boardCardTagGap,
        children: [
          content,
          _AgentTag(
            label: _hasRunningAgent(session)
                ? '$agents agent running'
                : '$agents agent',
            expanded: session.boardExpanded,
            onPressed: onToggle,
          ),
        ],
      );
    }

    final border = BoxDecoration(
      borderRadius: radius,
      border: Border.all(
        color: dwo.borderSoft,
        width: DwoMetrics.hairlineOf(context),
      ),
    );
    Widget face({bool floating = false}) => MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: border,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: dwo.boardCard,
              borderRadius: radius,
              boxShadow: floating ? _dragShadow() : null,
            ),
            child: Padding(
              padding: DwoMetrics.boardCardPadding,
              child: content,
            ),
          ),
        ),
      ),
    );

    final card = face();
    return Draggable<ShellSession>(
      data: session,
      onDragStarted: onDragStarted,
      onDragEnd: onDragEnd,
      // 跟手那张：歪一点、放大一点、带影子（Trello 拿起来的那张卡）。
      feedback: Builder(
        builder: (_) => Transform.rotate(
          angle: DwoMetrics.boardCardDragTilt,
          child: Transform.scale(
            scale: DwoMetrics.boardCardDragScale,
            child: SizedBox(width: width, child: face(floating: true)),
          ),
        ),
      ),
      childWhenDragging: Opacity(
        opacity: DwoMetrics.boardCardGhostOpacity,
        child: card,
      ),
      child: card,
    );
  }
}

/// 卡片底下那颗小 tag（`N agent` / `N agent running`）：点一下（或者行尾那颗
/// 小箭头）把子 agent 摊出来 / 收回去。它自己接点击（`opaque` 让它好按一点），
/// 卡片本体的点击照旧是开会话。
class _AgentTag extends StatelessWidget {
  const _AgentTag({
    required this.label,
    required this.expanded,
    required this.onPressed,
  });

  final String label;
  final bool expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Container(
          height: DwoMetrics.boardCardTagHeight,
          padding: DwoMetrics.boardCardTagPadding,
          decoration: BoxDecoration(
            color: dwo.badgeDefaultFill,
            borderRadius: BorderRadius.circular(DwoMetrics.boardCardTagRadius),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.badge.copyWith(
                    color: dwo.badgeDefaultForeground,
                  ),
                ),
              ),
              Icon(
                expanded ? FLucideIcons.chevronUp : FLucideIcons.chevronDown,
                size: DwoMetrics.boardCardTagIcon,
                color: dwo.badgeDefaultForeground,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 列尾那颗「新建会话」（稿子 `New Session`：高 40、圆角 10、一圈 `$border-soft`）。
class _NewSession extends StatefulWidget {
  const _NewSession({required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<_NewSession> createState() => _NewSessionState();
}

class _NewSessionState extends State<_NewSession> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: Container(
          height: DwoMetrics.boardNewSessionHeight,
          decoration: BoxDecoration(
            color: _hovered ? dwo.hover : null,
            borderRadius: BorderRadius.circular(
              DwoMetrics.boardNewSessionRadius,
            ),
            border: Border.all(color: dwo.borderSoft),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: DwoMetrics.boardNewSessionGap,
            children: [
              Icon(
                FLucideIcons.plus,
                size: DwoMetrics.boardNewSessionIcon,
                color: dwo.textSecondary,
              ),
              Text(
                context.tr('新建会话'),
                style: DwoText.boardNewSession.copyWith(
                  color: dwo.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 分区版的"往下收"：原来那一格（一列 + 它后面那格列距）往回收，后面的列跟着
/// 前移 / 后移 —— 和让位口同一个时长、同一条曲线。
class _ColumnDrain extends StatelessWidget {
  const _ColumnDrain({required this.onDone});

  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(
      begin: DwoMetrics.boardColumnWidth + DwoMetrics.boardColumnGap,
      end: 0,
    ),
    duration: DwoMetrics.boardDropYield,
    curve: Curves.easeOutCubic,
    onEnd: onDone,
    builder: (context, value, _) => SizedBox(width: value),
  );
}

/// 列与列之间的"让位口"：不拖的时候它就是一格列距（中缝 16、首尾 0），拖到这儿
/// 时动画长到一列大小 —— 后面的列跟着滑过去。同样不画任何东西：让出来的就是一
/// 块空的板面，**让位动画自己说话**。
///
/// 空闲也要占住那 16（`Row` 的 `spacing` 撤了，列距就靠它）；首尾那两个在空闲
/// 时是 0 宽，不然行首 / 行尾会多出一截。
class _ColumnBoundary extends StatelessWidget {
  const _ColumnBoundary({
    required this.active,
    required this.snap,
    required this.leading,
    required this.trailing,
  });

  final bool active;

  /// 落位那一下不补动画（直接换过来）。
  final bool snap;

  final bool leading;
  final bool trailing;

  @override
  Widget build(BuildContext context) {
    final gap = DwoMetrics.boardColumnGap;
    final wing = leading || trailing ? 0.0 : gap;

    return AnimatedContainer(
      duration: snap ? Duration.zero : DwoMetrics.boardDropYield,
      curve: Curves.easeOutCubic,
      width: active
          ? wing + gap + DwoMetrics.boardColumnWidth
          : (leading || trailing ? 0 : gap),
    );
  }
}

/// 拖分区时跟着指针那颗胶囊：色点 + 名字 + 计数（列头的浮起版）。
class _SectionDragChip extends StatelessWidget {
  const _SectionDragChip({required this.section});

  final ShellSection section;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Container(
      padding: DwoMetrics.boardSectionChipPadding,
      decoration: BoxDecoration(
        color: dwo.boardCard,
        borderRadius: BorderRadius.circular(DwoMetrics.boardCardRadius),
        boxShadow: _dragShadow(),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: DwoMetrics.boardColumnHeadGap,
        children: [
          SizedBox(
            width: DwoMetrics.boardColumnDotSlot,
            height: DwoMetrics.boardColumnDotSlot,
            child: Center(
              child: Container(
                width: DwoMetrics.boardColumnDot,
                height: DwoMetrics.boardColumnDot,
                decoration: BoxDecoration(
                  color: section.color,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
          Text(
            section.name,
            style: DwoText.boardColumnTitle.copyWith(color: dwo.textPrimary),
          ),
          Text(
            '${section.count}',
            style: DwoText.boardColumnCount.copyWith(color: dwo.textSecondary),
          ),
        ],
      ),
    );
  }
}

/// 拖起来的东西（卡片 / 分区胶囊）下面那圈影子。
List<BoxShadow> _dragShadow() => [
  BoxShadow(
    color: const Color(0xFF000000)
        .withValues(alpha: DwoMetrics.boardDragShadowAlpha),
    blurRadius: DwoMetrics.boardDragShadowBlur,
    offset: const Offset(0, DwoMetrics.boardDragShadowDy),
  ),
];

/// 分区拖动会改变列间距，取当前动画帧的列边界。
Rect? _globalRect(GlobalKey key) {
  final context = key.currentContext;
  if (context == null) return null;

  try {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  } on FlutterError {
    // 正被搬去别列的那一下（元素还是 inactive）：这一回当量不着。
    return null;
  }
}
