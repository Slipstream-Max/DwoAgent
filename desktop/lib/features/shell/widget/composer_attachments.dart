import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart' show Tooltip;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/composer_models.dart';
import '../state/composer_state.dart';
import 'chat_download.dart';
import 'chat_markdown_image.dart';
import 'chat_media_viewer.dart';

/// 悬浮卡跟那一格之间的空档、离窗口边的安全距离。
const _cardGap = 6.0;
const _cardMargin = 8.0;

/// 卡片大小只能估（量不到）：图卡按「最大图 + 一行路径」估，够判断翻不翻、会不会伸出
/// 右边；文字卡就是一行。
const _estimatedImageCardHeight = 270.0;
const _estimatedChipCardHeight = 68.0;

/// 悬浮卡那张卡自己 —— 卡片内容随附件变（图卡可能一个字都没有），按内容找不稳，
/// 测试按这个 key 定位。
const hoverCardKey = ValueKey('shell-attachment-hover-card');

/// 卡片摆在窗口坐标系里的哪一块 —— 直接给 `Positioned` 用的那组边距。
///
/// 翻到上面时用 `bottom` 定位（卡片自己往上长），所以**不用知道卡片多高** ——
/// 早先用 `CompositedTransformFollower` + `Align` 是做错了：Overlay 的 Stack 给孩子
/// 的是**紧约束**，`Align` 会撑满整窗，卡片就被顶到窗口最上面去了。
@immutable
class _HoverCardAnchor {
  const _HoverCardAnchor({this.top, this.bottom, this.left, this.right});

  final double? top;
  final double? bottom;
  final double? left;
  final double? right;
}

/// 用户消息气泡里那一排附件（输入条现在不用它 —— 附件在正文里，见
/// [ComposerInlineAttachment]）。
///
/// 图片画 56×56 缩略图、文件画一条「图标 + 名字 + 大小」；横着排一行，多了自己滚
/// （不换行 —— 不然挂十个文件输入条就被顶到天上了）。
///
/// [onRemove] 给了才画那颗 ✕：输入条上能删，已经发出去的消息里不能。
class ComposerAttachmentStrip extends StatelessWidget {
  const ComposerAttachmentStrip({
    super.key,
    required this.attachments,
    this.onRemove,
  });

  final List<ShellAttachment> attachments;
  final void Function(ShellAttachment item)? onRemove;

  @override
  Widget build(BuildContext context) => dwoScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      spacing: DwoMetrics.shellAttachGap,
      children: [
        for (final item in attachments)
          AttachmentHoverCard(
            key: ValueKey(item.id),
            item: item,
            child: item.isImage
                ? _Thumb(
                    item: item,
                    onRemove: onRemove == null ? null : () => onRemove!(item),
                  )
                : _FileChip(
                    item: item,
                    onRemove: onRemove == null ? null : () => onRemove!(item),
                  ),
          ),
      ],
    ),
  );
}

/// 图片：56×56、圆角 8、1px 描边；删除按钮压在右上角。
class _Thumb extends StatelessWidget {
  const _Thumb({required this.item, this.onRemove});

  final ShellAttachment item;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return SizedBox(
      width: DwoMetrics.shellAttachThumb,
      height: DwoMetrics.shellAttachThumb,
      child: Stack(
        children: [
          Positioned.fill(
            child: Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: dwo.glassInset,
                borderRadius: BorderRadius.circular(
                  DwoMetrics.shellAttachThumbRadius,
                ),
                border: Border.all(color: dwo.borderSoft),
              ),
              child: _image(context),
            ),
          ),
          if (onRemove case final onRemove?)
            Positioned(
              top: 2,
              right: 2,
              child: _RemoveButton(onPressed: onRemove, circular: true),
            ),
        ],
      ),
    );
  }

  /// 粘贴进来的图片带着字节、插入进来的有路径；都没有（或者文件坏了）就画个占位
  /// 图标 —— 别让一条坏附件把整条输入条弄崩。
  Widget _image(BuildContext context) {
    final thumb = attachmentImage(context, item);
    final source = item.remoteUri ?? item.remotePath ?? item.path;
    if (onRemove != null || (source == null && item.bytes == null)) {
      return thumb;
    }
    final svg =
        item.mimeType == 'image/svg+xml' ||
        item.name.toLowerCase().endsWith('.svg');
    final bytes = item.bytes;
    Widget image(bool fullSize) => ChatMarkdownImage(
      source: source ?? '',
      bytes: bytes,
      fullSize: fullSize,
      isSvg: svg,
    );
    return ChatMediaPreview(
      compact: true,
      source: source,
      fileName: item.name,
      bytes: bytes,
      isSvg: svg,
      enlarged: image(true),
      child: SizedBox.expand(
        child: svg || source?.startsWith('http') == true ? image(false) : thumb,
      ),
    );
  }
}

