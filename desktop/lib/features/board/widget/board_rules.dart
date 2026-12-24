import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../shell/model/shell_models.dart';
import '../state/board_rules_state.dart';

/// `规则` 那一屏：`内容` 小节头（右边一颗 `编辑`）+ 一块等宽正文。
///
/// 正文落在 `boardRulesProvider` 里（初值是 mock `boardRuleText`）—— 后端还没有
/// 「项目规则」这只口子（`project.rules.*` 没落地）。所以「编辑 → 保存」跟工具页
/// （`SkillDetailDialog` 那块 `内容`）**同一套做法**：就地改本地那份快照，只读态 /
/// 编辑态是**同一个框**（`TextField` 只读时关光标、关选择、鼠标不变形，行高用
/// `strutStyle` 钉死），点「编辑」时框和字一格都不挪，右侧动作换成「取消 / 保存」。
/// 真接上 RPC 就把保存换成 `project.rules.update`。
class BoardRules extends ConsumerStatefulWidget {
  const BoardRules({super.key, required this.project});

  final ShellProject project;

  @override
  ConsumerState<BoardRules> createState() => _BoardRulesState();
}

class _BoardRulesState extends ConsumerState<BoardRules> {
  late final _RuleController _controller;
  final _focus = FocusNode();
  bool _editing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _controller = _RuleController(
      text: ref.read(boardRulesProvider(widget.project.id)),
    );
  }

  @override
  void didUpdateWidget(covariant BoardRules oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了项目：手里这份草稿作废，换成新项目存着的那份。
    if (oldWidget.project.id != widget.project.id) {
      _controller.text = ref.read(boardRulesProvider(widget.project.id));
      _editing = false;
      _saving = false;
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _startEditing() {
    setState(() => _editing = true);
    // 只读态给焦点框里会冒光标，所以进编辑态才给。
    _focus.requestFocus();
  }

  /// 取消 = 丢掉草稿，回到存着的那份。
  void _cancelEditing() {
    setState(() {
      _controller.text = ref.read(boardRulesProvider(widget.project.id));
      _editing = false;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final ok = await ref
          .read(boardRulesProvider(widget.project.id).notifier)
          .save(_controller.text);
      if (ok && mounted) {
        setState(() => _editing = false);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final saved = ref.watch(boardRulesProvider(widget.project.id));
    if (!_editing && _controller.text != saved) {
      _controller.text = saved;
    }
    _controller
      ..primary = dwo.textPrimary
      ..secondary = dwo.textSecondary;

    final style = DwoText.toolsCode;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DwoSectionHead(
          title: context.tr('内容'),
          actions: [
            if (_editing) ...[
              DwoButton(
                label: context.tr('取消'),
                variant: DwoButtonVariant.glass,
                size: DwoButtonSize.small,
                onPressed: _cancelEditing,
              ),
              DwoButton(
                label: context.tr('保存'),
                variant: DwoButtonVariant.primary,
                size: DwoButtonSize.small,
                onPressed: _saving ? null : _save,
              ),
            ] else
              DwoButton(
                label: context.tr('编辑'),
                icon: FLucideIcons.pencil,
                variant: DwoButtonVariant.glass,
                size: DwoButtonSize.small,
                onPressed: _startEditing,
              ),
          ],
        ),
        const SizedBox(height: DwoMetrics.boardSectionGap),
        // 这块正文**不能用 `DwoGlassCard`**：它外面是 `Stack`，灰底那层是
        // **非定位**子项 —— 父级一给死宽度，灰底缩到文字宽度、而 `Positioned.fill`
        // 的线框照样铺满，就成了「线框满宽、灰底贴文字」，两块不齐（浅色主题下
        // 最刺眼）。这里一个 `BoxDecoration` 同时画底和描边：灰底和线框天生是
        // 同一个矩形；外面再写死宽度，父级给松约束也缩不了。
        //
        // 稿子那块 `Code Block` 就是 `fill_container`（高度跟着文字走，下面留白
        // 是页面的事）。
        SizedBox(
          key: const ValueKey('board-rule-panel'),
          width: double.infinity,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: dwo.glassFill,
              border: Border.all(color: dwo.borderSoft),
              borderRadius: BorderRadius.circular(DwoMetrics.cardRadius),
            ),
            child: Padding(
              padding: DwoMetrics.boardCodePadding,
              child: TextField(
                contextMenuBuilder: dwoEditableContextMenu,
                controller: _controller,
                focusNode: _focus,
                readOnly: !_editing,
                showCursor: _editing,
                enableInteractiveSelection: _editing,
                mouseCursor: _editing
                    ? SystemMouseCursors.text
                    : SystemMouseCursors.basic,
                maxLines: null,
                cursorColor: dwo.accent,
                cursorWidth: 1.4,
                style: style,
                strutStyle: StrutStyle.fromTextStyle(
                  style,
                  forceStrutHeight: true,
                ),
                decoration: const InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// `#` 开头的行用主色 + w500，其余用次要色；空行照样占一行。
///
/// （工具页 `_CodeController` 是私有类，这里照抄一份 —— 两个页面用同一套读法，
/// 等哪天真要抽公共组件再合并。）
class _RuleController extends TextEditingController {
  _RuleController({super.text});

  Color primary = const Color(0xFF000000);
  Color secondary = const Color(0xFF888888);

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final lines = text.replaceAll('\r\n', '\n').split('\n');

    return TextSpan(
      style: style,
      children: [
        for (var i = 0; i < lines.length; i++)
          TextSpan(
            text: i == lines.length - 1 ? lines[i] : '${lines[i]}\n',
            style: lines[i].trimLeft().startsWith('#')
                ? TextStyle(color: primary, fontWeight: FontWeight.w500)
                : TextStyle(color: secondary),
          ),
      ],
    );
  }
}
