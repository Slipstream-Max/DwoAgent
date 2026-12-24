part of '../shell_composer.dart';

/// 菜单行共用点击范围、选中背景和悬停行为。方向键也更新同一行选中状态。
class _SlashRow extends StatelessWidget {
  const _SlashRow({
    super.key,
    required this.selected,
    required this.kind,
    required this.onHover,
    required this.onPressed,
    required this.child,
  });

  final bool selected;
  final _SlashEntryKind kind;
  final VoidCallback onHover;
  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(),
      child: Semantics(
        selected: selected,
        button: switch (kind) {
          _SlashEntryKind.builtin || _SlashEntryKind.browseFiles => null,
          _ => true,
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: Container(
            height: DwoMetrics.shellComposerCommandItemHeight,
            padding: DwoMetrics.shellPopupItemPadding,
            decoration: BoxDecoration(
              color: selected ? dwo.menuHover : null,
              borderRadius: BorderRadius.circular(
                DwoMetrics.shellPopupItemRadius,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 命令、技能和二级菜单入口共用名称列与说明列。
class _SlashCommandRow extends StatelessWidget {
  const _SlashCommandRow({
    required this.kind,
    required this.name,
    required this.hint,
    required this.icon,
    required this.selected,
    this.badge,
  });

  final _SlashEntryKind kind;
  final String name;
  final String hint;
  final IconData icon;
  final bool selected;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final skill = kind == _SlashEntryKind.skill;
    final scope = kind == _SlashEntryKind.scope;
    final iconColor = skill || selected ? dwo.accent : dwo.textSecondary;
    return Row(
      children: [
        Icon(icon, size: DwoMetrics.shellComposerCommandIcon, color: iconColor),
        const SizedBox(width: 8),
        SizedBox(
          width: DwoMetrics.shellComposerCommandNameWidth,
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.shellMenuItem.copyWith(
              color: skill ? dwo.accent : dwo.textPrimary,
              fontWeight: skill ? FontWeight.w600 : null,
            ),
          ),
        ),
        if (hint.isNotEmpty) ...[
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.shellMenuDesc.copyWith(color: dwo.textSecondary),
            ),
          ),
        ] else if (scope || skill)
          const Spacer(),
        if (scope) ...[
          if (badge != null && badge!.isNotEmpty) ...[
            const SizedBox(width: 6),
            Text(
              badge!,
              style: DwoText.mono.copyWith(
                fontSize: 10.5,
                color: dwo.textSecondary,
              ),
            ),
          ],
          const SizedBox(width: 4),
          Icon(FLucideIcons.chevronRight, size: 13, color: iconColor),
        ] else if (selected) ...[
          const SizedBox(width: 8),
          Icon(FLucideIcons.cornerDownLeft, size: 13, color: dwo.textSecondary),
        ],
      ],
    );
  }
}

/// `/file` 二级浮层（或 `/` 直达）里的一条工作区文件 / 文件夹（单行 32px，与一级菜单等高）。
class _SlashFileRow extends StatelessWidget {
  const _SlashFileRow({required this.entry, required this.selected});

  final WorkspacePathEntry entry;
  final bool selected;

  String get _parentDir {
    final slash = entry.relativePath.lastIndexOf('/');
    if (slash <= 0) return '';
    return entry.relativePath.substring(0, slash);
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final parent = _parentDir;
    return Row(
      children: [
        SizedBox(
          width: 24,
          child: Center(
            child: InlinePathBadge(name: entry.name, isFolder: entry.isDir),
          ),
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: DwoMetrics.shellComposerCommandNameWidth,
          child: Text(
            entry.isDir ? '${entry.name}/' : entry.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.shellMenuItem.copyWith(color: dwo.textPrimary),
          ),
        ),
        if (parent.isNotEmpty) ...[
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              parent,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.shellMenuDesc.copyWith(color: dwo.textSecondary),
            ),
          ),
        ] else
          const Spacer(),
        if (selected) ...[
          const SizedBox(width: 8),
          Icon(FLucideIcons.cornerDownLeft, size: 13, color: dwo.textSecondary),
        ],
      ],
    );
  }
}

