import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:window_manager/window_manager.dart';

import '../../../app_shell/toast.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_control.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_row.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../../design/components/dwo_search_field.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../state/management_state.dart';
import '../widget/settings_section_card.dart';
import '../widget/settings_about.dart';
import '../widget/settings_storage.dart';
import '../widget/settings_usage.dart';
import '../widget/settings_model_picker.dart';
import '../widget/management_feedback.dart';
import '../../../storage/settings_repository.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../daemon/daemon_connection.dart';
import '../../connection/data/device_pairing.dart';
import '../../theme/state/theme_controller.dart';
import '../../speech/speech_model_section.dart';
import '../model/settings_models.dart';
import '../dialog/lan_mode_dialog.dart';
import '../dialog/websocket_toggle_dialog.dart';
import '../state/websocket_addresses.dart';
import '../widget/device_connections_section.dart';
import '../widget/websocket_settings_rows.dart';
import '../dialog/reset_websocket_token_dialog.dart';
import '../state/settings_controller.dart';
import '../state/language_controller.dart';
import '../state/websocket_tokens.dart';
import '../../notifications/model/notification_models.dart';
import '../../notifications/sound.dart';
import '../../notifications/state/notification_prefs.dart';
import '../widget/settings_channel_push.dart';
import 'provider_detail_page.dart';
import '../widget/catalog_visuals.dart';

part 'sections/settings_controls.dart';
part 'sections/settings_dialogs.dart';

/// 稿子 `04 Settings` / `Settings Full - 常规 … 连接`。
///
/// 这一页**不 import 壳层**：画哪一块由壳层把 [section] 传进来
/// （侧栏那几项就是壳层 `ShellState.settingsSection`）。
enum SettingsGeneralPanel {
  appearance('外观'),
  general('通用'),
  models('模型'),
  context('上下文'),
  notifications('通知'),
  logging('日志');

