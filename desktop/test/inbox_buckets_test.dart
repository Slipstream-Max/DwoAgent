import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/features/shell/data/project_repository.dart';
import 'package:dwo_desktop/features/shell/state/inbox_buckets.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';

void main() {
  test('时间档：阈值一个个钉住', () {
    expect(inboxTimeLabel(Duration.zero), '刚刚');
    expect(inboxTimeLabel(const Duration(minutes: 2, seconds: 59)), '刚刚');
    // 3min 整开始也还是「刚刚」
    expect(inboxTimeLabel(const Duration(minutes: 3)), '刚刚');
    expect(inboxTimeLabel(const Duration(minutes: 14, seconds: 59)), '刚刚');
    expect(inboxTimeLabel(const Duration(minutes: 15)), '15 分钟前');
    expect(inboxTimeLabel(const Duration(minutes: 59)), '59 分钟前');
    expect(inboxTimeLabel(const Duration(hours: 1)), '1 小时前');
    expect(inboxTimeLabel(const Duration(hours: 23)), '23 小时前');
    expect(inboxTimeLabel(const Duration(days: 1)), '1 天前');
    expect(inboxTimeLabel(const Duration(days: 6, hours: 23)), '6 天前');
    expect(inboxTimeLabel(const Duration(days: 7)), '1 周前');
    expect(inboxTimeLabel(const Duration(days: 29)), '4 周前');
    expect(inboxTimeLabel(const Duration(days: 30)), '1 个月前');
    expect(inboxTimeLabel(const Duration(days: 364)), '12 个月前');
    expect(inboxTimeLabel(const Duration(days: 365)), '1 年前');
    expect(inboxTimeLabel(const Duration(days: 800)), '2 年前');
  });

  test('英文时间档保持短标签', () {
    final previous = DwoL10n.active;
    DwoL10n.active = DwoLanguage.en;
    addTearDown(() => DwoL10n.active = previous);

    expect(inboxTimeLabel(Duration.zero), 'now');
    expect(inboxTimeLabel(const Duration(minutes: 3)), 'just now');
    expect(inboxTimeLabel(const Duration(minutes: 15)), '15m');
    expect(inboxTimeLabel(const Duration(hours: 1)), '1h');
    expect(inboxTimeLabel(const Duration(days: 1)), '1d');
    expect(inboxTimeLabel(const Duration(days: 7)), '1w');
    expect(inboxTimeLabel(const Duration(days: 30)), '1mo');
    expect(inboxTimeLabel(const Duration(days: 365)), '1y');
  });

  test('分组：进行中 / 已完成 / 更久远', () {
    // 还在跑的一律进行中，哪怕它上次完成是很久以前。
    expect(
      inboxGroupOf(active: true, age: Duration.zero),
      ShellInboxGroup.active,
    );
    expect(
      inboxGroupOf(active: true, age: const Duration(days: 90)),
      ShellInboxGroup.active,
    );
    expect(
      inboxGroupOf(active: false, age: const Duration(days: 29)),
      ShellInboxGroup.done,
    );
    // 30 天整开始算更久远；从没跑过（age 为空）也是更久远。
    expect(
      inboxGroupOf(active: false, age: const Duration(days: 30)),
      ShellInboxGroup.older,
    );
    expect(inboxGroupOf(active: false, age: null), ShellInboxGroup.older);
  });

  test('组头文案', () {
    expect(inboxGroupLabel(ShellInboxGroup.active), '进行中');
    expect(inboxGroupLabel(ShellInboxGroup.done), '已完成');
    expect(inboxGroupLabel(ShellInboxGroup.older), '更久远');
  });

  test('手机收件箱仅显示进行中与已完成', () {
    final sessions = [
      const ShellSession(id: 'active', title: 'active', running: true),
      const ShellSession(
        id: 'recent',
        title: 'recent',
        finishedAgo: Duration(minutes: 8),
      ),
      const ShellSession(id: 'never', title: 'never'),
      const ShellSession(
        id: 'old',
        title: 'old',
        finishedAgo: Duration(days: 45),
      ),
    ];

    final sections = inboxSections(sessions, mobile: true);
    expect(sections.map((section) => section.group), [
      ShellInboxGroup.active,
      ShellInboxGroup.done,
    ]);
    expect(sections.first.rows.map((row) => row.session.id), ['active']);
    expect(sections.last.rows.map((row) => row.session.id), ['recent', 'old']);
  });

  test('摊平 + 分桶 + 组内倒序（拿 mock 数据整条量一遍）', () {
    final sections = inboxSections([
      for (final project in shellProjects)
        for (final section in project.sections) ...section.sessions,
    ]);

    // 三段都在，顺序固定。
    expect(sections.map((s) => s.group), [
      ShellInboxGroup.active,
      ShellInboxGroup.done,
      ShellInboxGroup.older,
    ]);
    expect(sections.map((s) => s.label), ['进行中', '已完成', '更久远']);

    String titlesOf(int index) =>
        sections[index].rows.map((r) => r.session.title).join(' | ');
    String timesOf(int index) =>
        sections[index].rows.map((r) => r.time).join(' | ');

    // 在进行中的是那条 running（子会话有完成时间也照样按父会话说）。
    expect(titlesOf(0), 'Implement desktop shell');
    // 正在跑的写「工作中」（不是拿 finishedAgo 算出来的时间）。
    expect(timesOf(0), '工作中');

    // 已完成：近的在前（8m → 45m → 5h → 2d → 9d → 26d），标签跟着档位走。
    expect(
      titlesOf(1),
      'Prototype design review | Verify board interactions | '
      'Audit sidebar actions | Connect RPC transport | '
      'Wire tools & tasks | Channels 绑定流程',
    );
    expect(timesOf(1), '刚刚 | 45 分钟前 | 5 小时前 | 2 天前 | 1 周前 | 3 周前');

    // 更久远：≥ 30 天的按时间排，从没跑过的（null）排最后、不给时间标签。
    expect(titlesOf(2), 'Settings 页面骨架 | Shell 壳层与浮层 | 登录 / 连接配置 | 主题双色板');
    expect(timesOf(2), '1 个月前 | 4 个月前 | 1 年前 | ');
  });

  test('收件箱首次加载时区分压缩和普通工作中的话题', () {
    final session = ProjectSession.fromList({
      'sessionId': 's',
      'title': 'session',
      'status': 'compacting',
      'policy': 'full_access',
    });
    for (final item in [session.toShell(), session.toWork().toShell()]) {
      final bucket = inboxSections([item]).single;
      expect(bucket.group, ShellInboxGroup.active);
      expect(bucket.rows.single.time, '正在压缩上下文');
      final resumed = item.copyWith(compacting: false);
      expect(inboxSections([resumed]).single.rows.single.time, '工作中');
    }
  });

  test('列表只带 updatedAt：年龄按最后活动时间算，掉不进更久远', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final session = ProjectSession.fromList({
      'sessionId': 'w-121',
      'title': '121',
      'status': 'idle',
      'policy': 'full_access',
      'updatedAt': now - const Duration(hours: 5).inMilliseconds,
    });
    expect(session.finishedAgo, isNotNull);
    expect(session.finishedAgo!.inHours, 5);
    expect(
      inboxGroupOf(active: session.running, age: session.finishedAgo),
      ShellInboxGroup.done,
    );
    expect(inboxTimeLabel(session.finishedAgo!), '5 小时前');
  });

  test('置顶的会话不进 Inbox，子会话仍留在里面', () {
    final sections = inboxSections(
      [
        for (final project in shellProjects)
          for (final section in project.sections) ...section.sessions,
      ],
      hiddenIds: {'s-implement'},
    );
    final titles = [
      for (final section in sections)
        for (final row in section.rows) row.session.title,
    ];

    // 置顶的父会话本身藏掉。
    expect(titles, isNot(contains('Implement desktop shell')));
    // 子会话是另一条会话，还留在 Inbox 里。
    expect(titles, contains('Verify board interactions'));
    // 没置顶的照常留在里面。
    expect(titles, contains('Audit sidebar actions'));
  });

  test('lastTurnFinishedAtMs 优先于 updatedAt', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final session = ProjectSession.fromList({
      'sessionId': 's-old',
      'title': '很久没跑',
      'status': 'idle',
      'policy': 'full_access',
      'lastTurnFinishedAtMs': now - const Duration(days: 40).inMilliseconds,
      'updatedAt': now,
    });
    expect(session.finishedAgo! > const Duration(days: 30), isTrue);
    expect(
      inboxGroupOf(active: false, age: session.finishedAgo),
      ShellInboxGroup.older,
    );
  });
}
