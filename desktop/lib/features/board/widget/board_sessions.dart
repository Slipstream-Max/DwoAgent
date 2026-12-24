// `TextField` / `InputDecoration` 在 material 那边（自绘的外观照旧走 `Dwo*`）。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_row.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../shell/model/shell_models.dart';
import '../../shell/state/shell_controller.dart';
import '../model/board_models.dart';

/// `会话` 那一屏：一排筛选 + 一张会话卡。
///
/// 数据就是项目里那棵树（[boardSessionRows]），**子会话的展开跟
/// `ShellSession.boardExpanded` 走** —— 看板自己那颗开关
/// （`toggleBoardSession`），和侧栏那棵树互不相干。
///
/// 搜索词和两颗粒子是**这一屏自己的状态**：它们只影响眼前的过滤，切到别的屏
/// 再回来重来一遍就行（没必要往壳层那份状态里塞）。
class BoardSessions extends ConsumerStatefulWidget {
  const BoardSessions({
    super.key,
    required this.project,
    this.asSliver = false,
    this.onSessionOpened,
  });

  final bool asSliver;
  final VoidCallback? onSessionOpened;

  final ShellProject project;

  @override
  ConsumerState<BoardSessions> createState() => _BoardSessionsState();
}

class _BoardSessionsState extends ConsumerState<BoardSessions> {
  final _query = TextEditingController();

