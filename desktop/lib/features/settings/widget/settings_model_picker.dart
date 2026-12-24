import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_model_label.dart';
import '../../../design/components/dwo_model_menu_list.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/model_choices.dart';
import '../model/settings_models.dart';
import '../state/settings_controller.dart';

/// 设置页「模型 + 推理强度」选择器：默认、子代理和预测模型共用。
///
/// 就是 [DwoModelPicker] 的一层包装：值从设置快照里取，面板关闭时保存。
/// [unsetLabel] 非空 = 这颗控件允许「未设置」（子代理模型那份）。
class SettingsModelPicker extends ConsumerWidget {
  const SettingsModelPicker({
    super.key,
    required this.modelOf,
    required this.reasoningOf,
    required this.onSave,
    this.unsetLabel,
    this.emptyLabel,
    this.modelOnly = false,
    this.mode,
    this.noneModeLabel,
    this.onMode,
  });

  /// 从快照里取已保存的模型 id；空串 = 未设置。
  final String Function(SettingsSnapshot snapshot) modelOf;

  /// 从快照里取已保存的推理档位；空串 = 用模型自己的默认档。
  final String Function(SettingsSnapshot snapshot) reasoningOf;

  /// 浮层关闭时把模型 + 推理强度作为一次组合保存。
  final Future<bool> Function(String model, String reasoning) onSave;

  /// 「未设置」那一项的文案（比如「跟随父会话」）。
  final String? unsetLabel;

  /// Text for an unset value without adding an option to clear the selection.
  final String? emptyLabel;
  final bool modelOnly;
  final String? mode;
  final String? noneModeLabel;
  final Future<bool> Function(String)? onMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(settingsControllerProvider).asData?.value;
    final controller = ref.read(settingsControllerProvider.notifier);
    return DwoModelPicker(
      compactLabel: true,
      model: snapshot == null ? '' : modelOf(snapshot),
      reasoning: snapshot == null ? '' : reasoningOf(snapshot),
      models: controller.availableModels,
      providerLabels: snapshot?.providerLabels ?? const {},
      unsetLabel: unsetLabel,
      emptyLabel: emptyLabel,
      modelOnly: modelOnly,
      mode: mode,
      noneModeLabel: noneModeLabel,
      onMode: onMode,
      onChanged: (model, reasoning) {
        if (snapshot != null) unawaited(onSave(model, reasoning));
      },
    );
  }
}

/// 通用「模型 + 思考档位」选择器（设置页与任务编辑器共用）。
///
/// 面板和壳层模型选择器同款：上屏是推理档位 + 当前模型一行，点模型那行滑到
/// 下屏（搜索 + 分组模型列表），选完滑回来。点空白处收起。
///
/// [model] / [reasoning] 是当前值（空串 = 未设置），[models] 是目录
/// （`model.available` 的 `models` 原始形状）；浮层关闭时，只在值确有变化时把
/// 组合交回 [onChanged]（设置页拿它去保存，任务编辑器拿它回写草稿）。
class DwoModelPicker extends StatefulWidget {
  const DwoModelPicker({
    super.key,
    required this.model,
    required this.reasoning,
    required this.models,
    required this.onChanged,
    this.unsetLabel,
    this.emptyLabel,
    this.modelOnly = false,
    this.compactLabel = false,
    this.mode,
    this.noneModeLabel,
    this.onMode,
    this.customLabel,
    this.onCustom,
    this.secondaryActionLabel,
    this.secondaryActionIcon,
    this.secondaryActionKey,
    this.onSecondaryAction,
    this.child,
    this.triggerBuilder,
    this.providerLabels = const {},
  });

  /// 当前模型 id；空串 = 未设置。
  final String model;

  /// 当前推理档位；空串 = 用模型自己的默认档。
  final String reasoning;

  /// 模型目录。
  final List<Map<String, Object?>> models;

  /// 供应商 id → 展示名；模型列表按 id 分组，标题用这里换过的名字。
  final Map<String, String> providerLabels;

  /// 面板关闭时把「模型 + 档位」作为一次组合交回来（只在变了时调）。
  final void Function(String model, String reasoning) onChanged;

