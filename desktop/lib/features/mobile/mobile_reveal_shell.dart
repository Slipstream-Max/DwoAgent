import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../app_shell/client_platform.dart';
import '../../daemon/daemon_connection.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../notifications/notification_presenter.dart';
import '../settings/state/settings_controller.dart';
import '../shell/model/context_budget.dart';
import '../shell/model/shell_models.dart';
import '../shell/state/chat_runtime.dart';
import '../shell/state/chat_state.dart';
import '../shell/state/model_options.dart';
import '../shell/state/shell_controller.dart';
import '../shell/widget/chat_body.dart';
import 'mobile_activity.dart';
import 'mobile_terminal.dart';
import 'mobile_new_session.dart';
import 'mobile_settings.dart';
import 'mobile_sheets.dart';
import 'mobile_sidebar.dart';
import 'mobile_subpages.dart';
import 'mobile_tokens.dart';

/// Phones start in the inbox. The same home remains beside the thread on tablets.
class MobileRevealShell extends ConsumerStatefulWidget {
  const MobileRevealShell({super.key});

  @override
  ConsumerState<MobileRevealShell> createState() => _MobileRevealShellState();
}

class _MobileRevealShellState extends ConsumerState<MobileRevealShell> {
  bool _inChat = false;
  bool _covered = false;
  ShellController? _boundController;

  @override
  void initState() {
    super.initState();
    inboxAction.addListener(_onNotification);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onNotification();
    });
  }

  @override
  void dispose() {
    inboxAction.removeListener(_onNotification);
    super.dispose();
  }

  // The notification host has already selected the exact host and session.
  // Expose the conversation directly, including after a cold launch.
  void _onNotification() {
    if (inboxAction.value != InboxAction.showSession) return;
    if (ref.read(shellControllerProvider).activeTab?.sessionId == null) return;
    inboxAction.value = null;
    Navigator.of(context).popUntil((route) => route.isFirst);
    _openChat();
  }

  @override
  void deactivate() {
    _boundController?.mobileHomeVisible = false;
    _boundController = null;
    super.deactivate();
  }

  void _openChat() {
    if (!_inChat && mounted) setState(() => _inChat = true);
  }

  void _returnHome() {
    FocusManager.instance.primaryFocus?.unfocus();
    ref.read(shellControllerProvider.notifier).closePopup();
    if (_inChat) setState(() => _inChat = false);
  }

  Future<void> _pushPage(Widget page) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final before = ref.read(shellControllerProvider).activeTabId;
    setState(() => _covered = true);
    try {
      await Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: (_) => page));
    } finally {
      if (mounted) setState(() => _covered = false);
    }
    if (!mounted) return;
    final after = ref.read(shellControllerProvider).activeTab;
    if (after != null && after.id != before && after.sessionId != null) {
      _openChat();
    }
  }

  @override
  Widget build(BuildContext context) {
    final shell = ref.watch(shellControllerProvider);
    final controller = ref.read(shellControllerProvider.notifier);
    // The project actions sheet and board can create a tab themselves.
    ref.listen(shellControllerProvider.select((s) => s.activeTab), (
      prev,
      next,
    ) {
      if (next != null &&
          next.id != prev?.id &&
          next.kind == ShellTabKind.newSession) {
        _openChat();
      }
    });
    ref.listen(shellControllerProvider.select((s) => s.nav), (_, next) {
      if (next == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || ref.read(shellControllerProvider).nav != next) return;
        controller.toggleNav(next);
        _pushPage(switch (next) {
          ShellNav.tools => const MobileToolsPage(),
          ShellNav.tasks => MobileTasksPage(onSessionOpened: _openChat),
          ShellNav.channels => const MobileChannelsPage(),
        });
      });
    });

    return ProviderScope(
      overrides: [
        mobilePolicySheetOpenerProvider.overrideWithValue(
          showMobilePolicySheet,
        ),
        mobileModelSheetOpenerProvider.overrideWithValue(showMobileModelSheet),
        mobileSpeechSettingsOpenerProvider.overrideWithValue(
          showMobileSpeechSettings,
        ),
      ],
      child: Scaffold(
        backgroundColor: context.dwo.surface,
        body: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final tablet = width >= 720;
            _boundController = controller;
            final hidden = _covered || (!tablet && !_inChat);
            if (controller.mobileHomeVisible != hidden) {
              controller.mobileHomeVisible = hidden;
              // The active tab is retained on phones, so changing pages
              // does not itself emit a shell selection change.
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || _boundController != controller) return;
                ref.read(chatRuntimeProvider.notifier).syncChatVisibility();
              });
            }
            final home = MobileSidebar(
              width: tablet ? math.min(350.0, width * .43) : width,
              onOpenBoard: (id) => _pushPage(
                MobileBoardPage(projectId: id, onSessionOpened: _openChat),
              ),
              onOpenSettings: () =>
                  _pushPage(MobileSettings(onSessionOpened: _openChat)),
              onManageDevices: () => _pushPage(const MobileDeviceManager()),
              onDestinationOpened: _openChat,
            );
            final chat = _MobileChatPane(
              tablet: tablet,
              unreadCount: countUnreadMobileSessions(shell),
              onOpenDrawer: _returnHome,
            );
            return PopScope(
              canPop:
                  (tablet || !_inChat) &&
                  shell.dialog == null &&
                  shell.popup == null &&
                  !shell.searchOpen &&
                  shell.nav == null,
              onPopInvokedWithResult: (popped, _) {
                if (popped) return;
                if (shell.dialog != null) {
                  controller.closeDialog();
                } else if (shell.popup != null) {
                  controller.closePopup();
                } else if (shell.searchOpen) {
                  controller.closeSearch();
                } else if (shell.nav case final nav?) {
                  controller.toggleNav(nav);
                } else {
                  _returnHome();
                }
              },
              child: tablet
                  ? Row(
                      children: [
                        home,
                        VerticalDivider(color: context.dwo.divider, width: 1),
                        Expanded(child: chat),
                      ],
                    )
                  : Stack(
                      fit: StackFit.expand,
                      children: [
                        Offstage(
                          offstage: _inChat,
                          child: TickerMode(enabled: !_inChat, child: home),
                        ),
                        if (_inChat) chat,
                      ],
                    ),
            );
          },
        ),
      ),
    );
  }
}

