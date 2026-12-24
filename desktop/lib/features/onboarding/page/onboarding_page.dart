import 'dart:async' show unawaited;
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:window_manager/window_manager.dart';

import '../../../app_shell/window_glass.dart';
import '../../../design/components/dwo_brand_mark.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../channels/dialog/channel_bind_widgets.dart';
import '../../channels/dialog/channel_detail_dialog.dart';
import '../../channels/model/channel_models.dart';
import '../../channels/state/channels_controller.dart';
import '../../channels/widget/channel_glyph.dart';
import '../../channels/widget/channel_tile.dart';
import '../../settings/model/provider_draft_helpers.dart';
import '../../settings/model/provider_input_helpers.dart';
import '../../settings/model/settings_models.dart';
import '../../settings/page/model_detail_page.dart';
import '../../settings/page/model_template_editing.dart';
import '../../settings/state/language_controller.dart';
import '../../settings/state/management_state.dart';
import '../../settings/state/settings_controller.dart';
import '../../settings/widget/catalog_visuals.dart';
import '../../settings/widget/provider_discover_dialog.dart';
import '../../settings/widget/settings_detail.dart';
import '../../settings/widget/settings_model_picker.dart';
import '../state/onboarding_controller.dart';
import '../widget/provider_glyph.dart';

class OnboardingPage extends ConsumerStatefulWidget {
  const OnboardingPage({super.key});