/// `/session` 二级浮层（或 `/` 直达）里的一条会话（单行 32px，与一级菜单等高）。
class _SlashSessionRow extends StatelessWidget {
  const _SlashSessionRow({required this.session, required this.selected});

  final ComposerSessionRef session;
  final bool selected;

  String get _shortId {
    final id = session.id;
    return id.length <= 16 ? id : '${id.substring(0, 16)}…';
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final meta = [
      if (session.projectName != null && session.projectName!.isNotEmpty)
        session.projectName!,
      _shortId,
    ].join(' · ');

    return Row(
      children: [
        Icon(
          FLucideIcons.messageSquare,
          size: DwoMetrics.shellComposerCommandIcon,
          color: session.running || selected ? dwo.accent : dwo.textSecondary,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            session.displayTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.shellMenuItem.copyWith(color: dwo.textPrimary),
          ),
        ),
        const SizedBox(width: 12),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 185),
          child: Text(
            meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: DwoText.shellMenuDesc.copyWith(color: dwo.textSecondary),
          ),
        ),
        if (session.running) ...[
          const SizedBox(width: 8),
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: dwo.accent,
              shape: BoxShape.circle,
            ),
          ),
        ],
        if (selected) ...[
          const SizedBox(width: 8),
          Icon(FLucideIcons.cornerDownLeft, size: 13, color: dwo.textSecondary),
        ],
      ],
    );
  }
}

enum _SlashPopupMode { root, file, session, skill }

enum _SlashEntryKind { scope, builtin, skill, file, session, browseFiles }

class _SlashPopupEntry {
  const _SlashPopupEntry._({
    required this.id,
    required this.kind,
    this.commandName,
    this.description = '',
    this.badge,
    this.scopeMode,
    this.fileEntry,
    this.sessionRef,
  });

  factory _SlashPopupEntry.scope({
    required String name,
    required _SlashPopupMode mode,
    required String description,
    String? badge,
  }) => _SlashPopupEntry._(
    id: 'scope:$name',
    kind: _SlashEntryKind.scope,
    commandName: name,
    description: description,
    badge: badge,
    scopeMode: mode,
  );

  factory _SlashPopupEntry.builtin(Map<String, Object?> command) {
    final name = '${command['name']}';
    return _SlashPopupEntry._(
      id: 'cmd:$name',
      kind: _SlashEntryKind.builtin,
      commandName: name,
      description: '${command['description'] ?? ''}',
    );
  }

  factory _SlashPopupEntry.skill(Map<String, Object?> command) {
    final name = '${command['name']}';
    return _SlashPopupEntry._(
      id: 'skill:$name',
      kind: _SlashEntryKind.skill,
      commandName: name,
      description: '${command['description'] ?? ''}',
    );
  }

  factory _SlashPopupEntry.file(WorkspacePathEntry entry) => _SlashPopupEntry._(
    id: 'file:${entry.path}',
    kind: _SlashEntryKind.file,
    fileEntry: entry,
  );

  factory _SlashPopupEntry.session(ComposerSessionRef session) =>
      _SlashPopupEntry._(
        id: 'session:${session.id}',
        kind: _SlashEntryKind.session,
        sessionRef: session,
      );

  const _SlashPopupEntry.browseFiles()
    : id = 'action:browse-files',
      kind = _SlashEntryKind.browseFiles,
      commandName = null,
      description = '',
      badge = null,
      scopeMode = null,
      fileEntry = null,
      sessionRef = null;

  final String id;
  final _SlashEntryKind kind;
  final String? commandName;
  final String description;
  final String? badge;
  final _SlashPopupMode? scopeMode;
  final WorkspacePathEntry? fileEntry;
  final ComposerSessionRef? sessionRef;
}

/// 光标所在的那个斜杠词：`start` 是 `/` 的下标，`end` 是光标位置。
class _SlashTrigger {
  const _SlashTrigger({
    required this.start,
    required this.end,
    required this.query,
    required this.mode,
    required this.subQuery,
  });

  final int start;
  final int end;
  final String query;
  final _SlashPopupMode mode;
  final String subQuery;
}

class _SubmitIntent extends Intent {
  const _SubmitIntent();
}

class _NewlineIntent extends Intent {
  const _NewlineIntent();
}

class _PasteIntent extends Intent {
  const _PasteIntent();
}
