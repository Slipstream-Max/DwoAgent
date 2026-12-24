import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/model/storage_models.dart';
import 'package:dwo_desktop/features/settings/state/archived_sessions.dart';
import 'package:dwo_desktop/features/settings/state/storage_controller.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';
import 'support/shell_fixtures.dart';

const _mb = 1024 * 1024;

StorageSummary _buildStorageSummary({bool sizesIncluded = true}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  int db(int value) => sizesIncluded ? value : 0;
  int total(int dbBytes, int workspaceBytes) =>
      sizesIncluded ? dbBytes + workspaceBytes : workspaceBytes;
  return StorageSummary(
    profileRoot: r'C:\Users\demo\.dwoagent\profile',
    totalBytes: 1663 * _mb,
    sessionSizesIncluded: sizesIncluded,
    categories: const StorageCategories(
      sessionsBytes: 658 * _mb,
      workspacesBytes: 922 * _mb,
      attachmentsBytes: 3500 * 1024,
      skillsBytes: 79 * _mb,
      logsBytes: 540 * 1024,
    ),
    database: const StorageDatabaseInfo(
      bytes: 658 * _mb,
      freelistBytes: 15 * _mb,
      pageSize: 4096,
      pageCount: 168316,
      freelistCount: 3875,
    ),
    sessions: [
      StorageSessionItem(
        sessionId: 'session-large-1',
        title: '重构后端存储层',
        archived: false,
        updatedAtMs: now - const Duration(hours: 2).inMilliseconds,
        projectId: 'proj-a',
        projectName: 'DwoAgent',
        dbBytes: db(13 * _mb),
        workspaceBytes: 312 * _mb,
        totalBytes: total(13 * _mb, 312 * _mb),
      ),
      StorageSessionItem(
        sessionId: 'session-old-1',
        title: '早期渠道桥接压测记录',
        archived: false,
        updatedAtMs: now - const Duration(days: 26).inMilliseconds,
        projectId: 'proj-b',
        projectName: 'DwoDesktop',
        dbBytes: db(9 * _mb),
        workspaceBytes: 64 * _mb,
        totalBytes: total(9 * _mb, 64 * _mb),
      ),
      StorageSessionItem(
        sessionId: 'session-archived-1',
        title: '旧版对齐修复讨论',
        archived: true,
        updatedAtMs: now - const Duration(days: 5).inMilliseconds,
        projectId: 'proj-b',
        projectName: 'DwoDesktop',
        dbBytes: db(6 * _mb),
        workspaceBytes: 0,
        totalBytes: total(6 * _mb, 0),
      ),
      StorageSessionItem(
        sessionId: 'session-archived-2',
        title: '压缩策略草稿',
        archived: true,
        updatedAtMs: now - const Duration(days: 12).inMilliseconds,
        projectId: 'proj-a',
        projectName: 'DwoAgent',
        dbBytes: db(60 * _mb),
        workspaceBytes: 0,
        totalBytes: total(60 * _mb, 0),
      ),
      StorageSessionItem(
        sessionId: 'session-archived-3',
        title: '临时脚本调试记录',
        archived: true,
        updatedAtMs: now - const Duration(days: 15).inMilliseconds,
        dbBytes: db(14 * _mb),
        workspaceBytes: 0,
        totalBytes: total(14 * _mb, 0),
      ),
    ],
    workspaces: const [
      StorageWorkspaceItem(
        name: 'session-orphan-1',
        path: r'C:\Users\demo\.dwoagent\profile\runtime\workspaces\session-orphan-1',
        bytes: 410 * _mb,
        orphan: true,
        ownerKind: 'orphan',
        ownerTitle: null,
        archived: false,
      ),
      StorageWorkspaceItem(
        name: 'session-large-1',
        path: r'C:\Users\demo\.dwoagent\profile\runtime\workspaces\session-large-1',
        bytes: 312 * _mb,
        orphan: false,
        ownerKind: 'session',
        ownerTitle: '重构后端存储层',
        archived: false,
      ),
    ],
    skills: const [
      StorageSkillItem(name: 'yoso', bytes: 42 * _mb, disabled: false),
    ],
    logs: const StorageLogsInfo(bytes: 540 * 1024, fileCount: 9),
  );
}

List<ArchivedSessionEntry> _buildArchivedEntries() {
  final now = DateTime.now().millisecondsSinceEpoch;
  return [
    ArchivedSessionEntry(
      id: 'session-archived-1',
      title: '旧版对齐修复讨论',
      updatedAtMs: now - const Duration(days: 5).inMilliseconds,
    ),
    ArchivedSessionEntry(
      id: 'session-archived-2',
      title: '压缩策略草稿',
      updatedAtMs: now - const Duration(days: 12).inMilliseconds,
    ),
    ArchivedSessionEntry(
      id: 'session-archived-3',
      title: '临时脚本调试记录',
      updatedAtMs: now - const Duration(days: 15).inMilliseconds,
    ),
  ];
}

