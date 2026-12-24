import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../model/chat_models.dart';
import '../model/shell_models.dart';
import '../model/workspace.dart';
import 'shell_controller.dart';
import 'chat_runtime.dart';
import '../data/chat_presenter.dart';

/// 会话的对话内容（`Chat Body` 的数据源）。
///
/// 生产会话从 ACP v2 的 session timeline 呈现；这个 provider 只在显式
/// 界面 fixture 中提供设计稿示例对话。
///
/// 用户在输入条上发出来的话也挂在这儿（[ChatConversation.append]）—— 就是
/// `Chat Body` 里最后那个用户气泡。
class ChatConversation extends Notifier<List<ShellChatTurn>> {
  ChatConversation({this.initial});

  /// 单测 / 黄金图要喂一段自己的对话时用（`chatConversationProvider.overrideWith`）。
  final List<ShellChatTurn>? initial;

  @override
  List<ShellChatTurn> build() => initial ?? const [];

  void append(ShellChatTurn turn) => state = [...state, turn];
}

final chatConversationProvider =
    NotifierProvider<ChatConversation, List<ShellChatTurn>>(
      ChatConversation.new,
    );

/// 标题栏与聊天区不在同一棵窗格子树里。按标签传递查找请求，
/// 重复触发也能重新聚焦，切回标签时不重放上次请求。
final chatFindRequestsProvider = NotifierProvider.autoDispose
    .family<ChatFindRequests, int, String?>((_) => ChatFindRequests());

class ChatFindRequests extends Notifier<int> {
  @override
  int build() => 0;

  void open() => state++;
}

// A timeline belongs to the originating session even if another conversation
// has focus. Repeated jumps to the same message must also be delivered.
final chatTurnRequestsProvider = NotifierProvider.autoDispose
    .family<ChatTurnRequests, (int, String), String>((_) => ChatTurnRequests());

class ChatTurnRequests extends Notifier<(int, String)> {
  @override
  (int, String) build() => (0, '');

  void jump(String id) => state = (state.$1 + 1, id);
}

/// 工作区当前该显示什么：**会话 Tab 且已经有对话**时才返回内容，
/// 其余（还没开口的会话 / 新建会话 / 看板）返回 null —— 那边出的是空态。
///
/// 「有没有对话」看的是 Tab 上带的 [ShellTab.hasConversation]。
final _unloadedTurns = Expando<ShellChatTurn>('unloaded turn slots');

final chatForSessionProvider = Provider.autoDispose
    .family<List<ShellChatTurn>?, String>((ref, sessionId) {
      final session = ref.watch(acpSessionProvider(sessionId));
      if (session == null) return null;
      final (history, spine, order) = ref.watch(
        chatRuntimeProvider.select(
          (runtime) => (
            runtime.historyTurns[session.sessionId],
            runtime.spineTurns[session.sessionId],
            runtime.turnIndex[session.sessionId] ??
                const <ShellChatTurnIndexItem>[],
          ),
        ),
      );
      final turns = presentConversation(
        session,
        onPermission: (request, allow) =>
            ref.read(chatRuntimeProvider.notifier).permission(request, allow),
      );
      final byId = <String, ShellChatTurn>{
        ...?spine,
        ...?history,
        for (final turn in turns)
          if (turn.id != null) turn.id!: turn,
      };
      if (order.isEmpty) return turns;
      final absorbedIds = <String>{
        for (final turn in turns) ...turn.mergedTurnIds,
        if (history != null)
          for (final turn in history.values) ...turn.mergedTurnIds,
        if (spine != null)
          for (final turn in spine.values) ...turn.mergedTurnIds,
      };
      // 索引（`order`）给的是**全部**轮次的先后（含还没翻页加载的老轮次），
      // 而 `turns` 是这次真呈现出来的那些。拿**呈现顺序**当骨架：走到某一轮时，
      // 把它前面那些「索引里有、但没呈现」的轮次按索引顺序补成占位，再放这一轮。
      final position = <String, int>{
        for (var i = 0; i < order.length; i++) order[i].id: i,
      };
      final ordered = <ShellChatTurn>[];
      var next = 0;
      void appendBefore(int stop, {bool placeholders = true}) {
        while (next < stop) {
          final item = order[next];
          final loaded = byId[item.id];
          if (!absorbedIds.contains(item.id) &&
              (loaded != null ||
                  (placeholders && (next == 0 || item.userPreview != null)))) {
            ordered.add(
              loaded ??
                  (_unloadedTurns[item] ??= ShellChatTurn(
                    id: item.id,
                    loaded: false,
                  )),
            );
          }
          next++;
        }
      }

      for (final turn in turns) {
        final at = turn.id == null ? null : position[turn.id];
        if (at == null) {
          ordered.add(turn);
        } else {
          appendBefore(at);
          ordered.add(turn);
          var maxAt = at;
          for (final mergedId in turn.mergedTurnIds) {
            final mergedAt = position[mergedId];
            if (mergedAt != null && mergedAt > maxAt) maxAt = mergedAt;
          }
          if (maxAt >= next) next = maxAt + 1;
        }
      }
      // 订阅快照之后读取的 spine 可能已经包含更新的一轮，直接显示已加载的
      // 内容。实时尾部只有索引时不造历史占位，避免在新气泡下显示加载框。
      appendBefore(order.length, placeholders: next == 0);
      return mergeContinuationTurns(ordered);
    });

