import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/tokens/dwo_metrics.dart';
import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_settings.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../storage/dwo_storage.dart';
import '../../../storage/storage_providers.dart';
import '../data/project_repository.dart';
import '../data/session_seen.dart';
import '../model/shell_models.dart';
import '../model/split_layout.dart';
import '../model/workspace.dart';
import '../../../app_shell/client_platform.dart';
import '../../settings/model/settings_models.dart';
import '../../openui/session.dart';
import 'model_directory.dart';
import 'new_session_state.dart';

part 'shell/shell_state.dart';
part 'shell/shell_workspace.dart';
part 'shell/shell_board_drag.dart';
part 'shell/shell_tabs_layout.dart';
part 'shell/shell_inventory.dart';
part 'shell/shell_prefs.dart';
part 'shell/shell_project_ops.dart';
part 'shell/shell_session_ops.dart';

/// managed workspace 的相对路径前缀。
///
/// 后端 `session.new` 既不带 `project_id` 也不带 `cwd` 时，Host 用
/// `managed_workspace_path`（`<profile root>/runtime/workspaces/<session-id>`）
/// 给它建一个工作目录，Session 不写 Project assignment。
const _managedWorkspaceRoot = 'runtime/workspaces';

/// 「会话」组（没有项目归属的会话）在 `boardOrder` 里的顺序 key。
const _workOrderKey = 'work:sessions';

/// 壳层的整体状态。
///
/// 这一轮只做 `01 Project`：侧栏 / Tabs / 空态 / 状态栏 + 四个浮层。
/// 浮层是**互斥**的（同一时刻只允许一个），锚点矩形一变浮层就跟着换位置。

abstract class _ShellControllerBase extends Notifier<ShellState> {
  _ShellControllerBase({this.fixtureMode = false});

  /// Sample data and synchronous in-memory writes are opt-in for UI fixtures.
  final bool fixtureMode;
  // A phone retains the active tab when returning to its full-screen inbox.
  // This is transient presentation state, never part of the saved workspace.
  bool mobileHomeVisible = false;
  bool _emptyDraftOverride = false;
  var _tabSeq = 0;
  Timer? _saveTimer;
  void _saveWorkspace(ShellState? before, ShellState after) {
    final host = _hostId;
    if (host == null ||
        _inventory == null ||
        before == null ||
        (before.tabs.isEmpty && after.tabs.isEmpty) ||
        (before.workspace == after.workspace &&
            before.tabs == after.tabs &&
            before.activeTabId == after.activeTabId)) {
      return;
    }
    _saveTimer?.cancel();
    final storage = ref.read(storageProvider);
    _saveTimer = Timer(const Duration(milliseconds: 220), () {
      unawaited(
        storage
            .write('workspace.v1.$host', workspaceSnapshot(after))
            .catchError((Object e) {
              debugPrint('Workspace write failed: $e');
            }),
      );
    });
  }

  int _generation = 0;
  int _readSequence = 0;
  int _writing = 0;
  String? _hostId;
  ProjectInventory? _inventory;
  String? _signature;
  Timer? _inventoryRefresh;
  int? _lastInventoryEvent;
  final _changedSessions = <String>{};
  // The state stream is independent of transcript watches. Only the last
  // state per session matters within a frame. A null value is a tombstone.
  final _sessionChanges = <String, ProjectSession?>{};
  bool _snapshotInterrupted = false;
  bool _fullInventory = false;
  bool _inventoryRetryQueued = false;

  /// 有一拍清单刷新被「正在写」挡掉了（见 [refresh]）：等写队列空出来再补。
  bool _refreshPending = false;

  /// 已经有一拍清单在读：后来者只记一个「再补一拍」，别叠着发。
  Future<void>? _refreshInFlight;
  Future<void> _writeTail = Future.value();
  Future<String?>? _creating;
  String? _creatingTabId;

  /// 这些弹层动作在回包前先挡住重复点击：`_write` 只保证顺序，不去重。
  bool _creatingProject = false;
  bool _creatingSection = false;
  bool _deletingSection = false;
  final _conversationIds = <String>{};
  final _pendingConfiguration = <String, ProjectJson>{};

  /// 正在跑的 `session.set`（模型 / 档位 / 策略）：发第一条消息前要等它，
  /// 否则刚选完模型就回车，prompt 还会按旧配置发出去。
  final _configWrites = <String, Future<bool>>{};

