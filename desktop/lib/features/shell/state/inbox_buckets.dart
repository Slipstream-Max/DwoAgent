/// Inbox 那一支的「分组」与「时间档」。
///
/// 侧栏的 Inbox 按收件箱的方式排：先分组（进行中 / 已完成 / 更久远），组内按
/// 时间倒序，每行右端挂一个相对时间标签。阈值只写在这一处，别散进渲染里 ——
/// 后端接上以后，喂进来的是 `SessionStatusSnapshot` 的 `active_turn_id` 与
/// `last_turn_finished_at_ms`：
///
/// | 距现在 | 标签 |
/// |---|---|
/// | < 3 min | `now` |
/// | < 15 min | `just now` |
/// | < 1 h | `23m` |
/// | < 24 h | `3h` |
/// | < 7 d | `1d` … `6d` |
/// | < 30 d | `1w` … `4w` |
/// | ≥ 30 d | `1mo` …，≥ 365 d → `1y` |
library;

import 'package:flutter/foundation.dart';

import '../../../l10n/dwo_l10n.dart';
import '../model/shell_models.dart';

/// `now` 的上界：3 分钟以内。
const Duration inboxNowWindow = Duration(minutes: 3);

/// `just now` 的上界：15 分钟以内。
const Duration inboxJustNowWindow = Duration(minutes: 15);

/// 超过这个岁数就落「更久远」。
const Duration inboxOlderThan = Duration(days: 30);

/// 一条会话在 Inbox 里落哪一组。
enum ShellInboxGroup { active, done, older }

/// 分组：还在跑（有 `active_turn_id`）→ 进行中；跑完过 → 已完成；
/// 从没跑过、或者完成时间超过 [inboxOlderThan] → 更久远。
ShellInboxGroup inboxGroupOf({required bool active, Duration? age}) {
  if (active) return ShellInboxGroup.active;
  if (age == null || age >= inboxOlderThan) return ShellInboxGroup.older;
  return ShellInboxGroup.done;
}

/// 相对时间标签。`age` 是「距现在多久」（后端给的是绝对毫秒，调用方算差）。
String inboxTimeLabel(Duration age) {
  final english = DwoL10n.current.isEnglish;
  if (age < inboxNowWindow) return english ? 'now' : '刚刚';
  if (age < inboxJustNowWindow) return english ? 'just now' : '刚刚';
  if (age < const Duration(hours: 1)) {
    return english ? '${age.inMinutes}m' : '${age.inMinutes} 分钟前';
  }
  if (age < const Duration(days: 1)) {
    return english ? '${age.inHours}h' : '${age.inHours} 小时前';
  }
  if (age < const Duration(days: 7)) {
    return english ? '${age.inDays}d' : '${age.inDays} 天前';
  }
  if (age < inboxOlderThan) {
    final weeks = age.inDays ~/ 7;
    return english ? '${weeks}w' : '$weeks 周前';
  }
  if (age < const Duration(days: 365)) {
    final months = age.inDays ~/ 30;
    return english ? '${months}mo' : '$months 个月前';
  }
  final years = age.inDays ~/ 365;
  return english ? '${years}y' : '$years 年前';
}

/// 组头文案。
String inboxGroupLabel(ShellInboxGroup group) => switch (group) {
  ShellInboxGroup.active => '进行中',
  ShellInboxGroup.done => '已完成',
  ShellInboxGroup.older => '更久远',
};

/// Inbox 列表里的一行：会话 + 右端那个时间标签。
@immutable
class ShellInboxRow {
  const ShellInboxRow({required this.session, required this.time});

  final ShellSession session;

  /// 相对时间标签；从没跑过的会话是空串（那一格不画）。
  final String time;
}

/// Inbox 里的一组（进行中 / 已完成 / 更久远）。
@immutable
class ShellInboxSection {
  const ShellInboxSection({required this.group, required this.rows});

  final ShellInboxGroup group;
  final List<ShellInboxRow> rows;

  String get label => inboxGroupLabel(group);
}

/// 把会话（含所有层级的子会话）摊平、分桶、组内按时间倒序，得到 Inbox 的三段。
///
/// 组序固定「进行中 → 已完成 → 更久远」，**空组不返回**；组内近的在前，从没跑过
/// （[ShellSession.finishedAgo] 为 null）的排最后。时间标签：跑过的按
/// [inboxTimeLabel]；**正在跑的写 `working`**；从没跑过的不给（没数可写）。
///
/// [hiddenIds] 里的会话本身不进 Inbox（子会话仍照常收进来）—— 侧栏把已置顶
/// 的会话挪到了顶部置顶区，收件箱的列表里不再重复出现。
List<ShellInboxSection> inboxSections(
  Iterable<ShellSession> sessions, {
  Set<String> hiddenIds = const {},
  bool mobile = false,
}) {
  final flat = <ShellSession>[];
  void walk(Iterable<ShellSession> items) {
    for (final item in items) {
      if (hiddenIds.contains(item.id)) {
        // 置顶的会话本身不重复进 Inbox，但它的子会话还在。
        walk(item.children);
        continue;
      }
      flat.add(item);
      walk(item.children);
    }
  }

  walk(sessions);

  final sections = <ShellInboxSection>[];
  for (final group in ShellInboxGroup.values) {
    final bucket = [
      for (final session in flat)
        if ((mobile
                ? session.running
                      ? ShellInboxGroup.active
                      : session.finishedAgo != null
                      ? ShellInboxGroup.done
                      : null
                : inboxGroupOf(
                    active: session.running,
                    age: session.finishedAgo,
                  )) ==
            group)
          session,
    ]..sort((a, b) => _recency(a).compareTo(_recency(b)));
    if (mobile && group == ShellInboxGroup.older) continue;
    if (bucket.isEmpty) continue;
    sections.add(
      ShellInboxSection(
        group: group,
        rows: [
          for (final session in bucket)
            ShellInboxRow(session: session, time: _timeOf(session)),
        ],
      ),
    );
  }
  return sections;
}

/// 近的在前；从没跑过的当无穷远（排最后）。
Duration _recency(ShellSession session) =>
    session.finishedAgo ?? const Duration(days: 36500);

String _timeOf(ShellSession session) {
  // 正在跑的写「工作中」/ `working` —— 那一格不空着（旁边还有颗转圈）。
  if (session.running) {
    return DwoL10n.translate(session.compacting ? '正在压缩上下文' : '工作中');
  }
  final age = session.finishedAgo;
  return age == null ? '' : inboxTimeLabel(age);
}