List<ShellChatTurn>? _chatFor(Ref ref, ShellTab tab) {
  if (tab.kind != ShellTabKind.session &&
      tab.target?.page != WorkspacePage.agent) {
    return null;
  }
  final sessionId = tab.sessionId;
  if (sessionId != null) {
    final conversation = ref.watch(chatForSessionProvider(sessionId));
    if (conversation != null || tab.target?.page == WorkspacePage.agent) {
      return conversation;
    }
  }
  final fixture = ref.watch(chatConversationProvider);
  return tab.hasConversation ? fixture : null;
}

/// 与正文最终呈现保持 1:1 的左侧索引。
///
/// 合并、跳过和占位只在 [chatForSessionProvider] 里决定一次。这里不能再按
/// `userPreview` 或另一组 `mergedTurnIds` 独立过滤，否则点击目标和高亮会错位。
final effectiveTurnIndexProvider = Provider.autoDispose
    .family<List<ShellChatTurnIndexItem>, String?>((ref, sessionId) {
      if (sessionId == null) return const [];
      final raw = ref.watch(
        chatRuntimeProvider.select(
          (runtime) =>
              runtime.turnIndex[sessionId] ?? const <ShellChatTurnIndexItem>[],
        ),
      );
      final conversation = ref.watch(chatForSessionProvider(sessionId));
      if (conversation == null) return const [];
      final rawById = {for (final item in raw) item.id: item};
      final seen = <String>{};
      final effective = <ShellChatTurnIndexItem>[];
      for (final turn in conversation) {
        final id = turn.id;
        if (id == null || !seen.add(id)) continue;
        final item = rawById[id];
        effective.add(
          ShellChatTurnIndexItem(
            id: id,
            startedAtMs: item?.startedAtMs ?? 0,
            userPreview: item?.userPreview ?? turn.question,
            answerPreview: item?.answerPreview,
          ),
        );
      }
      return effective;
    });

final activeChatProvider = Provider.autoDispose<List<ShellChatTurn>?>((ref) {
  final tab = ref.watch(
    shellControllerProvider.select((state) => state.activeTab),
  );
  return tab == null ? null : _chatFor(ref, tab);
});

/// 分屏窗格按 Tab 取对话；每个窗格只跟自己那条会话。
final chatForTabProvider = Provider.autoDispose
    .family<List<ShellChatTurn>?, String>((ref, tabId) {
      final tab = ref.watch(
        shellControllerProvider.select(
          (state) => state.tabs.where((tab) => tab.id == tabId).firstOrNull,
        ),
      );
      return tab == null ? null : _chatFor(ref, tab);
    });