  /// 同一张卡 / 同一列连续操作时的本地序号：旧请求失败回来时，如果已经有
  /// 更新的操作，不能拿旧回滚把新动作盖掉。
  final _sessionMoveRevisions = <String, int>{};
  final _sectionMoveRevisions = <String, int>{};

  /// 每次 `session.set` 的序号：连续换两次模型时，第一次的回包不能把
  /// 第二次已经选好的模型短暂拨回去。
  final _configRevisions = <String, int>{};

  /// 会话顺序偏好（`{groupId: [sessionId, ...]}`）。
  ///
  /// key 可以是分区 id（分区根会话，看板 / 侧栏共用）、父会话 id（子会话那一层）
  /// 或 [_workOrderKey]（没有项目归属的「会话」组）。有远端偏好时跨端同步。
  Map<String, List<String>> _boardOrder = {};

  /// 读盘期间用户已经拖过：落盘 / 读回都不能拿旧偏好把他刚排的盖掉。
  bool _boardOrderTouched = false;
  Future<void>? _boardOrderLoad;

  /// 侧栏项目顺序偏好（`[projectId, ...]`）：daemon 按创建时间返回项目，
  /// 这里只改客户端显示顺序。
  List<String> _projectOrder = [];

  /// 读盘期间用户已经拖过项目：磁盘里的旧顺序只能补前面，不能盖掉新顺序。
  bool _projectOrderTouched = false;
  Future<void>? _projectOrderLoad;

  /// 置顶的会话（客户端偏好，`pinnedSessions` 落盘）。
  List<String> _pinnedSessionIds = [];
  bool _pinnedLoaded = false;
  final _pinnedPendingRemoved = <String>{};
  Future<void>? _pinnedLoad;
  final _pendingPrefs = <String, Future<void>>{};

  void _queueInventoryRefresh() {
    // 已经在等这一拍了就别再往后推：事件密集时「每次重置 100ms」会让刷新
    // 永远等不到。这一拍读到的就是当下最新状态，期间的新事件会走 pending。
    if (_inventoryRefresh?.isActive ?? false) return;
    final delay = _inventoryRetryQueued
        ? const Duration(milliseconds: 350)
        : _sessionChanges.isNotEmpty
        ? const Duration(milliseconds: 16)
        : const Duration(milliseconds: 100);
    _inventoryRefresh = Timer(delay, () {
      if (ref.mounted) unawaited(_flushInventory());
    });
  }

