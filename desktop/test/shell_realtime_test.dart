import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/new_session_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_gui_host.dart' show FakeGuiHost, eventually, guiTestTokens;

/// 侧栏那棵树里找一条会话（含子会话）。
ShellSession? sidebarSession(ShellState state, String id) {
  ShellSession? found;
  void walk(List<ShellSession> sessions) {
    for (final session in sessions) {
      if (found != null) return;
      if (session.id == id) {
        found = session;
        return;
      }
      walk(session.children);
    }
  }

  for (final project in state.projects) {
    for (final section in project.sections) {
      walk(section.sessions);
    }
  }
  return found;
}

/// 一个带分区的项目 + 每拍清单都带上标题 / 状态 —— 模拟真后端的字段。
void seedProject(FakeGuiHost host) {
  host.projectList = (_) => [
    {
      'id': 'p1',
      'name': '测试项目',
      'pwd': '/tmp/p1',
      'sections': [
        {'id': 'sec1', 'name': '看板分区', 'color': '#6B7280', 'order': 0},
      ],
      'sessionAssignments': [
        for (final id in host.sessions.keys)
          if (id == 's1' || id == 's2' || id.startsWith('created-'))
            {'sessionId': id, 'sectionId': 'sec1'},
      ],
    },
  ];
  host.sessionList = (_) => {
    'sessions': [
      for (final id in host.sessions.keys)
        {
          'sessionId': id,
          'title': (host.sessions[id]!['info'] as Map)['title'],
          'status': host.phases[id],
          'policy': 'full_access',
          'cwd': (host.sessions[id]!['info'] as Map)['cwd'],
        },
    ],
    'nextCursor': null,
  };
}

Future<ProviderContainer> boot(FakeGuiHost host) async {
  final container = ProviderContainer();
  // 跟挂着的 GUI 一样：运行时别被 Riverpod 暂停。
  container.listen(chatRuntimeProvider, (_, _) {});
  container.listen(composerProvider, (_, _) {});
  await container
      .read(daemonControllerProvider.notifier)
      .connect(host.profile(), guiTestTokens);
  await eventually(
    () => container.read(chatRuntimeProvider).connected,
    'ACP connected',
  );
  await container.read(shellControllerProvider.notifier).refresh();
  return container;
}

Future<void> shutdown(FakeGuiHost host, ProviderContainer container) async {
  await container.read(daemonControllerProvider.notifier).disconnect();
  container.dispose();
  await host.stop();
}

