import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/settings_controller.dart';
import 'customization_group.dart';

/// One document per RPC. A successful write only commits the submitted text.
class PromptDraft extends TextEditingController {
  String? _lastSnapshot;
  String? _saved;

  bool get dirty => _saved != null && text != _saved;

  void sync(String remote) {
    if (_lastSnapshot == remote) return;
    final keepEdit = dirty;
    _lastSnapshot = _saved = remote;
    if (!keepEdit && text != remote) text = remote;
  }

  void reset() => text = _saved ?? '';

  Future<bool> save(Future<bool> Function(String) write) async {
    if (!dirty) return true;
    final submitted = text;
    if (!await write(submitted)) return false;
    _saved = submitted;
    return true;
  }
}

/// Desktop and mobile retain separate drafts across tab switches.
mixin PromptEditing<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  final _system = PromptDraft();
  final _rules = PromptDraft();
  bool savingPrompts = false;
  bool get promptsDirty => _system.dirty || _rules.dirty;
  (bool, bool) _rendered = (false, false);

  @override
  void dispose() {
    _system.dispose();
    _rules.dispose();
    super.dispose();
  }

  void _draftChanged(String _) {
    if (_rendered != (_system.dirty, _rules.dirty)) setState(() {});
  }

  void watchPromptDrafts() {
    final prompts = ref.watch(
      settingsControllerProvider.select((state) {
        final settings = state.asData?.value;
        return settings == null
            ? null
            : (settings.systemPrompt, settings.systemRules);
      }),
    );
    if (prompts != null) {
      _system.sync(prompts.$1);
      _rules.sync(prompts.$2);
    }
    _rendered = (_system.dirty, _rules.dirty);
  }

  void resetPrompts() => setState(() {
    _system.reset();
    _rules.reset();
  });

  Future<void> savePrompts() async {
    if (!promptsDirty || savingPrompts) return;
    final connection = ref.read(daemonConnectionProvider);
    final controller = ref.read(settingsControllerProvider.notifier);
    setState(() => savingPrompts = true);
    try {
      final systemOK = await _system.save(controller.setSystemPrompt);
      if (!mounted || ref.read(daemonConnectionProvider) != connection) return;
      final rulesOK = await _rules.save(controller.setSystemRules);
      if (mounted &&
          systemOK &&
          rulesOK &&
          ref.read(daemonConnectionProvider) == connection) {
        ref.read(toastProvider.notifier).show(context.tr('已保存提示词与规则'));
      }
    } finally {
      if (mounted) setState(() => savingPrompts = false);
    }
  }

  Widget promptEditor({required bool enabled}) => CustomizationPromptsTab(
    systemPromptController: _system,
    extraRulesController: _rules,
    enabled: enabled && !savingPrompts,
    onChanged: _draftChanged,
    systemPromptDirty: _system.dirty,
    extraRulesDirty: _rules.dirty,
  );
}

/// 定制页 → 提示词与规则分段：直接编辑「系统提示词」（`SYSTEM.md`）与「额外规则」（`AGENTS.md`）。
/// 复用与 Skills 一致的 [CustomizationGroup] 可折叠卡片外壳，保存动作由页头右上角固定「保存」按钮统一触发。
class CustomizationPromptsTab extends StatelessWidget {
  const CustomizationPromptsTab({
    super.key,
    required this.onChanged,
    required this.systemPromptController,
    required this.extraRulesController,
    required this.enabled,
    required this.systemPromptDirty,
    required this.extraRulesDirty,
  });

  final TextEditingController systemPromptController;
  final TextEditingController extraRulesController;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final bool systemPromptDirty;
  final bool extraRulesDirty;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 18,
      children: [
        _PromptEditorCard(
          key: const ValueKey('customization-system-prompt'),
          title: context.tr('系统提示词'),
          fileTag: 'SYSTEM.md',
          hint: context.tr('定义 Agent 的角色、工作方式与整体风格…'),
          controller: systemPromptController,
          enabled: enabled,
          onChanged: onChanged,
          dirty: systemPromptDirty,
          minLines: 6,
        ),
        _PromptEditorCard(
          key: const ValueKey('customization-extra-rules'),
          title: context.tr('额外规则'),
          fileTag: 'AGENTS.md',
          hint: context.tr('填写适用于所有会话的全局规范与约束…'),
          controller: extraRulesController,
          enabled: enabled,
          onChanged: onChanged,
          dirty: extraRulesDirty,
          minLines: 6,
        ),
      ],
    );
  }
}

class _PromptEditorCard extends StatelessWidget {
  const _PromptEditorCard({
    super.key,
    required this.title,
    required this.fileTag,
    required this.onChanged,
    required this.hint,
    required this.controller,
    required this.enabled,
    required this.dirty,
    required this.minLines,
  });

  final String title;
  final String fileTag;
  final String hint;
  final TextEditingController controller;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final bool dirty;
  final int minLines;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final style = DwoText.body.copyWith(color: dwo.textPrimary);

    return CustomizationGroup(
      title: title,
      subtitle: fileTag,
      trailing: dirty
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
              decoration: BoxDecoration(
                color: dwo.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                context.tr('未保存'),
                style: DwoText.hint.copyWith(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  color: dwo.accent,
                ),
              ),
            )
          : null,
      child: Padding(
        padding: DwoMetrics.settingsTextBoxPadding,
        child: TextField(
          contextMenuBuilder: dwoEditableContextMenu,
          controller: controller,
          enabled: enabled,
          onChanged: onChanged,
          minLines: minLines,
          maxLines: null,
          style: style,
          strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
          cursorColor: dwo.accent,
          decoration: InputDecoration(
            isDense: true,
            border: InputBorder.none,
            contentPadding: EdgeInsets.zero,
            hintText: hint,
            hintStyle: style.copyWith(
              color: dwo.textSecondary.withValues(alpha: 0.65),
            ),
          ),
        ),
      ),
    );
  }
}
