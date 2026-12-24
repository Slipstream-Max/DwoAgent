import 'package:flutter/widgets.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';
import 'dwo_extent_sliver.dart';
import 'dwo_popup.dart';

/// Settings and the composer share a model list. The current model may be
/// hundreds of rows outside the viewport, so locate it by offset, not a key.
class DwoModelMenuList extends StatefulWidget {
  const DwoModelMenuList({
    super.key,
    required this.groups,
    required this.selected,
    required this.onSelect,
    required this.empty,
    this.actions = const [],
  });

  final List<({String label, List<(String, String)> entries})> groups;
  final String selected;
  final ValueChanged<String> onSelect;
  final DwoPopupItem empty;

  /// Optional groups of single-line actions above the model catalog.
  final List<List<DwoPopupItem>> actions;

  @override
  State<DwoModelMenuList> createState() => _DwoModelMenuListState();
}

class _DwoModelMenuListState extends State<DwoModelMenuList> {
  static const _pad = DwoMetrics.shellPopupGroupPadding;
  static const _gap = DwoMetrics.shellPopupGroupGap;
  static const _height = DwoMetrics.shellPopupItemHeight;
  final _scroll = ScrollController(keepScrollOffset: false);
  String? _lastSelection;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = <(String?, String)>[
      for (final group in widget.groups) ...[
        (null, group.label),
        ...group.entries,
      ],
    ];
    final prefix = widget.actions.length;
    final list = DwoExtentList(
      controller: _scroll,
      padding: EdgeInsets.zero,
      itemCount: prefix + (rows.isEmpty ? 1 : rows.length),
      extent: (index) {
        final i = index - prefix;
        if (i < 0) {
          final n = widget.actions[index].length;
          return 2 * _pad +
              n * _height +
              (n - 1) * _gap +
              DwoMetrics.shellPopupSeparatorHeight;
        }
        if (rows.isEmpty) return 2 * _pad + _height;
        final height = rows[i].$1 == null
            ? DwoMetrics.shellModelProviderHeight
            : _height;
        return (i == 0 ? _pad : _gap) +
            height +
            (i == rows.length - 1 ? _pad : 0);
      },
      itemBuilder: (context, index) {
        final i = index - prefix;
        if (i < 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DwoPopupGroup(children: widget.actions[index]),
              const DwoPopupSeparator(),
            ],
          );
        }
        if (rows.isEmpty) return DwoPopupGroup(children: [widget.empty]);
        final (id, title) = rows[i];
        return Padding(
          padding: EdgeInsets.fromLTRB(
            _pad,
            i == 0 ? _pad : _gap,
            _pad,
            i == rows.length - 1 ? _pad : 0,
          ),
          child: id == null
              ? Padding(
                  padding: DwoMetrics.shellPopupItemPadding,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      title,
                      style: DwoText.shellMenuSection.copyWith(
                        color: context.dwo.textSecondary,
                      ),
                    ),
                  ),
                )
              : DwoPopupItem(
                  key: ValueKey(id),
                  title: title,
                  selected: id == widget.selected,
                  trailing: id == widget.selected ? FLucideIcons.check : null,
                  marquee: true,
                  onPressed: () => widget.onSelect(id),
                ),
        );
      },
    );

    // Search changes should leave the user's own scroll position alone.
    final selected = widget.selected;
    if (_lastSelection != selected) {
      final i = rows.indexWhere((row) => row.$1 == selected);
      // A catalog arriving asynchronously can still reveal this selection.
      _lastSelection = i < 0 && rows.isEmpty ? null : selected;
      if (i >= 0) {
        final middle = list.offsets[prefix + i] + _gap + _height / 2;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients || selected != widget.selected) {
            return;
          }
          final position = _scroll.position;
          final target = middle - position.viewportDimension / 2;
          _scroll.jumpTo(
            target.clamp(position.minScrollExtent, position.maxScrollExtent),
          );
        });
      }
    }
    return list;
  }
}
