import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../settings/state/management_state.dart';
import '../model/tools_models.dart';
import '../../../l10n/dwo_l10n.dart';

class ToolsState {
  const ToolsState({
    required this.skills,
    required this.query,
    required this.selectedName,
    this.externalGroups = const [],
    this.draft,
  });

  /// 已安装（profile `.agents/skills/` 托管）技能列表。
  final List<ToolsSkill> skills;

  /// 外置技能目录分组列表（含每组所属的技能及其独立开关）。
  final List<ExternalSkillGroup> externalGroups;

  final String query;

  /// 当前在详情弹窗中打开的技能 key（优先匹配 `id`，兼容匹配 `name`）。
  final String? selectedName;
  final String? draft;

  bool _matchesQuery(ToolsSkill skill, String q) =>
      skill.name.toLowerCase().contains(q) ||
      skill.description.toLowerCase().contains(q);

  List<ToolsSkill> get visible {
    final q = query.trim().toLowerCase();
    return q.isEmpty
        ? skills
        : skills.where((s) => _matchesQuery(s, q)).toList();
  }

  /// 搜索时只显示有匹配项的目录，空查询复用原列表。
  List<ExternalSkillGroup> get visibleExternalGroups {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return externalGroups;
    final result = <ExternalSkillGroup>[];
    for (final group in externalGroups) {
      final matched = group.skills.where((s) => _matchesQuery(s, q)).toList();
      if (matched.isNotEmpty) result.add(group.copyWith(skills: matched));
    }
    return result;
  }

  /// 全部技能（已安装 + 全部外置）。
  List<ToolsSkill> get allSkills => [
    ...skills,
    for (final group in externalGroups) ...group.skills,
  ];

  /// 全部技能总数（含已安装与外置）。
  int get totalCount =>
      skills.length +
      externalGroups.fold<int>(0, (sum, g) => sum + g.skills.length);

  /// 过滤后的总技能数。
  int get visibleTotalCount =>
      visible.length +
      visibleExternalGroups.fold<int>(0, (sum, g) => sum + g.skills.length);

  ToolsSkill? findSkill(String keyOrName) {
    for (final s in allSkills) {
      if (s.key == keyOrName) return s;
    }
    for (final s in allSkills) {
      if (s.name == keyOrName) return s;
    }
    return null;
  }

  ToolsSkill? get selected =>
      selectedName == null ? null : findSkill(selectedName!);

  bool get editing => draft != null;

  ToolsState copyWith({
    List<ToolsSkill>? skills,
    List<ExternalSkillGroup>? externalGroups,
    String? query,
    String? selectedName,
    bool clearSelected = false,
    String? draft,
    bool clearDraft = false,
  }) => ToolsState(
    skills: skills ?? this.skills,
    externalGroups: externalGroups ?? this.externalGroups,
    query: query ?? this.query,
    selectedName: clearSelected ? null : selectedName ?? this.selectedName,
    draft: clearDraft ? null : draft ?? this.draft,
  );
}

/// 扫描拖入 / 选择的文件夹结果：支持单个技能目录（含 `SKILL.md`）和父目录（含 `*/SKILL.md`）。
class SkillDirectoryScanResult {
  const SkillDirectoryScanResult({
    this.error,
    this.skillPaths = const [],
    this.isCollection = false,
  });

  final String? error;
  final List<String> skillPaths;
  final bool isCollection;

  bool get isValid => error == null && skillPaths.isNotEmpty;
}