/// 正文里那一格：跟文字、光标排在同一行里的一个小缩略图 / 文件 chip。
///
/// 由输入条的 `TextEditingController.buildTextSpan` 把私用区那个占位字符换成它
/// （`WidgetSpan`）—— 这就是「图片在文本框里」的那一格。
class ComposerInlineAttachment extends StatelessWidget {
  const ComposerInlineAttachment({super.key, required this.item});

  final ShellAttachment item;

  @override
  Widget build(BuildContext context) {
    final child = item.isImage ? _inlineThumb(context) : _inlineChip(context);
    final masked = _UploadVeil(
      item: item,
      radius: item.isImage
          ? DwoMetrics.shellInlineThumbRadius
          : DwoMetrics.shellInlineChipRadius,
      child: child,
    );
    return AttachmentHoverCard(
      item: item,
      child: item.isImage && item.uploadFailed
          ? Stack(
              children: [
                masked,
                Positioned(
                  top: 1,
                  right: 1,
                  child: _AttachmentRetryButton(itemId: item.id),
                ),
              ],
            )
          : masked,
    );
  }

  Widget _inlineThumb(BuildContext context) => Container(
    width: DwoMetrics.shellInlineThumbWidth,
    height: DwoMetrics.shellInlineThumbHeight,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: context.dwo.glassInset,
      borderRadius: BorderRadius.circular(DwoMetrics.shellInlineThumbRadius),
      border: Border.all(
        color: item.uploadFailed
            ? context.dwo.dangerAction
            : context.dwo.borderSoft,
      ),
    ),
    child: attachmentImage(context, item),
  );

  Widget _inlineChip(BuildContext context) {
    final dwo = context.dwo;
    final fill = item.uploadFailed
        ? dwo.dangerAction.withValues(alpha: context.isDark ? 0.16 : 0.10)
        : dwo.accent.withValues(alpha: context.isDark ? 0.14 : 0.08);
    final border = item.uploadFailed
        ? dwo.dangerAction.withValues(alpha: 0.45)
        : dwo.accent.withValues(alpha: 0.22);

    return Container(
      height: DwoMetrics.shellInlineChipHeight,
      padding: DwoMetrics.shellInlineChipPadding,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(DwoMetrics.shellInlineChipRadius),
        border: Border.all(color: border),
      ),
      child: Row(
        // **`min` 不能省**：`WidgetSpan` 的孩子拿到的是「整行可用宽度」那个约束，
        // 默认的 `max` 会把 chip 撑满一整行（正文里那一格就成了一条横杠）。
        mainAxisSize: MainAxisSize.min,
        spacing: DwoMetrics.shellInlineChipGap,
        children: [
          _InlineFileBadge(item: item),
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: DwoMetrics.shellInlineChipMaxWidth,
            ),
            child: Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.shellAttachName.copyWith(
                color: item.uploadFailed ? dwo.dangerAction : dwo.accent,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (item.uploadFailed) _AttachmentRetryButton(itemId: item.id),
        ],
      ),
    );
  }
}

/// 行内文件块前导标识：常见源码 / 配置给短类型色标（如 `JS`、`Y`、`PY`、`RS`），
/// 文件夹与通用文件用紧凑线性图标，使文件 chip 与 [ComposerSkillChip] 视觉统一。
class InlinePathBadge extends StatelessWidget {
  const InlinePathBadge({
    super.key,
    required this.name,
    required this.isFolder,
    this.failed = false,
  });

  final String name;
  final bool isFolder;
  final bool failed;

