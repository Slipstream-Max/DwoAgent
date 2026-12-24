import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_model_menu_list.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../settings/model/model_choices.dart';
import '../../settings/model/settings_models.dart';
import '../model/shell_models.dart';
import '../state/mini_window.dart';
import '../state/model_directory.dart';
import '../state/shell_controller.dart';
import '../state/model_options.dart';

String _reasoningOptionLabel(Map<String, Object?> option) {
  final value = option['value']?.toString() ?? '';
  return DwoL10n.current.reasoningLabel(
    value,
    fallback: option['name']?.toString(),
  );
}

/// 模型列表保持滚动空间；推理页随当前模型的档位数量改变高度。
class ModelPopup extends ConsumerStatefulWidget {
  const ModelPopup({super.key});

  @override
  ConsumerState<ModelPopup> createState() => _ModelPopupState();
}

class _ModelPopupState extends ConsumerState<ModelPopup>
    with SingleTickerProviderStateMixin {
  static const _width = DwoMetrics.shellModelPanelWidth;
  static const _height = DwoMetrics.shellModelPanelHeight;

  late final AnimationController _push = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    reverseDuration: const Duration(milliseconds: 240),
  );

  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    // 浮层关掉再打开时状态里可能已经是模型列表，动画起点得对齐。
    if (ref.read(shellControllerProvider).modelStage ==
        ModelPanelStage.models) {
      _push.value = 1;
    }
  }

  @override
  void dispose() {
    _push.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(shellControllerProvider.select((s) => s.modelStage), (_, next) {
      if (next == ModelPanelStage.models) {
        _push.forward();
        // 进来就能直接打字。
        _searchFocus.requestFocus();
      } else {
        _push.reverse();
        _searchFocus.unfocus();
      }
    });

    final fixture = ref.read(shellControllerProvider.notifier).fixtureMode;
    final showPersistent =
        fixture ||
        ref.watch(
          daemonConnectionProvider.select(
            (connection) => connection?.capabilities.sessionPersistent == true,
          ),
        );
    final options = fixture
        ? [
            for (final value in [
              ShellReasoning.auto,
              ShellReasoning.off,
              ShellReasoning.high,
              ShellReasoning.max,
            ])
              <String, Object?>{'value': value.name, 'name': value.label},
          ]
        : ref.watch(activeReasoningOptionsProvider);

    // 208 高的小窗里要放下四个常用档位、持续执行和当前模型。更多档位单独滚动。
    final compact =
        showPersistent && ref.watch(miniWindowProvider) == MiniMode.compact;
    final itemHeight = compact ? 26.0 : DwoMetrics.shellPopupItemHeight;
    final padding = EdgeInsets.symmetric(
      horizontal: DwoMetrics.shellPopupGroupPadding,
      vertical: compact ? 2.0 : DwoMetrics.shellPopupGroupPadding,
    );
    final rowGroup = itemHeight + padding.vertical;
    const separator = DwoMetrics.shellPopupSeparatorHeight;
    final reasoningHeight = options.isEmpty
        ? 0.0
        : rowGroup +
              (options.length - 1) *
                  (itemHeight + DwoMetrics.shellPopupGroupGap) +
              separator;
    final modeHeight = showPersistent ? rowGroup + separator : 0.0;
    final thinkingHeight = (reasoningHeight + modeHeight + rowGroup).clamp(
      48.0,
      compact ? _height : 373.0,
    );
    return DwoPopupPanel(
      width: _width,
      child: AnimatedBuilder(
        animation: _push,
        builder: (context, _) {
          // 两页各自保持自然高度。只改变外层裁剪区域，避免推理页在
          // 滑出时先被压矮、和模型列表之间露出空白。
          final t = Curves.easeOutCubic.transform(_push.value);
          final boundary = (1 - t) * thinkingHeight;
          return SizedBox(
            height: boundary + t * _height,
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: boundary - thinkingHeight,
                  height: thinkingHeight,
                  child: _push.isCompleted
                      ? const SizedBox.shrink()
                      : _ThinkingView(
                          options: options,
                          showPersistent: showPersistent,
                          itemHeight: itemHeight,
                          padding: padding,
                        ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: boundary,
                  height: _height,
                  child: _ModelsView(
                    search: _search,
                    searchFocus: _searchFocus,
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

/// 第一层依次展示推理档位、独立的持续执行模式和当前模型。
class _ThinkingView extends ConsumerWidget {
  const _ThinkingView({
    required this.options,
    required this.showPersistent,
    required this.itemHeight,
    required this.padding,
  });

  final List<Map<String, Object?>> options;
  final bool showPersistent;
  final double itemHeight;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(shellControllerProvider);
    final controller = ref.read(shellControllerProvider.notifier);
    // 模型行与状态栏使用相同的显示名。
    final modelLabel = ref.watch(activeModelDisplayNameProvider);
    final modeColor = state.persistent
        ? context.dwo.accent
        : context.dwo.textPrimary;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (options.isNotEmpty)
          Flexible(
            child: dwoScrollView(
              child: DwoPopupGroup(
                padding: padding,
                children: [
                  for (final option in options)
                    DwoPopupItem(
                      height: itemHeight,
                      title: _reasoningOptionLabel(option),
                      selected: state.reasoning.name == option['value'],
                      trailing: state.reasoning.name == option['value']
                          ? FLucideIcons.check
                          : null,
                      onPressed: () =>
                          controller.setReasoningValue('${option['value']}'),
                    ),
                ],
              ),
            ),
          ),
        if (options.isNotEmpty) const DwoPopupSeparator(),
        if (showPersistent) ...[
          DwoPopupGroup(
            padding: padding,
            children: [
              DwoPopupItem(
                height: itemHeight,
                key: const ValueKey('model-persistent'),
                title: context.tr('持续执行'),
                leading: FLucideIcons.infinity,
                leadingSize: 18,
                leadingColor: modeColor,
                foreground: modeColor,
                toggled: state.persistent,
                onPressed: controller.togglePersistent,
              ),
            ],
          ),
          const DwoPopupSeparator(),
        ],
        DwoPopupGroup(
          padding: padding,
          children: [
            DwoPopupItem(
              height: itemHeight,
              title: modelLabel.isEmpty ? context.tr('未配置模型') : modelLabel,
              trailing: FLucideIcons.chevronUp,
              marquee: true,
              onPressed: controller.openModelList,
            ),
          ],
        ),
      ],
    );
  }
}

/// 下半屏：搜索框 + 分组模型列表（面板内滚动）。
class _ModelsView extends ConsumerWidget {
  const _ModelsView({required this.search, required this.searchFocus});

  final TextEditingController search;
  final FocusNode searchFocus;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final model = ref.watch(shellControllerProvider.select((s) => s.model));
    final query = ref.watch(
      shellControllerProvider.select((s) => s.modelQuery),
    );
    final controller = ref.read(shellControllerProvider.notifier);
    final directory =
        ref.watch(sessionModelDirectoryProvider).asData?.value ??
        SessionModelDirectory.empty;
    final available = directory.models;
    final groups = filterModelGroups(
      query,
      controller.fixtureMode
          ? [
              for (final provider in shellModelCatalog)
                ModelGroup(provider.name, provider.name, [
                  for (final name in provider.models) (name, name),
                ]),
            ]
          : groupModels(available, directory.providerLabels),
    );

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
                onChanged: controller.setModelQuery,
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
          child: DwoModelMenuList(
            selected: model,
            onSelect: controller.selectModel,
            groups: [
              for (final group in groups)
                (label: group.label, entries: group.entries),
            ],
            empty: !controller.fixtureMode && available.isEmpty
                ? DwoPopupItem(
                    title: context.tr('去设置配置模型提供商'),
                    leading: FLucideIcons.settings,
                    onPressed: () {
                      controller.closePopup();
                      controller.openSettings(SettingsSection.providers);
                    },
                  )
                : DwoPopupItem(title: context.tr('未找到模型'), enabled: false),
          ),
        ),
      ],
    );
  }
}
