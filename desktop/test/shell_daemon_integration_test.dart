import 'dart:async';

import 'package:dwo_desktop/app_shell/toast.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/daemon/daemon_settings.dart';
import 'package:dwo_desktop/features/shell/state/model_directory.dart';
import 'package:dwo_desktop/features/shell/state/model_options.dart';
import 'package:dwo_desktop/features/shell/data/project_repository.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/new_session_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/storage_providers.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_daemon_transport.dart';
void main() {
  late ProviderContainer container;
  late MemoryTransport transport;
  late ShellController controller;
  ShellState state() => container.read(shellControllerProvider);
  ShellSession root() => state().projects.first.sections.first.sessions.first;

  setUp(() async {
    transport = MemoryTransport();
    container = ProviderContainer(
      overrides: [
        daemonConnectionProvider.overrideWith((ref) => ref.watch(linkProvider)),
      ],
    );
    container.read(linkProvider.notifier).set(connection(transport));
    container.listen(shellControllerProvider, (_, _) {});
    controller = container.read(shellControllerProvider.notifier);
    await drain();
  });
  tearDown(() => container.dispose());

  test('channel 能力：v4 统一命名空间下的渠道方法逐字匹配能力表', () {
    final conn = connection(
      transport,
      methods: const [
        'channel.list',
        'channel.get',
        'channel.set',
        'channel.bind.begin',
        'channel.bind.poll',
        'channel.bind.cancel',
        'channel.account.set',
        'channel.account.del',
        'channel.send',
      ],
    );

    expect(conn.supports('channel.list'), isTrue);
    expect(conn.supports('channel.get'), isTrue);
    expect(conn.supports('channel.set'), isTrue);
    expect(conn.supports('channel.bind.begin'), isTrue);
    expect(conn.supports('channel.bind.poll'), isTrue);
    expect(conn.supports('channel.account.del'), isTrue);
    // 没登记的旧模板写法不算数。
    expect(conn.supports('channel.weixin.begin'), isFalse);
    expect(conn.supports('channel.<kind>.status'), isFalse);
  });

  test(
    'real pagination, assignment/parent tree and unassigned Work inventory',
    () {
      expect(state().projects.single.name, 'Project');
      expect(root().id, 'root');
      expect(root().children.single.id, 'child');
      expect(root().hasConversation, isTrue);
      expect(state().workSessions.single.id, 'work');
      expect(state().workSessions.single.workspace, '/repo');
      expect(transport.named('session.list').length, 2);
      controller.openSessionById('work');
      expect(state().activeTab?.sessionId, 'work');
    },
  );

  test(
    'default disconnected state is empty; fixtures require explicit opt-in',
    () {
      final empty = ProviderContainer();
      addTearDown(empty.dispose);
      expect(empty.read(shellControllerProvider).projects, isEmpty);
      expect(empty.read(newSessionProjectProvider), isEmpty);
      final fixture = ProviderContainer(
        overrides: [
          shellControllerProvider.overrideWith(
            () => ShellController(fixtureMode: true),
          ),
          newSessionProjectProvider.overrideWith(
            () => NewSessionProject(initialName: 'dwoagent'),
          ),
        ],
      );
      addTearDown(fixture.dispose);
      final mock = fixture.read(shellControllerProvider.notifier);
      mock.renameProject('dwoagent', 'Renamed fixture');
      expect(
        fixture.read(shellControllerProvider).projects.first.name,
        'Renamed fixture',
      );
      mock.moveSession(sessionId: 's-implement', sectionId: 'sec-review');
      expect(
        fixture
            .read(shellControllerProvider)
            .projects
            .first
            .sections[1]
            .sessions
            .last
            .children,
        isNotEmpty,
      );
    },
  );

  test(
    'fresh conversation adopts the daemon default model and reasoning',
    () async {
      // 还没挂会话、也没挑过任何东西：壳层已经把 daemon 的默认读进来了
      //（`model.available` 的 `default` 段）—— 药丸和首条消息都以它为准。
      expect(state().model, 'mock/default-model');
      expect(state().reasoning.name, 'low');

      controller.addTab();
      final id = await controller.ensureActiveSession(title: 'Fresh');
      expect(id, 'created-1', reason: container.read(toastProvider)?.text);
      final params = transport.named('session.set').single['params'] as Map;
      expect(params['model'], 'mock/default-model');
      // 关键回归：别再发模型不认识的 `off`（deepseek 上就是这么被拒的）。
      expect(params['reasoning'], 'low');
    },
  );

  test(
    'new tab starts from the daemon default model, not the previous session’s',
    () async {
      // 先开一条会话（`provider/model` · high）：打开会话会把它的配置读进壳层。
      controller.openSessionById('root');
      await drain();
      expect(state().model, 'provider/model');
      expect(state().reasoning.name, 'high');

      // 再点 `+`：新会话用 daemon 默认（`mock/default-model` · low），
      // 不能跟着上一条会话走 —— 不然设置里挑的默认模型形同虚设。
      controller.addTab();
      expect(state().model, 'mock/default-model');
      expect(state().reasoning.name, 'low');

      final id = await controller.ensureActiveSession(title: 'Fresh');
      expect(id, 'created-1', reason: container.read(toastProvider)?.text);
      final params = transport.named('session.set').single['params'] as Map;
      expect(params['model'], 'mock/default-model');
      expect(params['reasoning'], 'low');
    },
  );

  test('empty default picks a visible model; a manual choice is sent on creation', () async {
    transport.defaultSelection = null;
    container.read(linkProvider.notifier).set(connection(transport, sessionAddConfig: true));
    await drain();
    final directory = await container.read(sessionModelDirectoryProvider.future);
    expect(directory.defaultModel, 'mock/default-model');
    expect(state().model, directory.defaultModel);
    expect(container.read(activeModelDisplayNameProvider), 'Mock Default');
    controller.selectModelAndReasoning('mock/grok', 'medium');
    (transport.records['root']!['info'] as Map)['title'] = 'Sidebar update';
    await controller.refresh();
    expect(container.read(activeModelDisplayNameProvider), 'Mock Grok');
    final id = await controller.ensureActiveSession(title: 'Manual choice');
    expect(id, 'created-1');
    expect(transport.named('session.add').single['params'], containsPair('model', 'mock/grok'));
    expect(transport.named('session.add').single['params'], containsPair('reasoning', 'medium'));
    expect(transport.named('session.set'), isEmpty);
    expect(state().model, 'mock/grok');
    expect(state().reasoning.name, 'medium');
    controller.addTab();
    expect(state().model, 'mock/default-model');
    expect(state().reasoning.name, 'low');
  });

  test('legacy host with no default is repaired once before session.add', () async {
    transport.defaultSelection = null;
    container.read(linkProvider.notifier).set(connection(transport, methods: const [
      'config.get', 'config.set', 'model.list.available', 'session.add', 'session.set',
    ]));
    await drain();
    controller.addTab();
    controller.setModel('mock/grok');
    expect(await controller.ensureActiveSession(title: 'Manual'), 'created-1');
    expect(transport.defaultSelection, {'model': 'mock/default-model'});
    expect(transport.named('session.set').single['params'], containsPair('model', 'mock/grok'));
    controller.addTab();
    expect(await controller.ensureActiveSession(title: 'Default'), 'created-2');
    expect(transport.named('config.set'), hasLength(1));
    expect(transport.named('session.set').last['params'], containsPair('model', 'mock/default-model'));
  });

  test('only untouched draft tabs follow a new global default', () async {
    controller.addTab();
    controller.selectModelAndReasoning('mock/grok', 'high');
    final customized = state().activeTabId!;
    controller.addTab();
    transport.defaultSelection = {'model': 'mock/plain'};
    container.invalidate(daemonSettingsProvider);
    await drain();
    expect(state().model, 'mock/plain');
    expect(state().reasoning, ShellReasoning.none);
    controller.selectTab(customized);
    expect(state().model, 'mock/grok');
    expect(state().reasoning, ShellReasoning.high);
  });

  test('a draft tab keeps its own model across tab switches', () async {
    controller.addTab();
    controller.setModel('mock/grok');
    final draft = state().activeTabId!;
    expect(state().model, 'mock/grok');
    expect(state().reasoning.name, 'high');

    controller.openSessionById('root');
    await drain();
    expect(state().model, 'provider/model');

    // 切回空态 Tab：还是它自己挑的 grok，不是隔壁会话的模型。
    controller.selectTab(draft);
    expect(state().model, 'mock/grok');
    expect(state().reasoning.name, 'high');
  });

  test('picking a model for a new conversation follows that model’s default effort', () async {
    controller.addTab();
    controller.setModel('mock/grok');
    expect(state().model, 'mock/grok');
    // grok 的默认档是 high：不能带着默认模型的 low 去建会话。
    expect(state().reasoning.name, 'high');
  });

  test('inventory refresh and same-host reconnect preserve tabs and independent tree expansion', () async {
    controller.openSession(root());
    final tab = state().activeTabId;
    controller.toggleProject('p');
    controller.toggleSection('a');
    controller.toggleSession('root');
    controller.toggleBoardSession('root');
    (transport.records['root']!['info'] as Map)['title'] = 'Daemon title';
    await controller.refresh();
    await drain();
    expect(state().activeTabId, tab);
    expect(
      state().activeTab?.title,
      'Daemon title',
      reason: container.read(toastProvider)?.text,
    );
    expect(state().projects.single.expanded, isFalse);
    expect(state().projects.single.sections.first.expanded, isFalse);
    expect(root().expanded, isFalse);
    expect(root().boardExpanded, isTrue);
    container.read(linkProvider.notifier).set(null);
    await drain();
    container.read(linkProvider.notifier).set(connection(transport));
    await drain();
    expect(state().activeTabId, tab);
    expect(root().boardExpanded, isTrue);
  });

  test(
    'host switch clears selections and ignores a late old-host read',
    () async {
      controller.openSession(root());
      controller.toggleBoardSession('root');
      container.read(newSessionProjectProvider.notifier).select('Project');
      transport.blockMethod = 'project.list';
      transport.blocker = Completer<void>();
      final oldRefresh = controller.refresh();
      await drain();
      final other = MemoryTransport();
      other.projects.first['name'] = 'Other host';
      container.read(linkProvider.notifier).set(connection(other, id: 'other'));
      await drain();
      expect(state().tabs, isEmpty);
      expect(container.read(newSessionProjectProvider), isEmpty);
      transport.blocker!.complete();
      await oldRefresh;
      expect(state().projects.map((p) => p.name), [
        'Other host',
      ], reason: container.read(toastProvider)?.text);
      expect(root().boardExpanded, isFalse);
    },
  );

  test('a paired route change keeps tabs and tree expansion', () async {
    container
        .read(linkProvider.notifier)
        .set(connection(transport, pairingHostId: 'host-identity'));
    await drain();
    controller.openSession(root());
    final tab = state().activeTabId;
    controller.toggleProject('p');
    controller.toggleSection('a');
    expect(state().projects.single.expanded, isFalse);
    container
        .read(linkProvider.notifier)
        .set(
          connection(
            transport,
            pairingHostId: 'host-identity',
            address: 'wss://public.example/',
          ),
        );
    await drain();
    expect(state().activeTabId, tab);
    expect(state().projects.single.expanded, isFalse);
    expect(state().projects.single.sections.first.expanded, isFalse);
  });

  test('ensureActiveSession is single-flight and configures the selected real assignment', () async {
    controller.newSessionInSection(projectId: 'p', sectionId: 'b');
    controller.setPolicy(ShellPolicy.confirm);
    controller.setReasoning(ShellReasoning.high);
    controller.setModel('chosen/model');
    final placeholder = state().activeTabId;
    final first = controller.ensureActiveSession(title: 'Created');
    final second = controller.ensureActiveSession(title: 'Duplicate');
    expect(identical(first, second), isTrue);
    final id = await first;
    expect(id, 'created-1', reason: container.read(toastProvider)?.text);
    expect(state().activeTab?.sessionId, id);
    expect(state().activeTabId, placeholder);
    expect(state().activeTab?.hasConversation, isFalse);
    expect(transport.named('session.add').single['params'], {
      'projectId': 'p',
      'sectionId': 'b',
    });
    expect(transport.named('session.set').single['params'], {
      'sessionId': id,
      'policyMode': 'confirm',
      'reasoning': 'high',
      'model': 'chosen/model',
    });
    expect(
      state().reasoning,
      ShellReasoning.max,
    ); // Returned canonical snapshot.
    controller.setSessionHasConversation(id!);
    await controller.refresh();
    expect(state().activeTab?.hasConversation, isTrue);
    expect(await controller.ensureActiveSession(title: 'ignored'), id);
    expect(transport.named('session.add').length, 1);
  });

  test('configuration failure retains created ID and retries without creating twice', () async {
    controller.addTab();
    transport.failMethod = 'session.set';
    expect(await controller.ensureActiveSession(title: 'Unassigned'), isNull);
    expect(state().activeTab?.sessionId, 'created-1');
    expect(container.read(toastProvider)?.isError, isTrue);
    transport.failMethod = null;
    expect(await controller.ensureActiveSession(title: 'Retry'), 'created-1');
    expect(transport.named('session.add').length, 1);
    expect(state().workSessions.any((s) => s.id == 'created-1'), isTrue);
    // `session.add` 不带 title；没选项目 → 参数为空（走 managed workspace）。
    expect(transport.named('session.add').single['params'], isEmpty);
  });

  test(
    'null reasoning resolves to model default and never sends auto on new session',
    () async {
      expect(ShellReasoning.fromWire(null), ShellReasoning.none);
      expect(ShellReasoning.fromWire(''), ShellReasoning.none);
      transport.records['unset-reasoning'] = {
        'info': {
          'id': 'unset-reasoning',
          'title': 'Unset Reasoning',
          'cwd': '/repo',
          'mode': 'confirm',
          'parent_session_id': null,
          'workspace': {'kind': 'managed'},
        },
        'llm': {'model': 'mock/grok', 'reasoning': null},
        'has_conversation': true,
      };
      await controller.refresh();
      controller.openSessionById('unset-reasoning');
      await drain();
      expect(state().model, 'mock/grok');
      expect(state().reasoning.name, 'high');

      // 关掉最后一个 Tab 回到空态：不能把关掉的会话配置或伪造的 auto 带进新会话。
      controller.closeTab(state().activeTabId!);
      expect(state().activeTab, isNull);
      expect(state().model, 'mock/default-model');
      expect(state().reasoning.name, 'low');

      final id = await controller.ensureActiveSession(title: 'After close');
      expect(id, 'created-1', reason: container.read(toastProvider)?.text);
      final params = transport.named('session.set').single['params'] as Map;
      expect(params['model'], 'mock/default-model');
      expect(params['reasoning'], 'low');
    },
  );

  test(
    'picking a model without reasoning efforts clears reasoning and omits it from session.set',
    () async {
      controller.addTab();
      expect(state().reasoning.name, 'low');

      controller.selectModel('mock/plain');
      expect(state().model, 'mock/plain');
      expect(state().reasoning, ShellReasoning.none);

      final id = await controller.ensureActiveSession(title: 'Plain model');
      expect(id, 'created-1', reason: container.read(toastProvider)?.text);
      final params = transport.named('session.set').single['params'] as Map;
      expect(params['model'], 'mock/plain');
      expect(params.containsKey('reasoning'), isFalse);
    },
  );

  test(
    'invalid reasoning for a known model is normalized to a legal value and synced to state',
    () async {
      controller.addTab();
      controller.selectModel('mock/grok');
      controller.setReasoning(ShellReasoning.off);
      expect(state().reasoning.name, 'high');

      final id = await controller.ensureActiveSession(title: 'Sanitized');
      expect(id, 'created-1', reason: container.read(toastProvider)?.text);
      final params = transport.named('session.set').single['params'] as Map;
      expect(params['model'], 'mock/grok');
      expect(params['reasoning'], 'high');
    },
  );

  test(
    'changing model on a pending-configuration session merges and clears pending state',
    () async {
      controller.addTab();
      controller.setPolicy(ShellPolicy.confirm);
      transport.failMethod = 'session.set';
      expect(await controller.ensureActiveSession(title: 'Pending'), isNull);
      expect(state().activeTab?.sessionId, 'created-1');
      expect(controller.isPendingConfiguration('created-1'), isTrue);

      transport.failMethod = null;
      controller.selectModel('mock/grok');
      await drain();
      expect(controller.isPendingConfiguration('created-1'), isFalse);
      final setParams = transport.named('session.set').last['params'] as Map;
      expect(setParams, {
        'sessionId': 'created-1',
        'policyMode': 'confirm',
        'model': 'mock/grok',
        'reasoning': 'high',
      });
      final callsBefore = transport.named('session.set').length;
      expect(await controller.ensureActiveSession(title: 'Ready'), 'created-1');
      expect(transport.named('session.set').length, callsBefore);
    },
  );

  group('Persistent', () {
    Future<void> enableCapability() async {
      container
          .read(linkProvider.notifier)
          .set(
            connection(
              transport,
              sessionAddConfig: true,
              sessionPersistent: true,
            ),
          );
      await drain();
    }

    test('old hosts receive no flag or session.set from a toggle', () async {
      expect(connection(transport).capabilities.sessionPersistent, isFalse);
      controller.togglePersistent();
      expect(state().persistent, isFalse);
      controller.openSession(root());
      controller.togglePersistent();
      await drain();
      expect(transport.named('session.set'), isEmpty);
    });

    test(
      'welcome draft survives refresh and is sent with session.add',
      () async {
        await enableCapability();
        expect(state().activeTab, isNull);
        controller.togglePersistent();
        await controller.refresh();
        expect(state().persistent, isTrue);
        final id = await controller.ensureActiveSession(title: 'Persistent');
        expect(id, 'created-1');
        final params = transport.named('session.add').single['params'] as Map;
        expect(params['persistent'], isTrue);
        expect(transport.named('session.set'), isEmpty);
        expect(state().persistent, isTrue);
        controller.closeTab(state().activeTabId!);
        expect(state().persistent, isFalse);
        controller.openSessionById(id!);
        await drain();
        expect(state().persistent, isTrue);
      },
    );

    test(
      'each unsent tab keeps its mode independently of model and effort',
      () async {
        await enableCapability();
        controller.addTab();
        final first = state().activeTabId!;
        controller.togglePersistent();
        controller.selectModel('mock/grok');
        controller.setReasoningValue('medium');
        expect(state().persistent, isTrue);
        controller.addTab();
        expect(state().persistent, isFalse);
        controller.selectTab(first);
        expect(state().persistent, isTrue);
        expect(transport.named('session.set'), isEmpty);
        final id = await controller.startMobilePrompt(
          title: 'Inline',
          endpointId: 'new-tab',
          blocks: [
            {'type': 'text', 'text': 'verify'},
          ],
        );
        expect(id, 'created-1');
        final params =
            transport.named('session.prompt').single['params'] as Map;
        expect(params['persistent'], isTrue);
        expect(params['model'], 'mock/grok');
        expect(params['reasoning'], 'medium');
        expect(state().persistent, isTrue);
      },
    );

    test('active session writes only the flag, preserving model search and other tabs', () async {
      await enableCapability();
      controller.openSession(root());
      await drain();
      final id = state().activeTabId!;
      final before = (state().model, state().reasoning, state().policy);
      controller.togglePopup(ShellPopup.model, Rect.zero);
      transport.blockMethod = 'session.set';
      transport.blocker = Completer<void>();
      controller.togglePersistent();
      expect(state().persistent, isTrue);
      controller.openModelList();
      controller.setModelQuery('grok');
      transport.blocker!.complete();
      await drain();
      expect(transport.named('session.set').single['params'], {
        'sessionId': 'root',
        'persistent': true,
      });
      expect(state().persistent, isTrue);
      expect(state().popup?.popup, ShellPopup.model);
      expect(state().modelStage, ModelPanelStage.models);
      expect(state().modelQuery, 'grok');
      expect((state().model, state().reasoning, state().policy), before);
      controller.selectModel('mock/grok');
      await drain();
      expect(state().persistent, isTrue);
      controller.addTab();
      expect(state().persistent, isFalse);
      controller.selectTab(id);
      expect(state().persistent, isTrue);
      controller.togglePersistent();
      await drain();
      expect(transport.named('session.set').last['params'], {
        'sessionId': 'root',
        'persistent': false,
      });
      expect(state().persistent, isFalse);
      (transport.records['root']!['info'] as Map)['persistent'] = true;
      await controller.refresh();
      expect(state().persistent, isTrue);
    });

    test(
      'a click during session.add follows its draft across a tab switch',
      () async {
        await enableCapability();
        controller.addTab();
        final draft = state().activeTabId!;
        controller.togglePersistent();
        transport.blockMethod = 'session.add';
        transport.blocker = Completer<void>();
        final creating = controller.ensureActiveSession(title: 'Pending');
        await drain();
        expect(
          (transport.named('session.add').single['params']
              as Map)['persistent'],
          isTrue,
        );
        controller.togglePersistent();
        controller.addTab();
        final other = state().activeTabId!;
        controller.togglePersistent();
        transport.blocker!.complete();
        await creating;
        await drain();
        expect(state().activeTabId, other);
        expect(state().persistent, isTrue);
        controller.selectTab(draft);
        expect(state().activeTab?.sessionId, 'created-1');
        expect(state().persistent, isFalse);
        expect(transport.named('session.set').single['params'], {
          'sessionId': 'created-1',
          'persistent': false,
        });
      },
    );

    test(
      'rapid toggles honor the last tap and failed writes roll back',
      () async {
        await enableCapability();
        controller.openSession(root());
        await drain();
        transport.blockMethod = 'session.set';
        transport.blocker = Completer<void>();
        controller.togglePersistent();
        controller.togglePersistent();
        expect(state().persistent, isFalse);
        transport.blocker!.complete();
        await drain();
        expect(state().persistent, isFalse);
        expect(
          transport
              .named('session.set')
              .map((c) => (c['params'] as Map)['persistent']),
          [true, false],
        );
        transport.failOnceMethod = 'session.set';
        controller.togglePersistent();
        expect(state().persistent, isTrue);
        await drain();
        expect(state().persistent, isFalse);
        expect(container.read(toastProvider)?.isError, isTrue);
      },
    );
  });

  test('选完模型滑回推理档位，挑完档位才收起浮层', () async {
    controller.openSession(root());
    await drain();
    controller.togglePopup(ShellPopup.model, Rect.zero);
    controller.openModelList();
    expect(state().modelStage, ModelPanelStage.models);

    controller.selectModel('mock/grok');
    await drain();

    // 写回包之后不是收起浮层，而是退回上半屏等用户挑思维链。
    expect(state().model, 'mock/grok');
    expect(state().popup?.popup, ShellPopup.model);
    expect(state().modelStage, ModelPanelStage.thinking);
    expect(state().modelQuery, '');

    controller.setReasoning(ShellReasoning.high);
    await drain();

    expect(state().reasoning, ShellReasoning.high);
    expect(state().popup, isNull);
  });

  test(
    'failed section delete keeps dialog/data and never refreshes as a success',
    () async {
      controller.editSection('a');
      final reads = transport.named('project.list').length;
      transport.failMethod = 'project.section.del';
      controller.deleteSection('a');
      await drain();
      expect(state().dialog, ShellDialog.sectionSettings);
      expect(root().id, 'root');
      expect(transport.named('project.list').length, reads);
      expect(
        container.read(toastProvider)?.text,
        contains('section still owns sessions'),
      );
      expect(transport.named('project.section.del').single['params'], {
        'projectId': 'p',
        'sectionId': 'a',
      });
    },
  );

  test(
    'section color applies immediately and survives an event during the write',
    () async {
      final transport = MemoryTransport();
      final events = StreamController<DwoEvent>.broadcast();
      final local = ProviderContainer(
        overrides: [
          daemonConnectionProvider.overrideWith(
            (ref) => ref.watch(linkProvider),
          ),
          daemonEventsProvider.overrideWith((ref) => events.stream),
        ],
      );
      addTearDown(() async {
        await events.close();
        local.dispose();
      });
      local.read(linkProvider.notifier).set(connection(transport));
      local.listen(shellControllerProvider, (_, _) {});
      final controller = local.read(shellControllerProvider.notifier);
      await drain();

      Color color() => local
          .read(shellControllerProvider)
          .projects
          .single
          .sections
          .first
          .color;
      expect(color(), const Color(0xff123456));

      final reads = transport.named('project.list').length;
      transport.blockMethod = 'project.section.set';
      transport.blocker = Completer<void>();
      controller.updateSection(
        id: 'a',
        name: 'First',
        color: const Color(0xffb18cff),
      );
      await drain();
      // 写请求还没回复，列上已经是新区色（本地先对账）。
      expect(color(), const Color(0xffb18cff));

      // daemon 已落盘并发 `project.changed`，但写回复还卡着：这一拍清单
      // 会被写锁挡下 —— 不能因此让颜色一直停在旧值。
      ((transport.projects.first['sections'] as List).first as Map)['color'] =
          '#b18cff';
      events.add(const DwoEvent(seq: 1, name: 'project.changed', params: {}));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(color(), const Color(0xffb18cff));

      transport.blocker!.complete();
      await drain();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(color(), const Color(0xffb18cff));
      // 写队列空出来后补上的那一拍确实读了清单。
      expect(transport.named('project.list').length, greaterThan(reads));
    },
  );

  test('section update failure rolls the local color back', () async {
    controller.editSection('a');
    transport.failMethod = 'project.section.set';
    controller.updateSection(
      id: 'a',
      name: 'First',
      color: const Color(0xffb18cff),
    );
    await drain();
    expect(
      state().projects.single.sections.first.color,
      const Color(0xff123456),
    );
    // 失败不关弹层，用户还能改名 / 换色再试。
    expect(state().dialog, ShellDialog.sectionSettings);
  });

  test('slow section save never closes a dialog opened afterwards', () async {
    controller.editSection('a');
    transport.blockMethod = 'project.section.set';
    transport.blocker = Completer<void>();
    controller.updateSection(
      id: 'a',
      name: 'First',
      color: const Color(0xffb18cff),
    );
    await drain();

    // 保存还没回来，用户关掉分区设置、又开了新建项目。
    controller.closeDialog();
    controller.openDialog(ShellDialog.newProject);
    final instance = state().dialogInstance;

    transport.blocker!.complete();
    await drain();
    expect(state().dialog, ShellDialog.newProject);
    expect(state().dialogInstance, instance);
  });

  test('dragging before boardOrder loads is not overwritten by disk', () async {
    final storage = DelayedStorage({
      'boardOrder': {
        'a': ['root', 's2'],
      },
    });
    final transport = MemoryTransport();
    transport.records['s2'] = record('s2');
    (transport.projects.first['sessionAssignments'] as List).add({
      'sessionId': 's2',
      'sectionId': 'a',
    });
    final local = ProviderContainer(
      overrides: [
        daemonConnectionProvider.overrideWith((ref) => ref.watch(linkProvider)),
        storageProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(local.dispose);
    local.read(linkProvider.notifier).set(connection(transport));
    local.listen(shellControllerProvider, (_, _) {});
    final controller = local.read(shellControllerProvider.notifier);
    await drain();
    expect(
      local
          .read(shellControllerProvider)
          .projects
          .single
          .sections
          .first
          .sessions
          .map((session) => session.id),
      ['root', 's2'],
    );

    // 读盘还卡着，用户先把 root 拖到 s2 后面（同分区，纯本地顺序）。
    controller.moveSession(sessionId: 'root', sectionId: 'a', before: 2);
    expect(
      local
          .read(shellControllerProvider)
          .projects
          .single
          .sections
          .first
          .sessions
          .map((session) => session.id),
      ['s2', 'root'],
    );

    storage.gate.complete();
    await drain();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // 磁盘里的旧顺序不能把刚拖的那一下盖回去。
    expect(
      local
          .read(shellControllerProvider)
          .projects
          .single
          .sections
          .first
          .sessions
          .map((session) => session.id),
      ['s2', 'root'],
    );
    expect(await storage.read(StorageKeys.boardOrder), {
      'a': ['s2', 'root'],
    });
  });

  test(
    'moves adopt client ordering and only cross-section writes assignments',
    () async {
      // 同列换位 = 客户端自己的排序偏好：不发 RPC、也不再弹「不支持」。
      controller.moveSession(sessionId: 'root', sectionId: 'a', before: 0);
      await drain();
      expect(transport.named('project.session.set'), isEmpty);
      expect(container.read(toastProvider), isNull);
      controller.moveSession(sessionId: 'root', sectionId: 'b');
      await drain();
      expect(
        state().projects.single.sections.first.sessions,
        isEmpty,
        reason: container.read(toastProvider)?.text,
      );
      expect(
        state()
            .projects
            .single
            .sections
            .last
            .sessions
            .single
            .children
            .single
            .id,
        'child',
      );
      expect(transport.named('project.session.set').single['params'], {
        'projectId': 'p',
        'sectionId': 'b',
        'sessionId': 'root',
      });
      // 顺序偏好已落盘：a 空了、b 里排上 root（两列都被记过）。
      await drain();
      final stored = await container
          .read(storageProvider)
          .read(StorageKeys.boardOrder);
      expect(stored, {
        'a': <String>[],
        'b': <String>['root'],
      });
    },
  );

  test(
    'a failed cross-section move only rolls that card back, not newer moves',
    () async {
      // 给 a 再加两条根会话：root、s2、s3。
      transport.records['s2'] = record('s2');
      transport.records['s3'] = record('s3');
      final assignments =
          transport.projects.first['sessionAssignments'] as List<JsonObject>;
      assignments
        ..add({'sessionId': 's2', 'sectionId': 'a'})
        ..add({'sessionId': 's3', 'sectionId': 'a'});
      await controller.refresh();
      List<String> sectionA() => state().projects.single.sections.first.sessions
          .map((session) => session.id)
          .toList();
      expect(sectionA(), ['root', 's2', 's3']);

      // root 跨区拖去 b，assign 卡住。
      transport.blockMethod = 'project.session.set';
      transport.blocker = Completer<void>();
      controller.moveSession(sessionId: 'root', sectionId: 'b');
      await drain();
      expect(sectionA(), ['s2', 's3']);

      // 写还没回来，用户又在 a 里把 s3 排到 s2 前面（纯本地顺序）。
      controller.moveSession(sessionId: 's3', sectionId: 'a', before: 0);
      expect(sectionA(), ['s3', 's2']);

      // 让那条 assign 失败：只回滚 root，s3 的新顺序要留着。
      transport.failMethod = 'project.session.set';
      transport.blocker!.complete();
      await drain();
      expect(sectionA(), ['root', 's3', 's2']);
      expect(
        state().projects.single.sections.last.sessions.map(
          (session) => session.id,
        ),
        isEmpty,
      );
    },
  );

  test(
    'a stale failed move cannot clobber a newer move of the same card',
    () async {
      transport.records['s2'] = record('s2');
      final assignments =
          transport.projects.first['sessionAssignments'] as List<JsonObject>;
      assignments.add({'sessionId': 's2', 'sectionId': 'a'});
      await controller.refresh();
      List<String> sectionA() => state().projects.single.sections.first.sessions
          .map((session) => session.id)
          .toList();
      expect(sectionA(), ['root', 's2']);

      // root 跨区拖去 b，这条 assign 会失败；写还没回来，又把它拖回 a 的
      // 第 1 位（比原来更靠后）。旧失败不能把新位置盖回旧下标。
      transport.blockMethod = 'project.session.set';
      transport.blocker = Completer<void>();
      transport.failOnceMethod = 'project.session.set';
      controller.moveSession(sessionId: 'root', sectionId: 'b');
      await drain();
      expect(sectionA(), ['s2']);
      controller.moveSession(sessionId: 'root', sectionId: 'a', before: 1);
      expect(sectionA(), ['s2', 'root']);

      transport.blocker!.complete();
      await drain();
      expect(sectionA(), ['s2', 'root']);
    },
  );

  test('a late session.set echo never repaints an older model', () async {
    controller.openSessionById('root');
    await drain();
    final models = <String>[];
    final sub = container.listen(shellControllerProvider, (previous, next) {
      if (previous?.model != next.model) models.add(next.model);
    });
    addTearDown(sub.close);

    // 连着改两次模型：第一条 set 卡住，第二条排队。第一条回包只带旧模型，
    // 不能先把它画到药丸上再被第二条改回来。
    transport.blockMethod = 'session.set';
    transport.blocker = Completer<void>();
    controller.setModel('first/model');
    controller.setModel('second/model');
    transport.blocker!.complete();
    await drain();

    expect(state().model, 'second/model');
    expect(models, ['second/model']);
  });

  test(
    'session assignment after a board move uses the current section',
    () async {
      // 单独加一条没对话的会话，挂到 a。
      transport.records['fresh'] = record('fresh');
      final assignments =
          transport.projects.first['sessionAssignments'] as List<JsonObject>;
      assignments.add({'sessionId': 'fresh', 'sectionId': 'a'});
      await controller.refresh();
      controller.openSessionById('fresh');
      await drain();

      // 先拖去 b（本地 state 立刻是 b，清单里还是 a）。
      controller.moveSession(sessionId: 'fresh', sectionId: 'b');
      await drain();

      final params =
          transport.named('project.session.set').last['params'] as Map;
      expect(params, {
        'projectId': 'p',
        'sectionId': 'b',
        'sessionId': 'fresh',
      });
    },
  );

  test(
    'session config writes use user semantics and returned model/reasoning',
    () async {
      controller.openSession(root());
      transport.canonicalizeModel = true;
      controller.setModel('requested/model');
      controller.setPolicy(ShellPolicy.confirm);
      await drain();
      expect(state().model, 'canonical/model');
      expect(state().reasoning, ShellReasoning.max);
      expect(state().policy, ShellPolicy.confirm);
      for (final call in transport.named('session.set')) {
        expect(
          (call['params'] as Map).containsKey('callerSessionId'),
          isFalse,
        );
      }
      transport.failMethod = 'session.set';
      controller.setReasoning(ShellReasoning.off);
      await drain();
      expect(state().reasoning, ShellReasoning.max);
    },
  );

  test('sending waits for the in-flight model/policy write', () async {
    controller.openSession(root());
    await drain();
    transport.blockMethod = 'session.set';
    transport.blocker = Completer<void>();
    controller.setModel('later/model');
    await drain();

    var ready = false;
    final sending = controller.ensureActiveSession(title: 'first message').then(
      (id) {
        ready = id != null;
        return id;
      },
    );
    await drain();
    expect(ready, isFalse, reason: '模型还没写完，不能先把 prompt 发出去');

    transport.blocker!.complete();
    expect(await sending, 'root');
  });

  test(
    'late creation after host switch never configures or opens on another host',
    () async {
      controller.addTab();
      transport.blockMethod = 'session.add';
      transport.blocker = Completer<void>();
      final creating = controller.ensureActiveSession(title: 'Old host');
      await drain();
      final other = MemoryTransport();
      container.read(linkProvider.notifier).set(connection(other, id: 'other'));
      await drain();
      transport.blocker!.complete();
      expect(await creating, isNull);
      expect(state().tabs, isEmpty);
      expect(transport.named('session.set'), isEmpty);
      expect(other.named('session.add'), isEmpty);
    },
  );

  test(
    'switching tabs during creation keeps the result in its original tab',
    () async {
      controller.addTab();
      final placeholder = state().activeTabId;
      transport.blockMethod = 'session.add';
      transport.blocker = Completer<void>();
      final creating = controller.ensureActiveSession(
        title: 'Background creation',
      );
      await drain();
      controller.openSessionById('work');
      expect(
        await controller.ensureActiveSession(title: 'Already selected'),
        'work',
      );
      transport.blocker!.complete();
      expect(await creating, isNull);
      expect(state().activeTab?.sessionId, 'work');
      expect(
        state().tabs.where((t) => t.id == placeholder).single.sessionId,
        'created-1',
      );
      expect(transport.named('session.add').length, 1);
    },
  );

  test(
    'failed reads preserve the last complete snapshot and show an error',
    () async {
      controller.openSession(root());
      final tab = state().activeTabId;
      transport.failMethod = 'project.list';
      await controller.refresh();
      // A transient read failure gets one retry before an error is displayed.
      expect(container.read(toastProvider), isNull);
      await controller.refresh();
      expect(state().projects.single.id, 'p');
      expect(state().activeTabId, tab);
      expect(container.read(toastProvider)?.isError, isTrue);
    },
  );

  test('closing a session tab sends no cancellation or lifecycle RPC', () {
    controller.openSession(root());
    final count = transport.calls.length;
    controller.closeTab(state().activeTabId!);
    expect(state().tabs, isEmpty);
    expect(transport.calls.length, count);
  });

  test(
    'inventory refresh reads headers and preserves reasoning wire values',
    () async {
      expect(transport.named('session.get'), isEmpty);
      (transport.records['root']!['llm'] as Map)['reasoning'] = 'xhigh';
      await controller.refresh();
      controller.openSession(root());
      await drain();
      expect(state().reasoning.name, 'xhigh');
      final count = transport.named('session.get').length;
      await controller.refresh();
      await drain();
      await controller.refresh();
      expect(transport.named('session.get').length, count);
      expect(state().reasoning.name, 'xhigh');
      for (final value in [
        'low',
        'medium',
        'xhigh',
        'future-valid-value',
        'nonthink',
      ]) {
        final reasoning = ShellReasoning.fromWire(value);
        controller.setReasoningValue(value);
        await drain();
        expect(state().reasoning, reasoning);
        expect(
          (transport.named('session.set').last['params'] as Map)['reasoning'],
          value,
        );
      }
    },
  );

  test(
    'project rename/delete and section actions use actual RPC methods',
    () async {
      controller.openBoard('p');
      controller.renameProject('p', 'Renamed');
      await drain();
      expect(state().activeTab?.title, 'Renamed');
      controller.createSection(
        projectId: 'p',
        name: 'Next',
        color: const Color(0xff123456),
      );
      controller.updateSection(
        id: 'b',
        name: 'Second updated',
        color: const Color(0xff654321),
      );
      controller.moveSection(sectionId: 'a', before: 2);
      await drain();
      expect(transport.named('project.section.add').single['params'], {
        'projectId': 'p',
        'name': 'Next',
        'color': '#123456',
      });
      expect(transport.named('project.section.set').last['params'], {
        'projectId': 'p',
        'sectionId': 'a',
        'position': 1,
      });
      controller.deleteProject('p');
      await drain();
      expect(state().projects, isEmpty);
      expect(state().tabs, isEmpty);
      expect(state().workSessions.map((s) => s.id), ['work', 'root']);
      expect(
        state()
            .workSessions
            .firstWhere((s) => s.id == 'root')
            .children
            .single
            .id,
        'child',
      );
    },
  );

  test('项目顺序：本地拖动并落盘，刷新后保持', () async {
    transport.projects.add(secondProject());
    await controller.refresh();
    await drain();
    expect(state().projects.map((project) => project.id), ['p', 'p2']);

    controller.moveProject(projectId: 'p2', before: 0);
    expect(state().projects.map((project) => project.id), ['p2', 'p']);

    await drain();
    expect(
      await container.read(storageProvider).read(StorageKeys.projectOrder),
      ['p2', 'p'],
    );

    await controller.refresh();
    await drain();
    expect(state().projects.map((project) => project.id), ['p2', 'p']);
  });

  test('启动读回 projectOrder：项目按偏好排', () async {
    final storage = InMemoryStorage({
      StorageKeys.projectOrder: ['p2', 'p'],
    });
    final other = MemoryTransport();
    other.projects.add(secondProject());
    final local = ProviderContainer(
      overrides: [
        daemonConnectionProvider.overrideWith((ref) => ref.watch(linkProvider)),
        storageProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(local.dispose);
    local.read(linkProvider.notifier).set(connection(other));
    local.listen(shellControllerProvider, (_, _) {});
    await drain();

    expect(
      local.read(shellControllerProvider).projects.map((project) => project.id),
      ['p2', 'p'],
    );
  });

  test('子会话顺序：同一父下面换位并落盘', () async {
    transport.records['child2'] = record('child2', parent: 'root');
    await controller.refresh();
    await drain();
    expect(root().children.map((session) => session.id), ['child', 'child2']);

    controller.moveNestedSession(
      sessionId: 'child2',
      parentId: 'root',
      before: 0,
    );
    expect(root().children.map((session) => session.id), ['child2', 'child']);

    await drain();
    expect(await container.read(storageProvider).read(StorageKeys.boardOrder), {
      'root': ['child2', 'child'],
    });

    await controller.refresh();
    await drain();
    expect(root().children.map((session) => session.id), ['child2', 'child']);
  });

  test('「会话」组顺序：本地换位并落盘', () async {
    transport.records['work2'] = record('work2', title: 'Unassigned 2');
    await controller.refresh();
    await drain();
    expect(state().workSessions.map((session) => session.id), [
      'work',
      'work2',
    ]);

    controller.moveWorkSession(sessionId: 'work2', before: 0);
    expect(state().workSessions.map((session) => session.id), [
      'work2',
      'work',
    ]);

    await drain();
    expect(await container.read(storageProvider).read(StorageKeys.boardOrder), {
      'work:sessions': ['work2', 'work'],
    });

    await controller.refresh();
    await drain();
    expect(state().workSessions.map((session) => session.id), [
      'work2',
      'work',
    ]);
  });

  test('「会话」组子 Agent：挂在父会话下，折叠状态与同父子级顺序跨刷新保留', () async {
    transport.records['work-sub-1'] = record(
      'work-sub-1',
      title: 'Subagent 1',
      parent: 'work',
    );
    transport.records['work-sub-2'] = record(
      'work-sub-2',
      title: 'Subagent 2',
      parent: 'work',
    );
    await controller.refresh();
    await drain();

    expect(state().workSessions.map((s) => s.id), ['work']);
    final workRoot = state().workSessions.single;
    expect(workRoot.expanded, isTrue);
    expect(workRoot.children.map((c) => c.id), ['work-sub-1', 'work-sub-2']);
    expect(workRoot.children.every((c) => c.agent), isTrue);
    expect(state().sessionById('work-sub-1')?.agent, isTrue);

    controller.toggleSession('work');
    expect(state().workSessions.single.expanded, isFalse);

    controller.moveNestedSession(
      sessionId: 'work-sub-2',
      parentId: 'work',
      before: 0,
    );
    expect(state().workSessions.single.children.map((c) => c.id), [
      'work-sub-2',
      'work-sub-1',
    ]);

    await drain();
    expect(await container.read(storageProvider).read(StorageKeys.boardOrder), {
      'work': ['work-sub-2', 'work-sub-1'],
    });

    // 清单变化触发刷新后，折叠状态与子级排序都应保持。
    transport.records['work2'] = record('work2', title: 'Another root');
    await controller.refresh();
    await drain();
    final refreshedWork = state().workSessions.firstWhere(
      (s) => s.id == 'work',
    );
    expect(refreshedWork.expanded, isFalse);
    expect(refreshedWork.children.map((c) => c.id), [
      'work-sub-2',
      'work-sub-1',
    ]);
  });

  test('missing parents and cycles remain visible', () {
    final sessions = <String, ProjectSession>{};
    for (final entry in [
      record('orphan', parent: 'missing'),
      record('x', parent: 'y'),
      record('y', parent: 'x'),
    ]) {
      final s = ProjectSession.fromHeader(entry);
      sessions[s.id] = s;
    }
    final p = project();
    p['sessionAssignments'] = [
      for (final id in sessions.keys) {'sessionId': id, 'sectionId': 'a'},
    ];
    final inventory = ProjectRepository.mapInventory([p], sessions);
    expect(inventory.projects.single.sections.first.count, 3);
    expect(inventory.workSessions, isEmpty);
  });
}