  static (String label, Color color)? badgeForExtension(String ext) =>
      switch (ext) {
        'js' || 'mjs' || 'cjs' => ('JS', const Color(0xFFE5A00D)),
        'jsx' => ('JSX', const Color(0xFF4FB3D9)),
        'ts' || 'mts' || 'cts' => ('TS', const Color(0xFF3178C6)),
        'tsx' => ('TSX', const Color(0xFF3178C6)),
        'yaml' || 'yml' => ('Y', const Color(0xFF9B6BFF)),
        'json' || 'jsonc' => ('{}', const Color(0xFF2EA89C)),
        'py' => ('PY', const Color(0xFF4B8BBE)),
        'rs' => ('RS', const Color(0xFFDE6B48)),
        'dart' => ('DT', const Color(0xFF00B4AB)),
        'go' => ('GO', const Color(0xFF00ADD8)),
        'md' || 'mdx' => ('MD', const Color(0xFF6B8AFD)),
        'sh' || 'ps1' || 'bat' || 'cmd' => ('SH', const Color(0xFF4DAA57)),
        'html' || 'htm' => ('<>', const Color(0xFFE34F26)),
        'css' || 'scss' => ('#', const Color(0xFF2965F1)),
        'toml' || 'ini' || 'conf' => ('CFG', const Color(0xFF8B95A5)),
        'sql' => ('SQL', const Color(0xFFE38C00)),
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    if (isFolder) {
      return Icon(
        FLucideIcons.folder,
        size: DwoMetrics.shellInlineChipIcon,
        color: dwo.accent,
      );
    }
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 && dot < name.length - 1
        ? name.substring(dot + 1).toLowerCase()
        : '';
    final badge = badgeForExtension(ext);
    if (badge != null) {
      return Text(
        badge.$1,
        maxLines: 1,
        softWrap: false,
        style: DwoText.mono.copyWith(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          height: 1.0,
          color: badge.$2,
        ),
      );
    }
    return Icon(
      FLucideIcons.fileText,
      size: DwoMetrics.shellInlineChipIcon,
      color: failed ? dwo.dangerAction : dwo.accent,
    );
  }
}

class _InlineFileBadge extends StatelessWidget {
  const _InlineFileBadge({required this.item});

  final ShellAttachment item;

  @override
  Widget build(BuildContext context) => InlinePathBadge(
    name: item.name,
    isFolder: item.isFolder,
    failed: item.uploadFailed,
  );
}

class _AttachmentRetryButton extends ConsumerWidget {
  const _AttachmentRetryButton({required this.itemId});

  final String itemId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    return Tooltip(
      message: context.tr('重试'),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(composerProvider.notifier).retryUpload(itemId),
        child: Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            color: dwo.menu,
            shape: BoxShape.circle,
            border: Border.all(color: dwo.dangerAction.withValues(alpha: 0.45)),
          ),
          child: Icon(
            FLucideIcons.refreshCw,
            size: 10,
            color: dwo.dangerAction,
          ),
        ),
      ),
    );
  }
}

/// 未上传部分盖一层灰；蒙版从右往左退，原色从左往右露出来。
///
/// 文件条和图片缩略图共用这一层。左边界那条 1px 线是进度前沿 —— 单色文件条
/// 只靠灰罩很难看出在动。
class _UploadVeil extends StatelessWidget {
  const _UploadVeil({
    required this.item,
    required this.radius,
    required this.child,
  });