  /// 两颗粒子里的选择；`全部分区` / `全部状态` 就是「不过滤」。
  var _section = boardAllSections;
  var _status = boardAllStatus;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// 这一条过不过眼前这三道筛子。
  bool _match(BoardSessionRow row, String query) {
    if (query.isNotEmpty && !row.session.title.toLowerCase().contains(query)) {
      return false;
    }
    if (_section != boardAllSections && row.section.name != _section) {
      return false;
    }
    if (_status != boardAllStatus && row.statusLabel != _status) return false;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final query = _query.text.trim().toLowerCase();
    final rows = [
      for (final row in boardSessionRows(widget.project))
        if (_match(row, query)) row,
    ];

    final filters = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: DwoMetrics.boardFiltersGap,
          children: [
            Expanded(
              child: Container(
                height: DwoMetrics.boardSearchHeight,
                padding: DwoMetrics.boardSearchPadding,
                decoration: BoxDecoration(
                  color: dwo.glassFill,
                  borderRadius: BorderRadius.circular(
                    DwoMetrics.boardSearchRadius,
                  ),
                  border: Border.all(color: dwo.borderSoft),
                ),
                child: Row(
                  spacing: DwoMetrics.boardSearchGap,
                  children: [
                    Icon(
                      FLucideIcons.search,
                      size: DwoMetrics.boardSearchIcon,
                      color: dwo.textSecondary,
                    ),
                    Expanded(
                      child: TextField(
                        contextMenuBuilder: dwoEditableContextMenu,
                        controller: _query,
                        // 过滤是**本地**的：敲一个字就重算一遍眼前这几行。
                        onChanged: (_) => setState(() {}),
                        cursorColor: dwo.accent,
                        cursorWidth: 1.4,
                        style: DwoText.boardSearchHint.copyWith(
                          color: dwo.textPrimary,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                          hintText: context.tr('搜索会话'),
                          hintStyle: DwoText.boardSearchHint.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // 分区那颗：选项就是项目里那几个分区（外加「全部分区」）。
            _Filter(
              value: _section,
              options: [
                boardAllSections,
                for (final section in widget.project.sections) section.name,
              ],
              onSelected: (value) => setState(() => _section = value),
            ),
            _Filter(
              value: _status,
              options: boardStatusOptions,
              onSelected: (value) => setState(() => _status = value),
            ),
          ],
        ),
        const SizedBox(height: DwoMetrics.boardFiltersBottomGap),
        // 计数跟着筛子走：筛了就报过滤后的条数（稿子那张是全部 4 条）。
        DwoSectionHead(title: context.tr('会话'), count: rows.length),
        const SizedBox(height: DwoMetrics.boardSectionGap),
        // 稿子里没有空态（那张卡永远有内容）：筛空了给一行提示，别留一块只有
        // 两条边的空卡。
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: Text(
                context.tr('没有匹配的会话'),
                style: DwoText.boardRowDesc.copyWith(color: dwo.textSecondary),
              ),
            ),
          ),
      ],
    );
    final card = DwoSliverCard(
      itemCount: rows.length,
      itemExtent: DwoMetrics.boardRowHeight,
      itemBuilder: (_, index) => _SessionRow(
        key: ValueKey(rows[index].session.id),
        row: rows[index],
        onSessionOpened: widget.onSessionOpened,
      ),
    );
    if (widget.asSliver) {
      return SliverMainAxisGroup(
        slivers: [dwoSliverBox(filters), if (rows.isNotEmpty) card],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [filters, if (rows.isNotEmpty) card.buildBox(context)],
    );
  }
}

/// 一颗筛子（稿子 `Filter 全部分区` / `Filter 全部状态`）：高 38、圆角 10、
/// `$glass-fill` 底 + `$border-soft` 描边，里面是「当前那档 + 一颗小箭头」。
///
/// 弹层借 `DwoChoice`：它自己挂着 `Overlay`，页面不用 import 壳层那套浮层
/// （那套只认 `ShellPopup` 枚举）。
class _Filter extends StatelessWidget {
  const _Filter({
    required this.value,
    required this.options,
    required this.onSelected,
  });

  final String value;
  final List<String> options;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return DwoChoice(
      options: options,
      value: value,
      width: 200,
      onSelected: onSelected,
      child: Container(
        height: DwoMetrics.boardFilterHeight,
        padding: DwoMetrics.boardFilterPadding,
        decoration: BoxDecoration(
          color: dwo.glassFill,
          borderRadius: BorderRadius.circular(DwoMetrics.boardFilterRadius),
          border: Border.all(color: dwo.borderSoft),
        ),
        child: Row(
          spacing: DwoMetrics.boardFilterGap,
          children: [
            Text(
              value,
              style: DwoText.boardFilterLabel.copyWith(color: dwo.textPrimary),
            ),
            Icon(
              FLucideIcons.chevronDown,
              size: DwoMetrics.boardFilterChevron,
              color: dwo.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

/// 一行会话：行首那颗 lead → 图标块 → 标题 / 说明 → 状态。
class _SessionRow extends ConsumerWidget {
  const _SessionRow({super.key, required this.row, this.onSessionOpened});

  final BoardSessionRow row;
  final VoidCallback? onSessionOpened;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final session = row.session;
    final controller = ref.read(shellControllerProvider.notifier);

    // 行首那格：有子会话 → 收起 / 展开那颗（和侧栏同一套图标：收起指右、展开
    // 指上）；子会话（Agent 跑的）→ `bot`；都不是就空着。
    final Widget? lead = session.children.isNotEmpty
        ? _LeadButton(
            icon: session.boardExpanded
                ? FLucideIcons.chevronUp
                : FLucideIcons.chevronRight,
            onPressed: () => controller.toggleBoardSession(session.id),
          )
        : session.agent
        ? Icon(
            FLucideIcons.bot,
            size: DwoMetrics.boardRowLead,
            color: dwo.textSecondary,
          )
        : null;

    return DwoHoverFill(
      color: dwo.hover,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          controller.openSession(session);
          onSessionOpened?.call();
        },
        child: Container(
          height: DwoMetrics.boardRowHeight,
          padding: DwoMetrics.cardRowPadding,
          child: Row(
            spacing: DwoMetrics.boardRowGap,
            children: [
              if (lead != null)
                SizedBox(
                  width: DwoMetrics.boardRowLead,
                  height: DwoMetrics.boardRowLead,
                  child: Center(child: lead),
                ),
              Container(
                width: DwoMetrics.boardRowTile,
                height: DwoMetrics.boardRowTile,
                decoration: BoxDecoration(
                  color: dwo.glassInset,
                  borderRadius: BorderRadius.circular(
                    DwoMetrics.boardRowTileRadius,
                  ),
                ),
                child: Center(
                  child: Icon(
                    FLucideIcons.messageSquare,
                    size: DwoMetrics.boardRowTileIcon,
                    color: dwo.textPrimary,
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: DwoMetrics.boardRowTextGap,
                  children: [
                    Text(
                      session.title,
                      style: DwoText.boardRowTitle.copyWith(
                        color: dwo.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      row.description,
                      style: DwoText.boardRowDesc.copyWith(
                        color: dwo.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: DwoMetrics.boardStatusHeight,
                child: Row(
                  spacing: DwoMetrics.boardStatusGap,
                  children: [
                    Container(
                      width: DwoMetrics.boardStatusDot,
                      height: DwoMetrics.boardStatusDot,
                      decoration: BoxDecoration(
                        // 跑着那颗点走 `$accent`，其余走 `$text-2`（稿子就这两档）。
                        color: row.running ? dwo.accent : dwo.textSecondary,
                        shape: BoxShape.circle,
                      ),
                    ),
                    Text(
                      context.tr(row.statusLabel),
                      style: DwoText.boardStatusLabel.copyWith(
                        color: dwo.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 行首那颗收起 / 展开（点它只收这一棵子树，不会顺手把会话打开）。
class _LeadButton extends StatefulWidget {
  const _LeadButton({required this.icon, required this.onPressed});

  final IconData icon;
  final VoidCallback onPressed;

  @override
  State<_LeadButton> createState() => _LeadButtonState();
}

class _LeadButtonState extends State<_LeadButton> {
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
          width: DwoMetrics.boardRowLead,
          height: DwoMetrics.boardRowLead,
          decoration: BoxDecoration(
            color: _hovered ? dwo.hover : null,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Center(
            child: Icon(
              widget.icon,
              size: DwoMetrics.boardRowLead,
              color: dwo.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