  @override
  ShellState build() {
    if (!fixtureMode) {
      if (!ref.read(mobileClientProvider)) {
        listenSelf(_saveWorkspace);
        ref.onDispose(() => _saveTimer?.cancel());
      }
      ref.listen(daemonConnectionProvider, (previous, next) {
        _generation++;
        _readSequence++;
        // 换主机 / 重连：旧连接上那拍清单已经作废（哪怕还卡在 socket 上），
        // 别让新连接的第一拍去等它。
        if (previous != null) {
          // The transport may have received an entire replay right before
          // disconnect. Only trust it if this listener consumed its last item.
          _snapshotInterrupted =
              (previous.initialEventCursor != null &&
                  previous.receivedEventCursor != _lastInventoryEvent) ||
              _refreshInFlight != null ||
              _writing > 0 ||
              _fullInventory ||
              _changedSessions.isNotEmpty ||
              _sessionChanges.isNotEmpty ||
              _inventoryRetryQueued;
        }
        _refreshInFlight = null;
        _refreshPending = false;
        _lastInventoryEvent = next?.initialEventCursor;
        _changedSessions.clear();
        _sessionChanges.clear();
        _fullInventory = false;
        _inventoryRetryQueued = false;
        _inventoryRefresh?.cancel();
        _inventoryRefresh = null;
        _configWrites.clear();
        _configRevisions.clear();
        _pendingPrefs.clear();
        _creating = null;
        _creatingTabId = null;
        _creatingProject = false;
        _creatingSection = false;
        _deletingSection = false;
        _writing = 0;
        _writeTail = Future.value();
        // A reconnect to the same profile retains navigation and expansion.
        // Old operations still cannot write into the replacement connection.
        if (next != null) {
          // Paired devices share one identity across LAN / public routes.
          // Only a real host switch may discard open tabs and expansion.
          final host =
              '${next.profile.id}|'
              '${next.profile.pairingHostId ?? next.profile.endpoint}';
          if (_hostId != host) {
            _hostId = host;
            _emptyDraftOverride = false;
            _inventory = null;
            _signature = null;
            _conversationIds.clear();
            _pendingConfiguration.clear();
            _writeTail = Future.value();
            _writing = 0;
            state = _initialState();
            ref.read(newSessionProjectProvider.notifier).select('');
            ref.read(newSessionSectionProvider.notifier).select('看板分区');
          }
          final resume =
              next.replayedInventory &&
              _inventory != null &&
              !_snapshotInterrupted;
          _snapshotInterrupted = false;
          // Protect the interval before the scheduled read starts as well.
          _fullInventory = !resume;
          // Let repository providers observe the replacement connection before
          // reading them; listener delivery order is not dependency order.
          scheduleMicrotask(() {
            if (ref.mounted &&
                identical(ref.read(daemonConnectionProvider), next)) {
              if (!resume) unawaited(refresh());
              unawaited(_syncRemotePrefs());
            }
          });
        } else {
          _inventoryRefresh?.cancel();
        }
      });
      ref.listen(daemonEventsProvider, (_, next) {
        next.whenData((event) {
          final connection = ref.read(daemonConnectionProvider);
          if (connection == null) return;
          final compact = connection.supports('session.list.compact');
          final streaming = compact && connection.supports('event.read');
          final last = _lastInventoryEvent;
          _lastInventoryEvent = event.seq;
          final gap =
              event.name == 'session.resync' ||
              (compact && last != null && event.seq != last + 1);
          // Notices can reach the phone even when a session.changed was lost.
          // Both signals share the same timer and set of affected sessions.
          final notice =
              !streaming &&
              event.name == 'session.notified' &&
              const {
                'questionnaire',
                'permission',
                'completed',
                'failed',
              }.contains(event.params['kind']);
          if (gap ||
              event.name == 'project.changed' ||
              event.name == 'session.changed' ||
              notice) {
            final id = event.params['sessionId'];
            if (gap ||
                !compact ||
                event.name == 'project.changed' ||
                id is! String ||
                id.isEmpty) {
              _fullInventory = true;
            } else if (!_fullInventory) {
              final row = event.params['session'];
              var applied = false;
              if (streaming && event.params['removed'] == true) {
                _sessionChanges[id] = null;
                applied = true;
              } else if (streaming && row is Map && row['sessionId'] == id) {
                try {
                  _sessionChanges[id] = ProjectSession.fromList(
                    Map<String, Object?>.from(row),
                  );
                  applied = true;
                } on Object {
                  // A malformed event must never remove a valid session.
                  // Recover just this ID from the authoritative compact list.
                }
              }
              if (applied) {
                _changedSessions.remove(id);
              } else {
                _sessionChanges.remove(id);
                _changedSessions.add(id);
              }
              if (_changedSessions.length > 64) _fullInventory = true;
            }
            _queueInventoryRefresh();
          }
          if (event.name == 'client.prefs.changed' && !event.isReplay) {
            unawaited(_syncRemotePrefs(event.params));
          }
        });
      });
      // daemon 的默认模型 / 默认档位到位（以及设置页增删模型或默认配置变更）后，
      // 对齐壳层与待建会话草稿（见 [_reconcileModelConfig]），确保发出去的配置永远合法。
      ref.listen(sessionModelDirectoryProvider, (_, next) {
        final directory = next.asData?.value;
        if (directory != null) _reconcileModelConfig(directory);
      });
      _boardOrderLoad = _loadBoardOrder();
      _projectOrderLoad = _loadProjectOrder();
      _pinnedLoad = _loadPinnedSessions();
      final connection = ref.read(daemonConnectionProvider);
      if (connection != null) {
        _lastInventoryEvent = connection.receivedEventCursor;
        _hostId =
            '${connection.profile.id}|'
            '${connection.profile.pairingHostId ?? connection.profile.endpoint}';
        scheduleMicrotask(() {
          if (ref.mounted) {
            unawaited(refresh());
            unawaited(_syncRemotePrefs());
          }
        });
      }
      final initialDirectory = ref
          .read(sessionModelDirectoryProvider)
          .asData
          ?.value;
      if (initialDirectory != null) {
        scheduleMicrotask(() {
          if (ref.mounted) _reconcileModelConfig(initialDirectory);
        });
      }
      ref.onDispose(() {
        _inventoryRefresh?.cancel();
        _inventoryRetryQueued = false;
        _generation++;
        _readSequence++;
      });
    }
    return _initialState();
  }