  final ShellAttachment item;
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final pending = switch (item.uploadState) {
      ShellAttachmentUpload.queued => 1.0,
      ShellAttachmentUpload.uploading => (1 - item.uploadProgress).clamp(
        0.0,
        1.0,
      ),
      ShellAttachmentUpload.failed => 1.0,
      _ => 0.0,
    };
    if (pending <= 0.001) return child;
    final dwo = context.dwo;
    final edge = item.uploadFailed
        ? dwo.dangerAction
        : dwo.accent.withValues(alpha: 0.85);
    final veil = const Color(0xFF000000)
        .withValues(alpha: context.isDark ? 0.44 : 0.27);

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          child,
          Positioned.fill(
            child: IgnorePointer(
              child: FractionallySizedBox(
                alignment: Alignment.centerRight,
                widthFactor: pending,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: veil,
                    border: Border(left: BorderSide(color: edge, width: 1)),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 正文里「成形的 skill」那一格：`/skill codex-session` 这种写全了的指令，
/// 由输入条的 `buildTextSpan` 换成一个带立方体图标的小块 —— 跟斜杠浮层里的
/// 技能条一致：立方体图标 + accent 蓝的名字，不再是一段干巴巴的文本。
///
/// 只是**画法**变了：正文里的字符原样保留（发送 / 解析还走纯文本）。
class ComposerSkillChip extends StatelessWidget {
  const ComposerSkillChip({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Container(
      height: DwoMetrics.shellInlineChipHeight,
      padding: DwoMetrics.shellInlineChipPadding,
      decoration: BoxDecoration(
        color: dwo.accent.withValues(alpha: context.isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(DwoMetrics.shellInlineChipRadius),
        border: Border.all(color: dwo.accent.withValues(alpha: 0.22)),
      ),
      child: Row(
        // `min` 不能省（跟文件 chip 同理）：`WidgetSpan` 的孩子拿到整行宽度。
        mainAxisSize: MainAxisSize.min,
        spacing: DwoMetrics.shellInlineChipGap,
        children: [
          Icon(
            FLucideIcons.box,
            size: DwoMetrics.shellInlineChipIcon,
            color: dwo.accent,
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: DwoMetrics.shellInlineChipMaxWidth,
            ),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.shellAttachName.copyWith(
                color: dwo.accent,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 正文里「成形的 session 引用」那一格：`/session <id>` 在输入框和用户气泡里
/// 画成与文件块、技能块同构的小块（对话图标 + accent 蓝会话标题），悬停显示
/// 会话 ID 与所属项目 / 工作目录。
class ComposerSessionChip extends StatelessWidget {
  const ComposerSessionChip({super.key, required this.session, this.onTap});

  final ComposerSessionRef session;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    Widget chip = Container(
      height: DwoMetrics.shellInlineChipHeight,
      padding: DwoMetrics.shellInlineChipPadding,
      decoration: BoxDecoration(
        color: dwo.accent.withValues(alpha: context.isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(DwoMetrics.shellInlineChipRadius),
        border: Border.all(color: dwo.accent.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: DwoMetrics.shellInlineChipGap,
        children: [
          Icon(
            FLucideIcons.messageSquare,
            size: DwoMetrics.shellInlineChipIcon,
            color: dwo.accent,
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: DwoMetrics.shellInlineChipMaxWidth,
            ),
            child: Text(
              session.displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.shellAttachName.copyWith(
                color: dwo.accent,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
    if (onTap != null) {
      chip = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: chip,
        ),
      );
    }
    return _HoverCard(builder: _card, child: chip);
  }

  Widget _card(BuildContext context) {
    final dwo = context.dwo;
    final subtitle = [
      if (session.projectName != null && session.projectName!.isNotEmpty)
        session.projectName!,
      if (session.cwd != null && session.cwd!.isNotEmpty) session.cwd!,
    ].join(' · ');

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: DwoMetrics.shellInlineChipGap,
          children: [
            Icon(
              FLucideIcons.messageSquare,
              size: DwoMetrics.shellInlineChipIcon,
              color: dwo.accent,
            ),
            Flexible(
              child: Text(
                session.displayTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.shellAttachName.copyWith(color: dwo.textPrimary),
              ),
            ),
          ],
        ),
        Text(
          session.id,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: DwoText.mono.copyWith(fontSize: 11, color: dwo.textSecondary),
        ),
        if (subtitle.isNotEmpty)
          Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: DwoText.shellAttachSize.copyWith(color: dwo.textSecondary),
          ),
      ],
    );
  }
}

/// 悬停 180ms 后显示，移出时立即移除。卡片不接收指针事件。
class _HoverCard extends StatefulWidget {
  const _HoverCard({
    required this.child,
    required this.builder,
    this.estimatedHeight = _estimatedChipCardHeight,
    this.cardKey,
  });

  final Widget child;
  final WidgetBuilder builder;
  final double estimatedHeight;
  final Key? cardKey;

  @override
  State<_HoverCard> createState() => _HoverCardState();
}

class _HoverCardState extends State<_HoverCard> {
  Timer? _timer;
  OverlayEntry? _entry;
  _HoverCardAnchor _anchor = const _HoverCardAnchor(
    top: _cardMargin,
    right: _cardMargin,
  );

  @override
  void dispose() {
    _hide();
    super.dispose();
  }

  void _scheduleShow() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      _hide();
      _anchor = _place();
      _entry = OverlayEntry(builder: _card);
      Overlay.of(context).insert(_entry!);
    });
  }

  _HoverCardAnchor _place() {
    final box = context.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null || !box.hasSize) {
      return _anchor;
    }
    final origin = box.localToGlobal(Offset.zero, ancestor: overlay);
    final window = overlay.size;
    final above =
        origin.dy + box.size.height + _cardGap + widget.estimatedHeight >
        window.height - _cardMargin;
    final pinRight =
        origin.dx + DwoMetrics.shellHoverCardMaxWidth >
        window.width - _cardMargin;
    return _HoverCardAnchor(
      top: above ? null : origin.dy + box.size.height + _cardGap,
      bottom: above ? window.height - origin.dy + _cardGap : null,
      left: pinRight ? null : math.max(_cardMargin, origin.dx),
      right: pinRight ? _cardMargin : null,
    );
  }

  void _hide() {
    _timer?.cancel();
    _timer = null;
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
  }

  Widget _card(BuildContext context) {
    final dwo = context.dwo;
    return Positioned(
      top: _anchor.top,
      bottom: _anchor.bottom,
      left: _anchor.left,
      right: _anchor.right,
      child: IgnorePointer(
        child: Container(
          key: widget.cardKey,
          constraints: const BoxConstraints(
            maxWidth: DwoMetrics.shellHoverCardMaxWidth,
          ),
          padding: DwoMetrics.shellHoverCardPadding,
          decoration: BoxDecoration(
            color: dwo.menu,
            borderRadius: BorderRadius.circular(
              DwoMetrics.shellHoverCardRadius,
            ),
            border: Border.all(color: dwo.borderSoft),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 18,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: widget.builder(context),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => _scheduleShow(),
    onExit: (_) => _hide(),
    child: widget.child,
  );
}

/// 附件里那张图：有路径按路径读、有字节用字节，都没有（或者文件坏了）就画个占位
/// 图标 —— 别让一条坏附件把整条输入条弄崩。
Widget attachmentImage(
  BuildContext context,
  ShellAttachment item, {
  BoxFit fit = BoxFit.cover,
  Size decodeSize = const Size(
    DwoMetrics.shellAttachThumb,
    DwoMetrics.shellAttachThumb,
  ),
}) {
  Widget placeholder(BuildContext context, Object error, StackTrace? stack) =>
      Center(
        child: Icon(
          FLucideIcons.image,
          size: 18,
          color: context.dwo.textSecondary,
        ),
      );

  final useHost =
      item.remoteUri != null &&
      item.marker.isEmpty &&
      ProviderScope.containerOf(
            context,
            listen: false,
          ).read(daemonConnectionProvider)?.profile.isLocal !=
          true;
  final ImageProvider? source = item.path != null && !useHost
      ? FileImage(File(item.path!))
      : item.bytes != null
      ? MemoryImage(item.bytes!)
      : null;
  if (source != null) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return Image(
      image: ResizeImage(
        source,
        width: math.max(1, (decodeSize.width * ratio).ceil()),
        height: math.max(1, (decodeSize.height * ratio).ceil()),
        policy: ResizeImagePolicy.fit,
      ),
      fit: fit,
      errorBuilder: placeholder,
    );
  }
  return Icon(FLucideIcons.image, size: 18, color: context.dwo.textSecondary);
}

/// 图片预览和文件详情使用不同的预估高度。
class AttachmentHoverCard extends StatelessWidget {
  const AttachmentHoverCard({
    super.key,
    required this.item,
    required this.child,
  });

  final ShellAttachment item;
  final Widget child;

  @override
  Widget build(BuildContext context) => _HoverCard(
    cardKey: hoverCardKey,
    estimatedHeight: item.isImage
        ? _estimatedImageCardHeight
        : _estimatedChipCardHeight,
    builder: _card,
    child: child,
  );

  Widget _card(BuildContext context) {
    final dwo = context.dwo;
    // 没路径又没名字（粘进来的图就是这样）就**一个字都不写**：图本身就是它的名字。
    final isPastedImage = item.path == null && item.bytes != null;
    final detail =
        item.path ?? (isPastedImage ? null : item.remotePath) ?? item.name;
    final l10n = DwoL10n.of(context);
    final status = switch (item.uploadState) {
      ShellAttachmentUpload.queued => l10n.uploadQueued,
      ShellAttachmentUpload.uploading => l10n.uploadingProgress(
        item.uploadProgress,
      ),
      ShellAttachmentUpload.failed => item.uploadError ?? l10n.uploadFailed,
      ShellAttachmentUpload.ready =>
        isPastedImage || item.remotePath == null
            ? null
            : l10n.uploadedToRemote(item.remotePath!),
      ShellAttachmentUpload.none => null,
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (item.isImage)
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: DwoMetrics.shellHoverImageMaxWidth,
              maxHeight: DwoMetrics.shellHoverImageMaxHeight,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(
                DwoMetrics.shellInlineThumbRadius,
              ),
              child: attachmentImage(
                context,
                item,
                fit: BoxFit.contain,
                decodeSize: const Size(
                  DwoMetrics.shellHoverImageMaxWidth,
                  DwoMetrics.shellHoverImageMaxHeight,
                ),
              ),
            ),
          ),
        if (detail.isNotEmpty) ...[
          if (item.isImage) const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: DwoMetrics.shellInlineChipGap,
            children: [
              Icon(
                FLucideIcons.info,
                size: DwoMetrics.shellInlineChipIcon,
                color: dwo.textSecondary,
              ),
              Flexible(
                child: Text(
                  detail,
                  style: DwoText.shellAttachSize.copyWith(
                    color: dwo.textPrimary,
                  ),
                ),
              ),
              if (!item.isImage && item.sizeLabel.isNotEmpty)
                Text(
                  item.sizeLabel,
                  style: DwoText.shellAttachSize.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
            ],
          ),
        ],
        if (status != null) ...[
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: DwoMetrics.shellInlineChipGap,
            children: [
              Icon(
                item.uploadFailed
                    ? FLucideIcons.cloudAlert
                    : item.uploadReady
                    ? FLucideIcons.cloudCheck
                    : FLucideIcons.cloudUpload,
                size: DwoMetrics.shellInlineChipIcon,
                color: item.uploadFailed ? dwo.dangerAction : dwo.textSecondary,
              ),
              Flexible(
                child: Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.shellAttachSize.copyWith(
                    color: item.uploadFailed
                        ? dwo.dangerAction
                        : dwo.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// 文件 / 文件夹：高 28 的一条 —— 图标、名字（长了省略号）、大小（知道才画）。
class _FileChip extends StatelessWidget {
  const _FileChip({required this.item, this.onRemove});

  final ShellAttachment item;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final size = item.sizeLabel;
    final source = item.remoteUri ?? item.remotePath ?? item.path;
    final downloadable =
        onRemove == null &&
        !item.isFolder &&
        (item.bytes != null || source != null);

    final chip = Container(
      height: DwoMetrics.shellAttachChipHeight,
      padding: DwoMetrics.shellAttachChipPadding,
      decoration: BoxDecoration(
        color: dwo.glassInset,
        borderRadius: BorderRadius.circular(DwoMetrics.shellAttachChipRadius),
        border: Border.all(color: dwo.borderSoft),
      ),
      child: Row(
        spacing: DwoMetrics.shellAttachChipGap,
        children: [
          Icon(
            item.isFolder ? FLucideIcons.folder : FLucideIcons.file,
            size: DwoMetrics.shellAttachChipIcon,
            color: dwo.textSecondary,
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: DwoMetrics.shellAttachChipMaxWidth,
            ),
            child: Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.shellAttachName.copyWith(color: dwo.textPrimary),
            ),
          ),
          if (size.isNotEmpty)
            Text(
              size,
              style: DwoText.shellAttachSize.copyWith(color: dwo.textSecondary),
            ),
          if (downloadable)
            Icon(FLucideIcons.download, size: 14, color: dwo.accent),
          if (onRemove case final onRemove?) _RemoveButton(onPressed: onRemove),
        ],
      ),
    );
    if (!downloadable) return chip;
    return Tooltip(
      message: context.tr('下载文件'),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => saveChatContent(
            context,
            source: source,
            bytes: item.bytes,
            name: item.name,
            mimeType: item.mimeType,
            remote:
                source == null ||
                    item.bytes != null ||
                    RegExp(r'^https?://', caseSensitive: false).hasMatch(source)
                ? null
                : remoteChatFile(context, source),
          ),
          child: chip,
        ),
      ),
    );
  }
}

/// 删除那颗 18×18 的 ✕。缩略图上是压在角上的圆形（底得是不透明的，不然压在
/// 照片上根本看不见），文件那一条上就是一颗普通图标。
class _RemoveButton extends StatelessWidget {
  const _RemoveButton({required this.onPressed, this.circular = false});

  final VoidCallback onPressed;
  final bool circular;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onPressed,
        child: Container(
          width: DwoMetrics.shellAttachRemoveSize,
          height: DwoMetrics.shellAttachRemoveSize,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: circular ? dwo.menu : null,
            shape: BoxShape.circle,
            border: circular ? Border.all(color: dwo.borderSoft) : null,
          ),
          child: Icon(
            FLucideIcons.x,
            size: DwoMetrics.shellAttachRemoveIcon,
            color: dwo.textPrimary,
          ),
        ),
      ),
    );
  }
}
