import 'package:flutter/foundation.dart';

/// 存储管理页快照（对应 daemon `storage.summary`）。
@immutable
class StorageSummary {
  const StorageSummary({
    required this.profileRoot,
    required this.totalBytes,
    this.sessionSizesIncluded = true,
    required this.categories,
    required this.database,
    required this.sessions,
    required this.workspaces,
    required this.skills,
    required this.logs,
  });

  factory StorageSummary.fromJson(Map<String, Object?> json) {
    final categoriesRaw = json['categories'] as Map? ?? const {};
    final dbRaw = json['database'] as Map? ?? const {};
    final logsRaw = json['logs'] as Map? ?? const {};
    return StorageSummary(
      profileRoot: json['profileRoot'] as String? ?? '',
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      // Older daemons always computed the per-session sizes inline; only the
      // new fast summary marks them as omitted.
      sessionSizesIncluded: json['sessionSizesIncluded'] != false,
      categories: StorageCategories.fromJson(
        Map<String, Object?>.from(categoriesRaw),
      ),
      database: StorageDatabaseInfo.fromJson(Map<String, Object?>.from(dbRaw)),
      sessions: [
        for (final item in (json['sessions'] as List? ?? const []))
          if (item is Map)
            StorageSessionItem.fromJson(Map<String, Object?>.from(item)),
      ],
      workspaces: [
        for (final item in (json['workspaces'] as List? ?? const []))
          if (item is Map)
            StorageWorkspaceItem.fromJson(Map<String, Object?>.from(item)),
      ],
      skills: [
        for (final item in (json['skills'] as List? ?? const []))
          if (item is Map)
            StorageSkillItem.fromJson(Map<String, Object?>.from(item)),
      ],
      logs: StorageLogsInfo.fromJson(Map<String, Object?>.from(logsRaw)),
    );
  }

  final String profileRoot;
  final int totalBytes;

  /// False when `sessions[].dbBytes` was intentionally left at zero and the
  /// caller should fetch `storage.sessions` for the breakdown.
  final bool sessionSizesIncluded;
  final StorageCategories categories;
  final StorageDatabaseInfo database;
  final List<StorageSessionItem> sessions;
  final List<StorageWorkspaceItem> workspaces;
  final List<StorageSkillItem> skills;
  final StorageLogsInfo logs;

  List<StorageSessionItem> get activeSessions =>
      sessions.where((s) => !s.archived).toList(growable: false);

  List<StorageSessionItem> get archivedSessions =>
      sessions.where((s) => s.archived).toList(growable: false);

  List<StorageWorkspaceItem> get orphanWorkspaces =>
      workspaces.where((w) => w.orphan).toList(growable: false);
}

@immutable
class StorageCategories {
  const StorageCategories({
    required this.sessionsBytes,
    required this.workspacesBytes,
    required this.attachmentsBytes,
    required this.skillsBytes,
    required this.logsBytes,
  });

  factory StorageCategories.fromJson(Map<String, Object?> json) =>
      StorageCategories(
        sessionsBytes: (json['sessionsBytes'] as num?)?.toInt() ?? 0,
        workspacesBytes: (json['workspacesBytes'] as num?)?.toInt() ?? 0,
        attachmentsBytes: (json['attachmentsBytes'] as num?)?.toInt() ?? 0,
        skillsBytes: (json['skillsBytes'] as num?)?.toInt() ?? 0,
        logsBytes: (json['logsBytes'] as num?)?.toInt() ?? 0,
      );

  final int sessionsBytes;
  final int workspacesBytes;
  final int attachmentsBytes;
  final int skillsBytes;
  final int logsBytes;
}

@immutable
class StorageDatabaseInfo {
  const StorageDatabaseInfo({
    required this.bytes,
    required this.freelistBytes,
    required this.pageSize,
    required this.pageCount,
    required this.freelistCount,
  });