/// Reads a user-selected local directory; never reads paths returned by a host.
/// Symlinks are rejected rather than following files outside the selected tree.
final skillInstallFilesProvider =
    Provider<Future<List<Map<String, Object?>>> Function(String)>((ref) {
      return (path) async {
        final root = Directory(path.trim()).absolute;
        if (!await File('${root.path}/SKILL.md').exists()) {
          throw FormatException(DwoL10n.translate('技能目录必须包含 SKILL.md'));
        }
        final files = <Map<String, Object?>>[];
        await for (final entity in root.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is Link) {
            throw FormatException(DwoL10n.translate('技能目录不能包含符号链接'));
          }
          if (entity is! File) continue;
          final relative = entity.path
              .substring(root.path.length + 1)
              .replaceAll('\\', '/');
          files.add({
            'path': relative,
            'contentBase64': base64Encode(await entity.readAsBytes()),
          });
        }
        files.sort(
          (a, b) => (a['path'] as String).compareTo(b['path'] as String),
        );
        return files;
      };
    });

Future<String?> _defaultSkillDirectoryCheck(String path) async =>
    (await _scanSkillDirectoryOnDisk(path)).error;

/// 兼容旧测试的目录检查 Provider：直接扫描单技能目录或含多个 `*/SKILL.md` 的父目录。
final skillDirectoryCheckProvider = Provider<Future<String?> Function(String)>(
  (ref) => _defaultSkillDirectoryCheck,
);

/// 完整目录扫描 Provider（供 `AddSkillDialog` 区分单个技能 vs 父目录内含多个技能）。
/// 若测试覆盖了 [skillDirectoryCheckProvider]，直接委托给它以避免在 fake-async 中触发磁盘 I/O。
final skillDirectoryScanProvider =
    Provider<Future<SkillDirectoryScanResult> Function(String)>((ref) {
      final check = ref.read(skillDirectoryCheckProvider);
      if (!identical(check, _defaultSkillDirectoryCheck)) {
        return (path) async {
          final err = await check(path);
          return err == null
              ? SkillDirectoryScanResult(skillPaths: [path.trim()])
              : SkillDirectoryScanResult(error: err);
        };
      }
      return _scanSkillDirectoryOnDisk;
    });

Future<SkillDirectoryScanResult> _scanSkillDirectoryOnDisk(
  String rawPath,
) async {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) {
    return SkillDirectoryScanResult(error: DwoL10n.translate('路径是空的'));
  }
  final root = Directory(trimmed).absolute;
  if (await File(root.path).exists()) {
    return SkillDirectoryScanResult(error: DwoL10n.translate('这是一个文件，不是文件夹'));
  }
  if (!await root.exists()) {
    return SkillDirectoryScanResult(error: DwoL10n.translate('找不到这个文件夹'));
  }
  if (await File('${root.path}/SKILL.md').exists()) {
    return SkillDirectoryScanResult(
      skillPaths: [root.path],
      isCollection: false,
    );
  }
  // Check direct subdirectories for `*/SKILL.md`.
  final children = <String>[];
  try {
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      if (await File('${entity.path}/SKILL.md').exists()) {
        children.add(entity.path);
      }
    }
  } catch (_) {}
  children.sort();
  if (children.isNotEmpty) {
    return SkillDirectoryScanResult(skillPaths: children, isCollection: true);
  }
  return SkillDirectoryScanResult(error: DwoL10n.translate('目录里没有 SKILL.md'));
}

/// 技能目录路径的最后一段（装的时候给后端的 `name`）：`C:\work\my-skill` /
/// `~/skills/my-skill/` → `my-skill`；盘符根（`C:`）那段推不出来，回空串。
String skillNameOf(String path) {
  final segments = path
      .trim()
      .replaceAll('\\', '/')
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .toList();
  if (segments.isEmpty) return '';
  final last = segments.last;
  return last.endsWith(':') ? '' : last;
}

class ToolsController extends Notifier<ToolsState> {
  ToolsController({this.fixture});
  final ToolsState? fixture;
  final _refreshQueue = ManagementRefresh();
  ManagementClient get _remote => ManagementClient(ref, 'tools');
  static const _empty = ToolsState(
    skills: [],
    externalGroups: [],
    query: '',
    selectedName: null,
  );

