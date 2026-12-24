part of 'mobile_settings.dart';

const _liveChannel = MethodChannel('com.dwoagent.mobile/live_updates');

final _liveStatusProvider = FutureProvider.autoDispose<Map<String, Object?>?>((
  ref,
) async {
  final service = ref.watch(inboxLiveUpdatesProvider);
  if (service == null) return null;
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  service.revision.addListener(ref.invalidateSelf);
  ref.onDispose(() {
    lifecycle.dispose();
    service.revision.removeListener(ref.invalidateSelf);
  });
  try {
    return await _liveChannel.invokeMapMethod<String, Object?>('status');
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
});

String _liveSettingsTitle(Map<String, Object?> status, bool en) {
  if (status['channelEnabled'] == false) {
    return en ? 'Progress notification channel' : '进度通知渠道';
  }
  return switch (status['vendor']) {
    'ios' => en ? 'Dynamic Island and Live Activities' : '灵动岛与实时活动',
    'oppo' => en ? 'Live Alerts' : '流体云',
    'vivo' => en ? 'Atomic notifications' : '原子通知',
    'xiaomi' => en ? 'HyperIsland / Focus notifications' : '超级岛 / 焦点通知',
    'honor' => en ? 'Magic Capsule' : '灵动胶囊',
    _ => en ? 'System display' : '系统显示',
  };
}

String _liveDescription(Map<String, Object?> status, bool en) {
  if (status['vendor'] == 'ios') {
    if (status['promotionSupported'] != true) {
      return en ? 'Requires iOS 16.2 or later' : '需要 iOS 16.2 或更高版本';
    }
    return status['allowed'] == true
        ? (en
              ? 'Lock Screen and supported Dynamic Island devices'
              : '可在锁定屏幕和支持灵动岛的设备上查看')
        : (en ? 'Allow Live Activities in Settings' : '请在系统设置中允许实时活动');
  }
  if (status['notifications'] == false) {
    return en ? 'App notifications are blocked' : '系统未允许应用通知';
  }
  if (status['channelEnabled'] == false) {
    return en ? 'Enable this channel in system settings' : '通知渠道已关闭，点此在系统设置中开启';
  }
  if (status['promoted'] == true) {
    return en ? 'Android promoted the current update' : '系统已提升当前实时通知';
  }
  if (status['vendorEnabled'] == false) {
    return en
        ? 'Device alerts are off. Progress appears in notifications.'
        : '设备未开启增强显示，进度将显示在通知栏';
  }
  if (status['vendorRoute'] == 'vivo_atomic' ||
      status['vendorRoute'] == 'xiaomi_focus') {
    return en
        ? 'Device settings determine where progress appears.'
        : '已适配设备通知样式，实际显示位置由系统决定';
  }
  if (status['promotionSupported'] == false) {
    return en ? 'Progress appears in the notification shade.' : '当前系统通过通知栏显示进度';
  }
  if (status['allowed'] == false) {
    return en
        ? 'Standard notifications only. Tap to allow promotion.'
        : '仅在通知栏显示，点此允许提升显示';
  }
  if (status['posted'] == true) {
    return en ? 'Currently shown as a standard notification' : '当前以普通通知显示';
  }
  if (status['allowed'] == true) {
    return en
        ? 'Live updates allowed. Android determines placement.'
        : '已允许实时通知，显示位置由系统决定';
  }
  return en ? 'Progress appears in notifications.' : '进度将在通知栏显示';
}

bool _notificationsEnabled(NotificationPreferences prefs) =>
    prefs.permission != NotificationTrigger.never ||
    prefs.questionnaire != NotificationTrigger.never ||
    prefs.completed != NotificationTrigger.never ||
    prefs.automation != NotificationTrigger.never;

String _triggerLabel(NotificationTrigger value) => switch (value) {
  NotificationTrigger.always => DwoL10n.current.isEnglish ? 'Always' : '始终',
  NotificationTrigger.unfocused =>
    DwoL10n.current.isEnglish ? 'In background' : '仅在后台',
  NotificationTrigger.never => DwoL10n.current.isEnglish ? 'Never' : '从不',
};

class _MobileNotificationsPage extends ConsumerStatefulWidget {
  const _MobileNotificationsPage();

  @override
  ConsumerState<_MobileNotificationsPage> createState() =>
      _MobileNotificationsState();
}

class _MobileNotificationsState
    extends ConsumerState<_MobileNotificationsPage> {
  bool _changing = false;

  Future<void> _openLiveSettings({bool channel = false}) async {
    try {
      final method = channel ? 'openChannelSettings' : 'openSettings';
      if (await _liveChannel.invokeMethod<bool>(method) == true) return;
    } on MissingPluginException {
      // No system settings integration on this platform.
    } on PlatformException {
      // A vendor may restrict access to its Settings activities.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          DwoL10n.current.isEnglish
              ? 'Unable to open notification settings'
              : '无法打开系统通知设置',
        ),
      ),
    );
  }

  Future<void> _authorize({bool? progress}) async {
    if (_changing) return;
    setState(() => _changing = true);
    try {
      if (progress != false &&
          !await requestMobileNotificationAccess(context, ref)) {
        return;
      }
      if (!mounted || progress == null) return;
      await ref
          .read(notificationPrefsProvider.notifier)
          .setLiveUpdates(progress);
    } finally {
      if (mounted) {
        ref.invalidate(_liveStatusProvider);
        setState(() => _changing = false);
      }
    }
  }

  Future<void> _pick(
    String title,
    String description,
    NotificationTrigger value,
    Future<void> Function(NotificationTrigger) save,
  ) async {
    final next = await showMobileBottomSheet<NotificationTrigger>(
      context: context,
      builder: (sheet) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MobileSheetHeader(
              title: context.tr(title),
              subtitle: context.tr(description),
            ),
            for (final (option, icon) in const [
              (NotificationTrigger.always, FLucideIcons.bellRing),
              (NotificationTrigger.unfocused, FLucideIcons.smartphone),
              (NotificationTrigger.never, FLucideIcons.bellOff),
            ])
              ListTile(
                selected: option == value,
                selectedColor: sheet.dwo.accent,
                leading: Icon(icon, size: 18),
                title: Text(
                  sheet.tr(_triggerLabel(option)),
                  style: DwoText.body.copyWith(color: sheet.dwo.textPrimary),
                ),
                subtitle: option == NotificationTrigger.unfocused
                    ? Text(
                        sheet.tr('离开 DwoAgent 后才提醒'),
                        style: DwoText.hint.copyWith(
                          color: sheet.dwo.textSecondary,
                        ),
                      )
                    : null,
                trailing: option == value
                    ? const Icon(FLucideIcons.check, size: 18)
                    : null,
                onTap: () => Navigator.of(sheet).pop(option),
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (mounted && next != null && next != value) await save(next);
  }

  Future<void> _channels() async {
    final manage = await showMobileBottomSheet<bool>(
      context: context,
      builder: (sheet) => Consumer(
        builder: (context, ref, _) {
          final entries = ref.watch(channelsControllerProvider).entries;
          return SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MobileSheetHeader(title: context.tr('频道推送')),
                if (entries.every((c) => c.accounts.isEmpty))
                  Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      context.tr('还没有绑定账号'),
                      textAlign: TextAlign.center,
                      style: DwoText.body.copyWith(
                        color: context.dwo.textSecondary,
                      ),
                    ),
                  ),
                for (final entry in entries)
                  for (final account in entry.accounts)
                    _SettingsRow(
                      icon: FLucideIcons.messagesSquare,
                      title: account.label,
                      subtitle: context.tr(entry.kind.label),
                      trailing: !account.enabled
                          ? Text(
                              context.tr('账号已暂停'),
                              style: DwoText.hint.copyWith(
                                color: context.dwo.textSecondary,
                              ),
                            )
                          : DwoSwitch(
                              value: account.notify,
                              onChanged: (v) async {
                                final ok = await ref
                                    .read(channelsControllerProvider.notifier)
                                    .setAccountNotify(
                                      entry.kind,
                                      account.id,
                                      v,
                                    );
                                if (!ok && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(context.tr('更新失败，请重试')),
                                    ),
                                  );
                                }
                              },
                            ),
                    ),
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: MobileSecondaryButton(
                    label: context.tr('管理频道'),
                    radius: 99,
                    onPressed: () => Navigator.of(sheet).pop(true),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (mounted && manage == true) _push(context, const MobileChannelsPage());
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(notificationPrefsProvider);
    final prefs = data.asData?.value;
    final settings = ref.read(notificationPrefsProvider.notifier);
    final host = ref.watch(
      daemonControllerProvider.select((s) => s.connection?.profile.name),
    );
    final count = ref.watch(
      channelsControllerProvider.select(
        (s) => s.entries
            .expand((e) => e.accounts)
            .where((a) => a.enabled && a.notify)
            .length,
      ),
    );
    final access = ref.watch(notificationAccessGrantedProvider);
    final granted = access.asData?.value == true;
    final en = DwoL10n.current.isEnglish;
    final supportsProgress = ref.watch(inboxLiveUpdatesProvider) != null;
    final liveStatus = supportsProgress
        ? ref.watch(_liveStatusProvider).value
        : null;
    final tracked = supportsProgress
        ? ref.watch(trackedSessionIdProvider)
        : null;
    final topic = tracked == null
        ? null
        : ref.watch(
            shellControllerProvider.select(
              (s) => s.sessionById(tracked)?.title,
            ),
          );
    final dwo = context.dwo;
    return _SettingsScaffold(
      title: '通知',
      children: [
        if (prefs == null)
          Center(
            child: data.hasError
                ? TextButton(
                    onPressed: () => ref.invalidate(notificationPrefsProvider),
                    child: Text(context.tr('重试')),
                  )
                : DwoStepSpinner(size: 18, color: dwo.accent),
          )
        else ...[
          if (!granted && !access.isLoading)
            _SettingsCard(
              rows: [
                _SettingsRow(
                  key: const ValueKey('mobile-notifications-enabled'),
                  icon: FLucideIcons.bell,
                  title: en ? 'Allow notifications' : '允许发送通知',
                  subtitle: context.tr('开启后将请求系统通知权限'),
                  onTap: _changing ? null : () => _authorize(),
                ),
              ],
            ),
          _GroupLabel(en ? 'Event alerts' : '事件提醒'),
          _SettingsCard(
            rows: [
              for (final (title, description, icon, trigger, setter) in [
                (
                  '等待批准',
                  '有操作需要你确认时提醒。',
                  FLucideIcons.shieldCheck,
                  prefs.permission,
                  settings.setPermission,
                ),
                (
                  '等待回答',
                  '会话提出问题，需要你回答时提醒。',
                  FLucideIcons.messageSquare,
                  prefs.questionnaire,
                  settings.setQuestionnaire,
                ),
                (
                  '会话完成',
                  '当前一轮任务完成时提醒。',
                  FLucideIcons.circleCheck,
                  prefs.completed,
                  settings.setCompleted,
                ),
                (
                  en ? 'Automation started' : '自动化启动',
                  en
                      ? 'Notify me when a one-time or recurring task starts.'
                      : '一次性或周期任务启动时提醒。',
                  FLucideIcons.calendarClock,
                  prefs.automation,
                  settings.setAutomation,
                ),
              ])
                _SettingsRow(
                  title: context.tr(title),
                  icon: icon,
                  detail: _triggerLabel(trigger),
                  onTap: _changing
                      ? null
                      : () => _pick(title, description, trigger, setter),
                ),
              _SettingsRow(
                icon: FLucideIcons.volume2,
                title: context.tr('通知声音'),
                trailing: DwoSwitch(
                  value: prefs.sound,
                  onChanged: _changing
                      ? null
                      : (v) async {
                          await settings.setSound(v);
                          if (v) unawaited(playNotificationSound(true));
                        },
                ),
              ),
            ],
          ),
          if (supportsProgress) ...[
            if (Platform.isAndroid) ...[
              _GroupLabel(en ? 'Background connection' : '后台连接'),
              const _BackgroundConnectionSettings(),
            ],
            _GroupLabel(en ? 'Live updates' : '实时动态'),
            _SettingsCard(
              rows: [
                _SettingsRow(
                  icon: FLucideIcons.activity,
                  title: en ? 'Topic progress' : '话题进度',
                  subtitle: !prefs.liveUpdates
                      ? (en ? 'Event alerts are unaffected.' : '关闭后不影响事件提醒')
                      : topic != null && topic.isNotEmpty
                      ? (en ? 'Tracking $topic' : '正在跟踪「$topic」')
                      : (en
                            ? 'Tap a chat title to track one topic per computer.'
                            : '点会话标题选择跟踪，每台电脑可跟踪一个话题'),
                  trailing: DwoSwitch(
                    key: const ValueKey('mobile-live-updates-enabled'),
                    value: prefs.liveUpdates,
                    onChanged: _changing || access.isLoading
                        ? null
                        : (enabled) => _authorize(progress: enabled),
                  ),
                ),
                if (liveStatus != null)
                  _SettingsRow(
                    key: const ValueKey('mobile-live-update-settings'),
                    icon: FLucideIcons.settings,
                    title: _liveSettingsTitle(liveStatus, en),
                    subtitle: _liveDescription(liveStatus, en),
                    onTap: () => _openLiveSettings(
                      channel: liveStatus['channelEnabled'] == false,
                    ),
                  ),
              ],
            ),
          ],
        ],
        _GroupLabel([context.tr('频道推送'), ?host].join(' · ')),
        _SettingsCard(
          rows: [
            _SettingsRow(
              icon: FLucideIcons.messagesSquare,
              title: context.tr('接收提醒的账号'),
              detail: DwoL10n.current.isEnglish
                  ? '$count enabled'
                  : '$count 个已开启',
              onTap: _channels,
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
          child: Text(
            context.tr('电脑会向已启用的频道账号发送提醒。关闭手机通知不会影响频道推送。'),
            style: DwoText.hint.copyWith(color: dwo.textSecondary),
          ),
        ),
      ],
    );
  }
}