  @override
  ConsumerState<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends ConsumerState<OnboardingPage>
    with TickerProviderStateMixin {
  /// 启动门上那枚转着的 logo 就是 80，欢迎页沿用同一颗、不放大；
  /// 文案出现后「logo + 文案」整体居中，所以 logo 先往上抬一截，
  /// 点「开始配置」后再飞到流程页标题上方缩成 42。
  static const _mark = 80.0;
  static const _flowMark = 42.0;

  /// 页面四周留白。上下对称，整块内容才在窗口正中。
  static const _padding = EdgeInsets.fromLTRB(32, 24, 32, 24);

  final _pageKey = GlobalKey();
  final _slotKey = GlobalKey();

  /// 流程页那颗 logo 的落点：它在 `_Flow` 里占一格，跟着标题和卡片一起居中。
  final _flowSlotKey = GlobalKey();
  Offset? _slotCenter;
  Offset? _flowSlotCenter;
  Size? _measuredPage;
  bool _measureScheduled = false;
  bool _liftStarted = false;

  /// 欢迎页：logo 从窗口中心抬到文案上方那一格。
  late final AnimationController _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 360),
  );

  /// 欢迎页 → 第一步：logo 从中间飞到流程页标题上方，文字淡出、内容淡入。
  late final AnimationController _morph = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 560),
  );

  /// 位移曲线：起步略等一拍，末段长距离滑进落点。
  static const _fly = Cubic(0.7, 0, 0.2, 1);
  bool _welcome = true;

  @override
  void initState() {
    super.initState();
    _intro.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) setState(() {});
    });
  }

  void _scheduleMeasure(Size page, {required bool reducedMotion}) {
    if (_measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (!mounted) return;
      final pageBox = _pageKey.currentContext?.findRenderObject() as RenderBox?;
      if (pageBox == null) return;

      final flowSlot =
          _flowSlotKey.currentContext?.findRenderObject() as RenderBox?;
      if (flowSlot != null && flowSlot.hasSize) {
        final center = flowSlot.localToGlobal(
          flowSlot.size.center(Offset.zero),
          ancestor: pageBox,
        );
        if (center != _flowSlotCenter) setState(() => _flowSlotCenter = center);
      }

      if (!_welcome) return;
      if (_measuredPage == page && _slotCenter != null) return;
      _measuredPage = page;
      final slot = _slotKey.currentContext?.findRenderObject() as RenderBox?;
      if (slot == null || !slot.hasSize) return;
      final center = slot.localToGlobal(
        slot.size.center(Offset.zero),
        ancestor: pageBox,
      );
      if (center != _slotCenter) setState(() => _slotCenter = center);
      if (_liftStarted) return;
      _liftStarted = true;
      if (reducedMotion) {
        _intro.value = 1;
      } else {
        _intro.forward();
      }
    });
  }

  @override
  void dispose() {
    _intro.dispose();
    _morph.dispose();
    super.dispose();
  }

  void _start() {
    ref.read(onboardingControllerProvider.notifier).start();
    if (MediaQuery.disableAnimationsOf(context)) {
      _morph.value = 1;
      setState(() => _welcome = false);
      return;
    }
    _morph.forward().whenComplete(() {
      if (mounted) setState(() => _welcome = false);
    });
  }

  static Offset _swoop(Offset from, Offset to, double t) {
    final control = Offset(
      (from.dx + to.dx) / 2,
      (from.dy + to.dy) / 2 - (from.dy - to.dy).abs() * 0.18,
    );
    final k = 1 - t;
    return Offset(
      k * k * from.dx + 2 * k * t * control.dx + t * t * to.dx,
      k * k * from.dy + 2 * k * t * control.dy + t * t * to.dy,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 欢迎页期间就开始预热 settings 快照，点「开始配置」时预设和模型目录已就绪。
    ref.watch(settingsControllerProvider);
    final state = ref.watch(onboardingControllerProvider);
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final welcome = _welcome;
    final welcomeLayer = Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(key: _slotKey, width: _mark, height: _mark),
          const SizedBox(height: 22),
          _WelcomeBody(onStart: _start),
        ],
      ),
    );
    final flowLayer = switch (state.screen) {
      OnboardingScreen.provider ||
      OnboardingScreen.channels => _Flow(state: state, logoKey: _flowSlotKey),
      OnboardingScreen.done => _Done(
        onDone: ref.read(onboardingControllerProvider.notifier).dismiss,
      ),
      OnboardingScreen.startup => const SizedBox.shrink(),
    };
    return Stack(
      fit: StackFit.expand,
      children: [
        const DwoWindowBackdrop(),
        ColoredBox(color: DwoWindowGlass.surface(context)),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: DwoMetrics.shellTitlebarHeight,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) {
              try {
                windowManager.startDragging();
              } catch (_) {}
            },
          ),
        ),
        Padding(
          padding: _padding,
          child: AnimatedBuilder(
            animation: Listenable.merge([_intro, _morph]),
            builder: (context, _) => LayoutBuilder(
              builder: (context, box) {
                _scheduleMeasure(box.biggest, reducedMotion: reducedMotion);
                final progress = welcome ? _morph.value : 1.0;
                final fly = _fly.transform(progress);
                final lift = reducedMotion
                    ? 1.0
                    : Curves.easeOutCubic.transform(_intro.value);
                final media = MediaQuery.sizeOf(context);
                final windowCenter = Offset(
                  media.width / 2 - _padding.left,
                  media.height / 2 - _padding.top,
                );
                final slot = _slotCenter ?? windowCenter;
                final welcomeCenter = Offset.lerp(windowCenter, slot, lift)!;
                final shrink = Curves.easeInOutCubic.transform(progress);
                final breath = math.sin(progress * math.pi) * 0.06;
                final markSize = welcome
                    ? lerpDouble(_mark, _flowMark, shrink)! * (1 - breath)
                    : _flowMark;
                final welcomeFade =
                    1 -
                    Curves.easeInCubic.transform(
                      (progress / 0.38).clamp(0.0, 1.0),
                    );
                final flowFade = Curves.easeOutCubic.transform(
                  ((progress - 0.42) / 0.58).clamp(0.0, 1.0),
                );
                final settled =
                    _flowSlotCenter ?? Offset(box.maxWidth / 2, _flowMark / 2);
                final markCenter = welcome
                    ? _swoop(welcomeCenter, settled, fly)
                    : settled;
                return SizedBox.expand(
                  key: _pageKey,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        key: const ValueKey('onboarding-welcome-layer'),
                        child: IgnorePointer(
                          ignoring: progress > 0 || lift < 1,
                          child: Opacity(
                            opacity: lift * welcomeFade,
                            child: welcomeLayer,
                          ),
                        ),
                      ),
                      Positioned.fill(
                        key: const ValueKey('onboarding-flow-layer'),
                        child: IgnorePointer(
                          ignoring: welcome,
                          child: Opacity(opacity: flowFade, child: flowLayer),
                        ),
                      ),
                      if (state.screen != OnboardingScreen.done)
                        Positioned(
                          key: const ValueKey('onboarding-mark'),
                          left: 0,
                          top: 0,
                          width: _mark,
                          height: _mark,
                          child: IgnorePointer(
                            child: Transform.translate(
                              offset:
                                  markCenter -
                                  const Offset(_mark / 2, _mark / 2),
                              child: Transform.scale(
                                scale: markSize / _mark,
                                child: RepaintBoundary(
                                  child: DwoBrandMark(
                                    size: _mark,
                                    spinning:
                                        welcome &&
                                        !reducedMotion &&
                                        _intro.isAnimating,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        const Positioned(
          left: 20,
          bottom: 18,
          child: _OnboardingCornerControls(),
        ),
      ],
    );
  }
}

/// 引导页左下角常驻的语言切换（避开 macOS 红绿灯与 Windows 窗口按钮）。
class _OnboardingCornerControls extends ConsumerWidget {
  const _OnboardingCornerControls();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final language =
        ref.watch(languageControllerProvider).asData?.value ?? DwoLanguage.zh;
    final isZh = language == DwoLanguage.zh;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _CornerGlassButton(
          key: const ValueKey('onboarding-language-toggle'),
          tooltip: context.tr(isZh ? '切换为 English' : '切换为简体中文'),
          icon: FLucideIcons.globe,
          label: isZh ? '中文' : 'EN',
          onTap: () => ref
              .read(languageControllerProvider.notifier)
              .set(isZh ? DwoLanguage.en : DwoLanguage.zh),
        ),
      ],
    );
  }
}

class _CornerGlassButton extends StatefulWidget {
  const _CornerGlassButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.label,
  });

  final String tooltip;
  final IconData icon;
  final String? label;
  final VoidCallback onTap;

  @override
  State<_CornerGlassButton> createState() => _CornerGlassButtonState();
}

class _CornerGlassButtonState extends State<_CornerGlassButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final hasLabel = widget.label != null && widget.label!.isNotEmpty;

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            height: 30,
            width: hasLabel ? null : 30,
            padding: hasLabel
                ? const EdgeInsets.symmetric(horizontal: 10)
                : EdgeInsets.zero,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hovered ? dwo.hover : dwo.chromeButtonFill,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: dwo.chromeButtonBorder,
                width: DwoMetrics.hairlineOf(context),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [
                Icon(widget.icon, size: 14, color: dwo.textSecondary),
                if (hasLabel)
                  Text(
                    widget.label!,
                    style: DwoText.bodySmall.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: dwo.textPrimary,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WelcomeBody extends StatelessWidget {
  const _WelcomeBody({required this.onStart});
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Text(
        context.tr('欢迎使用 DwoAgent'),
        style: DwoText.pageTitle.copyWith(color: context.dwo.textPrimary),
      ),
      const SizedBox(height: 10),
      Text(
        context.tr('完成模型和消息频道配置，之后就可以开始工作。'),
        style: DwoText.body.copyWith(color: context.dwo.textSecondary),
      ),
      const SizedBox(height: 26),
      DwoButton(
        label: context.tr('开始配置'),
        icon: FLucideIcons.arrowRight,
        variant: DwoButtonVariant.primary,
        onPressed: onStart,
      ),
    ],
  );
}

class _Flow extends ConsumerStatefulWidget {
  const _Flow({required this.state, required this.logoKey});
  final OnboardingState state;
  final GlobalKey logoKey;

  @override
  ConsumerState<_Flow> createState() => _FlowState();
}

class _FlowState extends ConsumerState<_Flow> {
  final _scrollController = ScrollController();

  @override
  void didUpdateWidget(covariant _Flow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.screen != widget.state.screen &&
        _scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  /// 允许在引导页整个窗口范围内使用鼠标滚轮滚动中间列表：
  /// 指针在列表内时由内层 `Scrollable` 先注册信号，指针在两侧空白区或页头/页脚时由此处兜底接管。
  void _handleBackgroundPointerScroll(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        event.scrollDelta.dy == 0 ||
        !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (!position.hasContentDimensions || position.maxScrollExtent <= 0) {
      return;
    }
    final target = (position.pixels + event.scrollDelta.dy).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (_scrollController.hasClients) {
        _scrollController.position.pointerScroll(event.scrollDelta.dy);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final state = widget.state;
    final controller = ref.read(onboardingControllerProvider.notifier);
    final snapshot = ref.watch(settingsControllerProvider).asData?.value;
    final settingsController = ref.read(settingsControllerProvider.notifier);
    final step = state.step;
    final title = step == 1 ? context.tr('配置模型提供商') : context.tr('连接消息频道');
    final subtitle = step == 1
        ? context.tr('当前仅支持 OpenAI Responses API 格式接口')
        : context.tr('绑定后可在聊天软件里随时与 Agent 对话，也可先跳过');
    const contentWidth = 600.0;
    const scrollGutter = 12.0;

    final availableModels = settingsController.availableModels;
    final outerPickerModels = availableModels.isNotEmpty
        ? availableModels
        : <Map<String, Object?>>[
            for (final p in snapshot?.providers ?? const <ProviderEntry>[])
              if (p.enabled)
                for (final m in p.models)
                  {
                    'id': '${p.id}/${m.requestId}',
                    'name': m.label,
                    'provider': p.id,
                    if (m.efforts.isNotEmpty)
                      'reasoning': [
                        for (final e in m.efforts) {'id': e, 'name': e},
                      ],
                    if (m.defaultEffort.isNotEmpty)
                      'defaultReasoning': m.defaultEffort,
                  },
          ];
    final hasConfiguredProvider = outerPickerModels.isNotEmpty;
    final currentDefaultModel = snapshot?.defaultModel ?? '';
    final currentDefaultReasoning = snapshot?.defaultReasoning ?? '';
    final currentModelEntry = outerPickerModels
        .where((m) => m['id'] == currentDefaultModel)
        .firstOrNull;
    final currentModelLabel = !hasConfiguredProvider
        ? context.tr('未配置')
        : (currentModelEntry?['name']?.toString().trim().isNotEmpty ?? false)
        ? currentModelEntry!['name']!.toString().trim()
        : (currentDefaultModel.isNotEmpty
              ? currentDefaultModel.split('/').last
              : context.tr('选择模型'));

    Widget buildModelPill({VoidCallback? onTap}) {
      final enabled = onTap != null;
      return MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: DwoMetrics.buttonHeight,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: enabled ? dwo.glassFill : dwo.glassInset,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: dwo.borderSoft),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                Flexible(
                  child: Text(
                    currentModelLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.bodySmall.copyWith(
                      color: enabled ? dwo.textPrimary : dwo.textDisabled,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Icon(
                  FLucideIcons.chevronDown,
                  size: 14,
                  color: enabled ? dwo.textSecondary : dwo.textDisabled,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: _handleBackgroundPointerScroll,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final bodyHeight = (constraints.maxHeight - 210).clamp(180.0, 384.0);
          return Align(
            alignment: const Alignment(0, -0.06),
            child: SizedBox(
              width: contentWidth + scrollGutter * 2,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: scrollGutter),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: SizedBox(
                            key: widget.logoKey,
                            width: 42,
                            height: 42,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: DwoText.pageTitle.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          subtitle,
                          textAlign: TextAlign.center,
                          style: DwoText.bodySmall.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    height: bodyHeight,
                    child: Scrollbar(
                      controller: _scrollController,
                      thumbVisibility: step == 1,
                      child: DwoScrollFade(
                        edgeFade: 20,
                        child: ScrollConfiguration(
                          behavior: ScrollConfiguration.of(
                            context,
                          ).copyWith(scrollbars: false),
                          child: dwoScrollView(
                            key: const ValueKey('onboarding-step-scroll'),
                            controller: _scrollController,
                            primary: false,
                            padding: const EdgeInsets.symmetric(
                              horizontal: scrollGutter,
                            ),
                            child: switch (state.screen) {
                              OnboardingScreen.provider => _ProviderStep(
                                state: state,
                              ),
                              OnboardingScreen.channels => const _ChannelsStep(),
                              _ => const SizedBox.shrink(),
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 22),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: scrollGutter),
                  child: Row(
                    spacing: DwoMetrics.sectionHeadGap,
                    children: [
                      if (step == 1)
                        Expanded(
                          child: Row(
                            spacing: 10,
                            children: [
                              Text(
                                context.tr('默认模型'),
                                style: DwoText.bodySmall.copyWith(
                                  color: dwo.textSecondary,
                                ),
                              ),
                              Flexible(
                                child: hasConfiguredProvider
                                    ? DwoModelPicker(
                                        key: const ValueKey(
                                          'onboarding-outer-default-model',
                                        ),
                                        model: currentDefaultModel,
                                        reasoning: currentDefaultReasoning,
                                        models: outerPickerModels,
                                        providerLabels:
                                            snapshot?.providerLabels ??
                                            const {},
                                        onChanged: (model, reasoning) {
                                          unawaited(
                                            settingsController
                                                .setDefaultModelAndReasoning(
                                                  model,
                                                  reasoning,
                                                ),
                                          );
                                        },
                                        triggerBuilder: (toggle) =>
                                            buildModelPill(onTap: toggle),
                                      )
                                    : KeyedSubtree(
                                        key: const ValueKey(
                                          'onboarding-outer-default-model',
                                        ),
                                        child: buildModelPill(),
                                      ),
                              ),
                            ],
                          ),
                        )
                      else ...[
                        _TextAction(
                          label: context.tr('上一步'),
                          leadingFlush: true,
                          onPressed: state.busy
                              ? null
                              : () => controller.goTo(
                                  OnboardingScreen.provider,
                                ),
                        ),
                        const Spacer(),
                        _TextAction(
                          label: context.tr('跳过'),
                          onPressed: state.busy ? null : controller.skipStep,
                        ),
                      ],
                      DwoButton(
                        key: ValueKey(
                          step == 2
                              ? 'onboarding-complete'
                              : 'onboarding-next-step',
                        ),
                        label: context.tr(step == 2 ? '完成' : '下一步'),
                        icon: step == 2
                            ? FLucideIcons.check
                            : FLucideIcons.arrowRight,
                        variant: DwoButtonVariant.primary,
                        onPressed:
                            state.busy || (step == 1 && !hasConfiguredProvider)
                            ? null
                            : () async {
                                if (step == 2) {
                                  await controller.complete();
                                } else {
                                  controller.goTo(OnboardingScreen.channels);
                                }
                              },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
      ),
    );
  }
}

enum _ProviderCategory { vendor, aggregator, local }

class _ProviderChannelSpec {
  const _ProviderChannelSpec(this.presetId, this.shortLabel);
  final String presetId;
  final String shortLabel;
}

class _ProviderBrandSpec {
  const _ProviderBrandSpec({
    required this.id,
    required this.label,
    required this.category,
    required this.channels,
  });
  final String id;
  final String label;
  final _ProviderCategory category;
  final List<_ProviderChannelSpec> channels;
}

class _ProviderChannelOption {
  const _ProviderChannelOption({
    required this.preset,
    required this.shortLabel,
  });
  final ProviderPreset preset;
  final String shortLabel;
}

class _ProviderBrandGroup {
  const _ProviderBrandGroup({
    required this.id,
    required this.label,
    required this.category,
    required this.channels,
  });
  final String id;
  final String label;
  final _ProviderCategory category;
  final List<_ProviderChannelOption> channels;

  bool containsPreset(String? presetId) =>
      presetId != null && channels.any((c) => c.preset.id == presetId);
}

const _providerBrandSpecs = <_ProviderBrandSpec>[
  // ── 原厂（15 家模型原厂，预置模型齐全，填好 Key 即可）─────────────────────
  _ProviderBrandSpec(
    id: 'anthropic',
    label: 'Anthropic',
    category: _ProviderCategory.vendor,
    channels: [_ProviderChannelSpec('anthropic', 'Anthropic')],
  ),
  _ProviderBrandSpec(
    id: 'openai',
    label: 'OpenAI',
    category: _ProviderCategory.vendor,
    channels: [_ProviderChannelSpec('openai', 'OpenAI')],
  ),
  _ProviderBrandSpec(
    id: 'google',
    label: 'Google Gemini',
    category: _ProviderCategory.vendor,
    channels: [_ProviderChannelSpec('google', 'Google Gemini')],
  ),
  _ProviderBrandSpec(
    id: 'deepseek',
    label: 'DeepSeek',
    category: _ProviderCategory.vendor,
    channels: [_ProviderChannelSpec('deepseek', 'DeepSeek')],
  ),
  _ProviderBrandSpec(
    id: 'xai',
    label: 'xAI',
    category: _ProviderCategory.vendor,
    channels: [_ProviderChannelSpec('xai', 'xAI')],
  ),
  _ProviderBrandSpec(
    id: 'meta',
    label: 'Meta',
    category: _ProviderCategory.vendor,
    channels: [_ProviderChannelSpec('meta', 'Meta')],
  ),
  _ProviderBrandSpec(
    id: 'moonshot',
    label: 'Kimi',
    category: _ProviderCategory.vendor,
    channels: [
      _ProviderChannelSpec('moonshot', '国内'),
      _ProviderChannelSpec('moonshot-intl', '国际'),
      _ProviderChannelSpec('moonshot-coding', '国内 Coding'),
      _ProviderChannelSpec('moonshot-coding-intl', '国际 Coding'),
    ],
  ),
  _ProviderBrandSpec(
    id: 'zhipu',
    label: '智谱',
    category: _ProviderCategory.vendor,
    channels: [
      _ProviderChannelSpec('zhipu', '国内'),
      _ProviderChannelSpec('zhipu-coding', '国内 Coding'),
      _ProviderChannelSpec('zhipu-intl', '国际'),
      _ProviderChannelSpec('zhipu-coding-intl', '国际 Coding'),
    ],
  ),
  _ProviderBrandSpec(
    id: 'minimax',
    label: 'MiniMax',
    category: _ProviderCategory.vendor,
    channels: [
      _ProviderChannelSpec('minimax', '国内'),
      _ProviderChannelSpec('minimax-intl', '国际'),
    ],
  ),
  _ProviderBrandSpec(
    id: 'stepfun',
    label: '阶跃星辰',
    category: _ProviderCategory.vendor,
    channels: [
      _ProviderChannelSpec('stepfun', '国内'),
      _ProviderChannelSpec('stepfun-plan', '国内 Step Plan'),
      _ProviderChannelSpec('stepfun-intl', '国际'),
      _ProviderChannelSpec('stepfun-plan-intl', '国际 Step Plan'),
    ],
  ),
  _ProviderBrandSpec(
    id: 'xiaomi',
    label: '小米 MiMo',
    category: _ProviderCategory.vendor,
    channels: [
      _ProviderChannelSpec('xiaomi', '标准'),
      _ProviderChannelSpec('xiaomi-plan', 'Token Plan 国内'),
      _ProviderChannelSpec('xiaomi-plan-intl', 'Token Plan 亚太'),
      _ProviderChannelSpec('xiaomi-plan-eu', 'Token Plan 欧洲'),
    ],
  ),
  _ProviderBrandSpec(
    id: 'tencent',
    label: '腾讯',
    category: _ProviderCategory.vendor,
    channels: [
      _ProviderChannelSpec('tencent', 'TokenHub'),
      _ProviderChannelSpec('tencent-intl', 'TokenHub 国际'),
    ],
  ),
  _ProviderBrandSpec(
    id: 'volcengine',
    label: '火山方舟',
    category: _ProviderCategory.vendor,
    channels: [
      _ProviderChannelSpec('volcengine', '国内'),
      _ProviderChannelSpec('volcengine-coding', '国内 Coding'),
      _ProviderChannelSpec('volcengine-intl', '国际'),
      _ProviderChannelSpec('volcengine-coding-intl', '国际 Coding'),
    ],
  ),
  _ProviderBrandSpec(
    id: 'qwen',
    label: '通义千问',
    category: _ProviderCategory.vendor,
    channels: [
      _ProviderChannelSpec('qwen', '国内'),
      _ProviderChannelSpec('qwen-intl', '国际'),
      _ProviderChannelSpec('qwen-us', '美国'),
    ],
  ),
  _ProviderBrandSpec(
    id: 'mistral',
    label: 'Mistral',
    category: _ProviderCategory.vendor,
    channels: [_ProviderChannelSpec('mistral', 'Mistral')],
  ),
  // ── 聚合站（按 /models 自动检测可用模型）──────────────────────────────────
  _ProviderBrandSpec(
    id: 'openrouter',
    label: 'OpenRouter',
    category: _ProviderCategory.aggregator,
    channels: [_ProviderChannelSpec('openrouter', 'OpenRouter')],
  ),
  _ProviderBrandSpec(
    id: 'vercel',
    label: 'Vercel AI Gateway',
    category: _ProviderCategory.aggregator,
    channels: [_ProviderChannelSpec('vercel', 'Vercel AI Gateway')],
  ),
  _ProviderBrandSpec(
    id: 'groq',
    label: 'Groq',
    category: _ProviderCategory.aggregator,
    channels: [_ProviderChannelSpec('groq', 'Groq')],
  ),
  _ProviderBrandSpec(
    id: 'poe',
    label: 'Poe',
    category: _ProviderCategory.aggregator,
    channels: [_ProviderChannelSpec('poe', 'Poe')],
  ),
  _ProviderBrandSpec(
    id: 'opencode',
    label: 'OpenCode',
    category: _ProviderCategory.aggregator,
    channels: [_ProviderChannelSpec('opencode', 'OpenCode')],
  ),
  _ProviderBrandSpec(
    id: 'opendesign',
    label: 'OpenDesign',
    category: _ProviderCategory.aggregator,
    channels: [_ProviderChannelSpec('opendesign', 'OpenDesign')],
  ),
  _ProviderBrandSpec(
    id: 'commandcode',
    label: 'Command Code',
    category: _ProviderCategory.aggregator,
    channels: [_ProviderChannelSpec('commandcode', 'Command Code')],
  ),
  _ProviderBrandSpec(
    id: 'jdcloud',
    label: '京东云',
    category: _ProviderCategory.aggregator,
    channels: [
      _ProviderChannelSpec('jdcloud', '标准'),
      _ProviderChannelSpec('jdcloud-coding', 'Coding'),
    ],
  ),
  _ProviderBrandSpec(
    id: 'cijing',
    label: '词境',
    category: _ProviderCategory.aggregator,
    channels: [_ProviderChannelSpec('cijing', '词境')],
  ),
  // ── 本地（免 Key，自动检测本地模型）──────────────────────────────────────
  _ProviderBrandSpec(
    id: 'ollama',
    label: 'Ollama',
    category: _ProviderCategory.local,
    channels: [_ProviderChannelSpec('ollama', 'Ollama')],
  ),
  _ProviderBrandSpec(
    id: 'lmstudio',
    label: 'LM Studio',
    category: _ProviderCategory.local,
    channels: [_ProviderChannelSpec('lmstudio', 'LM Studio')],
  ),
  _ProviderBrandSpec(
    id: 'llamacpp',
    label: 'llama.cpp',
    category: _ProviderCategory.local,
    channels: [_ProviderChannelSpec('llamacpp', 'llama.cpp')],
  ),
];

List<_ProviderBrandGroup> _groupProviderPresets(
  Map<String, ProviderPreset> presets,
) {
  final consumed = <String>{};
  final groups = <_ProviderBrandGroup>[];
  for (final spec in _providerBrandSpecs) {
    final channels = <_ProviderChannelOption>[];
    for (final ch in spec.channels) {
      final preset = presets[ch.presetId];
      if (preset != null) {
        consumed.add(ch.presetId);
        channels.add(_ProviderChannelOption(
          preset: preset,
          shortLabel: ch.shortLabel,
        ));
      }
    }
    if (channels.isNotEmpty) {
      final cardLabel = channels.length == 1
          ? channels.first.preset.label
          : spec.label;
      groups.add(_ProviderBrandGroup(
        id: spec.id,
        label: cardLabel,
        category: spec.category,
        channels: channels,
      ));
    }
  }
  for (final preset in presets.values) {
    if (consumed.contains(preset.id)) continue;
    final category = OnboardingController.isLocalUrl(preset.baseUrl)
        ? _ProviderCategory.local
        : (preset.models.isEmpty
              ? _ProviderCategory.aggregator
              : _ProviderCategory.vendor);
    groups.add(_ProviderBrandGroup(
      id: preset.id,
      label: preset.label,
      category: category,
      channels: [
        _ProviderChannelOption(preset: preset, shortLabel: preset.label),
      ],
    ));
  }
  return groups;
}

/// 第一步：按「原厂 / 聚合站 / 本地」分组展示 3 列紧凑卡片，顶部右侧常驻「新建提供商」。
class _ProviderStep extends ConsumerStatefulWidget {
  const _ProviderStep({required this.state});
  final OnboardingState state;

  @override
  ConsumerState<_ProviderStep> createState() => _ProviderStepState();
}

class _ProviderStepState extends ConsumerState<_ProviderStep> {
  static const _columns = 3;
  static const _gridGap = 10.0;

  Future<void> _openCustomProviderPopup() async {
    final controller = ref.read(onboardingControllerProvider.notifier);
    controller.selectCustomProvider();
    final saved = await showDwoDialog<bool>(
      context: context,
      builder: (dialogContext) => _OnboardingProviderDialog(
        onCancel: () => Navigator.of(dialogContext).pop(false),
        onSaved: () => Navigator.of(dialogContext).pop(true),
      ),
    );
    if (!mounted) return;
    if (saved != true) {
      controller.clearProviderSelection();
    }
  }

  Future<void> _openPresetProviderPopup(
    _ProviderBrandGroup group,
    SettingsSnapshot? snapshot,
  ) async {
    final controller = ref.read(onboardingControllerProvider.notifier);
    final configuredChannel = group.channels
        .where(
          (ch) =>
              widget.state.configuredProviderIds.contains(ch.preset.id) ||
              widget.state.providerId == ch.preset.id ||
              (snapshot?.providers.any(
                    (p) => p.id == ch.preset.id && p.active,
                  ) ??
                  false),
        )
        .firstOrNull;
    controller.selectPreset(
      (configuredChannel ?? group.channels.first).preset.id,
    );
    final saved = await showDwoDialog<bool>(
      context: context,
      builder: (dialogContext) => _OnboardingProviderDialog(
        group: group,
        onCancel: () => Navigator.of(dialogContext).pop(false),
        onSaved: () => Navigator.of(dialogContext).pop(true),
      ),
    );
    if (!mounted) return;
    if (saved != true) {
      controller.clearProviderSelection();
    }
  }

  Widget _buildSectionHeader(
    BuildContext context, {
    required String title,
    required String subtitle,
    Widget? trailing,
  }) {
    final dwo = context.dwo;
    return Row(
      spacing: 8,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          title,
          style: DwoText.sectionHead.copyWith(
            fontSize: 13.5,
            color: dwo.textPrimary,
          ),
        ),
        Expanded(
          child: Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.bodySmall.copyWith(
              fontSize: 12,
              color: dwo.textSecondary,
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }

  Widget _buildCardGrid(List<Widget> cards) {
    final rows = <List<Widget>>[
      for (var i = 0; i < cards.length; i += _columns)
        cards.sublist(i, math.min(i + _columns, cards.length)),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var r = 0; r < rows.length; r++) ...[
          if (r > 0) const SizedBox(height: _gridGap),
          Row(
            spacing: _gridGap,
            children: [
              for (final card in rows[r]) Expanded(child: card),
              for (var pad = rows[r].length; pad < _columns; pad++)
                const Spacer(),
            ],
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final snapshot = ref.watch(settingsControllerProvider).asData?.value;
    final presets =
        snapshot?.providerPresets ?? const <String, ProviderPreset>{};
    final groups = _groupProviderPresets(presets);
    final vendors = [
      for (final g in groups)
        if (g.category == _ProviderCategory.vendor) g,
    ];
    final aggregators = [
      for (final g in groups)
        if (g.category == _ProviderCategory.aggregator) g,
    ];
    final locals = [
      for (final g in groups)
        if (g.category == _ProviderCategory.local) g,
    ];
    final presetIds = presets.keys.toSet();
    final configuredCustomProviders = [
      for (final p in snapshot?.providers ?? const <ProviderEntry>[])
        if (p.active && !presetIds.contains(p.id)) p,
    ];

    Widget buildBrandCard(_ProviderBrandGroup group) => _ProviderGridCard(
      key: ValueKey('onboarding-preset-${group.id}'),
      leading: ProviderIconTile(
        providerId: group.id,
        label: context.tr(group.label),
        selected: group.containsPreset(state.presetId),
      ),
      label: context.tr(group.label),
      selected: group.containsPreset(state.presetId),
      configured: group.channels.any(
        (ch) =>
            state.configuredProviderIds.contains(ch.preset.id) ||
            state.providerId == ch.preset.id ||
            (snapshot?.providers.any(
                  (p) => p.id == ch.preset.id && p.active,
                ) ??
                false),
      ),
      onTap: state.busy
          ? null
          : () => _openPresetProviderPopup(group, snapshot),
    );

    final customButton = DwoButton(
      key: const ValueKey('onboarding-custom-provider-card'),
      label: context.tr('新建提供商'),
      icon: FLucideIcons.plus,
      variant: DwoButtonVariant.glass,
      size: DwoButtonSize.small,
      onPressed: state.busy ? null : _openCustomProviderPopup,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionHeader(
          context,
          title: context.tr('原厂'),
          subtitle: context.tr('官方 API，填好 Key 即可'),
          trailing: customButton,
        ),
        if (vendors.isNotEmpty) ...[
          const SizedBox(height: 10),
          _buildCardGrid([for (final g in vendors) buildBrandCard(g)]),
        ],
        if (aggregators.isNotEmpty) ...[
          const SizedBox(height: 18),
          _buildSectionHeader(
            context,
            title: context.tr('聚合站'),
            subtitle: context.tr('自动检测可用模型'),
          ),
          const SizedBox(height: 10),
          _buildCardGrid([for (final g in aggregators) buildBrandCard(g)]),
        ],
        if (locals.isNotEmpty) ...[
          const SizedBox(height: 18),
          _buildSectionHeader(
            context,
            title: context.tr('本地'),
            subtitle: context.tr('免 Key，自动检测本地模型'),
          ),
          const SizedBox(height: 10),
          _buildCardGrid([for (final g in locals) buildBrandCard(g)]),
        ],
        if (configuredCustomProviders.isNotEmpty) ...[
          const SizedBox(height: 18),
          _buildSectionHeader(
            context,
            title: context.tr('自定义'),
            subtitle: '',
          ),
          const SizedBox(height: 10),
          _buildCardGrid([
            for (final provider in configuredCustomProviders)
              _ProviderGridCard(
                key: ValueKey('onboarding-configured-custom-${provider.id}'),
                leading: ProviderIconTile(
                  providerId: provider.id,
                  label: provider.label,
                  selected: false,
                ),
                label: provider.label,
                selected: false,
                configured: true,
                onTap: null,
              ),
          ]),
        ],
      ],
    );
  }
}

class _ChannelPill extends StatefulWidget {
  const _ChannelPill({
    super.key,
    required this.label,
    required this.tooltip,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final bool selected;
  final VoidCallback? onTap;

  @override
  State<_ChannelPill> createState() => _ChannelPillState();
}

class _ChannelPillState extends State<_ChannelPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final fill = widget.selected
        ? dwo.accent.withValues(alpha: 0.14)
        : _hovered
        ? dwo.glassTrack
        : dwo.glassInset;
    final border = widget.selected
        ? dwo.accent.withValues(alpha: 0.55)
        : dwo.borderSoft;
    final textColor = widget.selected ? dwo.accent : dwo.textPrimary;

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        cursor: widget.onTap != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: border),
            ),
            child: Text(
              widget.label,
              style: DwoText.bodySmall.copyWith(
                fontSize: 12,
                fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
                color: textColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProviderGridCard extends StatefulWidget {
  const _ProviderGridCard({
    super.key,
    required this.leading,
    required this.label,
    required this.selected,
    required this.configured,
    required this.onTap,
  });

  final Widget leading;
  final String label;
  final bool selected;
  final bool configured;
  final VoidCallback? onTap;

  @override
  State<_ProviderGridCard> createState() => _ProviderGridCardState();
}

class _ProviderGridCardState extends State<_ProviderGridCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final fill = widget.selected
        ? dwo.accent.withValues(alpha: 0.11)
        : _hovered
        ? dwo.glassTrack
        : dwo.glassFill;
    final border = widget.selected
        ? dwo.accent.withValues(alpha: 0.65)
        : _hovered
        ? dwo.border
        : dwo.borderSoft;

    return Semantics(
      button: true,
      selected: widget.selected,
      label: widget.label,
      child: MouseRegion(
        cursor: widget.onTap != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: border,
                width: widget.selected ? 1.4 : 1,
              ),
            ),
            child: Row(
              spacing: 10,
              children: [
                widget.leading,
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.settingsRowTitle.copyWith(
                      fontSize: 13.5,
                      fontWeight: widget.selected
                          ? FontWeight.w600
                          : FontWeight.w500,
                      color: dwo.textPrimary,
                    ),
                  ),
                ),
                if (widget.configured)
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: dwo.statusOk,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 预置提供商配置弹窗：与「新建提供商」弹窗保持完全一致的 540px 表单形态——
/// 多渠道顶部切换 + Base URL 直观展示与可编辑（支持自动 /v1）+
/// API Key 自动识别环境变量或密钥 + 模型选择 / 自动探测。
/// Unified provider setup dialog for Onboarding (both builtin presets and custom providers).
class _OnboardingProviderDialog extends ConsumerStatefulWidget {
  const _OnboardingProviderDialog({
    this.group,
    required this.onCancel,
    required this.onSaved,
  });

  final _ProviderBrandGroup? group;
  final VoidCallback onCancel;
  final VoidCallback onSaved;

  @override
  ConsumerState<_OnboardingProviderDialog> createState() =>
      _OnboardingProviderDialogState();
}

class _OnboardingProviderDialogState
    extends ConsumerState<_OnboardingProviderDialog>
    with ModelTemplateEditing<_OnboardingProviderDialog> {
  static const int _kCollapsedModelLimit = 12;

  bool _keyVisible = false;
  bool _quickConfiguring = false;
  bool _testing = false;
  bool _testFailedNonAuth = false;
  bool _showAllModels = false;
  ModelEditDraft? _expandedDraft;
  String? _discoverNotice;
  String? _testError;

  bool get _isPreset => widget.group != null;

  bool get _working => _quickConfiguring || _testing;

  static bool _isAuthProbeError(Object error) {
    final msg = error.toString().toLowerCase();
    return msg.contains('401') ||
        msg.contains('403') ||
        msg.contains('unauthorized') ||
        msg.contains('forbidden') ||
        msg.contains('invalid_api_key') ||
        msg.contains('invalid api key') ||
        msg.contains('authentication') ||
        msg.contains('认证') ||
        msg.contains('鉴权');
  }

  List<String> _discoverCandidates(OnboardingState state, ProviderPreset? preset) {
    final trimmed = state.baseUrl.trim();
    final presetUrl = preset?.baseUrl.trim() ?? '';
    final rawUrl = trimmed.isEmpty ? presetUrl : trimmed;
    if (rawUrl.isEmpty) return const [];
    return preset != null && rawUrl == presetUrl
        ? [rawUrl]
        : OnboardingController.discoverBaseUrlCandidates(rawUrl);
  }

  Future<bool> _oneClickConfigure(
    OnboardingState state,
    ProviderPreset? preset,
    List<ModelFamilyEntry> families, {
    required bool canDiscover,
  }) async {
    if (_working || state.busy) return false;
    final candidates = _discoverCandidates(state, preset);
    if (candidates.isEmpty) return false;
    if (!canDiscover) {
      if (mounted) {
        setState(() {
          _discoverNotice = context.tr(
            _isPreset
                ? '当前后端暂不支持自动获取模型，请使用自定义提供商手动添加'
                : '当前后端暂不支持一键配置，请点击「添加模型」手动添加',
          );
        });
      }
      return false;
    }
    final key = OnboardingController.cleanKeyInput(state.apiKey);
    final isEnv = OnboardingController.isEnvVarInput(
      key,
      presetEnvHint: preset?.apiKeyEnv,
    );
    final existingIds = <String>{
      for (final draft in state.models)
        if ((draft.value['modelId']?.toString() ?? '').trim().isNotEmpty)
          draft.value['modelId']!.toString().trim(),
    };
    final existingProfiles = preset != null
        ? <String>{
            for (final draft in state.models)
              if ((draft.value['profile']?.toString() ?? '').trim().isNotEmpty)
                draft.value['profile']!.toString().trim(),
          }
        : const <String>{};
    final settings = ref.read(settingsControllerProvider.notifier);
    final catalogRefs =
        ref.read(settingsControllerProvider).asData?.value.catalogRefs ??
        const <String, ModelEntry>{};
    final controller = ref.read(onboardingControllerProvider.notifier);
    final providerId = preset?.id ?? state.customName.trim();

    setState(() {
      _quickConfiguring = true;
      _discoverNotice = null;
      _testError = null;
    });
    try {
      final (workingUrl, raw) = await probeProviderModels(
        settings: settings,
        candidates: candidates,
        providerId: providerId,
        apiKey: !isEnv && key.isNotEmpty ? key : null,
        apiKeyEnv: isEnv ? key : null,
      );
      if (!mounted) return false;
      if (preset == null || workingUrl != preset.baseUrl.trim()) {
        controller.acceptProbedBaseUrl(workingUrl);
      }
      final batch = importsFromDiscoverResult(
        raw,
        families: families,
        existingModelIds: existingIds,
        existingProfiles: existingProfiles,
        catalogRefs: catalogRefs,
      );
      if (preset == null) {
        if (state.customName.trim().isEmpty) {
          final suggested =
              batch.suggestedDisplayName ??
              suggestProviderNameFromUrl(workingUrl);
          if (suggested.isNotEmpty) controller.setCustomName(suggested);
        }
        controller.applySuggestedServerFeatures(
          hostedTools: batch.suggestedHostedTools,
          imageFileUrl: batch.suggestedImageFileUrl,
          promptCacheKey: batch.suggestedPromptCacheKey,
        );
      }
      if (batch.imports.isNotEmpty) {
        controller.addDiscoveredModels(
          batch.imports,
          recommendedDefaultId: batch.recommendedDefaultId,
        );
      }
      setState(() {
        _quickConfiguring = false;
        _discoverNotice = formatOneClickConfigureNotice(
          DwoL10n.of(context),
          batch,
          onboarding: true,
        );
      });
      return true;
    } catch (error) {
      if (!mounted) return false;
      setState(() {
        _quickConfiguring = false;
        _discoverNotice = '$error';
      });
      return false;
    }
  }

  /// 内置有模型的预置提供商：验证 Base URL + API Key 连通性，通过后直接保存并关闭弹窗。
  Future<void> _testAndSaveBuiltInPreset(
    OnboardingState state,
    ProviderPreset preset, {
    required bool canDiscover,
  }) async {
    if (_working || state.busy) return;
    final controller = ref.read(onboardingControllerProvider.notifier);
    if (!controller.validatePresetInputs()) return;
    if (!canDiscover) {
      if (await controller.submitProviderStep() && mounted) {
        widget.onSaved();
      }
      return;
    }
    final latest = ref.read(onboardingControllerProvider);
    final candidates = _discoverCandidates(latest, preset);
    if (candidates.isEmpty) return;
    final key = OnboardingController.cleanKeyInput(latest.apiKey);
    final isEnv = OnboardingController.isEnvVarInput(
      key,
      presetEnvHint: preset.apiKeyEnv,
    );
    final settings = ref.read(settingsControllerProvider.notifier);

    setState(() {
      _testing = true;
      _testError = null;
      _testFailedNonAuth = false;
    });
    try {
      final (workingUrl, _) = await probeProviderModels(
        settings: settings,
        candidates: candidates,
        providerId: preset.id,
        apiKey: !isEnv && key.isNotEmpty ? key : null,
        apiKeyEnv: isEnv ? key : null,
      );
      if (!mounted) return;
      if (workingUrl != preset.baseUrl.trim()) {
        controller.acceptProbedBaseUrl(workingUrl);
      }
      setState(() => _testing = false);
      if (await controller.submitProviderStep() && mounted) {
        widget.onSaved();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _testError = '$error';
        _testFailedNonAuth = !_isAuthProbeError(error);
      });
    }
  }

  /// 内置动态/聚合预置（预设无固定模型列表）：自动通过 /models 获取全部可用模型后保存。
  Future<void> _fetchAndSaveDynamicPreset(
    OnboardingState state,
    ProviderPreset preset,
    List<ModelFamilyEntry> families, {
    required bool canDiscover,
  }) async {
    if (_working || state.busy) return;
    final controller = ref.read(onboardingControllerProvider.notifier);
    if (!controller.validatePresetInputs()) return;
    if (state.models.isEmpty) {
      final ok = await _oneClickConfigure(
        ref.read(onboardingControllerProvider),
        preset,
        families,
        canDiscover: canDiscover,
      );
      if (!ok || !mounted) return;
      final latest = ref.read(onboardingControllerProvider);
      if (latest.models.isEmpty) return;
    }
    if (await controller.submitProviderStep() && mounted) {
      widget.onSaved();
    }
  }

  Future<void> _openDiscoverModels(
    OnboardingState state,
    ProviderPreset? preset,
    List<ModelFamilyEntry> families, {
    required bool canDiscover,
  }) async {
    final candidates = _discoverCandidates(state, preset);
    if (candidates.isEmpty) return;
    if (!canDiscover) {
      if (mounted) {
        setState(() {
          _discoverNotice = context.tr(
            _isPreset
                ? '当前后端暂不支持自动获取模型，请使用自定义提供商手动添加'
                : '当前后端暂不支持自动探测，请点击「添加模型」手动添加',
          );
        });
      }
      return;
    }
    if (_discoverNotice != null && mounted) {
      setState(() => _discoverNotice = null);
    }
    final key = OnboardingController.cleanKeyInput(state.apiKey);
    final isEnv = OnboardingController.isEnvVarInput(
      key,
      presetEnvHint: preset?.apiKeyEnv,
    );
    final existingIds = <String>{
      for (final draft in state.models)
        if ((draft.value['modelId']?.toString() ?? '').trim().isNotEmpty)
          draft.value['modelId']!.toString().trim(),
    };
    final settings = ref.read(settingsControllerProvider.notifier);
    final catalogModels =
        ref.read(settingsControllerProvider).asData?.value.catalogModels ??
        const <Map<String, Object?>>[];
    final controller = ref.read(onboardingControllerProvider.notifier);
    final providerId = preset?.id ?? state.customName.trim();
    final imports = await showDialog<List<ProviderDiscoveredImport>>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      builder: (_) => ProviderDiscoverDialog(
        providerId: providerId,
        baseUrl: candidates.first,
        families: families,
        catalogModels: catalogModels,
        existingModelIds: existingIds,
        discover: () async {
          final (workingUrl, result) = await probeProviderModels(
            settings: settings,
            candidates: candidates,
            providerId: providerId,
            apiKey: !isEnv && key.isNotEmpty ? key : null,
            apiKeyEnv: isEnv ? key : null,
          );
          if (preset == null || workingUrl != preset.baseUrl.trim()) {
            controller.acceptProbedBaseUrl(workingUrl);
          }
          return result;
        },
      ),
    );
    if (!mounted || imports == null || imports.isEmpty) return;
    controller.addDiscoveredModels(imports);
  }

  @override
  List<ModelEditDraft> get templateDrafts =>
      ref.read(onboardingControllerProvider).models;

  @override
  void templatesChanged({required bool edited}) {
    ref.read(onboardingControllerProvider.notifier).notifyModelsChanged();
  }

  List<String> _hostedToolOptions(List<ModelEditDraft> drafts) => {
    for (final model in drafts)
      ...(model.value['hostedTools'] as List? ?? []).whereType<String>(),
  }.toList();

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final state = ref.watch(onboardingControllerProvider);
    final controller = ref.read(onboardingControllerProvider.notifier);
    final snapshot = ref.watch(settingsControllerProvider).asData?.value;
    final families = snapshot?.modelFamilies ?? const <ModelFamilyEntry>[];
    final catalogModels =
        snapshot?.catalogModels ?? const <Map<String, Object?>>[];
    final canDiscover = ref.watch(
      managementSupportsProvider('provider.add.autofill'),
    );
    final group = widget.group;
    final selectedPreset = group == null
        ? null
        : (group.channels
                      .where((ch) => ch.preset.id == state.presetId)
                      .firstOrNull ??
                  group.channels.first)
              .preset;

    final hasPresetModels =
        _isPreset && (selectedPreset?.models.isNotEmpty ?? false);
    final isDynamicPreset = _isPreset && !hasPresetModels;

    final configured =
        selectedPreset != null &&
        (state.configuredProviderIds.contains(selectedPreset.id) ||
            state.providerId == selectedPreset.id ||
            (snapshot?.providers.any(
                  (p) => p.id == selectedPreset.id && p.active,
                ) ??
                false));

    final trimmedUrl = state.baseUrl.trim();
    final urlReady = isValidHttpUrl(trimmedUrl);
    final normalizedUrl = urlReady
        ? OnboardingController.normalizeBaseUrl(trimmedUrl)
        : '';

    final isEnv = OnboardingController.isEnvVarInput(
      state.apiKey,
      presetEnvHint: selectedPreset?.apiKeyEnv,
    );
    final optionalKey =
        selectedPreset != null &&
        OnboardingController.isOptionalKeyPreset(
          selectedPreset,
          trimmedUrl.isEmpty ? selectedPreset.baseUrl : trimmedUrl,
        );
    final keyHint = selectedPreset == null
        ? context.tr('输入 API Key 或环境变量（本地模型可留空）')
        : configured && state.apiKey.isEmpty
        ? context.tr('已配置 · 输入可替换')
        : optionalKey
        ? context.tr('本地模型可留空（按回车一键配置）')
        : selectedPreset.apiKeyEnv.isNotEmpty
        ? context
              .tr('输入 API Key 或 {env}')
              .replaceAll('{env}', selectedPreset.apiKeyEnv)
        : context.tr('输入 API Key 或环境变量');

    final catalogCandidates = !hasPresetModels
        ? buildAddModelCandidates(
            families: families,
            catalogModels: catalogModels,
            existing: state.models,
          )
        : const <Map<String, Object?>>[];
    final templateCandidates = buildTemplatePickerCandidates(
      families: families,
      catalogModels: catalogModels,
    );

    Widget buildModelActions() => IgnorePointer(
      ignoring: state.busy || _working,
      child: DwoModelPicker(
        key: const ValueKey('onboarding-add-model-picker'),
        model: '',
        reasoning: '',
        models: catalogCandidates,
        modelOnly: true,
        secondaryActionLabel: canDiscover && urlReady
            ? context.tr('手动筛选探测模型')
            : null,
        secondaryActionIcon: FLucideIcons.listFilter,
        secondaryActionKey: const ValueKey('onboarding-filter-models'),
        onSecondaryAction: canDiscover && urlReady && !_working
            ? () => _openDiscoverModels(
                state,
                selectedPreset,
                families,
                canDiscover: canDiscover,
              )
            : null,
        customLabel: context.tr('自定义模型'),
        onCustom: () {
          final added = controller.addCustomModel();
          setState(() => _expandedDraft = added);
        },
        onChanged: (profile, _) => controller.addCatalogModel(profile),
        triggerBuilder: (toggle) => SplitAutoConfigureButton(
          primaryKey: ValueKey(
            _isPreset
                ? 'onboarding-preset-discover'
                : 'onboarding-discover-models',
          ),
          menuKey: const ValueKey('onboarding-add-model-button'),
          label: context.tr(_quickConfiguring ? '配置中…' : '自动配置'),
          icon: FLucideIcons.sparkles,
          primaryEnabled: !state.busy && !_working && urlReady,
          menuEnabled: !state.busy && !_working,
          onPrimary: () => _oneClickConfigure(
            state,
            selectedPreset,
            families,
            canDiscover: canDiscover,
          ),
          onMenu: toggle,
        ),
      ),
    );

    final primaryLabel = hasPresetModels
        ? context.tr(_testing ? '测试中…' : '测试并保存')
        : isDynamicPreset
        ? context.tr(
            _quickConfiguring
                ? '获取中…'
                : (state.models.isEmpty ? '获取并保存' : '保存'),
          )
        : context.tr('保存');

    return Center(
      child: DwoFormDialog(
        title: context.tr(group?.label ?? '新建提供商'),
        width: 540,
        onClose: state.busy || _working ? null : widget.onCancel,
        actions: [
          DwoButton(
            label: context.tr('取消'),
            onPressed: state.busy || _working ? null : widget.onCancel,
          ),
          const Spacer(),
          if (hasPresetModels && _testFailedNonAuth)
            DwoButton(
              key: const ValueKey('onboarding-preset-skip-test-save'),
              label: context.tr('直接保存'),
              variant: DwoButtonVariant.glass,
              onPressed: state.busy || _working
                  ? null
                  : () async {
                      if (await controller.submitProviderStep() && mounted) {
                        widget.onSaved();
                      }
                    },
            ),
          DwoButton(
            key: ValueKey(
              _isPreset ? 'onboarding-preset-save' : 'onboarding-custom-save',
            ),
            label: primaryLabel,
            icon: FLucideIcons.check,
            variant: DwoButtonVariant.primary,
            onPressed: state.busy || _working
                ? null
                : () async {
                    if (hasPresetModels) {
                      await _testAndSaveBuiltInPreset(
                        state,
                        selectedPreset!,
                        canDiscover: canDiscover,
                      );
                    } else if (isDynamicPreset) {
                      await _fetchAndSaveDynamicPreset(
                        state,
                        selectedPreset!,
                        families,
                        canDiscover: canDiscover,
                      );
                    } else {
                      if (await controller.submitProviderStep() && mounted) {
                        widget.onSaved();
                      }
                    }
                  },
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (isDirectResponsesUnsupportedUrl(state.baseUrl))
              Container(
                key: const ValueKey('onboarding-direct-responses-warning'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: dwo.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: dwo.warning.withValues(alpha: 0.35),
                    width: DwoMetrics.hairlineOf(context),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1.5),
                      child: Icon(
                        FLucideIcons.triangleAlert,
                        size: 14,
                        color: dwo.warning,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        context.tr(
                          '官方直连暂不支持 Responses API，请将 Base URL 修改为支持 /responses 的中转或代理地址。',
                        ),
                        style: DwoText.bodySmall.copyWith(color: dwo.warning),
                      ),
                    ),
                  ],
                ),
              )
            else
              Text(
                context.tr('仅支持 OpenAI Responses API 格式（/responses）。'),
                style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
              ),
            DwoGlassCard(
              padding: EdgeInsets.zero,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (group != null && group.channels.length > 1) ...[
                    SettingsDetailRow(
                      Row(
                        spacing: 12,
                        children: [
                          SettingsRowLabel(context.tr('渠道')),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: Wrap(
                                alignment: WrapAlignment.end,
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final option in group.channels)
                                    _ChannelPill(
                                      key: ValueKey(
                                        'onboarding-channel-${option.preset.id}',
                                      ),
                                      label: context.tr(option.shortLabel),
                                      tooltip: option.preset.baseUrl,
                                      selected:
                                          selectedPreset!.id == option.preset.id,
                                      onTap: state.busy || _working
                                          ? null
                                          : () {
                                              if (selectedPreset.id ==
                                                  option.preset.id) {
                                                return;
                                              }
                                              setState(() {
                                                _expandedDraft = null;
                                                _discoverNotice = null;
                                                _testError = null;
                                                _testFailedNonAuth = false;
                                              });
                                              controller.selectPreset(
                                                option.preset.id,
                                                preserveKey: true,
                                              );
                                            },
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const DwoDivider(),
                  ] else if (!_isPreset) ...[
                    SettingsInputRow(
                      inputKey: const ValueKey('onboarding-custom-name'),
                      label: context.tr('名称'),
                      value: state.customName,
                      hint: context.tr('可选，留空自动按网址生成'),
                      onChanged: controller.setCustomName,
                    ),
                    const DwoDivider(),
                  ],
                  SettingsInputRow(
                    inputKey: ValueKey(
                      _isPreset
                          ? 'onboarding-base-url-${selectedPreset!.id}'
                          : 'onboarding-custom-base-url',
                    ),
                    label: 'Base URL',
                    value: state.baseUrl,
                    mono: true,
                    hint: selectedPreset?.baseUrl ?? 'https://api.example.com/v1',
                    onChanged: (value) {
                      if (_discoverNotice != null ||
                          _testError != null ||
                          _testFailedNonAuth) {
                        setState(() {
                          _discoverNotice = null;
                          _testError = null;
                          _testFailedNonAuth = false;
                        });
                      }
                      controller.setBaseUrl(value);
                    },
                    onSubmitted: (_) {
                      final latest = ref.read(onboardingControllerProvider);
                      if (latest.busy || _working) return;
                      if (hasPresetModels) {
                        unawaited(
                          _testAndSaveBuiltInPreset(
                            latest,
                            selectedPreset!,
                            canDiscover: canDiscover,
                          ),
                        );
                      } else if (latest.models.isEmpty) {
                        unawaited(
                          _oneClickConfigure(
                            latest,
                            selectedPreset,
                            families,
                            canDiscover: canDiscover,
                          ),
                        );
                      }
                    },
                  ),
                  const DwoDivider(),
                  SettingsInputRow(
                    inputKey: ValueKey(
                      _isPreset
                          ? 'onboarding-api-key-${selectedPreset!.id}'
                          : 'onboarding-custom-api-key',
                    ),
                    label: 'API Key',
                    value: state.apiKey,
                    mono: true,
                    obscure: !isEnv && !_keyVisible,
                    hint: keyHint,
                    trailIcon: isEnv || state.apiKey.isEmpty
                        ? null
                        : (_keyVisible ? FLucideIcons.eyeOff : FLucideIcons.eye),
                    onTrail: () => setState(() => _keyVisible = !_keyVisible),
                    onChanged: (value) {
                      if (_discoverNotice != null ||
                          _testError != null ||
                          _testFailedNonAuth) {
                        setState(() {
                          _discoverNotice = null;
                          _testError = null;
                          _testFailedNonAuth = false;
                        });
                      }
                      controller.setApiKey(value);
                    },
                    onSubmitted: (_) {
                      final latest = ref.read(onboardingControllerProvider);
                      if (latest.busy || _working) return;
                      if (hasPresetModels) {
                        unawaited(
                          _testAndSaveBuiltInPreset(
                            latest,
                            selectedPreset!,
                            canDiscover: canDiscover,
                          ),
                        );
                      } else if (latest.models.isEmpty) {
                        unawaited(
                          _oneClickConfigure(
                            latest,
                            selectedPreset,
                            families,
                            canDiscover: canDiscover,
                          ),
                        );
                      }
                    },
                  ),
                  if (!hasPresetModels) ...[
                    const DwoDivider(),
                    SettingsDetailRow(
                      Row(
                        spacing: 8,
                        children: [
                          SettingsRowLabel(
                            state.models.isEmpty && isDynamicPreset
                                ? context.tr('模型')
                                : '${context.tr('模型')} (${state.models.length})',
                          ),
                          const Spacer(),
                          buildModelActions(),
                        ],
                      ),
                    ),
                    if (state.models.isEmpty)
                      SettingsPlaceholderRow(
                        text: context.tr(
                          isDynamicPreset
                              ? '填好 Base URL / Key 后按回车或点「自动配置」获取可用模型'
                              : '填好 Base URL / Key 后按回车或点「自动配置」，也可手动添加',
                        ),
                      )
                    else ...[
                      for (
                        var i = 0;
                        i <
                            (_showAllModels
                                ? state.models.length
                                : math.min(
                                    state.models.length,
                                    _kCollapsedModelLimit,
                                  ));
                        i++
                      ) ...[
                        const DwoDivider(
                          indent: DwoMetrics.settingsRowInset,
                          endIndent: DwoMetrics.settingsRowInset,
                        ),
                        ModelEditCard(
                          key: ObjectKey(state.models[i]),
                          draft: state.models[i],
                          family: false,
                          expanded: identical(_expandedDraft, state.models[i]),
                          onToggle: () => setState(() {
                            _expandedDraft =
                                identical(_expandedDraft, state.models[i])
                                ? null
                                : state.models[i];
                          }),
                          hostedToolOptions: {
                            ...state.hostedTools,
                            ..._hostedToolOptions(state.models),
                          }.toList(),
                          providerHostedTools: state.hostedTools,
                          providerImageFileUrl: state.imageFileUrl,
                          providerPromptCacheKey: state.promptCacheKey,
                          defaultImageFileUrl: providerFilesUrl(
                            normalizedUrl.isNotEmpty
                                ? normalizedUrl
                                : state.baseUrl,
                          ),
                          families: families,
                          templateCandidates: templateCandidates,
                          isFallbackTemplate:
                              (state.models[i].value['profile']
                                      ?.toString()
                                      .trim() ??
                                  '')
                                  .isEmpty,
                          onSelectTemplate: (profile) => selectModelTemplate(
                            state.models[i],
                            profile,
                            families,
                          ),
                          onDetachTemplate: () =>
                              detachModelTemplate(state.models[i], families),
                          onChanged: controller.notifyModelsChanged,
                          onRemove: () {
                            final target = state.models[i];
                            if (identical(_expandedDraft, target)) {
                              setState(() => _expandedDraft = null);
                            }
                            controller.removeModel(target);
                          },
                        ),
                      ],
                      if (!_showAllModels &&
                          state.models.length > _kCollapsedModelLimit) ...[
                        const DwoDivider(
                          indent: DwoMetrics.settingsRowInset,
                          endIndent: DwoMetrics.settingsRowInset,
                        ),
                        InkWell(
                          onTap: () => setState(() => _showAllModels = true),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            child: Text(
                              DwoL10n.of(context).isEnglish
                                  ? 'Show all ${state.models.length} models'
                                  : '展开全部 ${state.models.length} 个模型',
                              textAlign: TextAlign.center,
                              style: DwoText.buttonSmall.copyWith(
                                color: dwo.accent,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ],
                ],
              ),
            ),
            if (_discoverNotice != null)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 8,
                children: [
                  Flexible(
                    child: Text(
                      _discoverNotice!,
                      textAlign: TextAlign.center,
                      style: DwoText.bodySmall.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                  if (canDiscover && urlReady && !_working)
                    GestureDetector(
                      key: ValueKey(
                        _isPreset
                            ? 'onboarding-preset-filter'
                            : 'onboarding-custom-filter',
                      ),
                      onTap: () => _openDiscoverModels(
                        state,
                        selectedPreset,
                        families,
                        canDiscover: canDiscover,
                      ),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Text(
                          context.tr('筛选'),
                          style: DwoText.bodySmall.copyWith(
                            color: dwo.accent,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            if (_testError != null)
              Text(
                _testError!,
                textAlign: TextAlign.center,
                style: DwoText.bodySmall.copyWith(color: dwo.danger),
              ),
            if (state.error != null)
              Text(
                state.error!,
                textAlign: TextAlign.center,
                style: DwoText.bodySmall.copyWith(color: dwo.danger),
              ),
          ],
        ),
      ),
    );
  }
}

/// 第二步：与第一步统一的 3 列网格卡片，点击频道直接弹详情 / 绑定向导。
class _ChannelsStep extends ConsumerWidget {
  const _ChannelsStep();

  static const _columns = 3;
  static const _gridGap = 10.0;
  static const _displayOrder = [
    ChannelKind.weixin,
    ChannelKind.qq,
    ChannelKind.feishu,
    ChannelKind.telegram,
    ChannelKind.discord,
    ChannelKind.wecom,
  ];

  List<ChannelEntry> _ordered(List<ChannelEntry> entries) {
    final byKind = {for (final entry in entries) entry.kind: entry};
    return [
      for (final kind in _displayOrder) ?byKind[kind],
      for (final entry in entries)
        if (!_displayOrder.contains(entry.kind)) entry,
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = _ordered(
      ref.watch(channelsControllerProvider.select((state) => state.entries)),
    );
    final rows = <List<ChannelEntry>>[
      for (var i = 0; i < entries.length; i += _columns)
        entries.sublist(i, math.min(i + _columns, entries.length)),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var r = 0; r < rows.length; r++) ...[
          if (r > 0) const SizedBox(height: _gridGap),
          Row(
            spacing: _gridGap,
            children: [
              for (final entry in rows[r])
                Expanded(
                  child: _OnboardingChannelCard(
                    key: ValueKey('channel-row-${entry.kind.id}'),
                    entry: entry,
                    onTap: () => _openChannelDetail(context, ref, entry),
                  ),
                ),
              for (var pad = rows[r].length; pad < _columns; pad++)
                const Spacer(),
            ],
          ),
        ],
      ],
    );
  }
}

class _OnboardingChannelCard extends StatefulWidget {
  const _OnboardingChannelCard({
    super.key,
    required this.entry,
    required this.onTap,
  });

  final ChannelEntry entry;
  final VoidCallback onTap;

  @override
  State<_OnboardingChannelCard> createState() => _OnboardingChannelCardState();
}

class _OnboardingChannelCardState extends State<_OnboardingChannelCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final entry = widget.entry;
    return Semantics(
      button: true,
      label: context.tr(entry.kind.label),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            height: 58,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: _hovered ? dwo.glassTrack : dwo.glassFill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _hovered ? dwo.border : dwo.borderSoft,
              ),
            ),
            child: Row(
              spacing: 10,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: dwo.glassInset,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  alignment: Alignment.center,
                  child: ChannelGlyph(
                    kind: entry.kind,
                    size: 18,
                    color: dwo.textPrimary,
                  ),
                ),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      Text(
                        context.tr(entry.kind.label),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.settingsRowTitle.copyWith(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: dwo.textPrimary,
                        ),
                      ),
                      if (entry.accounts.isNotEmpty)
                        Text(
                          '${context.tr('已绑定')} ${entry.accounts.length}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.bodySmall.copyWith(
                            fontSize: 11.5,
                            color: dwo.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                if (entry.connected)
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: entry.enabled ? dwo.statusOk : dwo.textSecondary,
                      shape: BoxShape.circle,
                    ),
                  )
                else
                  const ChannelBindPill(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _openChannelDetail(
  BuildContext context,
  WidgetRef ref,
  ChannelEntry entry,
) async {
  final controller = ref.read(channelsControllerProvider.notifier);
  controller.open(entry.kind);
  await showDwoDialog<void>(
    context: context,
    builder: (dialogContext) => ChannelDetailDialog(
      kind: entry.kind,
      onBind: () => _openBindDialog(dialogContext, ref),
      onClose: () => Navigator.of(dialogContext).pop(),
    ),
  );
  if (context.mounted) controller.backToList();
}

void _openBindDialog(BuildContext context, WidgetRef ref) {
  final kind = ref.read(channelsControllerProvider).selected?.kind;
  if (kind == null) return;
  showChannelBindDialog(context, kind);
}

class _Done extends StatelessWidget {
  const _Done({required this.onDone});
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(FLucideIcons.checkCircle2, size: 58, color: context.dwo.statusOk),
        const SizedBox(height: 18),
        Text(
          context.tr('配置完成'),
          style: DwoText.pageTitle.copyWith(color: context.dwo.textPrimary),
        ),
        const SizedBox(height: 8),
        Text(
          context.tr('模型和消息频道都可以随时在设置里修改。'),
          style: DwoText.body.copyWith(color: context.dwo.textSecondary),
        ),
        const SizedBox(height: 24),
        DwoButton(
          label: context.tr('开始使用'),
          icon: FLucideIcons.arrowRight,
          variant: DwoButtonVariant.primary,
          onPressed: onDone,
        ),
      ],
    ),
  );
}

class _TextAction extends StatefulWidget {
  const _TextAction({
    required this.label,
    required this.onPressed,
    this.leadingFlush = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool leadingFlush;

  @override
  State<_TextAction> createState() => _TextActionState();
}

class _TextActionState extends State<_TextAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final enabled = widget.onPressed != null;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: Padding(
          padding: widget.leadingFlush
              ? const EdgeInsets.fromLTRB(0, 8, 6, 8)
              : const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Text(
            widget.label,
            style: DwoText.body.copyWith(
              color: !enabled
                  ? dwo.textDisabled
                  : _hovered
                  ? dwo.textPrimary
                  : dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