  @override
  ToolsState build() {
    if (fixture != null) return fixture!;
    ref.listen(daemonConnectionProvider, (_, next) {
      _refreshQueue.invalidate();
      state = _empty;
      unawaited(refresh());
    });
    ref.listen(daemonEventsProvider, (_, next) {
      next.whenData((event) {
        if (event.name == 'skill.changed' || event.name == 'config.changed') {
          unawaited(refresh());
        }
      });
    });
    Future.microtask(refresh);
    return _empty;
  }

  Future<void> refresh() =>
      fixture == null ? _refreshQueue.run(_refresh) : Future.value();

  Future<void> _refresh(int generation) async {
    if (!ref.mounted) return;
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    final status = ref.read(managementStatusProvider('tools').notifier);
    status.set(const ManagementStatus(loading: true));
    try {
      if (!_remote.supports('skill.list')) {
        throw UnsupportedError(DwoL10n.translate('技能列表不可用'));
      }
      final repository = DaemonRepository(connection);
      final result = await repository.object('skill.list');

      final hasStructured = result['installed'] is List;
      final List<ToolsSkill> installed;
      final List<ExternalSkillGroup> externalGroups;

      if (hasStructured) {
        installed = [
          for (final raw in result['installed'] as List)
            ToolsSkill.fromWire(jsonObject(raw), ''),
        ];
        externalGroups = [
          for (final rawGroup in result['externalGroups'] as List? ?? const [])
            (() {
              final g = jsonObject(rawGroup);
              final configuredPath = g['path'] as String? ?? '';
              final resolvedPath =
                  g['resolvedPath'] as String? ?? configuredPath;
              return ExternalSkillGroup(
                path: configuredPath,
                resolvedPath: resolvedPath,
                exists: g['exists'] != false,
                skills: [
                  for (final rawSkill in g['skills'] as List? ?? const [])
                    ToolsSkill.fromWire(
                      jsonObject(rawSkill),
                      '',
                      sourceRoot: configuredPath,
                    ),
                ],
              );
            })(),
        ];
      } else {
        // Backwards compatibility with older daemon or legacy test fixtures.
        final rawSkills = (result['skills'] as List? ?? const [])
            .map(jsonObject)
            .toList();
        final needsRoot = rawSkills.any((item) => item['managed'] is! bool);
        final host = needsRoot && connection.supports('daemon.get')
            ? await repository.object('daemon.get')
            : <String, Object?>{};
        final root = host['profileRoot'] as String? ?? '';
        final disabledDetails = <String, String>{
          for (final raw in result['disabledSkills'] as List? ?? const [])
            if (raw is Map)
              if (jsonObject(raw)['name'] case final String name)
                name: jsonObject(raw)['description'] as String? ?? '',
        };
        installed = [
          for (final item in rawSkills) ToolsSkill.fromWire(item, root),
          for (final name in result['disabled'] as List? ?? const [])
            if (!rawSkills.any(
              (item) => item['name'] == name || item['dirName'] == name,
            ))
              ToolsSkill(
                name: name as String,
                description: disabledDetails[name] ?? '',
                content: DwoL10n.translate('停用的技能未提供正文。'),
                enabled: false,
                managed: true,
              ),
        ];
        externalGroups = const [];
      }

      if (!ref.mounted ||
          ref.read(daemonConnectionProvider) != connection ||
          !_refreshQueue.isCurrent(generation)) {
        return;
      }

      String? cachedContent(ToolsSkill skill) {
        final prev = state.findSkill(skill.key);
        if (prev == null) return null;
        if (prev.content == '正在读取正文…') return null;
        return prev.content;
      }

      state = state.copyWith(
        skills: [
          for (final skill in installed)
            skill.copyWith(content: cachedContent(skill)),
        ],
        externalGroups: [
          for (final group in externalGroups)
            group.copyWith(
              skills: [
                for (final skill in group.skills)
                  skill.copyWith(content: cachedContent(skill)),
              ],
            ),
        ],
      );
      if (state.selectedName != null) {
        unawaited(_readContent(state.selectedName!));
      }
      status.set(const ManagementStatus());
    } catch (error) {
      if (ref.mounted &&
          ref.read(daemonConnectionProvider) == connection &&
          _refreshQueue.isCurrent(generation)) {
        _remote.fail(error);
      }
    }
  }

