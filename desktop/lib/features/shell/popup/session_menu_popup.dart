import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/dwo_l10n.dart';

import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../state/shell_controller.dart';

/// 会话行右键菜单：`修改标题`（就地改名）/ `重新生成标题` / `归档`。
///
/// 走壳层那套浮层（`ShellPopup.sessionMenu`）：贴着整行弹、点别处先吃掉
/// 这次点击再收、同一时刻只开一个。删除不在这张菜单里 —— 只有设置 ·
/// 归档页能给**已归档**的会话收尸。
class SessionMenuPopup extends ConsumerStatefulWidget {
  const SessionMenuPopup({super.key});

  @override
  ConsumerState<SessionMenuPopup> createState() => _SessionMenuPopupState();
}

class _SessionMenuPopupState extends ConsumerState<SessionMenuPopup> {
  /// 点了「修改标题」之后，卡片里就地换成改名输入。
  bool _renaming = false;

  final _title = TextEditingController();

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final state = ref.watch(shellControllerProvider);
    final id = state.sessionMenuId;
    if (id == null) return const SizedBox.shrink();

    final title = _findTitle(state, id);
    if (title == null) return const SizedBox.shrink();
    final pinned = state.pinnedSessionIds.contains(id);

    void close() => ref.read(shellControllerProvider.notifier).closePopup();

    void rename() {
      final name = _title.text.trim();
      if (name.isNotEmpty) {
        ref.read(shellControllerProvider.notifier).renameSession(id, name);
      }
      close();
    }

    void startRename() {
      _title.text = title;
      _title.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _title.text.length,
      );
      setState(() => _renaming = true);
    }

    if (!_renaming) {
      return DwoPopupPanel(
        width: DwoMetrics.menuWidth,
        child: DwoPopupGroup(
          children: [
            DwoPopupItem(
              leading: FLucideIcons.pin,
              title: DwoL10n.of(context).pinAction(pinned),
              onPressed: () {
                ref
                    .read(shellControllerProvider.notifier)
                    .togglePinnedSession(id);
                close();
              },
            ),
            DwoPopupItem(
              leading: FLucideIcons.pencil,
              title: context.tr('修改标题'),
              onPressed: startRename,
            ),
            DwoPopupItem(
              leading: FLucideIcons.sparkles,
              title: context.tr('重新生成标题'),
              onPressed: () {
                ref
                    .read(shellControllerProvider.notifier)
                    .regenerateSessionTitle(id);
                close();
              },
            ),
            const DwoPopupSeparator(inset: 0),
            DwoPopupItem(
              leading: FLucideIcons.archive,
              title: context.tr('归档'),
              onPressed: () {
                ref.read(shellControllerProvider.notifier).archiveSession(id);
                close();
              },
            ),
          ],
        ),
      );
    }

    return DwoPopupPanel(
      width: DwoMetrics.menuWidth,
      child: DwoPopupGroup(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: TextField(
              contextMenuBuilder: dwoEditableContextMenu,
              controller: _title,
              autofocus: true,
              onSubmitted: (_) => rename(),
              cursorColor: dwo.accent,
              style: DwoText.shellMenuItem.copyWith(color: dwo.textPrimary),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: context.tr('会话标题'),
                hintStyle: DwoText.shellMenuItem.copyWith(
                  color: dwo.textSecondary,
                ),
              ),
            ),
          ),
          const DwoPopupSeparator(inset: 0),
          DwoPopupItem(
            leading: FLucideIcons.check,
            title: context.tr('保存'),
            onPressed: rename,
          ),
          DwoPopupItem(title: context.tr('取消'), onPressed: close),
        ],
      ),
    );
  }

  /// 会话标题：先翻项目树，再翻「未分类会话」（含各层子会话）。
  String? _findTitle(ShellState state, String id) =>
      state.sessionById(id)?.title;
}