  ShellState _initialState() => ShellState(
    scope: ShellScope.sessions,
    projects: fixtureMode ? shellProjects : const [],
    // 启动态**没有 Tab**：Tab 栏只有 `+`（稿子 `04 Settings` 那种形态）。
    // 会话要么从侧栏点开，要么点 `+` 新建 —— 稿子里的「Session 1 / Session 2」
    // 是示例内容，不是初始状态。
    tabs: [],
    splitGroups: const [],
    activeTabId: null,
    selectedSessionId: null,
    nav: null,
    popup: null,
    modelStage: ModelPanelStage.thinking,
    policy: ShellPolicy.fullAccess,
    reasoning: fixtureMode ? ShellReasoning.off : ShellReasoning.none,
    model: fixtureMode ? 'GPT 5.6 Sol' : '',
    modelQuery: '',
    listMode: ShellListMode.sessions,
    sidebarWidth: DwoMetrics.shellSidebarWidth,
    sidebarHidden: false,
    searchOpen: false,
    dialog: null,
    dialogInstance: 0,
    boardSection: ShellBoardSection.board,
    dialogSectionId: null,
    workSessions: [],
    projectsExpanded: true,
    sessionsExpanded: true,
    pinnedSessionIds: List<String>.of(_pinnedSessionIds),
  );

  // ── 侧栏 ──────────────────────────────────────────────────────────────

  void setScope(ShellScope scope) => state = state.copyWith(scope: scope);

  /// 「项目」分组标题行：收起 / 展开下面整组项目。
  void toggleProjectsGroup() =>
      state = state.copyWith(projectsExpanded: !state.projectsExpanded);

  /// 「会话」分组标题行：收起 / 展开下面那串没有项目归属的会话。
  void toggleSessionsGroup() =>
      state = state.copyWith(sessionsExpanded: !state.sessionsExpanded);

  /// 「会话」标题行右边那颗 `+`：开一张**没有项目**的新会话。
  ///
  /// 跟 `New Session` 空态里点「不选择项目」同一条路：先把 hero 的项目 / 分区
  /// 清掉，再开一张还没开口的 Tab —— 真正的会话留到用户发出第一条消息时
  /// （`ensureActiveSession`）才建，落到 managed workspace 里。
  void startUnassignedSession() {
    deselectProject();
    addTab();
    // 新会话会落进「会话」那一组：收着的话建完看不见。
    if (!state.sessionsExpanded) {
      state = state.copyWith(sessionsExpanded: true);
    }
  }

  /// 点侧栏导航（`Tools`）：把整片工作区换成那一页；再点一次退回会话
  /// （和浮层一样，同一个入口点两下就是收起）。
  /// 进设置（默认落在「常规」）—— 用户菜单那颗 `Settings` 点这儿。
  ///
  /// 进设置**不动 `nav`**：退出来还是原来那一页。
  void openSettings([SettingsSection section = SettingsSection.general]) {
    state = state.copyWith(settingsSection: section);
  }

  void selectSettingsSection(SettingsSection section) {
    state = state.copyWith(settingsSection: section);
  }

  /// 侧栏底下那颗 `Back to app`。
  void closeSettings() {
    state = state.copyWith(clearSettings: true);
    _markVisibleSessionSeen();
  }

  void toggleNav(ShellNav nav) {
    final next = state.nav == nav ? null : nav;
    state = state.copyWith(
      nav: next,
      clearNav: next == null,
      clearPopup: true,
      clearDialog: true,
    );
    _markVisibleSessionSeen();
  }

  bool _current(int generation, DaemonConnection? connection) =>
      ref.mounted &&
      generation == _generation &&
      identical(connection, ref.read(daemonConnectionProvider));

  void _error(Object error) =>
      ref.read(toastProvider.notifier).show(error.toString(), isError: true);