  void setQuery(String query) => state = state.copyWith(query: query);

  void openSkill(String keyOrName) {
    state = state.copyWith(selectedName: keyOrName, clearDraft: true);
    if (fixture == null) unawaited(_readContent(keyOrName));
  }

  Future<void> _readContent(String keyOrName) async {
    final skill = state.findSkill(keyOrName);
    final connection = ref.read(daemonConnectionProvider);
    if (skill == null || connection == null) return;
    try {
      if (!connection.supports('skill.get')) {
        throw UnsupportedError(DwoL10n.translate('请更新 daemon 以读取技能正文'));
      }
      final result = await ref.read(daemonRepositoryProvider).object(
        'skill.get',
        {
          'name': skill.directory ?? skill.name,
          if (skill.path?.isNotEmpty == true) 'path': skill.path,
        },
      );
      if (!ref.mounted || connection != ref.read(daemonConnectionProvider)) {
        return;
      }
      final content = result['content'] as String;
      _updateSkillInState(skill.key, (item) => item.copyWith(content: content));
    } catch (error) {
      if (ref.mounted && connection == ref.read(daemonConnectionProvider)) {
        _remote.fail(error);
      }
    }
  }

  void _updateSkillInState(
    String targetKey,
    ToolsSkill Function(ToolsSkill) transform,
  ) {
    state = state.copyWith(
      skills: [
        for (final item in state.skills)
          item.key == targetKey ? transform(item) : item,
      ],
      externalGroups: [
        for (final group in state.externalGroups)
          group.copyWith(
            skills: [
              for (final item in group.skills)
                item.key == targetKey ? transform(item) : item,
            ],
          ),
      ],
    );
  }

  void backToList() =>
      state = state.copyWith(clearSelected: true, clearDraft: true);

  /// 独立开关任意技能（内置托管与外置技能均支持，上下文注入时过滤，不搬移文件）。
  Future<bool> setEnabled(String keyOrName, bool enabled) async {
    final skill = state.findSkill(keyOrName);
    if (skill == null) return false;
    final ok = await _remote.command(
      'skill.set',
      skill.wireToggleParams(enabled),
    );
    if (ok && ref.mounted) {
      _updateSkillInState(skill.key, (item) => item.copyWith(enabled: enabled));
    }
    return ok;
  }

  /// 删除一枚已安装（托管）技能（`skill.del`）。
  Future<bool> remove(String keyOrName) async {
    final skill = state.findSkill(keyOrName);
    if (skill == null || !skill.managed) return false;
    final ok = await _remote.command('skill.del', {
      'name': skill.directory ?? skill.name,
    });
    if (ok && ref.mounted) {
      state = state.copyWith(
        skills: [...state.skills.where((item) => item.key != skill.key)],
        clearSelected: true,
        clearDraft: true,
      );
    }
    return ok;
  }

  /// 以「仅引用，不复制」方式添加外置技能目录（单个技能或父目录均可）。
  Future<List<String>> addSkillRefs(List<String> paths) async {
    final cleaned = [
      for (final p in paths)
        if (p.trim().isNotEmpty) p.trim(),
    ];
    if (cleaned.isEmpty) return const [];
    if (!_remote.supports('skill.ref.add')) {
      _remote.fail(
        UnsupportedError(DwoL10n.translate('当前 daemon 不支持引用外部技能目录')),
      );
      return cleaned;
    }
    final ok = await _remote.command('skill.ref.add', {'paths': cleaned});
    if (ok) {
      await refresh();
      return const [];
    }
    return cleaned;
  }