  factory StorageDatabaseInfo.fromJson(Map<String, Object?> json) =>
      StorageDatabaseInfo(
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
        freelistBytes: (json['freelistBytes'] as num?)?.toInt() ?? 0,
        pageSize: (json['pageSize'] as num?)?.toInt() ?? 0,
        pageCount: (json['pageCount'] as num?)?.toInt() ?? 0,
        freelistCount: (json['freelistCount'] as num?)?.toInt() ?? 0,
      );

  final int bytes;
  final int freelistBytes;
  final int pageSize;
  final int pageCount;
  final int freelistCount;
}

@immutable
class StorageSessionItem {
  const StorageSessionItem({
    required this.sessionId,
    required this.title,
    required this.archived,
    required this.updatedAtMs,
    this.projectId,
    this.projectName,
    required this.dbBytes,
    required this.workspaceBytes,
    required this.totalBytes,
  });

  factory StorageSessionItem.fromJson(Map<String, Object?> json) =>
      StorageSessionItem(
        sessionId: json['sessionId'] as String? ?? '',
        title: json['title'] as String? ?? '',
        archived: json['archived'] == true,
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        projectId: json['projectId'] as String?,
        projectName: json['projectName'] as String?,
        dbBytes: (json['dbBytes'] as num?)?.toInt() ?? 0,
        workspaceBytes: (json['workspaceBytes'] as num?)?.toInt() ?? 0,
        totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      );

  final String sessionId;
  final String title;
  final bool archived;
  final int updatedAtMs;
  final String? projectId;
  final String? projectName;
  final int dbBytes;
  final int workspaceBytes;
  final int totalBytes;

  StorageSessionItem withDbBytes(int value) => StorageSessionItem(
    sessionId: sessionId,
    title: title,
    archived: archived,
    updatedAtMs: updatedAtMs,
    projectId: projectId,
    projectName: projectName,
    dbBytes: value,
    workspaceBytes: workspaceBytes,
    totalBytes: value + workspaceBytes,
  );
}

@immutable
class StorageWorkspaceItem {
  const StorageWorkspaceItem({
    required this.name,
    required this.path,
    required this.bytes,
    required this.orphan,
    required this.ownerKind,
    required this.ownerTitle,
    required this.archived,
  });

  factory StorageWorkspaceItem.fromJson(Map<String, Object?> json) =>
      StorageWorkspaceItem(
        name: json['name'] as String? ?? '',
        path: json['path'] as String? ?? '',
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
        orphan: json['orphan'] == true,
        ownerKind: json['ownerKind'] as String? ?? 'orphan',
        ownerTitle: json['ownerTitle'] as String?,
        archived: json['archived'] == true,
      );

  final String name;
  final String path;
  final int bytes;
  final bool orphan;
  final String ownerKind;
  final String? ownerTitle;
  final bool archived;
}

@immutable
class StorageSkillItem {
  const StorageSkillItem({
    required this.name,
    required this.bytes,
    required this.disabled,
  });

  factory StorageSkillItem.fromJson(Map<String, Object?> json) =>
      StorageSkillItem(
        name: json['name'] as String? ?? '',
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
        disabled: json['disabled'] == true,
      );

  final String name;
  final int bytes;
  final bool disabled;
}

@immutable
class StorageLogsInfo {
  const StorageLogsInfo({required this.bytes, required this.fileCount});

  factory StorageLogsInfo.fromJson(Map<String, Object?> json) =>
      StorageLogsInfo(
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
        fileCount: (json['fileCount'] as num?)?.toInt() ?? 0,
      );

  final int bytes;
  final int fileCount;
}

/// 人类可读字节数格式化（`1.28 GB` / `657.5 MB` / `512 KB` / `0 B`）。
String formatStorageBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const kb = 1024.0;
  const mb = kb * 1024.0;
  const gb = mb * 1024.0;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) {
    final v = bytes / mb;
    return '${v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1)} MB';
  }
  if (bytes >= kb) {
    final v = bytes / kb;
    return '${v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}