class _MobileChatPane extends ConsumerWidget {
  const _MobileChatPane({
    required this.tablet,
    required this.unreadCount,
    required this.onOpenDrawer,
  });

  final bool tablet;
  final int unreadCount;
  final VoidCallback onOpenDrawer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conversation = ref.watch(activeChatProvider);
    final daemon = ref.watch(daemonControllerProvider);
    final shell = ref.watch(shellControllerProvider);
    final sessionId = shell.activeTab?.sessionId;
    final (loading, error) = ref.watch(
      chatRuntimeProvider.select(
        (runtime) => (runtime.loading.contains(sessionId), runtime.error),
      ),
    );
    final turnIndex = ref.watch(effectiveTurnIndexProvider(sessionId));
    final hasConversation = conversation != null;

    return ColoredBox(
      color: ChatSurface.mobileBackground(context),
      child: SafeArea(
        child: Column(
          children: [
            _MobileChatTopBar(
              tablet: tablet,
              hasConversation: hasConversation,
              title: shell.activeTab?.title ?? context.tr('新会话'),
              unreadCount: unreadCount,
              onOpenDrawer: onOpenDrawer,
            ),
            if (daemon.phase == DaemonConnectionPhase.reconnecting ||
                (sessionId != null && (error != null || loading)))
              _ConnectionStatusBanner(
                reconnecting:
                    daemon.phase == DaemonConnectionPhase.reconnecting,
                message: daemon.phase == DaemonConnectionPhase.reconnecting
                    ? context.tr('正在重新连接主机…')
                    : error ?? context.tr('正在恢复会话…'),
                onRetry: daemon.phase == DaemonConnectionPhase.reconnecting
                    ? () => ref
                          .read(daemonControllerProvider.notifier)
                          .probeOrReconnect()
                    : null,
              ),
            Expanded(
              child: hasConversation
                  ? ChatSurface(
                      key: ValueKey(
                        '${daemon.connection?.profile.id}:$sessionId',
                      ),
                      conversation: conversation,
                      turnIndex: turnIndex,
                      onSearchSession: sessionId == null
                          ? null
                          : (query) => ref
                                .read(chatRuntimeProvider.notifier)
                                .searchSession(sessionId, query),
                      onLoadOlderSpine: sessionId == null
                          ? null
                          : () => ref
                                .read(chatRuntimeProvider.notifier)
                                .loadOlderSpinePage(sessionId),
                      onHydrateTurn: sessionId == null
                          ? null
                          : (turnId, {extraTurnIds = const []}) => ref
                                .read(chatRuntimeProvider.notifier)
                                .hydrateTurnDetail(
                                  sessionId,
                                  turnId,
                                  extraTurnIds: extraTurnIds,
                                ),
                      onHistoryViewport: sessionId == null
                          ? null
                          : (turnIds) => ref
                                .read(chatRuntimeProvider.notifier)
                                .updateHistoryViewport(sessionId, turnIds),
                    )
                  : const FractionallySizedBox(
                      widthFactor: ChatSurface.mobileContentWidth,
                      child: MobileNewSessionBody(),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MobileChatTopBar extends ConsumerWidget {
  const _MobileChatTopBar({
    required this.tablet,
    required this.hasConversation,
    required this.title,
    required this.unreadCount,
    required this.onOpenDrawer,
  });

  final bool tablet;
  final bool hasConversation;
  final String title;
  final int unreadCount;
  final VoidCallback onOpenDrawer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final tab = ref.watch(shellControllerProvider.select((s) => s.activeTab));
    final sessionId = tab?.sessionId;
    final canInspect = hasConversation && sessionId != null;
    final workspace = canInspect ? mobileWorkspace(ref, sessionId) : null;
    final model = ref.watch(activeModelIdProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
      child: Row(
        spacing: 10,
        children: [
          if (!tablet)
            MobileCircleButton(
              key: const ValueKey('mobile-chat-back'),
              icon: FLucideIcons.chevronLeft,
              tooltip: context.tr('返回'),
              size: 40,
              onPressed: onOpenDrawer,
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  key: const ValueKey('mobile-session-details'),
                  borderRadius: BorderRadius.circular(11),
                  onTap: canInspect
                      ? () => showMobileSessionDetails(
                          context,
                          sessionId,
                          tab!.id,
                          onArchived: onOpenDrawer,
                        )
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      spacing: 5,
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.dialogTitle.copyWith(
                              fontSize: 16.5,
                              color: dwo.textPrimary,
                            ),
                          ),
                        ),
                        if (canInspect)
                          Icon(
                            FLucideIcons.chevronDown,
                            size: 14,
                            color: dwo.textSecondary,
                          ),
                      ],
                    ),
                  ),
                ),
                if (canInspect)
                  Row(
                    spacing: 3,
                    children: [
                      Icon(
                        FLucideIcons.folder,
                        size: 13,
                        color: dwo.textSecondary,
                      ),
                      Flexible(
                        child: Text(
                          workspace!.name.isEmpty
                              ? context.tr('临时话题')
                              : workspace.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.hint.copyWith(
                            fontSize: 12,
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                      _MobileContextMeter(modelId: model, sessionId: sessionId),
                    ],
                  ),
              ],
            ),
          ),
          if (canInspect)
            DecoratedBox(
              decoration: BoxDecoration(
                color: context.isDark ? dwo.glassFill : Colors.white,
                borderRadius: BorderRadius.circular(25),
                border: Border.all(color: dwo.borderSoft),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x09001030),
                    blurRadius: 10,
                    offset: Offset(0, 3),
                  ),
                ],
              ),
              child: Row(
                children: [
                  MobileCircleButton(
                    key: const ValueKey('mobile-chat-terminal'),
                    icon: FLucideIcons.squareTerminal,
                    size: 41,
                    ghost: true,
                    tooltip: context.tr('远程终端'),
                    onPressed: () => showMobileTerminal(context, sessionId),
                  ),
                  MobileCircleButton(
                    key: const ValueKey('mobile-chat-activity'),
                    icon: FLucideIcons.squareMenu,
                    size: 41,
                    ghost: true,
                    tooltip: context.tr('活动详情'),
                    onPressed: () => showMobileActivity(context, sessionId),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _MobileContextMeter extends ConsumerWidget {
  const _MobileContextMeter({required this.modelId, this.sessionId});

  final String modelId;
  final String? sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final fixture = ref.read(shellControllerProvider.notifier).fixtureMode;
    final session = sessionId == null
        ? null
        : ref.watch(acpSessionProvider(sessionId!));
    final usage = session?.usage ?? (fixture ? fixtureContextUsage : null);
    final hasSession = sessionId != null || fixture;
    final fraction = hasSession ? (contextFraction(usage) ?? 0.0) : 0.0;
    final budget = contextBudgetFor(
      settings: ref.watch(settingsControllerProvider).asData?.value,
      usage: usage,
      modelId: modelId,
    );
    final level = contextLevelOf(fraction, budget);
    final color = contextLevelColor(dwo, level);

    return InkWell(
      key: const ValueKey('mobile-chat-context-trigger'),
      onTap: () => showMobileContextSheet(context),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(5, 0, 9, 0),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            SizedBox(
              width: 13,
              height: 13,
              child: CustomPaint(
                painter: _MiniRingPainter(
                  fraction: fraction,
                  color: color,
                  track: dwo.border,
                ),
              ),
            ),
            Text(
              formatContextPercent(fraction),
              style: DwoText.hint.copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: level == ContextLevel.normal ? dwo.textSecondary : color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniRingPainter extends CustomPainter {
  const _MiniRingPainter({
    required this.fraction,
    required this.color,
    required this.track,
  });

  final double fraction;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2 - 1.5;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * fraction.clamp(0.0, 1.0),
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 2.2,
    );
  }

  @override
  bool shouldRepaint(_MiniRingPainter old) =>
      old.fraction != fraction || old.color != color || old.track != track;
}

class _ConnectionStatusBanner extends StatelessWidget {
  const _ConnectionStatusBanner({
    required this.reconnecting,
    required this.message,
    this.onRetry,
  });

  final bool reconnecting;
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        color: reconnecting ? dwo.warning.withValues(alpha: 0.12) : dwo.rowFill,
        child: Row(
          spacing: 8,
          children: [
            Icon(
              reconnecting ? FLucideIcons.wifiOff : FLucideIcons.loaderCircle,
              size: 14,
              color: reconnecting ? dwo.warning : dwo.textSecondary,
            ),
            Expanded(
              child: Text(
                message,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.hint.copyWith(
                  color: reconnecting ? dwo.warning : dwo.textSecondary,
                ),
              ),
            ),
            if (onRetry != null)
              GestureDetector(
                onTap: onRetry,
                child: Text(
                  context.tr('重试'),
                  style: DwoText.hint.copyWith(
                    color: dwo.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