  /// 「未设置」那一项的文案（比如「跟随默认」）。
  final String? unsetLabel;
  final String? emptyLabel;
  final bool modelOnly;

  /// 在设置行中沿用会话底栏的模型名和推理档位样式。
  final bool compactLabel;

  /// Optional mode choices displayed in the same overlay as the model list.
  final String? mode;
  final String? noneModeLabel;
  final Future<bool> Function(String)? onMode;

  /// 模型目录里没有时的那一项（比如「自定义模型」）；给了 [onCustom] 才显示。
  final String? customLabel;
  final VoidCallback? onCustom;

  /// 可选顶部附加动作（例如「手动筛选探测模型」）。
  final String? secondaryActionLabel;
  final IconData? secondaryActionIcon;
  final Key? secondaryActionKey;
  final VoidCallback? onSecondaryAction;
  final Widget? child;
  final Widget Function(VoidCallback toggle)? triggerBuilder;

  @override
  State<DwoModelPicker> createState() => _DwoModelPickerState();
}

class _DwoModelPickerState extends State<DwoModelPicker>
    with TickerProviderStateMixin {
  final OverlayPortalController _overlay = OverlayPortalController();
  final GlobalKey _anchorKey = GlobalKey();
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: DwoMetrics.shellPopupInDuration,
    reverseDuration: DwoMetrics.shellPopupOutDuration,
  );
  late final AnimationController _push = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    reverseDuration: const Duration(milliseconds: 240),
  );

  bool _open = false;
  Rect? _rect;

  /// 浮层打开期间的草稿模型 / 档位；关闭时统一交回。
  String? _draftModel;
  String? _draftReasoning;
  String? _draftMode;

  @override
  void dispose() {
    _fade.dispose();
    _push.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _toggle() => _open ? _close() : _openPanel();

  void _openPanel() {
    final box = _anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    _draftModel = widget.model;
    _draftReasoning = widget.reasoning;
    _draftMode = widget.mode;
    _rect = box.localToGlobal(Offset.zero) & box.size;
    _search.clear();
    _push.value = widget.modelOnly ? 1 : 0;
    if (widget.modelOnly) _searchFocus.requestFocus();
    _overlay.show();
    _fade.forward(from: 0);
    setState(() => _open = true);
  }

  Future<void> _close() async {
    if (!_open) return;
    final draftModel = _draftModel;
    final draftReasoning = _draftReasoning;
    // 浮层关闭时统一交回：只在确有变化时写一次。
    if ((_draftMode == null || _draftMode == 'model') &&
        draftModel != null &&
        draftReasoning != null &&
        (draftModel != widget.model || draftReasoning != widget.reasoning)) {
      widget.onChanged(draftModel, draftReasoning);
    }
    setState(() => _open = false);
    await _fade.reverse();
    if (mounted && !_open) _overlay.hide();
    _draftModel = null;
    _draftReasoning = null;
    _draftMode = null;
  }

  void _openModels() {
    _push.forward();
    _searchFocus.requestFocus();
  }

  void _backToThinking() {
    _push.reverse();
    _searchFocus.unfocus();
  }

  /// 选模型时使用新模型的默认档位，未提供档位时清空旧值。
  void _selectModel(String id) {
    final options = _reasoningOptions(widget.models, id);
    final entry = widget.models.where((m) => m['id'] == id).firstOrNull;
    final preferred = entry?['defaultReasoning'];
    final next = preferred is String && options.any((o) => o.$1 == preferred)
        ? preferred
        : options.isNotEmpty
        ? options.first.$1
        : '';
    setState(() {
      _draftModel = id;
      _draftReasoning = next;
      _draftMode = 'model';
    });
    if (widget.modelOnly) {
      unawaited(_close());
    } else {
      _backToThinking();
    }
  }

  /// 收回「未设置」：草稿清空，关面板时按需交回。
  void _selectUnset() {
    setState(() {
      _draftModel = '';
      _draftReasoning = '';
    });
    _backToThinking();
  }

  /// 目录里没有的模型：收起面板，交给外面新起一张空模型卡片。
  void _selectCustom() {
    final custom = widget.onCustom;
    if (custom == null) return;
    unawaited(_close());
    custom();
  }

  void _selectSecondaryAction() {
    final action = widget.onSecondaryAction;
    if (action == null) return;
    unawaited(_close());
    action();
  }

  void _selectMode(String mode) {
    if (mode == 'model') {
      _openModels();
      return;
    }
    _draftMode = mode;
    if (widget.mode != mode) unawaited(widget.onMode?.call(mode));
    unawaited(_close());
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    // 浮层开着时行内跟随草稿，收起后回到外面给的值。
    final model = _open ? (_draftModel ?? widget.model) : widget.model;
    final reasoning = _open
        ? (_draftReasoning ?? widget.reasoning)
        : widget.reasoning;
    final activeMode = _open ? _draftMode : widget.mode;
    final hasModel =
        model.isNotEmpty && (activeMode == null || activeMode == 'model');
    final label = hasModel && !widget.modelOnly && reasoning.isNotEmpty
        ? _reasoningLabel(widget.models, model, reasoning)
        : '';
    final displayName = activeMode == 'none'
        ? (widget.noneModeLabel ?? DwoL10n.translate('无'))
        : activeMode == 'session'
        ? DwoL10n.translate('跟随会话')
        : model.isEmpty
        ? (widget.unsetLabel ??
              widget.emptyLabel ??
              (widget.modelOnly ? DwoL10n.translate('选择模型') : '—'))
        : modelDisplayName(widget.models, model);

    final value = widget.compactLabel && hasModel
        ? SizedBox(
            height: DwoMetrics.shellPillHeight,
            child: DwoModelLabel(name: displayName, effort: label, open: _open),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            spacing: DwoMetrics.taskChipGap,
            children: [
              Flexible(
                child: Text(
                  label.isEmpty ? displayName : '$displayName • $label',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.rowValueMono.copyWith(color: dwo.textPrimary),
                ),
              ),
              Icon(
                _open ? FLucideIcons.chevronUp : FLucideIcons.chevronDown,
                size: DwoMetrics.editorValueChevron,
                color: dwo.textSecondary,
              ),
            ],
          );

    return OverlayPortal(
      controller: _overlay,
      overlayChildBuilder: (context) => _buildOverlay(),
      child: KeyedSubtree(
        key: _anchorKey,
        child:
            widget.triggerBuilder?.call(_toggle) ??
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _toggle,
                child: widget.child ?? value,
              ),
            ),
      ),
    );
  }

  Widget _buildOverlay() {
    final rect = _rect;
    if (!_overlay.isShowing || rect == null) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, _) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _close,
            ),
          ),
          Positioned.fill(
            child: CustomSingleChildLayout(
              delegate: _PickerPlacement(
                rect: rect,
                margin: DwoMetrics.shellPopupMargin,
                width: DwoMetrics.shellModelPanelWidth,
              ),
              child: AnimatedBuilder(
                animation: _fade,
                builder: (context, child) => Opacity(
                  opacity: _fade.value.clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(
                      0,
                      8 * (1 - Curves.easeOutCubic.transform(_fade.value)),
                    ),
                    child: child,
                  ),
                ),
                child: _buildPanel(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPanel() {
    final model = _draftModel ?? widget.model;
    final reasoning = _draftReasoning ?? widget.reasoning;
    final options = _reasoningOptions(widget.models, model);
    final groups = groupModels(widget.models, widget.providerLabels);
    final modelLabel = model.isEmpty
        ? (widget.unsetLabel ?? widget.emptyLabel ?? '—')
        : modelDisplayName(widget.models, model);
    double groupHeight(int n) =>
        n * DwoMetrics.shellPopupItemHeight +
        (n - 1) * DwoMetrics.shellPopupGroupGap +
        DwoMetrics.shellPopupGroupPadding * 2;
    final thinkingHeight = widget.mode != null
        ? (groupHeight(widget.noneModeLabel == null ? 2 : 3) +
                  ((_draftMode ?? widget.mode) == 'model' &&
                          model.isNotEmpty &&
                          options.isNotEmpty
                      ? DwoMetrics.shellPopupSeparatorHeight +
                            groupHeight(options.length)
                      : 0))
              .clamp(48.0, 373.0)
        : options.isEmpty
        ? 48.0
        : (groupHeight(options.length) +
                  DwoMetrics.shellPopupSeparatorHeight +
                  groupHeight(1))
              .clamp(48.0, 373.0);
    const modelsHeight = DwoMetrics.shellModelPanelHeight;
    if (widget.modelOnly) {
      return DwoPopupPanel(
        width: DwoMetrics.shellModelPanelWidth,
        child: SizedBox(
          height: modelsHeight,
          child: _ModelsView(
            groups: groups,
            selected: model,
            search: _search,
            searchFocus: _searchFocus,
            onSelect: _selectModel,
            unsetLabel: null,
            onSelectUnset: _selectUnset,
            customLabel: widget.customLabel,
            onCustom: _selectCustom,
            secondaryActionLabel: widget.secondaryActionLabel,
            secondaryActionIcon: widget.secondaryActionIcon,
            secondaryActionKey: widget.secondaryActionKey,
            onSecondaryAction: widget.onSecondaryAction == null
                ? null
                : _selectSecondaryAction,
          ),
        ),
      );
    }

    return DwoPopupPanel(
      width: DwoMetrics.shellModelPanelWidth,
      child: AnimatedBuilder(
        animation: _push,
        builder: (context, _) {
          final t = Curves.easeOutCubic.transform(_push.value);
          return SizedBox(
            height: thinkingHeight + (modelsHeight - thinkingHeight) * t,
            child: Stack(
              children: [
                Transform.translate(
                  offset: Offset(0, -t * thinkingHeight),
                  child: SizedBox(
                    width: double.infinity,
                    height: thinkingHeight,
                    child: widget.mode == null
                        ? _ThinkingView(
                            options: options,
                            selected: reasoning,
                            modelLabel: modelLabel,
                            onOpenModels: _openModels,
                            onSelect: (value) =>
                                setState(() => _draftReasoning = value),
                          )
                        : _ModeView(
                            mode: _draftMode ?? widget.mode!,
                            noneLabel: widget.noneModeLabel,
                            modelLabel: modelLabel,
                            options: model.isEmpty ? const [] : options,
                            reasoning: reasoning,
                            onSelectMode: _selectMode,
                            onSelectReasoning: (value) =>
                                setState(() => _draftReasoning = value),
                          ),
                  ),
                ),
                Transform.translate(
                  offset: Offset(0, (1 - t) * thinkingHeight),
                  child: SizedBox(
                    width: double.infinity,
                    height: modelsHeight,
                    child: _ModelsView(
                      groups: groups,
                      selected: model,
                      search: _search,
                      searchFocus: _searchFocus,
                      onSelect: _selectModel,
                      unsetLabel: widget.mode == null
                          ? widget.unsetLabel
                          : null,
                      onSelectUnset: _selectUnset,
                      customLabel: widget.customLabel,
                      onCustom: _selectCustom,
                      secondaryActionLabel: widget.secondaryActionLabel,
                      secondaryActionIcon: widget.secondaryActionIcon,
                      secondaryActionKey: widget.secondaryActionKey,
                      onSecondaryAction: widget.onSecondaryAction == null
                          ? null
                          : _selectSecondaryAction,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _ModeView extends StatelessWidget {
  const _ModeView({
    required this.mode,
    required this.noneLabel,
    required this.modelLabel,
    required this.options,
    required this.reasoning,
    required this.onSelectMode,
    required this.onSelectReasoning,
  });

  final String mode;
  final String? noneLabel;
  final String modelLabel;
  final List<(String, String)> options;
  final String reasoning;
  final ValueChanged<String> onSelectMode;
  final ValueChanged<String> onSelectReasoning;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DwoPopupGroup(
          children: [
            if (noneLabel != null)
              DwoPopupItem(
                title: noneLabel!,
                selected: mode == 'none',
                trailing: mode == 'none' ? FLucideIcons.check : null,
                onPressed: () => onSelectMode('none'),
              ),
            DwoPopupItem(
              title: context.tr('跟随会话'),
              selected: mode == 'session',
              trailing: mode == 'session' ? FLucideIcons.check : null,
              onPressed: () => onSelectMode('session'),
            ),
            DwoPopupItem(
              title: mode == 'model' ? modelLabel : context.tr('选择模型'),
              selected: mode == 'model',
              trailing: FLucideIcons.chevronDown,
              marquee: true,
              onPressed: () => onSelectMode('model'),
            ),
          ],
        ),
        if (mode == 'model' && options.isNotEmpty) ...[
          const DwoPopupSeparator(),
          Flexible(
            child: dwoScrollView(
              child: DwoPopupGroup(
                children: [
                  for (final option in options)
                    DwoPopupItem(
                      title: option.$2,
                      selected: option.$1 == reasoning,
                      trailing: option.$1 == reasoning
                          ? FLucideIcons.check
                          : null,
                      onPressed: () => onSelectReasoning(option.$1),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 上屏：推理档位 + 一行当前模型（点它滑到下屏）。
class _ThinkingView extends StatelessWidget {
  const _ThinkingView({
    required this.options,
    required this.selected,
    required this.modelLabel,
    required this.onOpenModels,
    required this.onSelect,
  });

  /// (id, 显示名) —— 名字取模型目录里的记录。
  final List<(String, String)> options;
  final String selected;

  /// 当前模型的**显示名**（id 能查到目录记录就换成名字）；未设置时是那一项文案。
  final String modelLabel;
  final VoidCallback onOpenModels;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (options.isNotEmpty)
          Flexible(
            child: dwoScrollView(
              child: DwoPopupGroup(
                children: [
                  for (final option in options)
                    DwoPopupItem(
                      title: option.$2,
                      selected: option.$1 == selected,
                      trailing: option.$1 == selected
                          ? FLucideIcons.check
                          : null,
                      onPressed: () => onSelect(option.$1),
                    ),
                ],
              ),
            ),
          ),
        if (options.isNotEmpty) const DwoPopupSeparator(),
        DwoPopupGroup(
          children: [
            DwoPopupItem(
              title: modelLabel,
              trailing: FLucideIcons.chevronDown,
              marquee: true,
              onPressed: onOpenModels,
            ),
          ],
        ),
      ],
    );
  }
}

/// 下屏：搜索框 + 分组模型列表（面板内滚动）。[unsetLabel] 非空时顶上多一项。
class _ModelsView extends StatelessWidget {
  const _ModelsView({
    required this.groups,
    required this.selected,
    required this.search,
    required this.searchFocus,
    required this.onSelect,
    required this.unsetLabel,
    required this.onSelectUnset,
    this.customLabel,
    this.onCustom,
    this.secondaryActionLabel,
    this.secondaryActionIcon,
    this.secondaryActionKey,
    this.onSecondaryAction,
  });

  final List<ModelGroup> groups;
  final String selected;

  final TextEditingController search;
  final FocusNode searchFocus;
  final ValueChanged<String> onSelect;

  /// 「未设置」那一项（选中 = 清掉覆盖）。
  final String? unsetLabel;
  final VoidCallback onSelectUnset;

  /// 目录里没有的模型：列表最上面多一项「自定义模型」。
  final String? customLabel;
  final VoidCallback? onCustom;
  final String? secondaryActionLabel;
  final IconData? secondaryActionIcon;
  final Key? secondaryActionKey;
  final VoidCallback? onSecondaryAction;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Column(
      children: [
        SizedBox(
          height: DwoMetrics.shellModelSearchHeight,
          child: Padding(
            padding: DwoMetrics.shellModelSearchPadding,
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextField(
                contextMenuBuilder: dwoEditableContextMenu,
                controller: search,
                focusNode: searchFocus,
                style: DwoText.shellMenuItem.copyWith(color: dwo.textPrimary),
                cursorColor: dwo.accent,
                cursorHeight: DwoMetrics.shellPopupItemIcon,
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.zero,
                  hintText: context.tr('搜索模型'),
                  hintStyle: DwoText.shellMenuItem.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: DwoMetrics.shellPopupGroupPadding,
          ),
          child: SizedBox(
            height: 1,
            width: double.infinity,
            child: ColoredBox(color: dwo.borderSoft),
          ),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: search,
            builder: (context, _) {
              final filtered = filterModelGroups(search.text, groups);
              return DwoModelMenuList(
                selected: selected,
                onSelect: onSelect,
                groups: [
                  for (final group in filtered)
                    (label: group.label, entries: group.entries),
                ],
                empty: DwoPopupItem(title: context.tr('未找到模型'), enabled: false),
                actions: [
                  if ((secondaryActionLabel != null &&
                          onSecondaryAction != null) ||
                      (customLabel != null && onCustom != null))
                    [
                      if (secondaryActionLabel != null &&
                          onSecondaryAction != null)
                        DwoPopupItem(
                          key: secondaryActionKey,
                          title: secondaryActionLabel!,
                          leading:
                              secondaryActionIcon ?? FLucideIcons.listFilter,
                          onPressed: onSecondaryAction,
                        ),
                      if (customLabel != null && onCustom != null)
                        DwoPopupItem(
                          title: customLabel!,
                          leading: FLucideIcons.plus,
                          onPressed: onCustom,
                        ),
                    ],
                  if (unsetLabel != null)
                    [
                      DwoPopupItem(
                        title: unsetLabel!,
                        selected: selected.isEmpty,
                        trailing: selected.isEmpty ? FLucideIcons.check : null,
                        onPressed: onSelectUnset,
                      ),
                    ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

String _reasoningLabel(
  List<Map<String, Object?>> models,
  String model,
  String reasoning,
) {
  final entry = models.where((m) => m['id'] == model).firstOrNull;
  final raw = entry?['reasoning'];
  if (raw is List) {
    for (final effort in raw.whereType<Map>()) {
      if (effort['id'] == reasoning) {
        return DwoL10n.current.reasoningLabel(
          reasoning,
          fallback: (effort['name'] ?? reasoning).toString(),
        );
      }
    }
  }
  return DwoL10n.current.reasoningLabel(reasoning);
}

List<(String, String)> _reasoningOptions(
  List<Map<String, Object?>> models,
  String model,
) {
  final entry = models.where((m) => m['id'] == model).firstOrNull;
  final raw = entry?['reasoning'];
  if (raw is! List) return const [];
  return [
    for (final effort in raw.whereType<Map>())
      if (effort['id'] != null)
        (
          effort['id'].toString(),
          DwoL10n.current.reasoningLabel(
            effort['id'].toString(),
            fallback: (effort['name'] ?? effort['id']).toString(),
          ),
        ),
  ];
}

/// 面板落位：上方放得下就往上弹（底边离控件上沿 [DwoMetrics.shellPopupGap]），
/// 放不下就翻到下面；横向按控件所在半屏贴左 / 贴右，最后夹进窗口内。
class _PickerPlacement extends SingleChildLayoutDelegate {
  const _PickerPlacement({
    required this.rect,
    required this.margin,
    required this.width,
  });

  final Rect rect;
  final double margin;
  final double width;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: width,
        maxHeight: math.max(0, constraints.maxHeight - margin * 2),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const gap = DwoMetrics.shellPopupGap;
    final above = rect.top - gap - childSize.height;
    final top = above >= margin ? above : rect.bottom + gap;
    final left = rect.center.dx > size.width / 2
        ? rect.right - childSize.width
        : rect.left;
    return Offset(
      left.clamp(
        margin,
        math.max(margin, size.width - childSize.width - margin),
      ),
      top.clamp(
        margin,
        math.max(margin, size.height - childSize.height - margin),
      ),
    );
  }

  @override
  bool shouldRelayout(_PickerPlacement oldDelegate) =>
      oldDelegate.rect != rect ||
      oldDelegate.margin != margin ||
      oldDelegate.width != width;
}