  /// 移除一条外置技能目录引用（不删除磁盘文件）。
  Future<bool> removeSkillRef(String configuredPath) async {
    if (!_remote.supports('skill.ref.del')) {
      _remote.fail(
        UnsupportedError(DwoL10n.translate('当前 daemon 不支持移除外部技能目录')),
      );
      return false;
    }
    final ok = await _remote.command('skill.ref.del', {'path': configuredPath});
    if (ok && ref.mounted) {
      state = state.copyWith(
        externalGroups: [
          for (final g in state.externalGroups)
            if (g.path != configuredPath) g,
        ],
      );
      await refresh();
    }
    return ok;
  }

  void startEditing() {
    _remote.fail(UnsupportedError(DwoL10n.translate('当前 daemon 不支持编辑技能正文')));
  }

  void updateDraft(String text) => state = state.copyWith(draft: text);
  void cancelEditing() => state = state.copyWith(clearDraft: true);
  Future<bool> saveDraft() async {
    _remote.fail(UnsupportedError(DwoL10n.translate('当前 daemon 不支持编辑技能正文')));
    return false;
  }

  /// 添加一批目录：
  /// - `referenceOnly == true`：直接调用 `skill.ref.add` 登记路径，不复制文件；
  /// - `referenceOnly == false`：展开单技能目录及含多个 `*/SKILL.md` 的父目录，逐一复制安装。
  Future<List<String>> addSkills(
    List<String> paths, {
    bool referenceOnly = false,
  }) async {
    if (paths.isEmpty) return const [];
    if (referenceOnly) {
      return addSkillRefs(paths);
    }
    if (!_remote.supports('skill.add')) {
      _remote.fail(UnsupportedError(DwoL10n.translate('技能安装不可用')));
      return paths.toList();
    }
    final connection = ref.read(daemonConnectionProvider);
    final scan = ref.read(skillDirectoryScanProvider);
    final failed = <String>[];
    var installedAny = false;
    for (final entryPath in paths) {
      if (!ref.mounted || ref.read(daemonConnectionProvider) != connection) {
        failed.add(entryPath);
        continue;
      }
      final scanned = await scan(entryPath);
      final targets = scanned.isValid ? scanned.skillPaths : [entryPath];
      var entryFailed = false;
      for (final skillDir in targets) {
        if (!ref.mounted || ref.read(daemonConnectionProvider) != connection) {
          entryFailed = true;
          continue;
        }
        try {
          final files = await ref.read(skillInstallFilesProvider)(skillDir);
          if (!ref.mounted ||
              ref.read(daemonConnectionProvider) != connection) {
            entryFailed = true;
            continue;
          }
          final ok = await _remote.command('skill.add', {
            'name': skillNameOf(skillDir),
            'files': files,
          });
          if (ok) {
            installedAny = true;
          } else {
            entryFailed = true;
          }
        } catch (error) {
          if (ref.mounted && ref.read(daemonConnectionProvider) == connection) {
            _remote.fail(error);
          }
          entryFailed = true;
        }
      }
      if (entryFailed) {
        failed.add(entryPath);
      }
    }
    if (installedAny) await refresh();
    return failed;
  }
}

final toolsControllerProvider = NotifierProvider<ToolsController, ToolsState>(
  ToolsController.new,
);

/// 标题计数与列表共用一次过滤，详情弹窗的草稿不参与。
final visibleSkillsProvider = Provider.autoDispose((ref) {
  ref.watch(
    toolsControllerProvider.select(
      (s) => (s.skills, s.externalGroups, s.query),
    ),
  );
  final state = ref.read(toolsControllerProvider);
  final installed = state.visible;
  final groups = state.visibleExternalGroups;
  return (
    query: state.query,
    installed: installed,
    groups: groups,
    count:
        installed.length + groups.fold<int>(0, (n, g) => n + g.skills.length),
  );
});