class _RecordingStorageShellController extends ShellController {
  _RecordingStorageShellController() : super(fixtureMode: true);

  final restored = <String>[];
  final deleted = <String>[];

  @override
  Future<void> unarchiveSession(
    String sessionId, {
    VoidCallback? onSuccess,
  }) async {
    restored.add(sessionId);
    onSuccess?.call();
  }

  @override
  Future<void> deleteSession(
    String sessionId, {
    VoidCallback? onSuccess,
  }) async {
    deleted.add(sessionId);
    onSuccess?.call();
  }

  @override
  Future<bool> deleteArchivedSessions(Iterable<String> sessionIds) async {
    deleted.addAll(sessionIds);
    return true;
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<
    ({
      ProviderContainer container,
      List<(String method, Map<String, Object?> params)> rpcCalls,
      _RecordingStorageShellController shell,
    })
  >
  pumpStorageSettings(
    WidgetTester tester, {
    StorageSummary? summary,
    Map<String, int>? sessionSizes,
    List<ArchivedSessionEntry>? archives,
  }) async {
    final rpcCalls = <(String, Map<String, Object?>)>[];
    final shell = _RecordingStorageShellController();
    final snapshot = summary ?? _buildStorageSummary();
    final archived = archives ?? _buildArchivedEntries();

    final container = ProviderContainer(
      overrides: [
        ...shellFixtures(controller: () => shell),
        ...managementFixtures(),
        storageSummaryProvider.overrideWith((ref) async => snapshot),
        if (sessionSizes != null)
          storageSessionSizesProvider.overrideWith((ref) async => sessionSizes),
        archivedSessionsProvider.overrideWith((ref) async => archived),
        storageRpcCallerProvider.overrideWithValue((
          method, [
          params = const {},
        ]) async {
          rpcCalls.add((method, Map<String, Object?>.from(params)));
          return switch (method) {
            'storage.vacuum' => {
              'beforeBytes': 658 * _mb,
              'afterBytes': 643 * _mb,
              'reclaimedBytes': 15 * _mb,
            },
            'storage.workspace.del' => {
              'removedCount': 1,
              'reclaimedBytes': 410 * _mb,
              'skipped': const <Object>[],
            },
            'storage.log.del' => {
              'removedFiles': 9,
              'reclaimedBytes': 540 * 1024,
              'skippedFiles': 0,
            },
            'session.set' => {
              'archivedCount': (params['ids'] as List?)?.length ?? 0,
              'archivedIds': params['ids'] ?? const <Object>[],
              'skipped': const <Object>[],
            },
            'storage.open' => {'opened': true},
            _ => const <String, Object?>{},
          };
        }),
      ],
    );
    addTearDown(container.dispose);

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1280, 960) * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.light),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('本机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(SettingsSection.archived.label));
    await tester.pumpAndSettle();

    return (container: container, rpcCalls: rpcCalls, shell: shell);
  }

  testWidgets('存储管理：展示空间占用、五项维护工具与归档会话', (tester) async {
    await pumpStorageSettings(tester);

    expect(find.text('空间占用'), findsOneWidget);
    expect(find.text('空间维护'), findsOneWidget);
    expect(find.text('归档的会话'), findsOneWidget);
    expect(find.textContaining('总计'), findsOneWidget);
    expect(find.byKey(const ValueKey('storage-vacuum')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('storage-clean-workspaces')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('storage-clean-sessions')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('storage-clean-logs')), findsOneWidget);
    expect(find.byKey(const ValueKey('storage-open-profile')), findsOneWidget);
  });

  testWidgets('存储管理：长列表仅构建附近的归档行，滚动和搜索可访问末尾会话', (tester) async {
    final env = await pumpStorageSettings(
      tester,
      archives: [
        for (var i = 0; i < 500; i++)
          ArchivedSessionEntry(
            id: 'session-archived-${i + 1}',
            title: '归档记录 $i',
            updatedAtMs: 1,
          ),
      ],
    );
    final first = find.text('归档记录 0');
    final last = find.text('归档记录 499');
    expect(first, findsOneWidget);
    expect(last, findsNothing);
    final rows = find.byIcon(FLucideIcons.archiveRestore, skipOffstage: false);
    expect(rows.evaluate().length, lessThan(30));

    final scroll = Scrollable.of(tester.element(first)).position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    expect(last, findsOneWidget);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();

    final input = find.byKey(const ValueKey('archived-search-input'));
    await tester.enterText(input, '记录 499');
    await tester.pumpAndSettle();
    expect(last, findsOneWidget);
    await tester.tap(find.byIcon(FLucideIcons.archiveRestore));
    await tester.pumpAndSettle();
    expect(env.shell.restored, ['session-archived-500']);
  });

