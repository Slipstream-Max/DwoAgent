import 'dart:typed_data';

import 'package:flutter/widgets.dart';

/// 附件是图片、文件还是文件夹 —— 决定画缩略图还是画一行「图标 + 名字」。
enum ShellAttachmentKind { file, image, folder }

/// 远端附件的上传状态。本机附件永远是 [none]（路径直接可用）。
enum ShellAttachmentUpload { none, queued, uploading, ready, failed }

/// 能当图片挂上来的扩展名（拖拽 / 文件对话框只给路径，没有 MIME 可看）。
const shellImageExtensions = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'];

/// 按路径后缀认图片。
bool looksLikeImagePath(String path) {
  final name = path.split(RegExp(r'[\\/]')).last.toLowerCase();
  return shellImageExtensions.any(name.endsWith);
}

/// 正文里一个附件**只占一个字符**，那个字符藏在 Unicode 私用区（U+E000 起）。
///
/// 为什么可以这么干：`TextEditingController.buildTextSpan` 能把某个字符换成
/// `WidgetSpan`（真 widget），`RenderEditable` 是按 placeholder 布局的 —— 光标、选中、
/// 折行都认这一格。所以正文里留一个**不显示**的字符占坑，画的时候换成真的小缩略图 /
/// 文件 chip：附件的**位置就在正文里**（跟字、跟光标排在同一行）。
///
/// 一个字符一格还有个好处：退格删掉一格，附件跟着没；剪切 / 复制到别处，附件也跟着
/// 走（私用区那个字符粘回来，照样认得出是哪一条）。
const _markerBase = 0xE000;
const _skillMarkerBase = 0xE100;
const _sessionMarkerBase = 0xE200;

/// 槽位（0..255）对应的占位字符。
String markerFor(int slot) => String.fromCharCode(_markerBase + slot);

/// 这个 code unit 是不是附件占位字符。
bool isMarkerCode(int code) =>
    code >= _markerBase && code < _markerBase + 0x100;

/// 占位字符 → 槽位（只对 [isMarkerCode] 为真的 code 有意义）。
int slotOfMarker(int code) => code - _markerBase;

/// 输入框内部给已成形 `/skill <name>` 用的单字符占位（U+E100..U+E1FF）。
///
/// `RenderEditable` / `TextPainter` 里每个 `WidgetSpan` 固定占 **1 个 UTF-16
/// code unit**；如果把多字符文本直接画成单个 `WidgetSpan`，后面所有字符的光标
/// 与点击偏移都会错位。编辑器内部统一用 1 字符占位，同步到外部状态时再展开回
/// `/skill <name>`。
String skillMarkerFor(int slot) => String.fromCharCode(_skillMarkerBase + slot);

bool isSkillMarkerCode(int code) =>
    code >= _skillMarkerBase && code < _skillMarkerBase + 0x100;

int slotOfSkillMarker(int code) => code - _skillMarkerBase;

/// 输入框内部给已成形 `/session <id>` 用的单字符占位（U+E200..U+E2FF）。
String sessionMarkerFor(int slot) =>
    String.fromCharCode(_sessionMarkerBase + slot);

bool isSessionMarkerCode(int code) =>
    code >= _sessionMarkerBase && code < _sessionMarkerBase + 0x100;

int slotOfSessionMarker(int code) => code - _sessionMarkerBase;

/// 是否为任意行内块占位字符（附件块、技能块或会话块）。
bool isInlineChipCode(int code) =>
    isMarkerCode(code) || isSkillMarkerCode(code) || isSessionMarkerCode(code);

/// 这截正文里有哪些槽位（按出现顺序、同一个槽位只算一次）。
List<int> markerSlotsIn(String text) => [
  for (final code in {...text.codeUnits})
    if (isMarkerCode(code)) slotOfMarker(code),
];

/// 去掉正文里的占位字符 —— 发出去（以及拿来起标题）的正文不该带着它。
String stripMarkers(String text) =>
    text.replaceAll(RegExp(r'[\uE000-\uE0FF]'), '');

/// 挂在输入条上的一个附件：粘贴进来的图片（有字节）/ 插入的文件或文件夹（有路径）。
///
/// 三样都收在同一条模型里：图片画缩略图，文件 / 文件夹画一行「图标 + 名字 + 大小」。
/// 粘贴进来的图片**没有路径**（剪贴板给的就是字节，`pasteboard` 在 Windows 上
/// 也是先落一个临时文件再读成字节），所以字节留在内存里；从文件对话框选进来的
/// 都有路径，缩略图直接按路径读，不用把整张图读进内存。
///
/// 发出去时**剪贴板位图**在粘贴当下就会通过 `attachment.*` 分片上传给 daemon，
/// prompt 帧里只带轻量 `image` URI 引用，由后端读盘并统一转成 WebP q90；
/// 文件、文件夹、图片文件走路径引用（见 `prompt_blocks.dart`）。
@immutable
class ShellAttachment {
  const ShellAttachment({
    required this.id,
    required this.kind,
    required this.name,
    this.path,
    this.bytes,
    this.mimeType,
    this.size = 0,
    this.remotePath,
    this.remoteUri,
    this.uploadState = ShellAttachmentUpload.none,
    this.uploadProgress = 1,
    this.uploadError,
    this.marker = '',
  });

