import 'package:flutter/foundation.dart';

import '../../../l10n/dwo_l10n.dart';
import '../../shell/model/shell_models.dart';

/// 项目看板页里那几屏用到的数据。
///
/// 项目 / 分区 / 会话那棵树在壳层（`ShellProject` / `shellProjects`）—— 看板页
/// 读的就是**同一份**，不另起一套（侧栏看见的和看板上看见的永远是同一条会话）。
/// 这里放的是只有这一页才有的 `规则` 正文。

/// 会话视图那两颗筛子里的「不过滤」档。
const boardAllSections = '全部分区';
const boardAllStatus = '全部状态';

/// 状态那颗粒子的三档（稿子的卡片上只有「运行中 / 已完成」两种标签）。
const boardStatusOptions = <String>[boardAllStatus, '运行中', '已完成'];

/// 会话视图里的一行：一条会话 + 它在哪棵树上的位置。
@immutable
class BoardSessionRow {
  const BoardSessionRow({
    required this.session,
    required this.section,
    required this.parent,
  });

  final ShellSession session;

  /// 它挂在哪个分区下（那颗筛子按它过滤）。
  final ShellSection section;

  /// 父会话 —— 子会话才有（行下面那句的前缀用它，跟稿子一样）。
  final ShellSession? parent;

  bool get running => session.running;

  /// 右边那颗状态：跑着是 `运行中`，其余（跑完的 / 从没跑过的）落 `已完成`
  /// —— 稿子这两屏只画了这两档。
  String get statusLabel => running ? '运行中' : '已完成';

  /// 行下面那句 `看板分区染色与拖拽 · 昨天 18:40`：**父会话**（顶层会话就是
  /// 自己）· 时间；从没跑过的没有时间，只留前面那段。
  String get description {
    final prefix = parent?.title ?? session.title;
    final age = session.finishedAgo;
    return age == null ? prefix : '$prefix · ${boardTimeLabel(age)}';
  }
}

/// 项目里那棵会话树摊成的一行行。
///
/// 顺序 = 分区顺序 → 分区里的会话顺序，子会话紧跟在父会话后面；**收起
/// （`boardExpanded == false`）的父会话，整棵子树不进列表** —— 和侧栏
/// `_CollapseBox` 一个口径：看不见的东西不该在这儿，也不该被 `find.text` 找着。
/// 展开 / 收起走的是看板自己那颗开关（`ShellController.toggleBoardSession`）：
/// 这里动**不用带动侧栏那棵树**，两边互不相干。
List<BoardSessionRow> boardSessionRows(ShellProject project) {
  final rows = <BoardSessionRow>[];

  void walk(
    ShellSection section,
    List<ShellSession> sessions,
    ShellSession? parent,
  ) {
    for (final session in sessions) {
      rows.add(
        BoardSessionRow(session: session, section: section, parent: parent),
      );
      if (session.boardExpanded) walk(section, session.children, session);
    }
  }

  for (final section in project.sections) {
    walk(section, section.sessions, null);
  }
  return rows;
}

/// 会话行下面那句里的时间。
///
/// 稿子写的是绝对时间（`今天 11:02` / `昨天 18:40` / `09-08 15:10`）；绝对时间
/// 得看表，黄金图会随日历漂 —— `ShellSession.finishedAgo` 存的就是**相对值**
/// （见那个字段的注释，侧栏 Inbox 也是这个路子），所以这里落回相对时间。
/// 文案用中文：它跟 Inbox 那颗独立的时间标签不一样，是要读进句子里去的。
String boardTimeLabel(Duration age) => DwoL10n.current.boardTimeLabel(age);
