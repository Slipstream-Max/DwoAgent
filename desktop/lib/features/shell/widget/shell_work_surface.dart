import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../board/page/project_board_page.dart';
import '../../tools/page/tools_page.dart';
import '../../channels/dialog/channel_bind_widgets.dart';
import '../../channels/page/channels_page.dart';
import '../../channels/state/channels_controller.dart';
import '../../settings/page/settings_page.dart';
import '../model/chat_models.dart';
import '../model/shell_models.dart';
import '../state/chat_state.dart';
import '../state/chat_runtime.dart';
import '../state/composer_state.dart';
import '../state/tab_peel.dart';
import '../../../daemon/daemon_connection.dart';
import '../state/shell_controller.dart';
import '../../tasks/page/tasks_page.dart';
import 'chat_body.dart';
import 'new_session_body.dart';
import 'shell_split_surface.dart';
import 'workspace_surface.dart';
import 'shell_status_bar.dart';

/// Work Surface：`$surface` 底、只圆左上角 14；和侧栏之间不画分隔线，让两块
/// 直接相邻。
///
/// 里面按**导航**分岔：侧栏点了 `Tools` / `Tasks` / `Channels` 就画对应的那一页
/// （工具 / 频道页的详情是**列表上浮的一层弹窗**，任务页是 `TaskDialog`，
/// 各自留在自己的 feature 里）；没点导航就画当前 Tab —— 会话 Tab（已经有对话）出
/// [ChatSurface]，看板 Tab（[ShellTabKind.board]）出项目页
/// `ProjectBoardPage`，其余（新建会话 / 还没开口的会话）出空态
/// [NewSessionBody]。
///
/// **导航页不给状态栏**：底下那排（模型 / 策略 / 上下文环）是会话
/// 的东西，工具页用不上 —— 稿子那几张整页帧里也没有它，整片工作区都是页面的。
class ShellWorkSurface extends ConsumerWidget {
  const ShellWorkSurface({super.key, this.mini = false});

  final bool mini;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final nav = mini
        ? null
        : ref.watch(shellControllerProvider.select((state) => state.nav));
    // 设置模式：侧栏换成那四块，工作区画设置页（`04 Settings`）。
    final settings = mini
        ? null
        : ref.watch(
            shellControllerProvider.select((state) => state.settingsSection),
          );
    // 看板 Tab 挂的那个项目：`ShellTab.projectId` → `projects` 里那一条。
    // 取不到（项目被删了）就是 null，下面退回空态。
    final boardProject = mini || nav != null || settings != null
        ? null
        : ref.watch(
            shellControllerProvider.select((state) {
              final id = state.activeTab?.projectId;
              if (id == null) return null;
              return state.projects
                  .where((project) => project.id == id)
                  .firstOrNull;
            }),
          );
    // 分屏只在「当前 Tab 属于这个分组」且没有压着导航 / 设置页时接管工作区。
    // 切到标签条上的其它普通 Tab，看到的仍是它自己的单会话页。
    final splitGroup = mini
        ? null
        : ref.watch(
            shellControllerProvider.select((state) {
              if (state.nav != null || state.settingsSection != null) {
                return null;
              }
              final group = state.splitGroup;
              if (group == null || state.activeTabId == null) return null;
              return group.contains(state.activeTabId!) ? group : null;
            }),
          );
    // 后台会话仍可接收事件。管理页和分屏不渲染这棵聊天树，
    // 无需在每次流式更新时读取完整对话、合并轮次索引、重建页面。
    final workspace =
        !mini &&
        ref.watch(
          shellControllerProvider.select(
            (s) => s.splitGroups.isEmpty && s.tabs.isNotEmpty,
          ),
        );
    final showChat =
        mini ||
        (!workspace &&
            settings == null &&
            nav == null &&
            boardProject == null &&
            splitGroup == null);
    final conversation = showChat ? ref.watch(activeChatProvider) : null;
    final (phase, profileId) = ref.watch(
      daemonControllerProvider.select(
        (d) => (d.phase, d.connection?.profile.id),
      ),
    );
    final sessionId = ref.watch(
      shellControllerProvider.select((s) => s.activeTab?.sessionId),
    );
    final (loading, error) = ref.watch(
      chatRuntimeProvider.select(
        (runtime) => (runtime.loading.contains(sessionId), runtime.error),
      ),
    );
    final chat = conversation == null
        ? null
        : ChatSurface(
            mini: mini,
            showComposer: !mini,
            key: ValueKey('$profileId:$sessionId'),
            conversation: conversation,
            turnIndex: ref.watch(effectiveTurnIndexProvider(sessionId)),
            rawTurnIndex: ref.watch(
              chatRuntimeProvider.select(
                (runtime) =>
                    runtime.turnIndex[sessionId] ??
                    const <ShellChatTurnIndexItem>[],
              ),
            ),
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
            onSearchSession: sessionId == null
                ? null
                : (query) => ref
                      .read(chatRuntimeProvider.notifier)
                      .searchSession(sessionId, query),
            onHistoryViewport: sessionId == null
                ? null
                : (turnIds) => ref
                      .read(chatRuntimeProvider.notifier)
                      .updateHistoryViewport(sessionId, turnIds),
          );
    if (mini) {
      final emptyLabel = phase == DaemonConnectionPhase.reconnecting
          ? context.tr('正在重新连接 daemon…')
          : error ?? context.tr(loading ? '正在恢复会话…' : '还没有消息');
      final window = MiniSessionWindow(
        conversation: conversation ?? const [],
        emptyLabel: emptyLabel,
        transcript: chat ?? const SizedBox.shrink(),
      );
      final tabId = ref.watch(composerTargetTabProvider);
      if (tabId == null) return window;
      return UncontrolledProviderScope(
        key: ValueKey(tabId),
        container: ref.watch(tabComposerScopeProvider(tabId)),
        child: window,
      );
    }

