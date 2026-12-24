import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../daemon/daemon_connection.dart';
import '../../design/components/dwo_control.dart';
import '../../design/components/dwo_dialog.dart';
import '../../design/components/dwo_scroll_fade.dart';
import '../../design/components/dwo_step_spinner.dart';
import '../../design/components/dwo_switch.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_metrics.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../../storage/settings_repository.dart';
import '../channels/state/channels_controller.dart';
import '../connection/model/connection_profile.dart';
import '../connection/state/connection_controller.dart';
import '../notifications/model/notification_models.dart';
import '../notifications/notification_presenter.dart';
import '../notifications/sound.dart';
import '../notifications/state/notification_prefs.dart';
import '../notifications/state/topic_tracking.dart';
import '../settings/model/settings_models.dart';
import '../settings/model/storage_models.dart';
import '../settings/model/usage_models.dart';
import '../settings/page/provider_detail_page.dart';
import '../settings/page/settings_page.dart';
import '../settings/state/about_controller.dart';
import '../settings/state/language_controller.dart';
import '../settings/state/management_state.dart';
import '../settings/state/settings_controller.dart';
import '../settings/state/storage_controller.dart';
import '../settings/state/usage_controller.dart';
import '../settings/widget/management_feedback.dart';
import '../shell/state/shell_controller.dart';
import '../tasks/state/tasks_controller.dart';
import '../theme/state/theme_controller.dart';
import '../tools/state/tools_controller.dart';
import 'background_connection.dart';
import 'mobile_notification_access.dart';
import 'mobile_pairing.dart';
import 'mobile_sheets.dart';
import 'mobile_subpages.dart';
import 'mobile_tokens.dart';

part 'mobile_settings_catalog.dart';
part 'mobile_settings_models.dart';
part 'mobile_settings_notifications.dart';
part 'mobile_settings_background.dart';

void _push(BuildContext context, Widget page) =>
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));

Future<void> showMobileSpeechSettings(BuildContext context) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => const _SettingsScaffold(
          title: '本地语音输入',
          body: SettingsPage(section: SettingsSection.speech, mobile: true),
        ),
      ),
    );

/// Device-scoped controls are kept separate from this phone's preferences.
class MobileSettings extends ConsumerWidget {
  const MobileSettings({super.key, this.onSessionOpened});

  final VoidCallback? onSessionOpened;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final state = ref.watch(connectionControllerProvider).asData?.value;
    final daemon = ref.watch(daemonControllerProvider);
    final active =
        daemon.connection?.profile ??
        state?.connections
            .where((device) => device.id == state.activeId)
            .firstOrNull;
    final online = daemon.phase == DaemonConnectionPhase.connected;

    final language =
        ref.watch(languageControllerProvider).asData?.value ?? DwoLanguage.zh;
    final settings = ref.watch(settingsControllerProvider).asData?.value;
    final usage = ref.watch(usageOverviewProvider).asData?.value;
    final storage = ref.watch(storageSummaryProvider).asData?.value;
    final enabledProviders = settings?.providers.where((p) => p.enabled).length;
    final providersSummary = enabledProviders != null
        ? (language == DwoLanguage.en
              ? '$enabledProviders active'
              : '$enabledProviders 个已启用')
        : null;
    final usageSummary = usage != null && usage.totals.totalTokens > 0
        ? '${formatUsageTokens(usage.totals.totalTokens)} Tokens'
        : null;
    final storageSummary = storage != null && storage.totalBytes > 0
        ? formatStorageBytes(storage.totalBytes)
        : null;

    final en = language == DwoLanguage.en;
    final skills = ref.watch(
      toolsControllerProvider.select(
        (s) => s.allSkills.where((item) => item.enabled).length,
      ),
    );
    final accounts = ref.watch(
      channelsControllerProvider.select(
        (s) => s.entries.expand((c) => c.accounts).length,
      ),
    );
    final jobs = ref.watch(
      tasksControllerProvider.select(
        (s) => s.jobs.where((job) => job.enabled).length,
      ),
    );
    void manage() => _push(context, const MobileDeviceManager());

