import 'dart:io';

/// 三段式「定制」工作区页的分段。
enum CustomizationTab { skills, prompts, hooks }

/// 将用户主目录前缀折叠为 `~/`，统一斜杠与 Windows verbatim 前缀。
String contractHomePath(String rawPath) {
  final normalized = rawPath
      .trim()
      .replaceAll('\\', '/')
      .replaceFirst(RegExp(r'^//\?/'), '');
  if (normalized.isEmpty) return normalized;
  final home = Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
  if (home == null || home.isEmpty) return normalized;
  final prefix =
      '${home.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '')}/';
  final matched = Platform.isWindows
      ? normalized.toLowerCase().startsWith(prefix.toLowerCase())
      : normalized.startsWith(prefix);
  return matched ? '~/${normalized.substring(prefix.length)}' : normalized;
}

/// 节选较长路径用于分组标题展示（保留头部与末尾两段，完整路径由 Tooltip 承载）。
String shortenDisplayPath(String rawPath, {int maxChars = 44}) {
  final path = contractHomePath(rawPath);
  if (path.length <= maxChars) return path;
  final parts = path.split('/').where((s) => s.isNotEmpty).toList();
  if (parts.length <= 2) {
    final keep = (maxChars - 3) ~/ 2;
    return '${path.substring(0, keep)}…${path.substring(path.length - keep)}';
  }
  final prefix = path.startsWith('/') ? '/${parts.first}' : parts.first;
  final tail = '${parts[parts.length - 2]}/${parts.last}';
  final candidate = '$prefix/…/$tail';
  if (candidate.length <= maxChars) return candidate;
  final tailOnly = '…/$tail';
  if (tailOnly.length <= maxChars) return tailOnly;
  return '…/${parts.last}';
}

/// 一枚技能（后端 `skill.list` 返回的已安装 / 外置技能 + 独立开关状态）。
class ToolsSkill {
  const ToolsSkill({
    required this.name,
    required this.description,
    required this.content,
    this.id = '',
    this.directory,
    this.path,
    this.managed = false,
    this.enabled = true,
    this.source = 'managed',
    this.sourceRoot,
  });

  /// 稳定技能 ID（如 `managed:<dir>` 或 `external:<canon_path>`）。
  /// 测试 fixture 省略时退回 `directory ?? name`。
  final String id;

  /// `SKILL.md` frontmatter 里的 `name`（缺省时为目录名）。
  final String name;

  /// 技能目录名。后端按目录名删除（`skill.del`）。省略时等于 [name]。
  final String? directory;
  final String? path;
  final bool managed;

  /// frontmatter 里的 `description`。
  final String description;

  /// `SKILL.md` 全文，用于详情弹窗只读展示。
  final String content;

  /// 上下文注入开关（内置与外置技能均可独立开关，不再搬移磁盘目录）。
  final bool enabled;

  /// 来源标识：`managed` | `external` | `workspace`。
  final String source;

  /// 外置技能所属的配置目录根路径（可选）。
  final String? sourceRoot;

  /// 用于列表选择、开关与内容缓存的唯一键。
  String get key => id.isNotEmpty ? id : (directory ?? name);

  /// 发给 `skill.set` 的载荷：新版携带稳定 `id`，兼容旧版仅传 `name`。
  Map<String, Object?> wireToggleParams(bool nextEnabled) {
    if (id.isNotEmpty) {
      return {'id': id, 'enabled': nextEnabled};
    }
    return {'name': directory ?? name, 'enabled': nextEnabled};
  }

  factory ToolsSkill.fromWire(
    Map<String, Object?> value,
    String profileRoot, {
    String? sourceRoot,
  }) {
    final path = value['path'] as String? ?? '';
    final normalized = path
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^//\?/'), '');
    final parts = normalized.split('/');
    final inferredDir = parts.length > 1 ? parts[parts.length - 2] : null;
    final directory =
        (value['dirName'] as String?)?.trim().isNotEmpty == true
        ? value['dirName'] as String
        : inferredDir;
    final root = profileRoot
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^//\?/'), '')
        .replaceAll(RegExp(r'/+$'), '');
    final serverManaged = value['managed'];
    final managed = serverManaged is bool
        ? serverManaged
        : (root.isNotEmpty &&
              (normalized == '$root/.agents/skills/$directory/SKILL.md' ||
                  normalized == '$root/resource/skills/$directory/SKILL.md'));
    final wireId = (value['id'] as String?)?.trim() ?? '';
    final source =
        (value['source'] as String?)?.trim().isNotEmpty == true
        ? value['source'] as String
        : (managed ? 'managed' : 'external');
    return ToolsSkill(
      id: wireId,
      name: value['name'] as String,
      description: value['description'] as String? ?? '',
      content: value['content'] as String? ?? '正在读取正文…',
      directory: directory,
      path: path,
      managed: managed,
      enabled: value['enabled'] != false,
      source: source,
      sourceRoot: value['sourceRoot'] as String? ?? sourceRoot,
    );
  }

  String get directoryPath {
    final raw = path;
    if (raw == null || raw.isEmpty) return '不可用';
    final parts = raw
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^//\?/'), '')
        .split('/');
    return parts.length > 1 ? parts.take(parts.length - 1).join('/') : raw;
  }

  String get displayDirectoryPath {
    final directory = directoryPath;
    if (directory == '不可用') return directory;
    return contractHomePath(directory);
  }

  ToolsSkill copyWith({
    String? id,
    String? description,
    String? content,
    bool? enabled,
    String? source,
    String? sourceRoot,
  }) => ToolsSkill(
    id: id ?? this.id,
    name: name,
    directory: directory,
    path: path,
    managed: managed,
    description: description ?? this.description,
    content: content ?? this.content,
    enabled: enabled ?? this.enabled,
    source: source ?? this.source,
    sourceRoot: sourceRoot ?? this.sourceRoot,
  );
}

/// 一个外置技能目录分组（对应 `externalSkillsDirs` 中的一条配置路径）。
class ExternalSkillGroup {
  const ExternalSkillGroup({
    required this.path,
    required this.resolvedPath,
    required this.exists,
    required this.skills,
  });

  /// `profile.yaml` 中保存的原始路径（用于 `skill.ref.del`）。
  final String path;

  /// 展开 `~/` 后的解析路径。
  final String resolvedPath;

  /// 该目录在磁盘上是否存在。
  final bool exists;

  /// 从该目录（单 skill 或父目录）扫描出的全部技能。
  final List<ToolsSkill> skills;

  /// 分组头节选展示路径。
  String get shortLabel => shortenDisplayPath(path.isNotEmpty ? path : resolvedPath);

  /// Tooltip 完整展示路径。
  String get fullPath =>
      contractHomePath(resolvedPath.isNotEmpty ? resolvedPath : path);

  ExternalSkillGroup copyWith({
    String? path,
    String? resolvedPath,
    bool? exists,
    List<ToolsSkill>? skills,
  }) => ExternalSkillGroup(
    path: path ?? this.path,
    resolvedPath: resolvedPath ?? this.resolvedPath,
    exists: exists ?? this.exists,
    skills: skills ?? this.skills,
  );
}
