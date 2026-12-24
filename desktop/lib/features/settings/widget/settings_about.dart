import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/client_platform.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_brand_mark.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_row.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../data/about_cloud.dart';
import '../state/about_controller.dart';
import 'about_diagnostics_prompt.dart';
import 'settings_section_card.dart';
import 'update_prompt.dart';

class SettingsAbout extends ConsumerStatefulWidget {
  const SettingsAbout({super.key});

  @override
  ConsumerState<SettingsAbout> createState() => _SettingsAboutState();
}

class _SettingsAboutState extends ConsumerState<SettingsAbout> {
  @override
  void initState() {
    super.initState();
    ref.read(aboutControllerProvider).load();
  }

  @override
  Widget build(BuildContext context) {
    final mobile = ref.watch(mobileClientProvider);
    final controller = ref.watch(aboutControllerProvider);
    if (mobile) {
      final daemon = ref.watch(daemonControllerProvider);
      final profile = daemon.connection?.profile;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 20,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const DwoBrandMark(size: 76),
              const SizedBox(height: 10),
              Text(
                '赤铎',
                style: DwoText.pageTitleLarge.copyWith(
                  color: context.dwo.textPrimary,
                ),
              ),
              Text(
                'DwoAgent Mobile',
                style: DwoText.settingsRowTitle.copyWith(
                  color: context.dwo.textSecondary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                controller.cloud.productVersion ?? context.tr('版本未知'),
                style: DwoText.bodySmall.copyWith(
                  color: context.dwo.textSecondary,
                ),
              ),
            ],
          ),
          if (controller.cloud.isAndroid)
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) => _updates(context, controller),
            ),
          SettingsSectionCard(
            title: context.tr('连接信息'),
            rows: [
              _row(
                context.tr('当前主机'),
                profile?.name ?? context.tr('未连接'),
                Text(
                  context.tr(
                    daemon.phase == DaemonConnectionPhase.connected
                        ? '在线'
                        : '离线',
                  ),
                  style: DwoText.bodySmall.copyWith(
                    color: daemon.phase == DaemonConnectionPhase.connected
                        ? context.dwo.statusOk
                        : context.dwo.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (profile?.address case final addr? when addr.isNotEmpty)
                _row(context.tr('连接地址'), addr, const SizedBox.shrink()),
            ],
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: controller,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const DwoBrandMark(size: 80),
          const SizedBox(height: 8),
          Text(
            controller.cloud.productVersion ?? context.tr('版本未知'),
            style: DwoText.bodySmall.copyWith(color: context.dwo.textSecondary),
          ),
          const SizedBox(height: 8),
          Text(
            '赤铎',
            style: DwoText.pageTitleLarge.copyWith(
              color: context.dwo.textPrimary,
            ),
          ),
          Text(
            'DwoAgent',
            style: DwoText.settingsRowTitle.copyWith(
              color: context.dwo.textSecondary,
            ),
          ),
        ],
      ),
      builder: (context, header) {
        final enabled = controller.ready && !controller.saving;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 24,
          children: [
            header!,
            _updates(context, controller),
            SettingsSectionCard(
              title: context.tr('隐私与诊断'),
              rows: [
                _row(
                  context.tr('发送崩溃报告'),
                  context.tr('本机后台服务严重故障后，下次启动可预览；仅在确认后发送。'),
                  _toggle(
                    context.tr('发送崩溃报告'),
                    controller.diagnosticsEnabled,
                    enabled &&
                            controller.durablePreferences &&
                            !controller.sending
                        ? controller.setDiagnostics
                        : null,
                  ),
                ),
                if (controller.pending != null)
                  _row(
                    context.tr('待审阅的崩溃报告'),
                    context.tr('不会自动发送。'),
                    DwoButton(
                      label: context.tr('预览报告'),
                      onPressed: () =>
                          showDiagnosticPreview(context, controller),
                    ),
                  ),
                if (!controller.cloud.canSendDiagnostics)
                  _note(context, '诊断服务未配置或地址无效。'),
                if (!controller.durablePreferences ||
                    controller.persistenceError)
                  _note(context, '无法保存部分设置，请检查本地存储。'),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _updates(BuildContext context, AboutController controller) {
    final android = controller.cloud.isAndroid;
    final enabled = controller.ready && !controller.saving;
    final update = controller.update;
    final status =
        update.status == CloudStatus.idle && !controller.cloud.canCheck
        ? controller.cloud.updateEndpoint.isEmpty
              ? CloudStatus.unconfigured
              : CloudStatus.invalidEndpoint
        : update.status;
    final statusText = context.tr(switch (status) {
      CloudStatus.idle => '尚未检查更新。',
      CloudStatus.checking => '正在检查更新…',
      CloudStatus.unconfigured => '更新服务未配置。',
      CloudStatus.invalidEndpoint => '更新服务地址无效或不支持此平台。',
      CloudStatus.failed => '无法检查更新，请稍后重试。',
      CloudStatus.noRelease => '没有适用于此平台的发布版本。',
      CloudStatus.current => '未发现更高版本。最新发布：',
      CloudStatus.update => '发现新版本：',
      CloudStatus.unknownVersion => '无法比较已安装版本。最新发布：',
    });
    final frequencies = [
      for (final value in UpdateFrequency.values)
        context.tr(switch (value) {
          UpdateFrequency.onLaunch => '每次启动',
          UpdateFrequency.daily => '每天',
          UpdateFrequency.weekly => '每周',
          UpdateFrequency.monthly => '每 30 天',
        }),
    ];
    final installDescription = switch (controller.autoUpdateStage) {
      AutoUpdateStage.downloading =>
        context.tr('正在下载并校验更新包…') +
            (controller.updateBytesTotal > 0
                ? ' ${(controller.updateBytesReceived * 100 ~/ controller.updateBytesTotal)}%'
                : ''),
      AutoUpdateStage.installing => context.tr(
        android ? '正在打开系统安装器…' : '正在安装更新并重新打开…',
      ),
      AutoUpdateStage.waitingForIdle => context.tr(
        '新版本已就绪，等待当前任务完成后自动安装并重新打开。',
      ),
      AutoUpdateStage.countdown =>
        context
            .tr('新版本已就绪，将在 {seconds} 秒后自动更新并重启。')
            .replaceAll('{seconds}', '${controller.countdownSeconds}'),
      AutoUpdateStage.deferred || AutoUpdateStage.idle =>
        android
            ? context.tr(
                controller.hasStagedUpdate
                    ? '安装包已验证，安装时请按系统提示确认。'
                    : '下载后将校验安装包，再由你确认安装。',
              )
            : controller.hasStagedUpdate
            ? context.tr('新版本已下载校验完成，点击后立即安装并重新打开。')
            : context.tr('点击后下载并校验更新包，自动安装并重新打开。'),
    };
    final installButtonLabel = switch (controller.autoUpdateStage) {
      AutoUpdateStage.downloading => context.tr('正在下载…'),
      AutoUpdateStage.installing => context.tr('正在安装…'),
      AutoUpdateStage.waitingForIdle ||
      AutoUpdateStage.countdown ||
      AutoUpdateStage.deferred ||
      AutoUpdateStage.idle => context.tr(
        controller.hasStagedUpdate ? (android ? '立即安装' : '立即更新并重启') : '下载并安装',
      ),
    };
    final hasApk = android && status == CloudStatus.update;
    final checkButton = DwoButton(
      label: context.tr(hasApk ? '重新检查' : '立即检查更新'),
      onPressed:
          !controller.ready ||
              controller.installingUpdate ||
              status == CloudStatus.checking
          ? null
          : () => controller.check(),
    );
    final installButton = DwoButton(
      label: installButtonLabel,
      variant: android ? DwoButtonVariant.primary : DwoButtonVariant.secondary,
      onPressed: controller.canInstallUpdate
          ? () => installUpdateWithFeedback(context, ref, controller)
          : null,
    );
    return SettingsSectionCard(
      title: context.tr('软件更新'),
      rows: [
        _row(
          context.tr('自动检查更新'),
          context.tr(android ? '启动时检查，回到应用时定期复查。' : '在启动时按设定间隔检查新版本。'),
          _toggle(
            context.tr('自动检查更新'),
            controller.autoCheck,
            enabled ? controller.setAutoCheck : null,
          ),
        ),
        _row(
          context.tr(android ? '自动下载更新' : '静默自动更新'),
          context.tr(
            android ? '仅用非计费网络，安装前需确认。' : '发现新版本后自动后台下载，空闲时自动安装并重新打开。',
          ),
          _toggle(
            context.tr(android ? '自动下载更新' : '静默自动更新'),
            controller.autoUpdate,
            enabled ? controller.setAutoUpdate : null,
          ),
        ),
        if (!android)
          _row(
            context.tr('检查频率'),
            context.tr('从上一次检查尝试起计算。'),
            enabled
                ? DwoChoice(
                    width: 120,
                    options: frequencies,
                    value: frequencies[controller.frequency.index],
                    onSelected: (label) => controller.setFrequency(
                      UpdateFrequency.values[frequencies.indexOf(label)],
                    ),
                  )
                : Text(
                    frequencies[controller.frequency.index],
                    style: DwoText.rowValue.copyWith(
                      color: context.dwo.textSecondary,
                    ),
                  ),
          ),
        if (hasApk)
          _row(
            androidReleaseLabel(context, controller),
            installDescription,
            OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: 8,
              overflowSpacing: 8,
              children: [checkButton, installButton],
            ),
            actionBelow: true,
          )
        else
          _row(
            context.tr('更新状态'),
            update.version == null
                ? statusText
                : '$statusText ${update.version}',
            checkButton,
            actionBelow: android,
          ),
        if (!android && update.download != null)
          _row(context.tr('安装更新'), installDescription, installButton),
      ],
    );
  }

  Widget _row(
    String title,
    String description,
    Widget child, {
    bool actionBelow = false,
  }) => Builder(
    builder: (context) {
      final dwo = context.dwo;
      final labels = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: DwoMetrics.settingsRowTextGap,
        children: [
          Text(
            title,
            style: DwoText.settingsRowTitle.copyWith(color: dwo.textPrimary),
          ),
          Text(
            description,
            style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
          ),
        ],
      );
      return ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: DwoMetrics.settingsRowTallHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: DwoMetrics.settingsRowInset,
            vertical: 10,
          ),
          child: actionBelow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [labels, child],
                )
              : Row(
                  spacing: DwoMetrics.infoRowGap,
                  children: [
                    Expanded(child: labels),
                    child,
                  ],
                ),
        ),
      );
    },
  );

  Widget _note(BuildContext context, String message) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: DwoMetrics.settingsRowInset,
      vertical: 12,
    ),
    child: Text(
      context.tr(message),
      style: DwoText.bodySmall.copyWith(color: context.dwo.textSecondary),
    ),
  );

  Widget _toggle(String label, bool value, ValueChanged<bool>? onChanged) =>
      Semantics(
        label: label,
        toggled: value,
        enabled: onChanged != null,
        onTap: onChanged == null ? null : () => onChanged(!value),
        child: InkWell(
          excludeFromSemantics: true,
          borderRadius: BorderRadius.circular(8),
          onTap: onChanged == null ? null : () => onChanged(!value),
          child: SizedBox.square(
            dimension: 44,
            child: Center(
              child: IgnorePointer(
                child: DwoSwitch(value: value, onChanged: onChanged),
              ),
            ),
          ),
        ),
      );
}
