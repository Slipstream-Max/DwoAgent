part of 'mobile_settings.dart';

class _BackgroundConnectionSettings extends ConsumerWidget {
  const _BackgroundConnectionSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(androidNotificationAccessProvider) == null) {
      return const SizedBox.shrink();
    }
    final en = DwoL10n.current.isEnglish;
    final prefs = ref.watch(notificationPrefsProvider).value;
    final enabled = prefs?.backgroundConnection == true;
    final status = ref.watch(backgroundConnectionProvider);
    final running = status.value?.running == true;
    final access = ref.watch(notificationAccessGrantedProvider);
    final connected = ref.watch(
      daemonControllerProvider.select((s) => s.connection != null),
    );

    Future<void> change(bool next) async {
      if (next && !await requestMobileNotificationAccess(context, ref)) return;
      if (!context.mounted) return;
      await ref
          .read(notificationPrefsProvider.notifier)
          .setBackgroundConnection(next);
    }

    String description() {
      if (!enabled) {
        return en
            ? 'Receive updates after leaving the app. Shows a persistent notification and uses more battery.'
            : '切到后台后继续接收动态，会显示常驻通知并增加耗电。';
      }
      if (running) {
        return en
            ? 'Running. Removing the app from Recents stops this connection.'
            : '服务运行中。从最近任务划掉应用会停止连接。';
      }
      if (status.isLoading) return en ? 'Checking service…' : '正在检查后台服务…';
      if (access.value != true) {
        return en
            ? 'Allow notifications to start the service.'
            : '允许通知后才能启动服务。';
      }
      if (!connected) {
        return en ? 'Starts once a computer is connected.' : '连接电脑后自动启动。';
      }
      return en
          ? 'Not running. Check the background notification channel, then tap to retry.'
          : '未启动。检查「后台连接」通知渠道后，点此重试。';
    }

    final exempt = status.value?.exempt;
    return _SettingsCard(
      rows: [
        _SettingsRow(
          icon: FLucideIcons.monitorSmartphone,
          title: en ? 'Keep connected in background' : '后台保持连接',
          subtitle: description(),
          onTap: enabled && !running && !status.isLoading && connected
              ? () async {
                  if (!await requestMobileNotificationAccess(context, ref)) {
                    return;
                  }
                  if (context.mounted) {
                    ref.invalidate(backgroundConnectionProvider);
                  }
                }
              : null,
          trailing: DwoSwitch(
            key: const ValueKey('mobile-background-connection'),
            value: enabled,
            onChanged: prefs == null || (!enabled && access.isLoading)
                ? null
                : change,
          ),
        ),
        _SettingsRow(
          key: const ValueKey('mobile-background-battery'),
          icon: FLucideIcons.batteryCharging,
          title: en ? 'Battery optimization' : '电池优化',
          subtitle: exempt == true
              ? (en
                    ? 'DwoAgent is exempt from Android battery optimization.'
                    : 'DwoAgent 已在系统电池优化白名单中。')
              : (en
                    ? 'Choose DwoAgent and select Don’t optimize to reduce disconnects.'
                    : '选择 DwoAgent，设为「不优化」可减少锁屏断连。'),
          onTap: () async {
            if (await openBatterySettings() || !context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  en ? 'Unable to open battery settings' : '无法打开电池设置',
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