void main() {
  test('新建会话创建后立刻落到侧栏，不等下一次轮询', () async {
    final host = FakeGuiHost()..addSession('s1');
    await host.start();
    seedProject(host);
    // 创建成功后立即显示。
    final container = await boot(host);
    addTearDown(() => shutdown(host, container));

    container.read(newSessionProjectProvider.notifier).select('测试项目');
    container
        .read(shellControllerProvider.notifier)
        .startSession(title: 'first question');
    await eventually(
      () =>
          sidebarSession(
            container.read(shellControllerProvider),
            'created-1',
          ) !=
          null,
      '刚建的会话立刻出现在侧栏',
      timeout: const Duration(seconds: 4),
    );
  });

  test('会话变更事件把外部变化收敛进侧栏', () async {
    final host = FakeGuiHost()..addSession('s1', phase: 'running');
    await host.start();
    seedProject(host);
    final container = await boot(host);
    addTearDown(() => shutdown(host, container));

    expect(
      sidebarSession(container.read(shellControllerProvider), 's1')?.running,
      isTrue,
    );

    // 渠道、规划任务和其他客户端统一发布会话变更事件。
    host.addSession('s2', phase: 'running');
    host.phases['s1'] = 'idle';
    (host.sessions['s1']!['info'] as Map)['title'] = '事件更新的标题';
    host.event(++host.cursor, name: 'session.changed');

    await eventually(
      () =>
          sidebarSession(container.read(shellControllerProvider), 's2') != null,
      '新会话被事件收敛进侧栏',
    );
    await eventually(
      () =>
          sidebarSession(
            container.read(shellControllerProvider),
            's1',
          )?.running ==
          false,
      '跑完的会话状态跟着更新',
    );
    await eventually(
      () =>
          sidebarSession(
            container.read(shellControllerProvider),
            's1',
          )?.title ==
          '事件更新的标题',
      '生成后的标题跟着更新',
    );
  });

  test('未分类会话：会话变更事件把「跑没跑」收敛进 Work 那一行', () async {
    final host = FakeGuiHost()..addSession('w1');
    await host.start();
    seedProject(host);
    final container = await boot(host);
    addTearDown(() => shutdown(host, container));

    ShellWorkSession workRow() => container
        .read(shellControllerProvider)
        .workSessions
        .singleWhere((item) => item.id == 'w1');

    // `w1` 没有 assignment → Work 范围那一行；初始就是跑着的。
    expect(workRow().running, isTrue);

    host.phases['w1'] = 'idle';
    host.event(++host.cursor, name: 'session.changed');
    await eventually(() => workRow().running == false, '跑完的未分类会话状态跟着更新');
  });

  test('会话清单的工具审批状态收敛进侧栏和 Work，并且只变审批也会刷新', () async {
    final host = FakeGuiHost()
      ..addSession('s1', phase: 'waiting_permission')
      ..addSession('w1', phase: 'waiting_permission');
    await host.start();
    seedProject(host);
    final container = await boot(host);
    addTearDown(() => shutdown(host, container));

    ShellWorkSession workRow() => container
        .read(shellControllerProvider)
        .workSessions
        .singleWhere((item) => item.id == 'w1');

    expect(
      sidebarSession(
        container.read(shellControllerProvider),
        's1',
      )?.waitingPermission,
      isTrue,
    );
    expect(workRow().waitingPermission, isTrue);

    // 审批处理完、回合继续跑：running 不变，只有 waiting_permission 消失。
    // 清单指纹必须盖住这个字段，否则这一拍会被当成“没变化”跳过。
    host.phases['s1'] = 'running';
    host.phases['w1'] = 'running';
    host.event(++host.cursor, name: 'session.changed');

    await eventually(
      () =>
          sidebarSession(
            container.read(shellControllerProvider),
            's1',
          )?.waitingPermission ==
          false,
      '侧栏的工具审批状态熄灭',
    );
    await eventually(
      () => workRow().waitingPermission == false,
      'Work 那行的工具审批状态熄灭',
    );
    expect(
      sidebarSession(container.read(shellControllerProvider), 's1')?.running,
      isTrue,
    );
  });

  test('未分类会话：ACP 一手推送把 running 即时落到 Work 那一行', () async {
    final host = FakeGuiHost()..addSession('w1', phase: 'idle');
    await host.start();
    seedProject(host);
    // 验证当前打开会话的 ACP 实时路径。
    final container = await boot(host);
    addTearDown(() => shutdown(host, container));

    ShellWorkSession workRow() => container
        .read(shellControllerProvider)
        .workSessions
        .singleWhere((item) => item.id == 'w1');

    container.read(shellControllerProvider.notifier).openSessionById('w1');
    await container.read(chatRuntimeProvider.notifier).ensureLoaded('w1');
    expect(workRow().running, isFalse);

    host.update('w1', {'sessionUpdate': 'state_update', 'state': 'running'});
    await eventually(() => workRow().running, 'ACP 推的 running 即时落到 Work 那一行');

    host.update('w1', {'sessionUpdate': 'state_update', 'state': 'idle'});
    await eventually(() => !workRow().running, '跑完的瞬间状态熄灭');
  });

  test('开着的会话：ACP 一手推送把标题和运行状态即时改掉', () async {
    final host = FakeGuiHost()..addSession('s1', phase: 'running');
    await host.start();
    seedProject(host);
    // 验证当前打开会话的 ACP 实时路径。
    final container = await boot(host);
    addTearDown(() => shutdown(host, container));

    container.read(shellControllerProvider.notifier).openSessionById('s1');
    await container.read(chatRuntimeProvider.notifier).ensureLoaded('s1');

    host.update('s1', {
      'sessionUpdate': 'session_info_update',
      'title': '生成后的标题',
    });
    await eventually(
      () =>
          sidebarSession(
            container.read(shellControllerProvider),
            's1',
          )?.title ==
          '生成后的标题',
      '标题即时落到侧栏',
    );
    expect(
      container
          .read(shellControllerProvider)
          .tabs
          .where((tab) => tab.sessionId == 's1')
          .single
          .title,
      '生成后的标题',
      reason: '标签也一起改',
    );

    host.update('s1', {'sessionUpdate': 'state_update', 'state': 'idle'});
    await eventually(
      () =>
          sidebarSession(
            container.read(shellControllerProvider),
            's1',
          )?.running ==
          false,
      '跑完的瞬间状态熄灭',
    );
  });

  test('打开一条跑完的会话：重放的历史 turn_started 不会让它闪进「进行中」', () async {
    final host = FakeGuiHost()..addSession('s1', phase: 'idle');
    await host.start();
    seedProject(host);
    // 真 Host 重放 transcript 时会把历史里的 `turn_started` 推成一帧
    // `state=running`，最后才推真实状态 —— 这里照那个顺序排一遍。
    host.histories['s1'] = [
      {'sessionUpdate': 'state_update', 'state': 'running'},
      ...host.histories['s1']!,
      {'sessionUpdate': 'state_update', 'state': 'idle'},
    ];
    final container = await boot(host);
    addTearDown(() => shutdown(host, container));

    final flips = <bool>[];
    container.listen(shellControllerProvider, (_, _) {
      final session = sidebarSession(
        container.read(shellControllerProvider),
        's1',
      );
      if (session != null) flips.add(session.running);
    });

    container.read(shellControllerProvider.notifier).openSessionById('s1');
    await container.read(chatRuntimeProvider.notifier).ensureLoaded('s1');
    // 让重放的那些帧都落完。
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(flips, isNot(contains(true)), reason: '跑完的会话不该先闪成「进行中」再挪回「已完成」');
    expect(
      sidebarSession(container.read(shellControllerProvider), 's1')?.running,
      isFalse,
    );
  });
}