    // 左上角归左边那条 Tab：贴边时收成直角（白面从侧栏边上直接长出来，
    // 和 Tab 连成一条竖线），被拉开 / 没有 Tab 盖着时退回 14 —— 进度由
    // 标签条统一算（内容区圆角 + Tab 反角 = 拉开距离）。
    final peel = ref.watch(shellTabPeelProvider);

    return ListenableBuilder(
      listenable: Listenable.merge([peel.surface, peel.firstHovered]),
      builder: (context, child) {
        final slotPeel = peel.surface.value;
        // Workspace tabs float on a solid header, including at the sidebar edge.
        final radius = workspace
            ? 0.0
            : DwoMetrics.shellSurfaceCorner * slotPeel;
        final corner = BorderRadius.only(topLeft: Radius.circular(radius));
        final surface = Container(
          // Workspace panes paint their own surfaces. The gaps must expose
          // the original window backdrop without another layer of tint.
          decoration: BoxDecoration(
            color: workspace && settings == null && nav == null
                ? null
                : dwo.surface,
            borderRadius: corner,
          ),
          child: ClipRRect(borderRadius: corner, child: child),
        );
        // 第一条正被悬停：圆角挖空的那块补成和 Tab 一样的悬停色，
        // 让浅色底一直连到下面。圆角轮廓和底下的内容都不动。
        //
        // 这里必须始终返回同一个 Stack 结构：以前按 hover 条件在 `surface`
        // 和 `Stack(surface)` 之间切换，会让整棵工作区子树换型重建，
        // ChatSurface 的滚动控制器被销毁重建，鼠标扫过第一条 Tab 时
        // 就会「闪回顶部再跳回底部」。
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned(
              left: 0,
              top: 0,
              width: radius,
              height: radius,
              child: ColoredBox(
                color: peel.firstHovered.value && radius > 0
                    ? dwo.hover
                    : const Color(0x00000000),
              ),
            ),
            surface,
          ],
        );
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (workspace)
            Offstage(
              offstage: settings != null || nav != null,
              child: const WorkspaceSurface(),
            ),
          if (!workspace || settings != null || nav != null)
            Column(
              children: [
                if (phase == DaemonConnectionPhase.reconnecting ||
                    (sessionId != null && (error != null || loading)))
                  Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        phase == DaemonConnectionPhase.reconnecting
                            ? context.tr('正在重新连接 daemon…')
                            : error ?? context.tr('正在恢复会话…'),
                        style: TextStyle(color: dwo.textSecondary),
                      ),
                    ),
                  ),
                Expanded(
                  child: settings != null
                      ? SettingsPage(section: settings)
                      : splitGroup != null
                      ? ShellSplitSurface(group: splitGroup)
                      : switch (nav) {
                          ShellNav.tools => ToolsPage(
                            activeSessionId: sessionId,
                            onAddSkill: () => ref
                                .read(shellControllerProvider.notifier)
                                .openDialog(ShellDialog.addSkill),
                          ),
                          // 任务页 / 频道页**不 import 壳层**，也不用往外抛动作：
                          // 这两页上没有壳层才有的东西（对话框、浮层都在各自 feature 里
                          // 自己画 —— 任务页那几颗筛子就是 `Overlay` 挂的）。
                          ShellNav.tasks => const TasksPage(),
                          ShellNav.channels => ChannelsPage(
                            style: ChannelListStyle.grid,
                            padding: DwoMetrics.pagePadding,
                            // 详情里那颗 `绑定` / `重新绑定`（微信 / QQ 走二维码，
                            // Telegram / 飞书走各自的三步向导）→ 壳层那层模态（稿子
                            // `Popup · Bind Weixin` / Telegram / 飞书向导）。频道页
                            // **不 import 壳层**，跟工具页一样把动作抛上来。
                            onBind: () => _openBindDialog(context, ref),
                          ),
                          // 看板那张 Tab 出项目页（稿子 `Project Board ebpEV` 起那四帧）。
                          null when boardProject != null => ProjectBoardPage(
                            project: boardProject,
                          ),
                          null => chat ?? const NewSessionBody(),
                        },
                ),
                // 设置模式（`04 Settings`）底下那条状态条不该出现 —— 稿子里没有；
                // 看板 Tab 同理：底下那排（策略 / 添加文件 / 上下文环 / 模型 /
                // 发送）是**会话**的东西 —— 看板没有 composer 可发，
                // 稿子那几帧整页里也没有它，整片工作区都是页面的。
                if (nav == null &&
                    settings == null &&
                    boardProject == null &&
                    splitGroup == null)
                  const ShellStatusBar(),
              ],
            ),
        ],
      ),
    );
  }

  /// 频道详情里那颗 `绑定`：把对应渠道的绑定向导推成一层路由（叠在详情
  /// 弹窗上面）。详情弹窗自己留在底下，绑完回来状态已经刷新了。
  void _openBindDialog(BuildContext context, WidgetRef ref) {
    final kind = ref.read(channelsControllerProvider).selected?.kind;
    if (kind == null) return;
    showChannelBindDialog(context, kind);
  }
}