  /// 列表里的身份 —— 同名的两个文件也是两条。
  final String id;

  final ShellAttachmentKind kind;

  /// 显示用的文件名。
  final String name;

  /// 磁盘上的位置；粘贴进来的图片没有。
  final String? path;

  /// 粘贴进来的图片字节（PNG/JPEG/WebP）；有 [path] 的图片不用它。
  final Uint8List? bytes;

  /// 粘贴进来的图片 MIME 类型（如 `image/png`）。
  final String? mimeType;

  /// 字节数；0 = 不知道（剪贴板没给、路径读不到）。
  final int size;

  /// 上传成功后 daemon 侧的路径；本机附件没有。
  final String? remotePath;

  /// 上传成功后 daemon 侧的 file URI；prompt 里用它。
  final String? remoteUri;

  /// 远端上传状态；本机附件是 [ShellAttachmentUpload.none]。
  final ShellAttachmentUpload uploadState;

  /// 上传进度（0..1）；本机附件是 1。
  final double uploadProgress;

  /// 上传失败 / 超过限制时的显示文案。
  final String? uploadError;

  /// 它在正文里占的那个字符（私用区，见 [markerFor]）；转录里别人发来的附件没有，
  /// 就是空串。
  final String marker;

  bool get isImage => kind == ShellAttachmentKind.image;

  bool get isFolder => kind == ShellAttachmentKind.folder;

  bool get uploadReady =>
      uploadState == ShellAttachmentUpload.none ||
      uploadState == ShellAttachmentUpload.ready;

  bool get uploadBusy =>
      uploadState == ShellAttachmentUpload.queued ||
      uploadState == ShellAttachmentUpload.uploading;

  bool get uploadFailed => uploadState == ShellAttachmentUpload.failed;

  ShellAttachment copyWith({
    String? marker,
    String? mimeType,
    String? remotePath,
    String? remoteUri,
    ShellAttachmentUpload? uploadState,
    double? uploadProgress,
    String? uploadError,
    bool clearUploadError = false,
  }) => ShellAttachment(
    id: id,
    kind: kind,
    name: name,
    path: path,
    bytes: bytes,
    mimeType: mimeType ?? this.mimeType,
    size: size,
    remotePath: remotePath ?? this.remotePath,
    remoteUri: remoteUri ?? this.remoteUri,
    uploadState: uploadState ?? this.uploadState,
    uploadProgress: uploadProgress ?? this.uploadProgress,
    uploadError: clearUploadError ? null : uploadError ?? this.uploadError,
    marker: marker ?? this.marker,
  );

  /// `12 KB` / `1.2 MB` 那档；不知道就不显示（空串，调用方按空串跳过那段）。
  String get sizeLabel {
    if (size <= 0) return '';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).round()} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// 可通过 `/session` 提及的会话条目（同时服务于二级浮层与行内会话块）。
@immutable
class ComposerSessionRef {
  const ComposerSessionRef({
    required this.id,
    required this.title,
    this.projectName,
    this.cwd,
    this.running = false,
    this.finishedAgo,
  });

  final String id;
  final String title;
  final String? projectName;
  final String? cwd;
  final bool running;
  final Duration? finishedAgo;

  String get displayTitle => title.trim().isEmpty ? id : title.trim();
}

/// daemon `workspace.list` 返回的一条工作区文件或文件夹。
@immutable
class WorkspacePathEntry {
  const WorkspacePathEntry({
    required this.name,
    required this.relativePath,
    required this.path,
    required this.uri,
    required this.isDir,
    this.size = 0,
  });

  final String name;
  final String relativePath;
  final String path;
  final String uri;
  final bool isDir;
  final int size;
}

@immutable
class WorkspacePathSearchResult {
  const WorkspacePathSearchResult({
    this.root = '',
    this.entries = const [],
    this.truncated = false,
    this.supported = true,
  });

  final String root;
  final List<WorkspacePathEntry> entries;
  final bool truncated;
  final bool supported;
}

/// 后端展开后的会话引用标签：`<session_reference id="..." title="..." />`。
final sessionReferenceTagPattern = RegExp(
  r'<session_reference\s+id="([^"]+)"(?:\s+title="([^"]*)")?\s*/>',
);

String unescapeXmlAttr(String value) => value
    .replaceAll('&quot;', '"')
    .replaceAll('&#x27;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

/// 将后端展开的 `<session_reference id="..." ... />` 还原成 `/session <id>`，
/// 供编辑历史消息时在输入框里重新折成会话块。
String collapseSessionReferenceTagsToDirective(String text) =>
    text.replaceAllMapped(
      sessionReferenceTagPattern,
      (match) => '/session ${unescapeXmlAttr(match.group(1)!)}',
    );