  testWidgets('存储管理：会话体积按需加载，首屏快照不带全表扫描', (tester) async {
    final env = await pumpStorageSettings(
      tester,
      summary: _buildStorageSummary(sizesIncluded: false),
      sessionSizes: {'session-large-1': 13 * _mb, 'session-old-1': 9 * _mb},
    );

    // 快照本身没有逐会话体积；体积明细加载完后才出现「个大体积」。
    expect(find.textContaining('2 个大体积'), findsOneWidget);
    expect(find.textContaining('2 个活跃会话'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('storage-clean-sessions')));
    await tester.pumpAndSettle();
    expect(find.text('重构后端存储层'), findsOneWidget);
    expect(find.text('早期渠道桥接压测记录'), findsOneWidget);
    // 明细里的 13 MB 数据库体积来自 storage.session.list，而不是首屏快照。
    expect(find.textContaining('数据库 13.0 MB'), findsOneWidget);
    expect(
      env.rpcCalls.where((call) => call.$1 == 'storage.session.list'),
      isEmpty,
    );
  });

  testWidgets('存储管理：没有活跃会话时不扫描数据库体积', (tester) async {
    final env = await pumpStorageSettings(
      tester,
      summary: StorageSummary.fromJson({
        'sessionSizesIncluded': false,
        'sessions': [
          {'sessionId': 'session-archived-1', 'archived': true},
        ],
      }),
    );
    expect(find.textContaining('0 个活跃会话'), findsOneWidget);
    expect(
      env.rpcCalls.where((call) => call.$1 == 'storage.session.list'),
      isEmpty,
    );
  });

  testWidgets('存储管理：维护操作触发对应 RPC（压缩、工作区孤儿清理、会话清理、清理日志、打开目录）', (tester) async {
    final env = await pumpStorageSettings(tester);

    // 1. 压缩数据库
    await tester.tap(find.byKey(const ValueKey('storage-vacuum')));
    await tester.pumpAndSettle();
    expect(env.rpcCalls.last.$1, 'storage.vacuum');

    // 2. 清理会话工作区（默认已勾选孤儿，确认删除）
    await tester.tap(find.byKey(const ValueKey('storage-clean-workspaces')));
    await tester.pumpAndSettle();
    expect(find.textContaining('runtime/workspaces'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('confirm-clean-workspaces')));
    await tester.pumpAndSettle();
    expect(env.rpcCalls.last.$1, 'storage.workspace.del');
    expect(env.rpcCalls.last.$2['names'], ['session-orphan-1']);

    // 3. 会话清理（切到旧会话并全选归档）
    await tester.tap(find.byKey(const ValueKey('storage-clean-sessions')));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FLucideIcons.clock3));
    await tester.pumpAndSettle();
    expect(find.text('早期渠道桥接压测记录'), findsOneWidget);
    expect(find.text('重构后端存储层'), findsNothing);
    await tester.tap(find.text('全选当前'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-archive-sessions')));
    await tester.pumpAndSettle();
    expect(env.rpcCalls.last.$1, 'session.set');
    expect(env.rpcCalls.last.$2, {
      'ids': ['session-old-1'],
      'archived': true,
    });

    // 4. 清理日志（二次确认后调用）
    await tester.tap(find.byKey(const ValueKey('storage-clean-logs')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清理').last);
    await tester.pumpAndSettle();
    expect(env.rpcCalls.last.$1, 'storage.log.del');

    // 5. 打开 Profile 目录
    await tester.tap(find.byKey(const ValueKey('storage-open-profile')));
    await tester.pumpAndSettle();
    expect(env.rpcCalls.last.$1, 'storage.open');

    // 等待 toast 的定时收起定时器走完
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('存储管理：归档会话支持搜索、按项目筛选以及单条恢复/删除', (tester) async {
    final env = await pumpStorageSettings(tester);

    final searchInput = find.byKey(const ValueKey('archived-search-input'));
    await tester.ensureVisible(searchInput);
    await tester.pumpAndSettle();

    // 按项目筛选：DwoAgent
    final projectFilter = find.byKey(const ValueKey('archived-project-filter'));
    await tester.tap(projectFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('DwoAgent').last);
    await tester.pumpAndSettle();
    expect(find.text('压缩策略草稿'), findsOneWidget);
    expect(find.text('旧版对齐修复讨论'), findsNothing);
    expect(find.text('临时脚本调试记录'), findsNothing);

    // 切回未归属项目
    await tester.tap(projectFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('未归属项目').last);
    await tester.pumpAndSettle();
    expect(find.text('临时脚本调试记录'), findsOneWidget);
    expect(find.text('压缩策略草稿'), findsNothing);

    // 切回全部项目后搜索关键词
    await tester.tap(projectFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部项目').last);
    await tester.pumpAndSettle();

    await tester.enterText(searchInput, '对齐');
    await tester.pumpAndSettle();
    expect(find.text('旧版对齐修复讨论'), findsOneWidget);
    expect(find.text('压缩策略草稿'), findsNothing);

    // 点击恢复按钮
    await tester.tap(find.byIcon(FLucideIcons.archiveRestore).first);
    await tester.pumpAndSettle();
    expect(env.shell.restored, ['session-archived-1']);
  });
}