  /// Serialize user writes so an older session.set reply cannot win a race.
  Future<bool> _write(
    Future<void> Function(ProjectRepository repository) action, {
    void Function()? onSuccess,
    void Function()? onFailure,
  }) {
    final connection = ref.read(daemonConnectionProvider);
    final generation = _generation;
    if (connection == null) {
      _error(DwoL10n.translate('尚未连接 daemon'));
      // 没连上 = 这次写根本没发生：本地已经乐观改过的状态要退回去。
      onFailure?.call();
      return Future.value(false);
    }
    final repository = ref.read(projectRepositoryProvider);
    final result = _writeTail.then((_) async {
      if (!_current(generation, connection)) return false;
      _writing++;
      _readSequence++;
      var succeeded = false;
      try {
        await action(repository);
        if (!_current(generation, connection)) return false;
        onSuccess?.call();
        succeeded = true;
      } catch (error) {
        onFailure?.call();
        if (_current(generation, connection)) _error(error);
      } finally {
        if (generation == _generation) {
          _writing--;
          // 写锁挡下的那一拍清单（见 [refresh]）：写队列空了现在补上。
          if (_writing == 0 && _refreshPending) {
            _refreshPending = false;
            _queueInventoryRefresh();
          }
        }
      }
      // Mutations update the local tree optimistically.  A delayed full
      // inventory refresh makes drag-and-drop feel like it was undone and
      // resets expanded/selected UI state, so reconciliation is event-driven.
      return succeeded;
    });
    // 某条写的回调抛异常不能把整条写队列毒死：后面的写还得能跑。
    _writeTail = result.then((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _mutate(
    String method,
    ProjectJson params, {
    bool closeDialog = false,
    void Function()? onSuccess,
    void Function()? onFailure,
  }) {
    // 记下这次是「哪一次弹层」发起的：回复回来时若不是同一个（用户已经关掉
    // 又开了别的），就别把后来那个顺手关掉。
    final dialogInstance = closeDialog ? state.dialogInstance : null;
    unawaited(
      _write(
        (repository) => repository.mutate(method, params),
        onSuccess: () {
          if (closeDialog && state.dialogInstance == dialogInstance) {
            state = state.copyWith(
              clearDialog: true,
              clearDialogSection: true,
              clearDialogProject: true,
            );
          }
          onSuccess?.call();
        },
        onFailure: onFailure,
      ),
    );
  }

  ShellProject? _sectionProject(String sectionId) => state.projects
      .where((p) => p.sections.any((s) => s.id == sectionId))
      .firstOrNull;

  // Cross-mixin contracts resolved by ShellController's mixin stack:
  Future<void> refresh();
  Future<void> _flushInventory();
  void _reconcileModelConfig(SessionModelDirectory directory);
  void _syncActiveConfig();
  ({String model, ShellReasoning reasoning})? _newSessionDefaults([
    SessionModelDirectory? directory,
  ]);
  void _rememberDraftConfig();
  ShellProject? get _selectedProject;
  ShellReasoning _resolveReasoningFor(
    SessionModelDirectory? directory,
    String model, {
    ShellReasoning? current,
    bool preferModelDefault = false,
    bool allowDaemonDefault = false,
  });
  ProjectJson _sanitizeSessionConfig(
    ProjectJson raw, {
    bool preferModelDefault = false,
  });
  Future<void> _loadBoardOrder();
  Future<void> _loadProjectOrder();
  Future<void> _loadPinnedSessions();
  Future<void> _syncRemotePrefs([Map<String, Object?>? snapshot]);
  void _rememberBoardOrder(List<String> sectionIds);
  void _rememberGroupOrder(String groupId, List<String> ids);
  void _persistProjectOrder();
  void _persistPinnedSessions();
  (List<ShellProject>, bool) _orderedProjects(List<ShellProject> projects);
  List<ShellProject> _orderProjects(List<ShellProject> projects);
  List<ShellWorkSession> _orderWorkSessions(List<ShellWorkSession> sessions);
  void _markVisibleSessionSeen();
  void _openTab({
    required String sessionId,
    required String title,
    required bool hasConversation,
    bool replaceNewSession = false,
  });
  void selectTab(String id);
  void addTab();
  void closeTab(String id);
  void deselectProject();
  void selectNewSessionProject(String name);
  void startSession({required String title});
  void openSession(ShellSession session);
  void _syncNewSessionSection();
  void closeDialog();
  Future<String?> ensureActiveSession({required String title});
  void createUnassignedSession();
  List<ShellSplitGroup> _pruneSplitGroups(
    List<ShellSplitGroup> groups,
    List<ShellTab> tabs,
  );
}

class ShellController extends _ShellControllerBase
    with
        _ShellPrefsMixin,
        _ShellInventoryMixin,
        _ShellTabsLayoutMixin,
        _WorkspaceMixin,
        _ShellBoardDragMixin,
        _ShellProjectOpsMixin,
        _ShellSessionOpsMixin {
  ShellController({super.fixtureMode});
}

final shellControllerProvider = NotifierProvider<ShellController, ShellState>(
  ShellController.new,
);