  const SettingsGeneralPanel(this.label);
  final String label;
}

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({
    super.key,
    required this.section,
    this.mobile = false,
    this.generalPanel,
    this.generalPanels,
  });

  final SettingsSection section;
  final bool mobile;
  final SettingsGeneralPanel? generalPanel;
  final Set<SettingsGeneralPanel>? generalPanels;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  bool _lanConfirmationOpen = false;
  bool _resetTokenBusy = false;
  bool _wsConfirmationOpen = false;
  bool _shutdownInProgress = false;
  bool _showFamiliesTab = false;
  String _providerQuery = '';
  String _familyQuery = '';

  Future<void> _resetWebsocketToken() async {
    if (_resetTokenBusy) return;
    setState(() => _resetTokenBusy = true);
    final controller = ref.read(settingsControllerProvider.notifier);
    final connection = ref.read(daemonConnectionProvider);
    try {
      if (!await ResetWebsocketTokenDialog.show(context) || !mounted) return;
      if (ref.read(daemonConnectionProvider) != connection) return;
      if (await controller.resetWsToken() && mounted) {
        ref.invalidate(websocketTokenProvider);
      }
    } finally {
      if (mounted) setState(() => _resetTokenBusy = false);
    }
  }

  Future<bool> _confirmLanMode() async {
    if (_lanConfirmationOpen) return false;
    _lanConfirmationOpen = true;
    try {
      return await LanModeDialog.show(context) && mounted;
    } finally {
      _lanConfirmationOpen = false;
    }
  }

  Future<void> _setWsEnabled(bool enabled) async {
    if (_wsConfirmationOpen) return;
    final snapshot = ref.read(settingsControllerProvider).asData?.value;
    if (snapshot == null || snapshot.wsEnabled == enabled) return;
    final controller = ref.read(settingsControllerProvider.notifier);
    final connection = ref.read(daemonConnectionProvider);
    _wsConfirmationOpen = true;
    try {
      final confirmed = await WebsocketToggleDialog.show(
        context,
        enabled: enabled,
        mode: snapshot.wsMode,
        port: snapshot.wsPort,
        deviceName: connection == null || connection.profile.isLocal
            ? context.tr('本机')
            : connection.profile.name,
      );
      if (confirmed &&
          mounted &&
          ref.read(daemonConnectionProvider) == connection) {
        await controller.setWsEnabled(enabled);
      }
    } finally {
      _wsConfirmationOpen = false;
    }
  }

  Future<void> _setWsMode(WebsocketMode mode) async {
    final snapshot = ref.read(settingsControllerProvider).asData?.value;
    if (snapshot == null || snapshot.wsMode == mode) return;
    final controller = ref.read(settingsControllerProvider.notifier);
    final connection = ref.read(daemonConnectionProvider);
    if (mode == WebsocketMode.lan && !await _confirmLanMode()) return;
    if (mounted && ref.read(daemonConnectionProvider) == connection) {
      await controller.setWsMode(mode);
    }
  }

  Future<void> _shutdownDaemon() async {
    if (_shutdownInProgress) return;
    final connection =
        ref.read(localDeviceConnectionProvider).asData?.value ??
        ref.read(daemonConnectionProvider);
    if (connection == null || !connection.profile.isLocal) return;
    _shutdownInProgress = true;
    try {
      await _confirmAndShutdownDaemon(connection);
    } finally {
      _shutdownInProgress = false;
    }
  }

  Future<void> _confirmAndShutdownDaemon(DaemonConnection connection) async {
    final confirmed = await showDwoDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final dwo = dialogContext.dwo;
        return Material(
          type: MaterialType.transparency,
          child: DwoDialogShell(
            title: context.tr('完全退出 DwoAgent'),
            onClose: () => Navigator.of(dialogContext).pop(false),
            actions: [
              const Spacer(),
              DwoButton(
                label: context.tr('取消'),
                onPressed: () => Navigator.of(dialogContext).pop(false),
              ),
              DwoButton(
                key: const ValueKey('confirm-daemon-shutdown'),
                label: context.tr('完全退出'),
                icon: FLucideIcons.logOut,
                variant: DwoButtonVariant.danger,
                onPressed: () => Navigator.of(dialogContext).pop(true),
              ),
            ],
            children: [
              Text(
                context.tr('桌面、后端、正在运行的任务和频道都会停止。'),
                style: DwoText.body.copyWith(color: dwo.textSecondary),
              ),
            ],
          ),
        );
      },
    );
    if (confirmed != true ||
        !mounted ||
        (ref.read(localDeviceConnectionProvider).asData?.value ??
                ref.read(daemonConnectionProvider)) !=
            connection) {
      return;
    }
    final daemon = ref.read(daemonControllerProvider.notifier);
    try {
      if (ref.read(daemonConnectionProvider) == connection) {
        if (!await ref
            .read(settingsControllerProvider.notifier)
            .shutdownDaemon()) {
          return;
        }
      } else {
        await connection.rpc.daemonStop();
      }
      // Stop reconnecting and let the Windows pipe drain its native callbacks
      // before destroying the Flutter engine. The peer may already have closed
      // our pipe, so also await the original connection's idempotent close.
      await daemon.disconnect();
      await connection.close();
      // The ordinary Windows close runs WM_DESTROY and the runner's cleanup.
      // windowManager.destroy() posts WM_QUIT and skips that path.
      await windowManager.close();
    } catch (error) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    }
  }

  void _openCatalog(Widget dialog) => showDwoDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => dialog,
  );

  /// 新建供应商直接打开完整配置弹窗：名称、Base URL、认证和模型在一处完成。
  void _createProvider() => _openCatalog(const ModelCatalogDialog.provider());

  void _createFamily() => _openCatalog(const ModelCatalogDialog.family());

  @override
  Widget build(BuildContext context) {
    final padding = widget.mobile
        ? const EdgeInsets.fromLTRB(16, 8, 16, 24)
        : DwoMetrics.settingsPagePadding;
    final width = widget.mobile
        ? double.infinity
        : DwoMetrics.settingsColumnWidth;
    if (widget.section == SettingsSection.archived) {
      return DwoScrollPage(
        padding: padding,
        maxWidth: width,
        slivers: [
          dwoSliverBox(_sectionList(context)),
          const SettingsArchivedSessionsSliver(),
        ],
      );
    }
    if (widget.section == SettingsSection.providers) {
      final state = ref.watch(settingsControllerProvider);
      final snapshot = state.asData?.value;
      if (!state.isLoading && snapshot != null) {
        return DwoScrollPage(
          padding: padding,
          maxWidth: width,
          slivers: _providerSlivers(context, snapshot),
        );
      }
    }
    return dwoScrollView(
      padding: padding,
      child: Center(
        child: SizedBox(width: width, child: _list(context)),
      ),
    );
  }

  Widget _list(BuildContext context) {
    if (widget.section == SettingsSection.about) return const SettingsAbout();
    if (widget.section == SettingsSection.usage ||
        widget.section == SettingsSection.speech) {
      return _sectionList(context);
    }
    final state = ref.watch(settingsControllerProvider);
    if (state.hasError) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.tr(widget.section.label),
            style: DwoText.pageTitleLarge.copyWith(
              color: context.dwo.textPrimary,
            ),
          ),
          const SizedBox(height: DwoMetrics.settingsTitleGap),
          Text(
            'settings failed: ${state.error}',
            style: DwoText.body.copyWith(color: context.dwo.danger),
          ),
        ],
      );
    }
    if (state.isLoading) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.tr(widget.section.label),
            style: DwoText.pageTitleLarge.copyWith(
              color: context.dwo.textPrimary,
            ),
          ),
          const SizedBox(height: DwoMetrics.settingsTitleGap),
          Text(
            'settings loading…',
            style: DwoText.body.copyWith(color: context.dwo.textSecondary),
          ),
        ],
      );
    }
    return _sectionList(context);
  }

  bool _showGeneral(SettingsGeneralPanel panel) {
    if (widget.generalPanels case final panels?) {
      return panels.contains(panel);
    }
    return widget.generalPanel == null || widget.generalPanel == panel;
  }

  Widget _sectionList(
    BuildContext context, {
    Widget? providerSwitcher,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (!widget.mobile)
        if (providerSwitcher != null)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            spacing: 16,
            children: [
              Expanded(
                child: Text(
                  context.tr(widget.section.label),
                  style: DwoText.pageTitleLarge.copyWith(
                    color: context.dwo.textPrimary,
                  ),
                ),
              ),
              providerSwitcher,
            ],
          )
        else
          Text(
            context.tr(widget.section.label),
            style: DwoText.pageTitleLarge.copyWith(
              color: context.dwo.textPrimary,
            ),
          ),
      if (!widget.mobile) const SizedBox(height: DwoMetrics.settingsTitleGap),
      ...switch (widget.section) {
        SettingsSection.general => _general(context, ref),
        SettingsSection.speech => [SpeechModelSection(mobile: widget.mobile)],
        SettingsSection.providers =>
          const [], // Rows follow the heading as slivers.
        SettingsSection.connection => _connection(context, ref),
        SettingsSection.usage => const [SettingsUsageSection()],
        SettingsSection.archived => const [SettingsStorageSection()],
        SettingsSection.about => const [], // Rendered independently in _list.
      },
    ],
  );

  // ── 常规：外观 / 通用 / 日志 ─────────────────────────────────────────────
  List<Widget> _general(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(settingsControllerProvider).asData?.value;
    final theme =
        ref.watch(themeControllerProvider).asData?.value ?? DwoThemeMode.system;
    final language =
        ref.watch(languageControllerProvider).asData?.value ?? DwoLanguage.zh;
    final controller = ref.read(settingsControllerProvider.notifier);
    final l10n = DwoL10n.of(context);
    final notificationPrefs = ref
        .watch(notificationPrefsProvider)
        .asData
        ?.value;
    if (snapshot == null) return const [];

    const triggerOptions = [
      (NotificationTrigger.never, FLucideIcons.bellOff, '从不'),
      (NotificationTrigger.unfocused, FLucideIcons.bell, '未聚焦'),
      (NotificationTrigger.always, FLucideIcons.bellRing, '一直'),
    ];
    return [
      if (_showGeneral(SettingsGeneralPanel.appearance))
        SettingsSectionCard(
          title: l10n.t('外观'),
          rows: [
            _Row(
              label: l10n.t('语言'),
              child: DwoChoice(
                width: 160,
                options: const ['简体中文', 'English'],
                value: language == DwoLanguage.en ? 'English' : '简体中文',
                onSelected: (value) => ref
                    .read(languageControllerProvider.notifier)
                    .set(value == 'English' ? DwoLanguage.en : DwoLanguage.zh),
              ),
            ),
            _Row(
              label: l10n.t('主题'),
              child: DwoSegmented<DwoThemeMode>(
                value: theme,
                onChanged: (mode) =>
                    ref.read(themeControllerProvider.notifier).set(mode),
                options: [
                  DwoSegmentOption(
                    value: DwoThemeMode.light,
                    icon: FLucideIcons.sun,
                    label: l10n.t('浅色'),
                  ),
                  DwoSegmentOption(
                    value: DwoThemeMode.dark,
                    icon: FLucideIcons.moon,
                    label: l10n.t('深色'),
                  ),
                  DwoSegmentOption(
                    value: DwoThemeMode.system,
                    icon: FLucideIcons.monitor,
                    label: l10n.t('系统'),
                  ),
                ],
              ),
            ),
            _Row(
              label: l10n.t('界面字号'),
              child: DwoStepper(
                value: '${snapshot.uiFontSize}',
                onMinus: snapshot.uiFontSize > SettingsSnapshot.minFontSize
                    ? () => controller.setUiFontSize(snapshot.uiFontSize - 1)
                    : null,
                onPlus: snapshot.uiFontSize < SettingsSnapshot.maxFontSize
                    ? () => controller.setUiFontSize(snapshot.uiFontSize + 1)
                    : null,
                onSubmitted: (text) {
                  final value = int.tryParse(text);
                  if (value != null) controller.setUiFontSize(value);
                },
              ),
            ),
            _Row(
              label: l10n.t('聊天字号'),
              child: DwoStepper(
                value: '${snapshot.chatFontSize}',
                onMinus: snapshot.chatFontSize > SettingsSnapshot.minFontSize
                    ? () =>
                          controller.setChatFontSize(snapshot.chatFontSize - 1)
                    : null,
                onPlus: snapshot.chatFontSize < SettingsSnapshot.maxFontSize
                    ? () =>
                          controller.setChatFontSize(snapshot.chatFontSize + 1)
                    : null,
                onSubmitted: (text) {
                  final value = int.tryParse(text);
                  if (value != null) controller.setChatFontSize(value);
                },
              ),
            ),
            _Row(
              label: l10n.t('恢复默认字号'),
              child: _SquareIconButton(
                icon: FLucideIcons.rotateCcw,
                onPressed: snapshot.isDefaultFontSizes
                    ? null
                    : controller.resetFontSizes,
              ),
            ),
          ],
        ),
      if (_showGeneral(SettingsGeneralPanel.appearance) &&
          (_showGeneral(SettingsGeneralPanel.general) ||
              _showGeneral(SettingsGeneralPanel.models) ||
              _showGeneral(SettingsGeneralPanel.context) ||
              _showGeneral(SettingsGeneralPanel.notifications) ||
              _showGeneral(SettingsGeneralPanel.logging)))
        const SizedBox(height: DwoMetrics.settingsCardGap),
      if (_showGeneral(SettingsGeneralPanel.general))
        SettingsSectionCard(
          title: l10n.t('通用'),
          rows: [
            _Row(
              label: l10n.t('策略模式'),
              description: l10n.t('控制终端与文件写入是否需要批准。'),
              tall: true,
              child: ManagementGate(
                method: 'config.set',
                scope: 'settings',
                child: DwoSegmented<SettingsPolicyMode>(
                  value: snapshot.policyMode,
                  onChanged: controller.setPolicyMode,
                  options: [
                    DwoSegmentOption(
                      value: SettingsPolicyMode.fullAccess,
                      icon: FLucideIcons.shieldAlert,
                      label: l10n.t('全权'),
                    ),
                    DwoSegmentOption(
                      value: SettingsPolicyMode.confirm,
                      icon: FLucideIcons.shieldCheck,
                      label: l10n.t('确认'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      if (_showGeneral(SettingsGeneralPanel.general) &&
          (_showGeneral(SettingsGeneralPanel.models) ||
              _showGeneral(SettingsGeneralPanel.context) ||
              _showGeneral(SettingsGeneralPanel.notifications) ||
              _showGeneral(SettingsGeneralPanel.logging)))
        const SizedBox(height: DwoMetrics.settingsCardGap),
      if (_showGeneral(SettingsGeneralPanel.models))
        SettingsSectionCard(
          title: l10n.t('模型'),
          rows: [
            _Row.model(
              label: l10n.t('默认模型'),
              child: ManagementGate(
                method: 'config.set',
                scope: 'settings',
                child: SettingsModelPicker(
                  modelOf: (snapshot) => snapshot.defaultModel,
                  reasoningOf: (snapshot) => snapshot.defaultReasoning,
                  onSave: controller.setDefaultModelAndReasoning,
                ),
              ),
            ),
            _Row.model(
              label: l10n.t('子会话模型'),
              child: ManagementGate(
                method: 'config.set',
                scope: 'settings',
                child: _ModelMode(
                  id: 'subagent',
                  mode: snapshot.subagentModel.isEmpty ? 'session' : 'model',
                  onMode: (mode) =>
                      controller.setSubagentModelAndReasoning('', ''),
                  modelOf: (s) => s.subagentModel,
                  reasoningOf: (s) => s.subagentReasoning,
                  onSave: controller.setSubagentModelAndReasoning,
                ),
              ),
            ),
            _AuxiliaryTasks(snapshot: snapshot, controller: controller),
          ],
        ),
      if (_showGeneral(SettingsGeneralPanel.models) &&
          (_showGeneral(SettingsGeneralPanel.context) ||
              _showGeneral(SettingsGeneralPanel.notifications) ||
              _showGeneral(SettingsGeneralPanel.logging)))
        const SizedBox(height: DwoMetrics.settingsCardGap),
      if (_showGeneral(SettingsGeneralPanel.context))
        SettingsSectionCard(
          title: l10n.t('上下文'),
          rows: [
            _Row(
              label: l10n.t('压缩触发比例'),
              child: ManagementGate(
                method: 'config.set',
                scope: 'settings',
                // 一档 5 个百分点，按到边界那侧就熄掉；中间那格仍可手填。
                child: _CompressRatioStepper(
                  percent: (snapshot.compressRatio * 100).round(),
                  controller: controller,
                ),
              ),
            ),
            _Row(
              label: l10n.t('后台压缩'),
              child: ManagementGate(
                method: 'config.set',
                scope: 'settings',
                child: DwoSwitch(
                  key: const ValueKey('background-compaction'),
                  value: snapshot.backgroundCompaction,
                  onChanged: controller.setBackgroundCompaction,
                ),
              ),
            ),
          ],
        ),
      if (notificationPrefs != null &&
          _showGeneral(SettingsGeneralPanel.notifications)) ...[
        if (widget.generalPanel == null)
          const SizedBox(height: DwoMetrics.settingsCardGap),
        SettingsSectionCard(
          title: l10n.t('通知'),
          rows: [
            _Row(
              label: l10n.t('会话完成通知'),
              description: l10n.t('回合结束时提醒，窗口未聚焦时才算「未聚焦」。'),
              tall: true,
              child: DwoSegmented<NotificationTrigger>(
                value: notificationPrefs.completed,
                onChanged: (value) => ref
                    .read(notificationPrefsProvider.notifier)
                    .setCompleted(value),
                options: [
                  for (final (value, icon, label) in triggerOptions)
                    DwoSegmentOption(
                      value: value,
                      icon: icon,
                      label: l10n.t(label),
                    ),
                ],
              ),
            ),
            _Row(
              label: l10n.t('Permission 通知'),
              description: l10n.t('有工具调用等待批准时提醒。'),
              tall: true,
              child: DwoSegmented<NotificationTrigger>(
                value: notificationPrefs.permission,
                onChanged: (value) => ref
                    .read(notificationPrefsProvider.notifier)
                    .setPermission(value),
                options: [
                  for (final (value, icon, label) in triggerOptions)
                    DwoSegmentOption(
                      value: value,
                      icon: icon,
                      label: l10n.t(label),
                    ),
                ],
              ),
            ),
            _Row(
              label: l10n.t('问卷通知'),
              description: l10n.t('会话发出问卷、等待回答时提醒。'),
              tall: true,
              child: DwoSegmented<NotificationTrigger>(
                value: notificationPrefs.questionnaire,
                onChanged: (value) => ref
                    .read(notificationPrefsProvider.notifier)
                    .setQuestionnaire(value),
                options: [
                  for (final (value, icon, label) in triggerOptions)
                    DwoSegmentOption(
                      value: value,
                      icon: icon,
                      label: l10n.t(label),
                    ),
                ],
              ),
            ),
            _Row(
              label: l10n.t('通知声音'),
              description: l10n.t('开启时播放系统提示音。'),
              tall: true,
              child: DwoSwitch(
                value: notificationPrefs.sound,
                onChanged: (enabled) {
                  unawaited(
                    ref
                        .read(notificationPrefsProvider.notifier)
                        .setSound(enabled),
                  );
                  if (enabled) unawaited(playNotificationSound(true));
                },
              ),
            ),
            _Row(
              label: l10n.t('频道主动推送'),
              description: l10n.t('其他会话完成、需要批准或提问时，向开启的频道账号发消息。'),
              tall: true,
              child: const SettingsChannelPushMenu(),
            ),
          ],
        ),
      ],
      if (widget.generalPanel == null)
        const SizedBox(height: DwoMetrics.settingsCardGap),
      if (_showGeneral(SettingsGeneralPanel.logging))
        ManagementGate(
          method: 'config.set',
          scope: 'settings',
          child: SettingsSectionCard(
            title: l10n.t('日志'),
            rows: [
              _Row(
                label: l10n.t('日志级别'),
                child: DwoChoice(
                  options: logLevels,
                  value: snapshot.logLevel,
                  mono: true,
                  width: 160,
                  onSelected: controller.setLogLevel,
                ),
              ),
              _Row(
                label: l10n.t('日志保留天数'),
                child: DwoStepper(
                  value: l10n.days(snapshot.logRetentionDays),
                  onMinus: snapshot.logRetentionDays > 1
                      ? () => controller.setLogRetentionDays(
                          snapshot.logRetentionDays - 1,
                        )
                      : null,
                  onPlus: () => controller.setLogRetentionDays(
                    snapshot.logRetentionDays + 1,
                  ),
                  onSubmitted: (text) {
                    final value = int.tryParse(
                      RegExp(r'\d+').firstMatch(text)?.group(0) ?? '',
                    );
                    if (value != null) controller.setLogRetentionDays(value);
                  },
                ),
              ),
            ],
          ),
        ),
    ];
  }

  Widget _providersTabSwitcher(
    BuildContext context,
    SettingsSnapshot snapshot,
    int modifiedFamilyCount,
  ) {
    final l10n = DwoL10n.of(context);
    final configuredCount = snapshot.providers.length;
    return CatalogSegmentedBar<bool>(
      value: _showFamiliesTab,
      height: DwoMetrics.taskLayoutToggleHeight,
      horizontalPadding: 10,
      compact: true,
      radius: DwoMetrics.taskLayoutToggleRadius,
      items: [
        CatalogSegmentItem(
          itemKey: const ValueKey('providers-tab'),
          value: false,
          label: l10n.t('供应商'),
          count: configuredCount,
        ),
        CatalogSegmentItem(
          itemKey: const ValueKey('families-tab'),
          value: true,
          label: l10n.t('模型家族'),
          count: modifiedFamilyCount,
        ),
      ],
      onChanged: (showFamilies) =>
          setState(() => _showFamiliesTab = showFamilies),
    );
  }

  // ── 供应商与模型 ───────────────────────────────────────────────────────
  //
  // 顶部通过分段切换「供应商 | 模型家族」：
  // - 供应商：外面展示用户已配置的全部供应商（已启用排前面，已停用排后面）；
  //   全部供应商与未配置预设收进「显示全部」弹窗，「+ 新建」直开自定义。
  // - 模型家族：外面只展示被修改或自定义过的家族（config/models/model-extra.yaml）；
  //   全量模型库（config/models/model-catalog.yaml）收进「显示全部」弹窗按需流式浏览。
  List<Widget> _providerSlivers(
    BuildContext context,
    SettingsSnapshot snapshot,
  ) {
    final l10n = DwoL10n.of(context);
    final dwo = context.dwo;

    // 搜索只计算当前页签。未配置的预设等到打开「显示全部」时再合并。
    final hasProviders =
        snapshot.providers.isNotEmpty || snapshot.providerPresets.isNotEmpty;
    late final configuredIds = {
      for (final provider in snapshot.providers) provider.id,
    };
    late final configured = [
      for (final provider in snapshot.providers)
        if (provider.enabled) provider,
      for (final provider in snapshot.providers)
        if (!provider.enabled) provider,
    ];
    late final providerQ = _providerQuery.trim().toLowerCase();
    late final filteredProviders = providerQ.isEmpty
        ? configured
        : [
            for (final provider in configured)
              if (provider.label.toLowerCase().contains(providerQ) ||
                  provider.id.toLowerCase().contains(providerQ) ||
                  provider.baseUrl.toLowerCase().contains(providerQ))
                provider,
          ];
    late final allProviders = <Object>[
      ...configured,
      for (final preset in snapshot.providerPresets.values)
        if (!configuredIds.contains(preset.id)) preset,
    ];

    final custom = snapshot.customFamilies.toSet();
    final modifiedFamilies = [
      for (final family in snapshot.modelFamilies)
        if (custom.contains(family.label)) family,
    ];
    final switcher = _providersTabSwitcher(
      context,
      snapshot,
      modifiedFamilies.length,
    );
    late final familyQ = _familyQuery.trim().toLowerCase();
    late final filteredFamilies = familyQ.isEmpty
        ? modifiedFamilies
        : [
            for (final family in modifiedFamilies)
              if (family.displayName.toLowerCase().contains(familyQ) ||
                  family.label.toLowerCase().contains(familyQ) ||
                  family.models.any(
                    (m) =>
                        m.label.toLowerCase().contains(familyQ) ||
                        m.requestId.toLowerCase().contains(familyQ),
                  ))
                family,
          ];
    final canUpsertProvider = ref.watch(
      managementSupportsProvider('provider.add'),
    );
    final canUpsertFamily = ref.watch(
      managementSupportsProvider('model.family.add'),
    );
    final hasAnyFamilies =
        snapshot.modelFamilies.isNotEmpty ||
        (snapshot.catalogMeta?.available ?? false);

    final standardSize = MediaQuery.textScalerOf(context).scale(15) <= 15;
    return [
      dwoSliverBox(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionList(context, providerSwitcher: switcher),
            if (widget.mobile) ...[
              Align(alignment: Alignment.centerLeft, child: switcher),
              const SizedBox(height: 16),
            ],
            if (!_showFamiliesTab) ...[
              DwoSectionHead(
                title: l10n.t('模型接口与认证'),
                actions: [
                  DwoSearchField(
                    inputKey: const ValueKey('providers-search'),
                    value: _providerQuery,
                    hint: l10n.t('搜索已配置供应商'),
                    onChanged: (v) => setState(() => _providerQuery = v),
                  ),
                  DwoButton(
                    key: const ValueKey('show-all-providers'),
                    label: l10n.t('显示全部'),
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.small,
                    onPressed: !hasProviders
                        ? null
                        : () => _openAllProvidersPicker(allProviders, snapshot),
                  ),
                  DwoButton(
                    key: const ValueKey('new-provider'),
                    label: l10n.t('新建'),
                    icon: FLucideIcons.plus,
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.small,
                    onPressed: canUpsertProvider ? _createProvider : null,
                  ),
                ],
              ),
              const SizedBox(height: DwoMetrics.settingsHeadGap),
            ] else ...[
              DwoSectionHead(
                title: l10n.t('默认上下文窗口与能力预设'),
                actions: [
                  DwoSearchField(
                    inputKey: const ValueKey('families-search'),
                    value: _familyQuery,
                    hint: l10n.t('搜索已修改家族'),
                    onChanged: (v) => setState(() => _familyQuery = v),
                  ),
                  DwoButton(
                    key: const ValueKey('show-all-families'),
                    label: l10n.t('显示全部'),
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.small,
                    onPressed: hasAnyFamilies
                        ? () => _openAllFamiliesPicker(snapshot)
                        : null,
                  ),
                  DwoButton(
                    key: const ValueKey('new-family'),
                    label: l10n.t('新建'),
                    icon: FLucideIcons.plus,
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.small,
                    onPressed: canUpsertFamily ? _createFamily : null,
                  ),
                ],
              ),
              const SizedBox(height: DwoMetrics.settingsHeadGap),
            ],
          ],
        ),
      ),
      if (!_showFamiliesTab) ...[
        if (configured.isEmpty)
          dwoSliverBox(
            DwoGlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
              child: Row(
                spacing: 12,
                children: [
                  Expanded(
                    child: Text(
                      l10n.t('还没有已配置的供应商'),
                      style: DwoText.rowValue.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                  if (hasProviders)
                    GestureDetector(
                      onTap: () =>
                          _openAllProvidersPicker(allProviders, snapshot),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Text(
                          l10n.t('浏览全部预设'),
                          style: DwoText.buttonSmall.copyWith(
                            color: dwo.accent,
                          ),
                        ),
                      ),
                    ),
                  if (canUpsertProvider)
                    GestureDetector(
                      onTap: _createProvider,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Text(
                          l10n.t('自定义添加'),
                          style: DwoText.buttonSmall.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          )
        else if (filteredProviders.isEmpty)
          dwoSliverBox(
            DwoGlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
              child: Text(
                l10n.t('没有匹配的项'),
                style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
              ),
            ),
          )
        else
          DwoSliverCard(
            itemCount: filteredProviders.length,
            itemExtent: standardSize ? DwoMetrics.providerRowHeight : null,
            itemBuilder: (context, i) {
              final item = filteredProviders[i];
              return _ProviderOverviewRow(
                key: ValueKey('provider-${item.id}'),
                provider: item,
                onPressed: () =>
                    _editCatalogItem(item, snapshot, familyMode: false),
              );
            },
          ),
      ] else ...[
        if (modifiedFamilies.isEmpty)
          dwoSliverBox(
            DwoGlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
              child: Row(
                spacing: 12,
                children: [
                  Expanded(
                    child: Text(
                      l10n.t('还没有修改或自定义的模型家族'),
                      style: DwoText.rowValue.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                  if (hasAnyFamilies)
                    GestureDetector(
                      onTap: () => _openAllFamiliesPicker(snapshot),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Text(
                          l10n.t('浏览全部家族'),
                          style: DwoText.buttonSmall.copyWith(
                            color: dwo.accent,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          )
        else if (filteredFamilies.isEmpty)
          dwoSliverBox(
            DwoGlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
              child: Text(
                l10n.t('没有匹配的项'),
                style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
              ),
            ),
          )
        else
          DwoSliverCard(
            itemCount: filteredFamilies.length,
            itemExtent: standardSize ? DwoMetrics.settingsRowHeight : null,
            itemBuilder: (context, i) {
              final item = filteredFamilies[i];
              return _FamilyOverviewRow(
                key: ValueKey('family-${item.label}'),
                family: item,
                modified: true,
                onPressed: () =>
                    _editCatalogItem(item, snapshot, familyMode: true),
              );
            },
          ),
      ],
    ];
  }

  Future<void> _openAllProvidersPicker(
    List<Object> items,
    SettingsSnapshot snapshot,
  ) => showDwoDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _AllProvidersDialog(
      items: items,
      onPick: (item) => _editCatalogItem(item, snapshot, familyMode: false),
    ),
  );

  Future<void> _openAllFamiliesPicker(SettingsSnapshot snapshot) =>
      showDwoDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (_) => _AllFamiliesDialog(
          snapshot: snapshot,
          onPickLoaded: (loaded) => _openLoadedFamily(loaded),
          onPickLocal: (entry) =>
              _editCatalogItem(entry, snapshot, familyMode: true),
        ),
      );

  void _openLoadedFamily(LoadedCatalogFamily loaded) {
    _openCatalog(
      ModelCatalogDialog.family(
        entry: loaded.entry,
        initialRaw: loaded.rawSpec,
        resettable: loaded.resettable,
        allowExistingModelRemoval: true,
        removableModelIds: loaded.resettable
            ? loaded.entry.customModelIds
            : {for (final model in loaded.entry.models) model.requestId},
      ),
    );
  }

  /// 打开一项的完整配置弹窗。
  ///
  /// 首页的行和「显示全部」里选中的项都走这一个入口：先关掉列表弹窗，再
  /// 开配置弹窗，避免弹窗里再嵌一张卡片。
  void _editCatalogItem(
    Object item,
    SettingsSnapshot snapshot, {
    required bool familyMode,
  }) {
    if (familyMode) {
      if (item is! ModelFamilyEntry) return;
      if (ref.read(managementSupportsProvider('model.family.get'))) {
        unawaited(() async {
          final loaded = await ref
              .read(settingsControllerProvider.notifier)
              .loadCatalogFamily(item.label);
          if (!mounted) return;
          if (loaded != null) {
            _openLoadedFamily(loaded);
          } else {
            _openCatalog(
              ModelCatalogDialog.family(
                entry: item,
                allowExistingModelRemoval: true,
                removableModelIds: {
                  for (final model in item.models) model.requestId,
                },
              ),
            );
          }
        }());
        return;
      }
      _openCatalog(
        ModelCatalogDialog.family(
          entry: item,
          allowExistingModelRemoval: true,
          removableModelIds: {for (final model in item.models) model.requestId},
        ),
      );
      return;
    }
    if (item is ProviderEntry) {
      _openCatalog(
        ModelCatalogDialog.provider(
          entry: item,
          resettable:
              snapshot.providerPresets[item.id]?.models.isNotEmpty ?? false,
          builtinPreset: snapshot.providerPresets[item.id],
          allowExistingModelRemoval: true,
          removableModelIds: {
            for (final model in item.models)
              if (!(snapshot.providerPresets[item.id]?.models.contains(
                    model.profile,
                  ) ??
                  false))
                model.requestId,
          },
        ),
      );
    } else if (item is ProviderPreset) {
      _openCatalog(ModelCatalogDialog.provider(preset: item));
    }
  }

  // ── 连接：本机生命周期 / WebSocket / 设备连接 ───────────────────────
  List<Widget> _connection(BuildContext context, WidgetRef ref) {
    final local = ref.watch(localDeviceConnectionProvider).asData?.value;
    final active = ref.watch(daemonConnectionProvider);
    if (local?.supports('device.invite.add') == true ||
        active?.supports('device.route.list') == true) {
      final runtime = ref.watch(localDeviceRuntimeProvider).asData?.value;
      Future<void> change(Map<String, Object?> patch) async {
        if (local == null) return;
        try {
          await local.rpc.daemonSet(patch);
          if (context.mounted) ref.invalidate(localDeviceRuntimeProvider);
        } catch (_) {
          if (context.mounted) {
            ref
                .read(toastProvider.notifier)
                .show(context.tr('连接设置保存失败，请重试。'), isError: true);
          }
        }
      }

      return [
        const PairedConnectionsSection(),
        const SizedBox(height: 24),
        const IncomingDeviceSettings(),
        const SizedBox(height: 24),
        DeviceSettingsGroup(
          title: context.tr('本机后台服务'),
          rows: [
            DeviceSettingRow(
              icon: FLucideIcons.power,
              title: context.tr('开机自启'),
              description: context.tr('只启动本机后台服务，不打开桌面窗口。'),
              trailing: DwoSwitch(
                value: runtime?['autostart'] == true,
                onChanged:
                    runtime == null || local?.supports('daemon.set') != true
                    ? null
                    : (value) => change({'autostart': value}),
              ),
            ),
            DeviceSettingRow(
              icon: FLucideIcons.moon,
              title: context.tr('防止睡眠'),
              description: context.tr('让本机在空闲时保持运行，屏幕常亮。'),
              trailing: DwoSwitch(
                value: (runtime?['powerPolicy'] as Map?)?['enabled'] == true,
                onChanged:
                    (runtime?['powerPolicy'] as Map?)?['supported'] == true &&
                        local?.supports('daemon.set') == true
                    ? (value) => change({'powerPolicy': value})
                    : null,
              ),
            ),
            DeviceSettingRow(
              icon: FLucideIcons.logOut,
              title: context.tr('完全退出'),
              description: context.tr('关闭桌面和本机后台服务，停止本机任务和频道。'),
              trailing: DwoButton(
                key: const ValueKey('daemon-stop-button'),
                label: context.tr('退出'),
                variant: DwoButtonVariant.danger,
                size: DwoButtonSize.small,
                onPressed: local?.supports('daemon.stop') == true
                    ? _shutdownDaemon
                    : null,
              ),
            ),
          ],
        ),
      ];
    }
    final snapshot = ref.watch(settingsControllerProvider).asData?.value;
    final controller = ref.read(settingsControllerProvider.notifier);
    final l10n = DwoL10n.of(context);
    final tokens = ref.watch(websocketTokenProvider);
    final addresses = ref.watch(websocketAddressesProvider);
    final connection = ref.watch(daemonConnectionProvider);
    if (snapshot == null) return const [];
    Widget label(String text) => Text(
      l10n.t(text),
      style: DwoText.settingsRowTitle.copyWith(color: context.dwo.textPrimary),
    );

    return [
      SettingsSectionCard(
        title: l10n.t('本机'),
        rows: [
          _TwoLineRow(
            label: l10n.t('开机自启'),
            description: l10n.t('只启动后端，不自动打开桌面窗口。'),
            child: DwoSwitch(
              value: snapshot.autostartEnabled,
              onChanged:
                  connection?.profile.isLocal == true &&
                      ref.watch(managementSupportsProvider('daemon.set'))
                  ? (value) => controller.setAutostart(value)
                  : null,
            ),
          ),
          _TwoLineRow(
            label: l10n.t('防止睡眠'),
            description: snapshot.powerPolicySupported
                ? l10n.t('保持本机屏幕和系统不会因空闲自动关闭。')
                : l10n.t('当前平台暂不支持。'),
            child: DwoSwitch(
              value: snapshot.powerPolicyEnabled,
              onChanged:
                  connection?.profile.isLocal == true &&
                      snapshot.powerPolicySupported &&
                      ref.watch(managementSupportsProvider('daemon.set'))
                  ? (value) => controller.setPowerPolicy(value)
                  : null,
            ),
          ),
          _Row(
            label: l10n.t('完全退出'),
            description: l10n.t('关闭桌面和本机后端，正在运行的任务与频道也会停止。'),
            child: DwoButton(
              key: const ValueKey('daemon-stop-button'),
              label: l10n.t('退出'),
              icon: FLucideIcons.logOut,
              variant: DwoButtonVariant.danger,
              size: DwoButtonSize.small,
              onPressed:
                  connection?.profile.isLocal == true &&
                      ref.watch(managementSupportsProvider('daemon.stop'))
                  ? _shutdownDaemon
                  : null,
            ),
          ),
        ],
      ),
      const SizedBox(height: 16),
      SettingsSectionCard(
        title: l10n.t('远程 WebSocket'),
        rows: [
          _TwoLineRow(
            label: l10n.t('启用'),
            description: l10n.t('为局域网或远程客户端提供 ACP 与管理 RPC 接入。'),
            child: DwoSwitch(
              key: const ValueKey('toggle-websocket'),
              value: snapshot.wsEnabled,
              onChanged:
                  ref.watch(managementSupportsProvider('websocket.set')) &&
                      !ref.watch(managementStatusProvider('settings')).busy
                  ? _setWsEnabled
                  : null,
            ),
          ),
          // 关着就只留上面那颗开关 —— 监听地址 / Token 都是「开着才有意义」
          // 的信息，别在关着的时候还占两行。
          if (snapshot.wsEnabled) ...[
            WebsocketSettingsPair(
              left: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Tooltip(
                      message: snapshot.wsMode == WebsocketMode.local
                          ? l10n.t('仅本机连接；公网访问请使用加密代理。')
                          : l10n.t('仅用于可信局域网；ws:// 连接不加密。'),
                      child: label('IP 模式'),
                    ),
                  ),
                  ManagementGate(
                    method: 'websocket.set',
                    scope: 'settings',
                    child: DwoSegmented<WebsocketMode>(
                      value: snapshot.wsMode,
                      options: [
                        DwoSegmentOption(
                          value: WebsocketMode.local,
                          label: l10n.t('仅本机'),
                          icon: FLucideIcons.monitor,
                        ),
                        DwoSegmentOption(
                          value: WebsocketMode.lan,
                          label: l10n.t('局域网'),
                          icon: FLucideIcons.network,
                        ),
                      ],
                      onChanged: _setWsMode,
                    ),
                  ),
                ],
              ),
              right: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(child: label('端口')),
                  ManagementGate(
                    method: 'websocket.set',
                    scope: 'settings',
                    child: DwoInput(
                      mono: true,
                      width: 84,
                      center: true,
                      initial: '${snapshot.wsPort}',
                      onSubmitted: controller.setWsPort,
                      onFocusLost: controller.setWsPort,
                    ),
                  ),
                ],
              ),
            ),
            WebsocketCredentialsRow(
              key: ValueKey(connection),
              addresses: addresses.asData?.value ?? const [],
              addressesLoading: addresses.isLoading,
              token: tokens.asData?.value,
              tokenLoading: tokens.isLoading && !tokens.hasValue,
              tokenFailed: tokens.hasError,
              onReset:
                  !_resetTokenBusy &&
                      !ref.watch(managementStatusProvider('settings')).busy &&
                      ref.watch(
                        managementSupportsProvider('websocket.token.reset'),
                      )
                  ? _resetWebsocketToken
                  : null,
            ),
          ],
        ],
      ),
      const SizedBox(height: 28),
      const DeviceConnectionsSection(),
    ];
  }
}
