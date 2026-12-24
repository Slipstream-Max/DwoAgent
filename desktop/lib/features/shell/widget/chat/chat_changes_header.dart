part of '../chat_body.dart';

final _localChatHost = daemonConnectionProvider.select(
  (connection) => connection?.profile.isLocal,
);

/// A path gets its own line. Keep the last component visible when the
/// containing directory has to be shortened.
class _ChangePath extends StatelessWidget {
  const _ChangePath({required this.prefix, required this.name});

  final String prefix;
  final Widget name;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prefix.isNotEmpty)
          Flexible(
            child: Text(
              prefix,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.shellChatTool.copyWith(
                color: context.dwo.textSecondary,
                fontSize: 13.5,
                fontWeight: FontWeight.w400,
              ),
            ),
          ),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: size.maxWidth),
          child: name,
        ),
      ],
    ),
  );
}

class _TurnChangesHeader extends StatelessWidget {
  const _TurnChangesHeader({
    required this.count,
    required this.added,
    required this.removed,
    required this.cwd,
    required this.remote,
    required this.open,
  });

  final int count;
  final int added;
  final int removed;
  final String? cwd;
  final bool remote;
  final VoidCallback? open;

  Future<void> _copy(BuildContext context, String path) async {
    try {
      await Clipboard.setData(ClipboardData(text: path));
      if (context.mounted) showDwoToast(context, context.tr('已复制到剪贴板'));
    } catch (_) {
      if (context.mounted) {
        showDwoToast(context, context.tr('复制失败，请重试'), isError: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      final dwo = context.dwo;
      final compact = size.maxWidth < 480;
      final small = size.maxWidth < 264;
      final path = cwd;
      final title = count == 1
          ? context.tr('本轮修改 1 个文件')
          : context.tr('本轮修改 # 个文件').replaceFirst('#', '$count');
      final shortTitle = count == 1
          ? context.tr('1 个文件')
          : context.tr('# 个文件').replaceFirst('#', '$count');
      final style = DwoText.shellChatTool.copyWith(
        color: dwo.textPrimary,
        fontSize: compact ? 14 : 15,
        fontWeight: FontWeight.w600,
      );
      final caption = DwoText.shellChatTool.copyWith(
        fontSize: 13.5,
        color: dwo.textSecondary,
        fontWeight: FontWeight.w400,
      );
      final totals = Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          if (added > 0)
            Text(
              '+$added',
              style: caption.copyWith(color: dwo.chatDiffAddText),
            ),
          if (removed > 0)
            Text(
              '-$removed',
              style: caption.copyWith(color: dwo.chatDiffDelText),
            ),
        ],
      );
      final summary = Row(
        spacing: compact ? 6 : 13,
        children: [
          Flexible(
            fit: compact ? FlexFit.tight : FlexFit.loose,
            child: Text(
              small ? shortTitle : title,
              semanticsLabel: title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          if (added > 0 || removed > 0)
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: size.maxWidth * .39),
              child: FittedBox(fit: BoxFit.scaleDown, child: totals),
            ),
        ],
      );
      if (path == null) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            spacing: 8,
            children: [
              Icon(FLucideIcons.pencil, size: 14, color: dwo.chatToolText),
              Expanded(child: summary),
            ],
          ),
        );
      }

      final leaf = path.split(RegExp(r'[/\\]')).last;
      final label = context.tr('打开文件夹');
      final icon = Container(
        width: small ? 32 : 40,
        height: small ? 32 : 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Color.alphaBlend(dwo.glassTrack, dwo.chatCodeSurface),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(
          remote ? FLucideIcons.server : FLucideIcons.folderOpen,
          size: small ? 18 : 21,
          color: dwo.textPrimary,
        ),
      );
      final action = Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 5,
        children: [
          Flexible(
            child: Text(
              compact && leaf.isNotEmpty && leaf.length <= (small ? 5 : 14)
                  ? context.tr('打开 # 文件夹').replaceFirst('#', leaf)
                  : label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: compact
                  ? caption
                  : caption.copyWith(color: dwo.textPrimary),
            ),
          ),
          Icon(
            FLucideIcons.arrowUpRight,
            size: 14,
            color: compact ? dwo.textSecondary : dwo.textPrimary,
          ),
        ],
      );
      final location = ChatTooltip(
        message: '$path\n${context.tr('右键复制路径')}',
        child: GestureDetector(
          key: const ValueKey('turn-changes-location'),
          behavior: HitTestBehavior.opaque,
          onSecondaryTap: () => _copy(context, path),
          onLongPress: () => _copy(context, path),
          child: compact && open != null
              ? DwoAction(onPressed: open, child: action)
              : Row(
                  spacing: 7,
                  children: [
                    if (remote) Text(context.tr('远程'), style: caption),
                    Expanded(
                      child: _ChangePath(
                        prefix: path.substring(0, path.length - leaf.length),
                        name: Text(
                          leaf,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: caption.copyWith(color: dwo.textPrimary),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      );
      return Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 14,
          vertical: 12,
        ),
        child: Row(
          spacing: compact ? 9 : 12,
          children: [
            if (open == null)
              icon
            else
              ChatTooltip(
                message: '$label\n$path',
                child: DwoAction(
                  key: const ValueKey('turn-changes-folder'),
                  onPressed: open,
                  label: label,
                  radius: 10,
                  child: icon,
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [summary, location],
              ),
            ),
            if (!compact && open != null)
              DwoAction(
                key: const ValueKey('turn-changes-open-folder'),
                onPressed: open,
                radius: 8,
                child: Container(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: dwo.border,
                      width: DwoMetrics.hairlineOf(context),
                    ),
                  ),
                  child: action,
                ),
              ),
          ],
        ),
      );
    },
  );
}