    return _SettingsScaffold(
      title: '设置',
      children: [
        MobileCard(
          key: const ValueKey('mobile-settings-current-device'),
          onTap: () =>
              showMobileHostSwitcherSheet(context, onManageDevices: manage),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            spacing: 12,
            children: [
              Stack(
                children: [
                  Container(
                    width: 43,
                    height: 43,
                    decoration: BoxDecoration(
                      color: dwo.badgeDefaultFill,
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(
                      FLucideIcons.monitor,
                      size: 21,
                      color: dwo.accent,
                    ),
                  ),
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      width: 11,
                      height: 11,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: online ? dwo.statusOk : dwo.textDisabled,
                        border: Border.all(color: dwo.surface, width: 2),
                      ),
                    ),
                  ),
                ],
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 3,
                  children: [
                    Text(
                      active?.name ?? context.tr('选择电脑'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.rowTitle.copyWith(
                        fontSize: 16,
                        color: dwo.textPrimary,
                      ),
                    ),
                    if (active != null)
                      Text(
                        '${context.tr(online ? '已连接' : '离线')} · ${_routeLabel(context, active)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.hint.copyWith(
                          fontSize: 12,
                          color: dwo.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              Row(
                spacing: 4,
                children: [
                  Text(
                    context.tr('切换'),
                    style: DwoText.bodySmall.copyWith(color: dwo.textPrimary),
                  ),
                  Icon(
                    FLucideIcons.chevronDown,
                    size: 14,
                    color: dwo.textPrimary,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          spacing: 10,
          children: [
            for (final (icon, title, detail, page) in [
              (
                FLucideIcons.slidersHorizontal,
                '定制',
                en ? '$skills skills' : '$skills 项技能',
                const MobileToolsPage(),
              ),
              (
                FLucideIcons.messagesSquare,
                '频道',
                en ? '$accounts accounts' : '$accounts 个账号',
                const MobileChannelsPage(),
              ),
              (
                FLucideIcons.calendarClock,
                '规划任务',
                en ? '$jobs enabled' : '$jobs 项已启用',
                MobileTasksPage(
                  onSessionOpened: () {
                    if (!context.mounted) return;
                    Navigator.of(context).maybePop();
                    onSessionOpened?.call();
                  },
                ),
              ),
            ])
              Expanded(
                child: MobileCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  onTap: () => _push(context, page),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    spacing: 3,
                    children: [
                      Icon(icon, size: 20, color: dwo.accent),
                      Text(
                        context.tr(title),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.rowTitle.copyWith(
                          fontSize: 14,
                          color: dwo.textPrimary,
                        ),
                      ),
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.hint.copyWith(
                          fontSize: 12,
                          color: dwo.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        _SettingsCard(
          rows: [
            _SettingsRow(
              key: const ValueKey('mobile-settings-general'),
              icon: FLucideIcons.smartphone,
              title: context.tr('常规'),
              onTap: () => _push(context, const _MobileGeneralPage()),
            ),
            _SettingsRow(
              key: const ValueKey('mobile-settings-speech'),
              icon: FLucideIcons.mic,
              title: context.tr('本地语音输入'),
              detail: 'X-ASR',
              onTap: () => showMobileSpeechSettings(context),
            ),
          ],
        ),
        Row(
          children: [
            const Expanded(child: _GroupLabel('当前电脑')),
            TextButton(
              onPressed: state?.pendingId == null ? manage : null,
              child: Text(context.tr('管理电脑')),
            ),
          ],
        ),
        _SettingsCard(
          rows: [
            _SettingsRow(
              key: const ValueKey('mobile-settings-defaults'),
              icon: FLucideIcons.box,
              title: context.tr('默认模型'),
              detail: settings == null
                  ? null
                  : _modelName(ref, settings.defaultModel),
              onTap: () => _push(context, const _MobileDefaultsPage()),
            ),
            ManagementGate(
              method: 'config.set',
              scope: 'settings',
              child: _SettingsRow(
                key: const ValueKey('mobile-settings-policy'),
                icon: FLucideIcons.shieldCheck,
                title: context.tr('默认权限策略'),
                detail: settings == null
                    ? null
                    : context.tr(settings.policyMode.label),
                onTap: settings == null
                    ? null
                    : () => _pickPolicy(context, ref, settings.policyMode),
              ),
            ),
            _SettingsRow(
              key: const ValueKey('mobile-settings-catalog'),
              icon: FLucideIcons.boxes,
              title: context.tr('供应商与模型'),
              detail: providersSummary,
              onTap: () => _push(context, const _CatalogPage()),
            ),
            _SettingsRow(
              key: const ValueKey('mobile-settings-usage'),
              icon: FLucideIcons.chartColumn,
              title: context.tr('模型用量'),
              detail: usageSummary,
              onTap: () => _push(
                context,
                const _SettingsScaffold(
                  title: '模型用量',
                  host: true,
                  body: SettingsPage(
                    section: SettingsSection.usage,
                    mobile: true,
                  ),
                ),
              ),
            ),
            _SettingsRow(
              key: const ValueKey('mobile-settings-storage'),
              icon: FLucideIcons.hardDrive,
              title: context.tr('存储管理'),
              detail: storageSummary,
              onTap: () => _push(
                context,
                _SettingsScaffold(
                  title: '存储管理',
                  host: true,
                  action: MobileSecondaryButton(
                    label: context.tr('日志'),
                    radius: 999,
                    height: 34,
                    compact: true,
                    onPressed: () => _showLogOptions(context),
                  ),
                  body: const SettingsPage(
                    section: SettingsSection.archived,
                    mobile: true,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _MobileGeneralPage extends ConsumerWidget {
  const _MobileGeneralPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final theme =
        ref.watch(themeControllerProvider).asData?.value ?? DwoThemeMode.system;
    final language =
        ref.watch(languageControllerProvider).asData?.value ?? DwoLanguage.zh;
    final data = ref.watch(settingsControllerProvider);
    final settings = data.value;
    final version = ref.watch(aboutControllerProvider).cloud.productVersion;

    final themeLabel = context.tr(switch (theme) {
      DwoThemeMode.light => '浅色',
      DwoThemeMode.dark => '深色',
      DwoThemeMode.system => '跟随系统',
    });
    final languageLabel = language == DwoLanguage.en ? 'English' : '简体中文';
    final preferences = ref.watch(notificationPrefsProvider).asData?.value;
    final access = ref.watch(notificationAccessGrantedProvider);
    final tracking =
        preferences?.liveUpdates == true &&
        ref.watch(inboxLiveUpdatesProvider) != null &&
        ref.watch(trackedSessionIdProvider) != null;
    void pickTheme() {
      showMobileBottomSheet<void>(
        context: context,
        builder: (sheetContext) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MobileSheetHeader(title: context.tr('外观与主题')),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (mode, icon, label) in const [
                    (DwoThemeMode.light, FLucideIcons.sun, '浅色'),
                    (DwoThemeMode.dark, FLucideIcons.moon, '深色'),
                    (DwoThemeMode.system, FLucideIcons.monitor, '跟随系统'),
                  ])
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      leading: Icon(
                        icon,
                        size: 18,
                        color: theme == mode ? dwo.accent : dwo.textSecondary,
                      ),
                      title: Text(
                        context.tr(label),
                        style: DwoText.body.copyWith(
                          color: theme == mode ? dwo.accent : dwo.textPrimary,
                          fontWeight: theme == mode
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      trailing: theme == mode
                          ? Icon(FLucideIcons.check, color: dwo.accent)
                          : null,
                      onTap: () {
                        ref.read(themeControllerProvider.notifier).set(mode);
                        Navigator.of(sheetContext).pop();
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    void pickLanguage() {
      showMobileBottomSheet<void>(
        context: context,
        builder: (sheetContext) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MobileSheetHeader(title: context.tr('语言')),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (lang, label) in const [
                    (DwoLanguage.zh, '简体中文'),
                    (DwoLanguage.en, 'English'),
                  ])
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      title: Text(
                        label,
                        style: DwoText.body.copyWith(
                          color: language == lang
                              ? dwo.accent
                              : dwo.textPrimary,
                          fontWeight: language == lang
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      trailing: language == lang
                          ? Icon(FLucideIcons.check, color: dwo.accent)
                          : null,
                      onTap: () {
                        ref.read(languageControllerProvider.notifier).set(lang);
                        Navigator.of(sheetContext).pop();
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final controller = ref.read(settingsControllerProvider.notifier);
    Widget fontRow(String label, int size, ValueChanged<int> setSize) =>
        _SettingsRow(
          icon: FLucideIcons.aLargeSmall,
          title: context.tr(label),
          trailing: DwoStepper(
            key: ValueKey('mobile-font-$label'),
            value: '$size',
            onMinus: size > SettingsSnapshot.minFontSize
                ? () => setSize(size - 1)
                : null,
            onPlus: size < SettingsSnapshot.maxFontSize
                ? () => setSize(size + 1)
                : null,
            onSubmitted: (text) {
              final value = int.tryParse(text);
              if (value != null && value != size) setSize(value);
            },
          ),
        );

    return _SettingsScaffold(
      title: '常规',
      children: [
        _SettingsCard(
          rows: [
            _SettingsRow(
              icon: FLucideIcons.sun,
              title: context.tr('外观'),
              detail: themeLabel,
              onTap: pickTheme,
            ),
            _SettingsRow(
              key: const ValueKey('mobile-settings-notifications'),
              icon: FLucideIcons.bell,
              title: context.tr('通知'),
              detail: preferences == null || access.isLoading
                  ? null
                  : context.tr(
                      access.asData?.value != true
                          ? '未授权'
                          : _notificationsEnabled(preferences) || tracking
                          ? '已开启'
                          : '已关闭',
                    ),
              onTap: () => _push(context, const _MobileNotificationsPage()),
            ),
            _SettingsRow(
              icon: FLucideIcons.globe,
              title: context.tr('语言'),
              detail: languageLabel,
              onTap: pickLanguage,
            ),
          ],
        ),
        Row(
          children: [
            const Expanded(child: _GroupLabel('字号')),
            if (settings != null && !settings.isDefaultFontSizes)
              TextButton(
                onPressed: controller.resetFontSizes,
                child: Text(context.tr('恢复默认字号')),
              ),
          ],
        ),
        if (settings != null)
          _SettingsCard(
            rows: [
              fontRow('界面字号', settings.uiFontSize, controller.setUiFontSize),
              fontRow(
                '聊天字号',
                settings.chatFontSize,
                controller.setChatFontSize,
              ),
            ],
          )
        else if (data.hasError)
          Center(
            child: TextButton(
              onPressed: () => ref.invalidate(settingsControllerProvider),
              child: Text(context.tr('重试')),
            ),
          )
        else
          Center(child: DwoStepSpinner(size: 18, color: dwo.accent)),
        const SizedBox(height: 16),
        _SettingsCard(
          rows: [
            _SettingsRow(
              icon: FLucideIcons.info,
              title: context.tr('关于 DwoAgent'),
              detail: version,
              onTap: () => _push(
                context,
                const _SettingsScaffold(
                  title: '关于 DwoAgent',
                  body: SettingsPage(
                    section: SettingsSection.about,
                    mobile: true,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class MobileDeviceSwitcher extends ConsumerStatefulWidget {
  const MobileDeviceSwitcher({super.key, this.initialError});
  final String? initialError;

  @override
  ConsumerState<MobileDeviceSwitcher> createState() =>
      _MobileDeviceSwitcherState();
}

class _MobileDeviceSwitcherState extends ConsumerState<MobileDeviceSwitcher> {
  late String? _error = widget.initialError;

  Future<void> _select(ConnectionProfile profile) async {
    final state = ref.read(connectionControllerProvider).asData?.value;
    if (state == null || state.pendingId != null) return;
    final online =
        ref.read(daemonControllerProvider).phase ==
        DaemonConnectionPhase.connected;
    if (state.activeId == profile.id && online) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() => _error = null);
    final result = await ref
        .read(connectionControllerProvider.notifier)
        .connect(profile);
    if (!mounted) return;
    if (result.ok) {
      Navigator.of(context).maybePop();
    } else {
      setState(() => _error = result.error ?? '无法连接到设备。');
    }
  }

  Future<void> _addDevice() async {
    final profile = await showMobileAddDeviceSheet(context, ref);
    if (profile == null || !mounted) return;
    await _select(profile);
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final state = ref.watch(connectionControllerProvider).asData?.value;
    final daemon = ref.watch(daemonControllerProvider);
    final devices = state?.connections ?? const <ConnectionProfile>[];

    return _SettingsScaffold(
      title: '切换设备',
      action: MobileSecondaryButton(
        icon: FLucideIcons.settings,
        label: context.tr('管理设备'),
        compact: true,
        height: 34,
        radius: 999,
        onPressed: state?.pendingId != null
            ? null
            : () => _push(context, const MobileDeviceManager()),
      ),
      children: [
        if (devices.isNotEmpty)
          _SettingsCard(
            rows: [
              for (final device in devices)
                _DeviceRow(
                  name: device.name,
                  routeLabel: _routeLabel(context, device),
                  active: state?.activeId == device.id,
                  online:
                      state?.activeId == device.id &&
                      daemon.phase == DaemonConnectionPhase.connected,
                  connecting: state?.pendingId == device.id,
                  onTap: state?.pendingId == null
                      ? () => _select(device)
                      : null,
                ),
            ],
          ),
        if (_error case final message?)
          Padding(
            padding: const EdgeInsets.only(top: 12, left: 4, right: 4),
            child: Text(
              context.tr(message),
              style: DwoText.bodySmall.copyWith(color: dwo.danger),
            ),
          ),
        const SizedBox(height: 16),
        MobilePrimaryButton(
          icon: FLucideIcons.scanLine,
          label: context.tr('添加设备'),
          height: 50,
          radius: 14,
          onPressed: state == null || state.pendingId != null
              ? null
              : _addDevice,
        ),
      ],
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.name,
    required this.routeLabel,
    required this.active,
    required this.online,
    required this.connecting,
    this.showStatus = true,
    this.trailingIcon,
    this.onTap,
  });

  final String name;
  final String routeLabel;
  final bool active;
  final bool online;
  final bool connecting;
  final bool showStatus;
  final IconData? trailingIcon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 58),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            spacing: 12,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: dwo.badgeDefaultFill,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(FLucideIcons.monitor, size: 18, color: dwo.accent),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 3,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.rowTitle.copyWith(
                        fontSize: 15,
                        color: dwo.textPrimary,
                      ),
                    ),
                    Row(
                      spacing: 5,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: online
                                ? dwo.statusOk
                                : connecting
                                ? dwo.warning
                                : dwo.textDisabled,
                            shape: BoxShape.circle,
                          ),
                        ),
                        Flexible(
                          child: Text(
                            connecting
                                ? context.tr('正在连接…')
                                : active && showStatus
                                ? '${context.tr(online ? '当前连接' : '已选中')} · $routeLabel'
                                : routeLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.hint.copyWith(
                              fontSize: 12,
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (connecting)
                DwoStepSpinner(size: 16, color: dwo.composerActionActive)
              else if (trailingIcon != null)
                Icon(
                  trailingIcon,
                  size: 16,
                  color: dwo.textSecondary.withValues(alpha: 0.75),
                )
              else if (active)
                Icon(FLucideIcons.check, size: 18, color: dwo.accent),
            ],
          ),
        ),
      ),
    );
  }
}

String _routeLabel(BuildContext context, ConnectionProfile profile) {
  if (profile.isLocal) return context.tr('本机');
  final host = profile.endpoint?.host ?? '';
  if (host.isEmpty) return context.tr('已配对');
  final local =
      host.endsWith('.local') ||
      RegExp(r'^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)').hasMatch(host);
  return context.tr(local ? '局域网直连' : '外网连接');
}

class MobileDeviceManager extends ConsumerWidget {
  const MobileDeviceManager({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(connectionControllerProvider).asData?.value;
    final daemon = ref.watch(daemonControllerProvider);
    final devices = state?.connections ?? const <ConnectionProfile>[];
    final activeId = daemon.connection?.profile.id ?? state?.activeId;
    final online = daemon.phase == DaemonConnectionPhase.connected;
    final active = devices.where((device) => device.id == activeId).firstOrNull;
    final others = devices.where((device) => device.id != activeId);

    Widget row(ConnectionProfile profile) {
      final current = activeId == profile.id;
      final host = profile.endpoint?.host ?? '';
      return _DeviceRow(
        name: profile.name,
        routeLabel: [
          _routeLabel(context, profile),
          if (host.isNotEmpty) host,
        ].join(' · '),
        active: current,
        showStatus: false,
        online: current && online,
        connecting: state?.pendingId == profile.id,
        trailingIcon: FLucideIcons.chevronRight,
        onTap: state?.pendingId != null
            ? null
            : () => showMobileBottomSheet<void>(
                context: context,
                builder: (_) => _DeviceDetails(profile: profile),
              ),
      );
    }

    return _SettingsScaffold(
      title: '管理电脑',
      children: [
        if (active != null) ...[
          _GroupLabel(online ? '当前连接' : '上次连接'),
          _SettingsCard(rows: [row(active)]),
        ],
        if (others.isNotEmpty) ...[
          _GroupLabel(active == null ? '已配对电脑' : '其他已配对电脑'),
          _SettingsCard(rows: [for (final device in others) row(device)]),
        ],
        const SizedBox(height: 16),
        MobileSecondaryButton(
          icon: FLucideIcons.plus,
          label: context.tr('添加电脑'),
          height: 46,
          radius: 14,
          onPressed: state == null || state.pendingId != null
              ? null
              : () async {
                  final profile = await showMobileAddDeviceSheet(context, ref);
                  if (profile == null || !context.mounted) return;
                  final result = await ref
                      .read(connectionControllerProvider.notifier)
                      .connect(profile);
                  if (context.mounted && !result.ok) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(result.error ?? context.tr('无法连接到设备。')),
                      ),
                    );
                  }
                },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
          child: Text(
            context.tr('点电脑名称可查看连接详情。切换电脑后，原电脑上的任务会继续运行。'),
            style: DwoText.hint.copyWith(color: context.dwo.textSecondary),
          ),
        ),
      ],
    );
  }
}

class _DeviceDetails extends ConsumerWidget {
  const _DeviceDetails({required this.profile});
  final ConnectionProfile profile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(connectionControllerProvider).asData?.value;
    final daemon = ref.watch(daemonControllerProvider);
    final current =
        (daemon.connection?.profile.id ?? state?.activeId) == profile.id;
    final online = current && daemon.phase == DaemonConnectionPhase.connected;
    final busy = state == null || state.pendingId != null;
    final host = profile.endpoint?.host ?? '';
    final error = state?.errors[profile.id];
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MobileSheetHeader(title: profile.name),
          _SettingsRow(
            icon: FLucideIcons.wifi,
            title: context.tr('连接方式'),
            detail: _routeLabel(context, profile),
          ),
          if (host.isNotEmpty)
            _SettingsRow(
              icon: FLucideIcons.link,
              title: context.tr('连接地址'),
              subtitle: host,
            ),
          if (error != null && !online)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Text(
                error,
                style: DwoText.hint.copyWith(color: context.dwo.danger),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: MobileSecondaryButton(
              icon: online ? FLucideIcons.check : FLucideIcons.monitor,
              label: context.tr(
                online
                    ? '当前连接'
                    : busy
                    ? '正在连接…'
                    : current
                    ? '重新连接'
                    : '切换电脑',
              ),
              radius: 99,
              onPressed: busy || profile.disabled
                  ? null
                  : () async {
                      if (online) {
                        Navigator.of(context).pop();
                        return;
                      }
                      final result = await ref
                          .read(connectionControllerProvider.notifier)
                          .connect(profile);
                      if (context.mounted && result.ok) {
                        Navigator.of(context).pop();
                      }
                    },
            ),
          ),
          if (!current && !profile.isLocal)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: MobileSecondaryButton(
                icon: FLucideIcons.trash2,
                label: context.tr('移除设备'),
                danger: true,
                radius: 99,
                onPressed: busy
                    ? null
                    : () async {
                        final confirmed = await showMobileConfirmDialog(
                          context,
                          title: context.tr('移除设备'),
                          message: profile.name,
                          confirmLabel: context.tr('移除'),
                          danger: true,
                        );
                        if (confirmed != true || !context.mounted) return;
                        try {
                          await ref
                              .read(connectionControllerProvider.notifier)
                              .removeConnection(profile.id);
                          if (context.mounted) Navigator.of(context).pop();
                        } catch (_) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(context.tr('无法移除设备。'))),
                            );
                          }
                        }
                      },
              ),
            ),
        ],
      ),
    );
  }
}

Future<void> _showLogOptions(
  BuildContext context,
) => showMobileBottomSheet<void>(
  context: context,
  builder: (sheet) => Consumer(
    builder: (context, ref, _) {
      final state = ref.watch(settingsControllerProvider);
      final settings = state.value;
      final controller = ref.read(settingsControllerProvider.notifier);
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MobileSheetHeader(title: context.tr('日志')),
            if (settings != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
                child: ManagementGate(
                  method: 'config.set',
                  scope: 'settings',
                  child: _SettingsCard(
                    rows: [
                      _SettingsRow(
                        icon: FLucideIcons.slidersHorizontal,
                        title: context.tr('日志级别'),
                        trailing: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            isDense: true,
                            value: settings.logLevel,
                            style: DwoText.body.copyWith(
                              color: context.dwo.textPrimary,
                            ),
                            items: [
                              for (final level in logLevels)
                                DropdownMenuItem(
                                  value: level,
                                  child: Text(level),
                                ),
                            ],
                            onChanged: (level) {
                              if (level != null) controller.setLogLevel(level);
                            },
                          ),
                        ),
                      ),
                      _SettingsRow(
                        icon: FLucideIcons.calendarClock,
                        title: context.tr('日志保留天数'),
                        trailing: DwoStepper(
                          value: DwoL10n.of(context)
                              .days(settings.logRetentionDays),
                          onMinus: settings.logRetentionDays > 1
                              ? () => controller.setLogRetentionDays(
                                  settings.logRetentionDays - 1,
                                )
                              : null,
                          onPlus: () => controller.setLogRetentionDays(
                            settings.logRetentionDays + 1,
                          ),
                          onSubmitted: (text) {
                            final value = int.tryParse(
                              RegExp(r'\d+').firstMatch(text)?.group(0) ?? '',
                            );
                            if (value != null) {
                              controller.setLogRetentionDays(value);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else if (state.hasError)
              TextButton(
                onPressed: () => ref.invalidate(settingsControllerProvider),
                child: Text(context.tr('重试')),
              )
            else
              Center(
                child: DwoStepSpinner(size: 18, color: context.dwo.accent),
              ),
          ],
        ),
      );
    },
  ),
);

class _SettingsScaffold extends StatelessWidget {
  const _SettingsScaffold({
    required this.title,
    this.action,
    this.host = false,
    this.children = const [],
    this.body,
  });
  final String title;
  final Widget? action;
  final bool host;
  final List<Widget> children;
  final Widget? body;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return MobileSubpageScaffold(
      title: context.tr(title),
      trailing: action,
      showHost: host,
      body: DwoScrollFade(
        fadeColor: dwo.surface,
        edgeFade: DwoMetrics.mobileListEdgeFade,
        child:
            body ??
            ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: children,
            ),
      ),
    );
  }
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
    child: Text(
      context.tr(label),
      style: DwoText.sectionHead.copyWith(
        fontSize: 12.5,
        color: context.dwo.textSecondary,
      ),
    ),
  );
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.rows});
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    if (rows.isEmpty) return const SizedBox.shrink();
    return MobileCard(
      child: Column(
        children: [
          for (final (index, row) in rows.indexed) ...[
            if (index != 0)
              Divider(
                height: 1,
                thickness: .7,
                indent: 14,
                endIndent: 14,
                color: dwo.divider,
              ),
            row,
          ],
        ],
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.detail,
    this.trailing,
    this.onTap,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final String? detail;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final endIcon = onTap == null || trailing != null
        ? null
        : FLucideIcons.chevronRight;
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        alignment: Alignment.center,
        child: Row(
          spacing: 9,
          children: [
            SizedBox.square(
              dimension: 20,
              child: Center(
                child: Icon(icon, size: 17, color: dwo.textPrimary),
              ),
            ),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: DwoText.body.copyWith(
                      fontSize: 14,
                      height: 1.35,
                      color: dwo.textPrimary,
                    ),
                  ),
                  if (subtitle case final text?)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        text,
                        style: DwoText.hint.copyWith(color: dwo.textSecondary),
                      ),
                    ),
                ],
              ),
            ),
            if (detail case final text?)
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.hint.copyWith(
                      fontSize: 12.5,
                      height: 1.35,
                      color: dwo.textSecondary,
                    ),
                  ),
                ),
              ),
            ?trailing,
            if (endIcon != null)
              Icon(
                endIcon,
                size: 15,
                color: dwo.textSecondary.withValues(alpha: 0.7),
              ),
          ],
        ),
      ),
    );
  }
}
