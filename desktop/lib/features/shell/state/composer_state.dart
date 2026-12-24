import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/composer_io.dart';
import '../data/prompt_blocks.dart';
import '../data/prompt_image.dart';
import '../data/remote_attachment_uploader.dart';
import '../../../app_shell/client_platform.dart';
import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/composer_models.dart';
import '../model/shell_models.dart' show ShellTab, ShellTabKind;
import '../model/workspace.dart';
import 'chat_runtime.dart';
import 'new_session_state.dart';
import 'shell_controller.dart';

/// 输入条里那句话 + 从它正文里认出来的附件。
@immutable
class ComposerState {
  const ComposerState({
    this.text = '',
    this.attachments = const [],
    this.sending = false,
    this.edit,
  });

  final bool sending;
  final ComposerEditTarget? edit;

  /// 正文原样（**含**附件那几截 token）。
  final String text;

  /// 正文里那几个 token 对应的附件。**不是**另存一份的东西：正文删掉 token，这儿就少
  /// 一条（见 [ComposerController.setText]）。
  final List<ShellAttachment> attachments;

  /// 什么都没有 —— 发送键按下去也不该有动静。
  bool get isEmpty => text.trim().isEmpty && attachments.isEmpty;

  /// 还有附件在排队 / 上传，或者上传失败。
  bool get hasPendingUploads => attachments.any((item) => !item.uploadReady);

  bool get hasUploadFailures => attachments.any((item) => item.uploadFailed);

  bool get uploadsReady => attachments.every((item) => item.uploadReady);

  bool get canSend => !isEmpty && !sending && uploadsReady;

  ComposerState copyWith({
    String? text,
    List<ShellAttachment>? attachments,
    bool? sending,
    ComposerEditTarget? edit,
    bool clearEdit = false,
  }) => ComposerState(
    text: text ?? this.text,
    attachments: attachments ?? this.attachments,
    sending: sending ?? this.sending,
    edit: clearEdit ? null : edit ?? this.edit,
  );
}

@immutable
class ComposerEditTarget {
  const ComposerEditTarget({
    required this.sessionId,
    required this.turnId,
    required this.messageId,
    required this.confirmRewind,
    required this.laterTurnCount,
  });

  final String sessionId;
  final String turnId;
  final String messageId;
  final bool confirmRewind;
  final int laterTurnCount;
}

typedef _DraftKey = ({String profile, String hostKey, String? tabId});

/// A new conversation may gain its first tab while the host handles session.add.
/// The pending prompt follows that tab, independently of the next draft.
class _MobileSubmission {
  _MobileSubmission(this.key, this.prompt);

  _DraftKey key;
  final ComposerState prompt;
}

/// 输入条的状态：正文（附件就是正文里的 token）、认出来的附件、以及「发送」。
///
/// 文本放这儿（而不是只留在一个 `TextEditingController` 里）是因为发送键**不在**
/// 输入条上 —— 状态栏右边那颗 ↑ 也要能读到当前这句话。
class ComposerController extends Notifier<ComposerState> {
  var _seq = 0;
  bool _submissionPending = false;
  late _DraftKey _draftKey;
  final _drafts = <_DraftKey, ComposerState>{};
  final _slots = <_DraftKey, Map<int, ShellAttachment>>{};
  final _uploads = <String, _AttachmentUpload>{};
  final _uploadQueue = <String>[];
  int _activeUploads = 0;
  final _draftIds = <_DraftKey, String>{};
  final _editBackupStates = <_DraftKey, ComposerState>{};
  final _editBackupSlots = <_DraftKey, Map<int, ShellAttachment>>{};
  final _mobileSends = <_DraftKey, _MobileSubmission>{};
  final _mobileRecovery = <_DraftKey, List<ComposerState>>{};
  final _random = math.Random();

  static const _maxConcurrentUploads = 2;

  /// 槽位 → 附件。正文是**唯一事实**：`setText` 按正文里还剩哪几个占位字符推
  /// [ComposerState.attachments]，所以退格删掉那一格、附件就没了，不用两处对齐。
  /// 图片字节也挂在这儿 —— 它就活在这一格上，格没了字节也该放掉。
  final _bySlot = <int, ShellAttachment>{};

  @override
  ComposerState build() {
    _draftKey = _key();
    ref.listen(composerTargetTabProvider, (_, next) => _scheduleDraftSwitch());
    ref.listen(
      shellControllerProvider.select((shell) => shell.tabs),
      (_, _) => _scheduleDraftSwitch(),
    );
    ref.onDispose(_cancelAllUploads);
    ref.listen(daemonConnectionProvider, (previous, next) {
      if (!identical(previous, next)) {
        _cancelAllUploads(error: DwoL10n.translate('连接已切换，附件需要重新上传'));
      }
      _scheduleDraftSwitch();
    });
    return const ComposerState();
  }

  /// 换 Tab / 换连接 → 把草稿换成那一格的。
  ///
  /// **不能在树的 build 阶段改自己的 state**：输入条是懒创建的，第一帧
  /// `initState` 里一 `read(composerProvider)` 就会把这个 provider 连同它的
  /// 依赖一起 flush 一遍，依赖的回调如果在那一刻同步写 state，Riverpod 会断言
  /// 「Tried to modify a provider while the widget tree was building」。
  /// 所以：空闲时就地切（用户点一下 Tab 的那一刻，状态立刻是对的）；
  /// 正在建树 / 正在画就挪到这一帧末尾再切。
  void _scheduleDraftSwitch() {
    final binding = _schedulerBinding;
    if (binding == null || binding.schedulerPhase == SchedulerPhase.idle) {
      _switchDraft();
      return;
    }
    binding.addPostFrameCallback((_) {
      if (ref.mounted) _switchDraft();
    });
  }

  /// 纯 state 单测里（没有 widget 树）`SchedulerBinding.instance` 还没初始化，
  /// 取它会抛 —— 那种场合本来就不存在「建树中途改 provider」的问题，直接切。
  static SchedulerBinding? get _schedulerBinding {
    try {
      return SchedulerBinding.instance;
    } catch (_) {
      return null;
    }
  }

  _DraftKey _key() {
    final connection = ref.read(daemonConnectionProvider);
    final profile = connection?.profile;
    final hostKey = profile == null
        ? 'offline'
        : profile.pairingHostId ??
              (profile.isLocal ? 'local' : '${profile.endpoint ?? ''}');
    return (
      profile: profile?.id ?? 'offline',
      hostKey: hostKey,
      tabId: ref.read(composerTargetTabProvider),
    );
  }

  void _switchDraft() {
    final key = _key();
    final sending = _mobileSends[_draftKey];
    if (sending != null &&
        _draftKey.tabId == null &&
        key.tabId != null &&
        key.profile == _draftKey.profile &&
        key.hostKey == _draftKey.hostKey) {
      final active = ref.read(shellControllerProvider).activeTab;
      final id = active?.sessionId;
      if (active?.id == key.tabId &&
          id != null &&
          ref
              .read(shellControllerProvider.notifier)
              .isPendingConfiguration(id)) {
        // Keep anything already typed for the next message in the new tab.
        _mobileSends.remove(_draftKey);
        _mobileSends[key] = sending..key = key;
        if (_mobileRecovery.remove(_draftKey) case final failed?) {
          _mobileRecovery[key] = failed;
        }
        if (_draftIds.remove(_draftKey) case final owner?) {
          _draftIds[key] = owner;
        }
        _drafts.remove(_draftKey);
        _slots.remove(_draftKey);
        _draftKey = key;
      }
    }
    if (key != _draftKey) {
      _drafts[_draftKey] = state.copyWith(sending: false);
      _slots[_draftKey] = Map.of(_bySlot);
      _draftKey = key;
      _bySlot
        ..clear()
        ..addAll(_slots[key] ?? {});
      final next = _drafts[key] ?? const ComposerState();
      state = _mobileSends.containsKey(key)
          ? next.copyWith(sending: true)
          : next;
    }
    _pruneClosedDrafts();
  }

  void _pruneClosedDrafts() {
    final openTabs = ref
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toSet();
    final keys = {
      _draftKey,
      ..._drafts.keys,
      ..._slots.keys,
      ..._draftIds.keys,
      ..._editBackupStates.keys,
      ..._editBackupSlots.keys,
      ..._mobileSends.keys,
      ..._mobileRecovery.keys,
    };
    for (final key in keys) {
      if (key.profile != _draftKey.profile ||
          key.hostKey != _draftKey.hostKey ||
          key.tabId == null ||
          openTabs.contains(key.tabId)) {
        continue;
      }
      final attachments = [
        ...?_slots.remove(key)?.values,
        ...?_editBackupSlots.remove(key)?.values,
      ];
      for (final attachment in attachments) {
        _cancelUpload(attachment.id);
      }
      _drafts.remove(key);
      _draftIds.remove(key);
      _editBackupStates.remove(key);
      _mobileSends.remove(key);
      _mobileRecovery.remove(key);
      if (key == _draftKey) clear();
    }
  }

  /// 正文变了（用户打字 / 程序往光标处插了一个占位字符）。
  void setText(String text) {
    if (text == state.text) return;
    final slots = markerSlotsIn(text);
    final removed = <ShellAttachment>[];
    _bySlot.removeWhere((slot, item) {
      if (slots.contains(slot)) return false;
      removed.add(item);
      return true;
    });
    for (final item in removed) {
      _cancelUpload(item.id);
    }
    state = state.copyWith(
      text: text,
      attachments: [
        for (final slot in slots)
          if (_bySlot[slot] != null) _bySlot[slot]!,
      ],
    );
  }

  /// 粘贴：剪贴板里有图片 / 文件就**返回一串占位字符**（调用方插到光标那儿，附件就
  /// 画在那儿），返回 null 表示剪贴板里没附件、调用方照常粘文本（放着文件时那串
  /// 路径不是用户想打进输入框的东西）。
  Future<String?> paste() async {
    final draft = _draftKey;
    final data = await ref.read(composerIoProvider).clipboard();
    if (!ref.mounted || draft != _draftKey) return '';
    ({Uint8List bytes, String mimeType})? pasted;
    if (data.image != null) {
      try {
        pasted = await preparePromptImage(data.image!);
      } catch (error) {
        if (ref.mounted) {
          ref
              .read(toastProvider.notifier)
              .show(DwoL10n.current.pasteImageFailed(error), isError: true);
        }
        return '';
      }
    }
    if (!ref.mounted || draft != _draftKey) return '';
    final connection = ref.read(daemonConnectionProvider);
    final items = <ShellAttachment>[
      if (pasted != null)
        _pastedImage(
          pasted.bytes,
          mimeType: pasted.mimeType,
          connection: connection,
        ),
      ..._pathItems(data.files, connection: connection),
    ];
    final markers = _register(items);
    _startUploads(items, connection);
    return markers;
  }

  /// 当前草稿的槽位表快照 —— 供输入条在更新 `TextEditingValue` 之前同步喂给
  /// `TextEditingController`，确保首帧 `buildTextSpan` 就能拿到对应的 `WidgetSpan`，
  /// 不会出现少一格字符的偏移错位。
  Map<int, ShellAttachment> get slotAttachments => Map.unmodifiable(_bySlot);

  /// 打开系统对话框挑文件 / 文件夹并注册进槽位表，返回对应的占位字符串（供输入条
  /// 插到当前光标处并自动补尾随空格）；未选或草稿已切换时返回 null / 空串。
  Future<String?> pickMarkers() async {
    final draft = _draftKey;
    final connection = ref.read(daemonConnectionProvider);
    final paths = await ref
        .read(composerIoProvider)
        .pickPaths(
          allowFolders: connection == null || connection.profile.isLocal,
        );
    if (!ref.mounted || draft != _draftKey) return '';
    return registerPaths(paths);
  }

  /// 注册一批本地路径（拖拽或文件选择器返回的路径）并启动远端上传，返回占位字符串。
  String? registerPaths(List<String> paths) {
    final connection = ref.read(daemonConnectionProvider);
    final items = _pathItems(paths, connection: connection);
    final markers = _register(items);
    _startUploads(items, connection);
    return markers;
  }

  /// 注册一条由 daemon `workspace.list` 返回的工作区文件或文件夹。
  ///
  /// 本机连接直接按本地路径挂上；远端连接时该路径已位于 daemon 机器上，
  /// 直接带 `remotePath` / `remoteUri` 作为 `resource_link` 发送，无需上传，
  /// 远端文件夹也可直接引用。
  String? registerWorkspaceEntry(WorkspacePathEntry entry) {
    if (entry.path.isEmpty) return null;
    final duplicate = state.attachments.any(
      (item) => item.path == entry.path || item.remotePath == entry.path,
    );
    if (duplicate) return null;
    final connection = ref.read(daemonConnectionProvider);
    final remote = connection != null && !connection.profile.isLocal;
    final kind = entry.isDir
        ? ShellAttachmentKind.folder
        : (!remote && looksLikeImagePath(entry.name))
        ? ShellAttachmentKind.image
        : ShellAttachmentKind.file;
    final item = ShellAttachment(
      id: _nextId(),
      kind: kind,
      name: entry.name,
      path: remote ? null : entry.path,
      size: entry.isDir ? 0 : entry.size,
      remotePath: remote ? entry.path : null,
      remoteUri: remote && entry.uri.isNotEmpty ? entry.uri : null,
      uploadState: ShellAttachmentUpload.none,
    );
    return _register([item]);
  }

  /// 把这几条路径挂上并接在当前草稿末尾（带尾随空格）；输入条内拖拽优先走
  /// [registerPaths] 插在当前光标处。
  void attachPaths(List<String> paths) {
    final markers = registerPaths(paths);
    if (markers != null && markers.isNotEmpty) {
      _appendMarkersWithTrailingSpace(markers);
    }
  }

  void _appendMarkersWithTrailingSpace(String markers) {
    final prefix =
        state.text.isEmpty ||
            state.text.endsWith(' ') ||
            state.text.endsWith('\n')
        ? state.text
        : '${state.text} ';
    setText('$prefix$markers ');
  }

  void clear() {
    _editBackupStates.remove(_draftKey);
    _editBackupSlots.remove(_draftKey);
    for (final item in _bySlot.values.toList()) {
      _cancelUpload(item.id);
    }
    _bySlot.clear();
    state = ComposerState(sending: _mobileSends.containsKey(_draftKey));
  }

  /// 进入某条历史用户消息的编辑态。正文和附件先放进输入条；当前草稿暂存，
  /// 取消编辑时恢复。
  void beginEdit({
    required String sessionId,
    required String turnId,
    required String messageId,
    required String text,
    required List<ShellAttachment> attachments,
    required bool confirmRewind,
    required int laterTurnCount,
  }) {
    if (state.edit != null) cancelEdit();
    _editBackupStates[_draftKey] = state.copyWith(sending: false);
    _editBackupSlots[_draftKey] = Map.of(_bySlot);
    _bySlot.clear();
    final connection = ref.read(daemonConnectionProvider);
    final slots = <int, ShellAttachment>{};
    final markers = <String>[];
    final toUpload = <ShellAttachment>[];
    for (final (slot, item) in attachments.indexed) {
      var marked = item.copyWith(marker: markerFor(slot));
      if (connection != null &&
          marked.isImage &&
          marked.bytes != null &&
          marked.remoteUri == null) {
        marked = marked.copyWith(
          mimeType: marked.mimeType ?? detectPromptImageMime(marked.bytes!),
          uploadState: ShellAttachmentUpload.queued,
          uploadProgress: 0,
        );
        toUpload.add(marked);
      }
      slots[slot] = marked;
      markers.add(marked.marker);
    }
    _bySlot.addAll(slots);
    final restoredText = collapseSessionReferenceTagsToDirective(text);
    final draft = markers.isEmpty
        ? restoredText
        : [
            if (restoredText.trimRight().isNotEmpty) restoredText.trimRight(),
            markers.join(' '),
          ].join(' ');
    state = ComposerState(
      text: draft,
      attachments: slots.values.toList(),
      edit: ComposerEditTarget(
        sessionId: sessionId,
        turnId: turnId,
        messageId: messageId,
        confirmRewind: confirmRewind,
        laterTurnCount: laterTurnCount,
      ),
    );
    if (toUpload.isNotEmpty) {
      _startUploads(toUpload, connection);
    }
  }

  void cancelEdit() {
    if (state.edit == null) return;
    _bySlot
      ..clear()
      ..addAll(
        _editBackupSlots.remove(_draftKey) ?? const <int, ShellAttachment>{},
      );
    state = _editBackupStates.remove(_draftKey) ?? const ComposerState();
  }

  bool get hasFailedMobilePrompt =>
      _mobileRecovery[_draftKey]?.isNotEmpty ?? false;

  /// Never overwrite a newer draft or resend automatically. Recovery is an
  /// explicit append, with fresh marker slots for the failed attachments.
  void recoverMobilePrompt({bool discard = false}) {
    final failed = _mobileRecovery[_draftKey];
    if (failed == null ||
        failed.isEmpty ||
        state.edit != null ||
        state.sending) {
      return;
    }
    final prompt = failed.removeAt(0);
    if (failed.isEmpty) _mobileRecovery.remove(_draftKey);
    if (discard) {
      state = state.copyWith();
      return;
    }
    final replacements = <int, String>{};
    for (final item in prompt.attachments) {
      replacements[item.marker.codeUnitAt(0)] = _register([item])!;
    }
    final recovered = StringBuffer();
    for (final code in prompt.text.codeUnits) {
      recovered.write(replacements[code] ?? String.fromCharCode(code));
    }
    setText(
      state.text.isEmpty ? recovered.toString() : '${state.text}\n$recovered',
    );
  }

  void _finishMobileSubmission(
    _MobileSubmission request, {
    required bool sent,
  }) {
    // Riverpod may still owe us the tab-change notification when an RPC
    // completes. Resolve it before choosing the destination for a failed draft.
    _switchDraft();
    final key = request.key;
    if (!identical(_mobileSends[key], request)) return;
    _mobileSends.remove(key);
    final active = _draftKey == key;
    final current = active ? state : _drafts[key];
    if (current == null) return;
    var next = current.copyWith(sending: false);
    if (!sent) {
      if (current.text.isEmpty &&
          current.attachments.isEmpty &&
          current.edit == null) {
        next = request.prompt;
        final slots = {
          for (final item in next.attachments)
            slotOfMarker(item.marker.codeUnitAt(0)): item,
        };
        if (active) {
          _bySlot
            ..clear()
            ..addAll(slots);
        } else {
          _slots[key] = slots;
        }
      } else {
        _mobileRecovery.putIfAbsent(key, () => []).add(request.prompt);
      }
    }
    if (active) {
      state = next;
    } else {
      _drafts[key] = next;
    }
  }

  /// With no initial tab, session.prompt can create one directly. In that case
  /// move the *next* draft to the resulting conversation, even on a late reply.
  void _carryMobileDraft(_MobileSubmission request, String sessionId) {
    if (request.key.tabId != null) return;
    _switchDraft();
    final origin = request.key;
    if (origin.tabId != null ||
        origin.profile != _draftKey.profile ||
        origin.hostKey != _draftKey.hostKey) {
      return;
    }
    final tab = ref
        .read(shellControllerProvider)
        .tabs
        .where((tab) => tab.sessionId == sessionId)
        .firstOrNull;
    if (tab == null) return;
    final target = (
      profile: origin.profile,
      hostKey: origin.hostKey,
      tabId: tab.id,
    );
    final current = target == _draftKey ? state : _drafts[target];
    if (current != null &&
        (current.text.isNotEmpty || current.edit != null || current.sending)) {
      return;
    }
    final draft = origin == _draftKey ? state : _drafts[origin];
    if (draft == null) return;
    final slots = origin == _draftKey ? Map.of(_bySlot) : _slots.remove(origin);
    _drafts.remove(origin);
    if (origin == _draftKey) {
      _bySlot.clear();
      state = const ComposerState();
    }
    if (target == _draftKey) {
      _bySlot
        ..clear()
        ..addAll(slots ?? {});
      state = draft.copyWith(sending: false);
    } else {
      _drafts[target] = draft.copyWith(sending: false);
      _slots[target] = slots ?? {};
    }
    if (_mobileRecovery.remove(origin) case final failed?) {
      _mobileRecovery[target] = failed;
    }
    if (_draftIds.remove(origin) case final owner?) {
      _draftIds[target] = owner;
    }
  }

  ShellTab? get btwSource {
    if (ref.read(mobileClientProvider)) return null;
    final id = ref.read(composerTargetTabProvider);
    return ref
        .read(shellControllerProvider)
        .tabs
        .where(
          (t) =>
              t.id == id &&
              t.kind == ShellTabKind.session &&
              t.sessionId != null,
        )
        .firstOrNull;
  }

  // Handle this locally, before any path that could create or steer a turn.
  static final _btw = RegExp(r'^/btw(?=\s|$)', caseSensitive: false);

  /// 发送（输入框里按 Enter / 状态栏那颗 ↑ 都走这儿）。
  ///
  /// 正文里那几个占位字符是**附件自己的位置**，发出去前摘掉（附件单独交给对话那条）。
  ///
  /// 新会话的首条普通消息在远程连接上随配置一起提交。本机和斜杠命令
  /// 先准备会话，已有会话直接续上。
  Future<void> submit({Future<bool> Function(int)? confirmEditRewind}) async {
    if (state.isEmpty ||
        state.sending ||
        _submissionPending ||
        _mobileSends.containsKey(_draftKey)) {
      return;
    }
    if (state.hasUploadFailures) {
      _showToast(DwoL10n.current.uploadFailedRetry, isError: true);
      return;
    }
    if (state.hasPendingUploads) {
      _showToast(DwoL10n.current.uploadInProgress, isError: true);
      return;
    }
    final body = stripMarkers(state.text).trim();
    final attachments = state.attachments;
    final btw = _btw.firstMatch(body);
    if (btw != null) {
      final source = btwSource;
      if (source == null || state.edit != null || attachments.isNotEmpty) {
        _showToast(
          DwoL10n.translate('请在桌面端已有会话中使用 /btw，临时提问仅支持纯文本'),
          isError: true,
        );
        return;
      }
      final target = WorkspaceTarget(
        WorkspacePage.btw,
        source.sessionId,
        initialQuestion: body.substring(btw.end).trim(),
      );
      clear();
      ref
          .read(shellControllerProvider.notifier)
          .openView(target, source: source.id);
      return;
    }
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) {
      ref
          .read(toastProvider.notifier)
          .show(DwoL10n.translate('请先连接 daemon'), isError: true);
      return;
    }
    if (state.edit != null) {
      await _submitEdit(connection, confirmEditRewind: confirmEditRewind);
      return;
    }
    // 每个分屏窗格都有自己的输入条：提交前先把它对应的 Tab 切成当前，
    // 这样 ensureActiveSession / 空态建会话都落在这一格。
    final targetTabId = ref.read(composerTargetTabProvider);
    if (targetTabId != null &&
        ref.read(shellControllerProvider).activeTabId != targetTabId) {
      ref.read(shellControllerProvider.notifier).selectTab(targetTabId);
    }
    final key = _draftKey;
    final original = state;
    final mobile = ref.read(mobileClientProvider)
        ? _MobileSubmission(key, original)
        : null;
    final onDemand = useOnDemandChat(connection, mobile: mobile != null);
    var sent = false;
    String? submittedSession;
    if (mobile != null) {
      _mobileSends[key] = mobile;
      _bySlot.clear();
      _draftIds.remove(key);
      state = const ComposerState(sending: true);
    } else {
      _submissionPending = true;
      state = state.copyWith(sending: true);
    }
    try {
      final preparedAttachments = await _ensurePastedImagesUploaded(
        attachments,
        connection,
      );
      final blocks = await promptBlocks(
        body,
        preparedAttachments,
        remote: !connection.profile.isLocal,
      );
      if (!ref.mounted) return;
      if (!identical(connection, ref.read(daemonConnectionProvider)) ||
          key != _draftKey ||
          (onDemand &&
              (key != _key() ||
                  targetTabId !=
                      ref.read(shellControllerProvider).activeTabId))) {
        throw StateError(DwoL10n.translate('连接或会话已切换，草稿已保留'));
      }
      final shell = ref.read(shellControllerProvider.notifier);
      final title = _sessionTitle(body, attachments);
      final firstPrompt =
          onDemand &&
          !shell.fixtureMode &&
          ref.read(shellControllerProvider).activeTab?.sessionId == null &&
          !body.startsWith('/');
      final id = firstPrompt
          ? await shell.startMobilePrompt(
              title: title,
              endpointId: ref.read(chatRuntimeProvider.notifier).endpointId,
              blocks: blocks,
            )
          : await shell.ensureActiveSession(title: title);
      if (!ref.mounted) return;
      if (id == null) {
        if (mobile != null || firstPrompt) return;
        // 建会话失败时 ShellController 已弹出真实错误（或用户中途切走 Tab /
        // 断连），不能再抛泛化 StateError 把真实提示覆盖掉。若空态建出新 Tab
        // 后在 session.set 阶段失败，把草稿迁到该待配 Tab 上方便用户重试。
        if (ref.mounted &&
            identical(connection, ref.read(daemonConnectionProvider)) &&
            key.tabId == null &&
            _draftKey != key &&
            state.isEmpty) {
          final activeSessionId = ref
              .read(shellControllerProvider)
              .activeTab
              ?.sessionId;
          if (activeSessionId != null &&
              ref
                  .read(shellControllerProvider.notifier)
                  .isPendingConfiguration(activeSessionId)) {
            _drafts.remove(key);
            _bySlot
              ..clear()
              ..addAll(_slots.remove(key) ?? {});
            state = original.copyWith(sending: false);
          }
        }
        return;
      }
      if (firstPrompt) {
        // This ID is already the host's acknowledgement. Only the phone has
        // cleared the field optimistically and needs to carry its next draft.
        sent = true;
        if (mobile != null) _carryMobileDraft(mobile, id);
      } else {
        submittedSession = id;
        if (!identical(connection, ref.read(daemonConnectionProvider))) {
          throw StateError(DwoL10n.translate('连接已切换'));
        }
        await ref
            .read(chatRuntimeProvider.notifier)
            .send(id, body, blocks: blocks);
        sent = true;
        if (!ref.mounted) return;
        ref
            .read(shellControllerProvider.notifier)
            .setSessionHasConversation(id);
      }
      if (mobile != null) return;
      if (firstPrompt &&
          (_draftKey == key ? state : _drafts[key])?.text != original.text) {
        return;
      }
      _drafts.remove(key);
      _slots.remove(key);
      _draftIds.remove(key);
      if (_draftKey == key && state.text == original.text) clear();
    } catch (error) {
      if (!ref.mounted) return;
      final onSubmittedTab =
          submittedSession != null &&
          ref.read(shellControllerProvider).activeTab?.sessionId ==
              submittedSession;
      if (ref.mounted &&
          identical(connection, ref.read(daemonConnectionProvider)) &&
          (_draftKey == key || onSubmittedTab)) {
        if (mobile == null && onSubmittedTab && state.isEmpty) {
          _drafts.remove(key);
          _bySlot
            ..clear()
            ..addAll(_slots.remove(key) ?? {});
          state = original.copyWith(sending: false);
        }
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    } finally {
      if (mobile != null) {
        if (ref.mounted) _finishMobileSubmission(mobile, sent: sent);
      } else {
        _submissionPending = false;
        if (ref.mounted && (_draftKey == key || state.sending)) {
          state = state.copyWith(sending: false);
        }
      }
    }
  }

  // Existing daemons send this specific confirmation request as an internal error.
  static final _rewindConfirmation = RegExp(
    r'^editing this prompt rewinds ([1-9][0-9]*) turn\(s\); confirmation required$',
  );

  Future<void> _submitEdit(
    DaemonConnection connection, {
    required Future<bool> Function(int)? confirmEditRewind,
  }) async {
    if (state.isEmpty || state.sending || _submissionPending) return;
    if (state.hasUploadFailures) {
      _showToast(DwoL10n.current.uploadFailedRetry, isError: true);
      return;
    }
    if (state.hasPendingUploads) {
      _showToast(DwoL10n.current.uploadInProgress, isError: true);
      return;
    }
    final edit = state.edit;
    if (edit == null) return;
    final key = _draftKey;
    final original = state;
    final body = stripMarkers(state.text).trim();
    final attachments = state.attachments;
    _submissionPending = true;
    state = state.copyWith(sending: true);
    bool isCurrentEdit() =>
        ref.mounted &&
        identical(connection, ref.read(daemonConnectionProvider)) &&
        key == _draftKey &&
        key == _key() &&
        identical(state.edit, edit);

    try {
      final preparedAttachments = await _ensurePastedImagesUploaded(
        attachments,
        connection,
      );
      final blocks = await promptBlocks(
        body,
        preparedAttachments,
        remote: !connection.profile.isLocal,
      );
      if (!isCurrentEdit()) return;
      Future<void> sendEdit({required bool confirmRewind}) => ref
          .read(chatRuntimeProvider.notifier)
          .edit(
            edit.sessionId,
            turnId: edit.turnId,
            messageId: edit.messageId,
            text: body,
            blocks: blocks,
            confirmRewind: confirmRewind,
          );
      try {
        await sendEdit(confirmRewind: edit.confirmRewind);
      } on DwoRpcException catch (error) {
        int? turns;
        if (error.code == 'confirmation_required') {
          final data = error.data;
          if (data is Map && data['removedTurns'] is num) {
            turns = (data['removedTurns'] as num).toInt();
          } else {
            final match = _rewindConfirmation.firstMatch(error.message);
            turns = match == null ? null : int.tryParse(match.group(1) ?? '');
          }
        } else if (error.code == 'internal_error') {
          final match = _rewindConfirmation.firstMatch(error.message);
          turns = match == null ? null : int.tryParse(match.group(1) ?? '');
        }
        if (turns == null || edit.confirmRewind || confirmEditRewind == null) {
          rethrow;
        }
        if (!isCurrentEdit() || !await confirmEditRewind(turns)) return;
        if (!isCurrentEdit() || state.text != original.text) return;
        await sendEdit(confirmRewind: true);
      }
      _drafts.remove(key);
      _slots.remove(key);
      _draftIds.remove(key);
      _editBackupStates.remove(key);
      _editBackupSlots.remove(key);
      if (isCurrentEdit()) clear();
    } catch (error) {
      if (isCurrentEdit()) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    } finally {
      _submissionPending = false;
      if (ref.mounted && _draftKey == key && identical(state.edit, edit)) {
        state = state.copyWith(sending: false);
      }
    }
  }

  /// 给这批附件各占一个**没人用的**槽位、记进 [_bySlot]，返回拼好的一串占位字符
  /// （一条附件都没有就返回 null），调用方把它插到光标处。
  String? _register(List<ShellAttachment> items) {
    if (items.isEmpty) return null;
    final taken = <int>{..._bySlot.keys, ...markerSlotsIn(state.text)};
    final markers = <String>[];
    for (final item in items) {
      final slot = _freshSlot(taken);
      taken.add(slot);
      _bySlot[slot] = item.copyWith(marker: markerFor(slot));
      markers.add(markerFor(slot));
    }
    // 一次粘两条的话中间留个空格，不然两个 chip 会贴在一起。
    return markers.join(' ');
  }

  /// 找一个还没被占的槽位。私用区那段够 256 条，用不完。
  int _freshSlot(Set<int> taken) {
    for (var slot = 0; ; slot++) {
      if (!taken.contains(slot)) return slot;
    }
  }

  /// 剪贴板里的图：没有文件名、没有本地路径；连接就绪时立刻排队分片上传。
  ShellAttachment _pastedImage(
    Uint8List bytes, {
    required String mimeType,
    DaemonConnection? connection,
  }) {
    var uploadState = ShellAttachmentUpload.none;
    var uploadProgress = 1.0;
    String? uploadError;
    if (connection != null) {
      if (bytes.length > remoteAttachmentMaxBytes) {
        uploadState = ShellAttachmentUpload.failed;
        uploadProgress = 0;
        uploadError = DwoL10n.current.attachmentTooLargeRemote('image');
      } else {
        uploadState = ShellAttachmentUpload.queued;
        uploadProgress = 0;
      }
    }
    return ShellAttachment(
      id: _nextId(),
      kind: ShellAttachmentKind.image,
      // 剪贴板不给名字，就**不留名字**（空串）：显示的地方看见空名字就跳过那一段。
      // 别编 `粘贴的图片.png` / 「图」这种，缩略图本身就是它的名字。
      name: '',
      bytes: bytes,
      mimeType: mimeType,
      size: bytes.length,
      uploadState: uploadState,
      uploadProgress: uploadProgress,
      uploadError: uploadError,
    );
  }

  /// 从一条路径建附件：目录认成文件夹，其余按扩展名分图片 / 文件，
  /// 顺手量一下大小（文件夹不量，量不到就算 0）。
  ShellAttachment _fromPath(String path) {
    // 文件夹路径可能带尾部分隔符（`C:\foo\`），直接按分隔符切会切出一个空名字。
    final normalized = path.replaceAll(RegExp(r'[\\/]+$'), '');
    final name = (normalized.isEmpty ? path : normalized)
        .split(RegExp(r'[\\/]'))
        .last;
    final isFolder =
        FileSystemEntity.typeSync(path, followLinks: true) ==
        FileSystemEntityType.directory;
    var size = 0;
    if (!isFolder) {
      try {
        // **同步**量：一次 `stat` 的事，换来这条路整条是同步的 —— 不用一边等 IO
        // 一边攒列表，测试里也不会因为假时钟推不动真 IO 而卡住。
        size = File(path).lengthSync();
      } on FileSystemException {
        // 路径没了 / 读不到：大小留 0（那一档就不显示）。
      }
    }
    return ShellAttachment(
      id: _nextId(),
      kind: isFolder
          ? ShellAttachmentKind.folder
          : looksLikeImagePath(name)
          ? ShellAttachmentKind.image
          : ShellAttachmentKind.file,
      name: name,
      path: path,
      size: size,
    );
  }

  String _nextId() => 'att-${++_seq}';

  /// Turn local paths into attachments, applying the remote-only rules:
  /// folders are rejected and files start queued for upload.
  List<ShellAttachment> _pathItems(
    List<String> paths, {
    DaemonConnection? connection,
  }) {
    final remote = connection != null && !connection.profile.isLocal;
    final items = <ShellAttachment>[];
    for (final path in paths) {
      if (path.isEmpty) continue;
      if (state.attachments.any((item) => item.path == path) ||
          items.any((item) => item.path == path)) {
        continue;
      }
      final item = _fromPath(path);
      if (!remote) {
        items.add(item);
        continue;
      }
      if (item.isFolder) {
        _showToast(
          DwoL10n.current.remoteFolderUnsupported(item.name),
          isError: true,
        );
        continue;
      }
      if (item.size > remoteAttachmentMaxBytes) {
        items.add(
          item.copyWith(
            uploadState: ShellAttachmentUpload.failed,
            uploadProgress: 0,
            uploadError: DwoL10n.current.attachmentTooLargeRemote(item.name),
          ),
        );
        continue;
      }
      if (!connection.supports('attachment.begin')) {
        items.add(
          item.copyWith(
            uploadState: ShellAttachmentUpload.failed,
            uploadProgress: 0,
            uploadError: DwoL10n.current.remoteUploadUnsupported,
          ),
        );
        continue;
      }
      items.add(
        item.copyWith(
          uploadState: ShellAttachmentUpload.queued,
          uploadProgress: 0,
        ),
      );
    }
    return items;
  }

  void _startUploads(
    List<ShellAttachment> items,
    DaemonConnection? connection,
  ) {
    if (connection == null) return;
    final owner = _uploadOwner();
    for (final item in items) {
      if (item.uploadState != ShellAttachmentUpload.queued) continue;
      if (_uploads.containsKey(item.id)) continue;
      if (item.bytes != null) {
        final mime = item.mimeType ?? detectPromptImageMime(item.bytes!);
        final ext = promptImageExtensionForMime(mime);
        _uploads[item.id] = _AttachmentUpload(
          id: item.id,
          connection: connection,
          owner: owner,
          bytes: item.bytes,
          name: item.name.isNotEmpty ? item.name : 'pasted.$ext',
          size: item.bytes!.length,
        );
        _uploadQueue.add(item.id);
      } else if (item.path != null && !connection.profile.isLocal) {
        _uploads[item.id] = _AttachmentUpload(
          id: item.id,
          connection: connection,
          owner: owner,
          path: item.path,
          name: item.name,
          size: item.size,
        );
        _uploadQueue.add(item.id);
      }
    }
    _pumpUploads();
  }

  /// Ensure any pasted images created while disconnected are uploaded in chunks
  /// before building prompt blocks.
  Future<List<ShellAttachment>> _ensurePastedImagesUploaded(
    List<ShellAttachment> attachments,
    DaemonConnection connection,
  ) async {
    final needsUpload = attachments.any(
      (item) => item.isImage && item.bytes != null && item.remoteUri == null,
    );
    if (!needsUpload) return attachments;
    final uploader = ref.read(remoteAttachmentUploaderProvider);
    final owner = _uploadOwner();
    final updated = <ShellAttachment>[];
    for (final item in attachments) {
      if (!item.isImage || item.bytes == null || item.remoteUri != null) {
        updated.add(item);
        continue;
      }
      final mime = item.mimeType ?? detectPromptImageMime(item.bytes!);
      final ext = promptImageExtensionForMime(mime);
      final result = await uploader.uploadBytes(
        connection: connection,
        owner: owner,
        bytes: item.bytes!,
        name: item.name.isNotEmpty ? item.name : 'pasted.$ext',
        onProgress: (_) {},
        cancelled: () =>
            !ref.mounted ||
            !identical(ref.read(daemonConnectionProvider), connection),
      );
      if (result == null) {
        throw StateError(DwoL10n.current.uploadCancelled);
      }
      final ready = item.copyWith(
        mimeType: mime,
        uploadState: ShellAttachmentUpload.ready,
        uploadProgress: 1,
        remotePath: result.path,
        remoteUri: result.uri,
        clearUploadError: true,
      );
      _patchAttachment(item.id, (_) => ready);
      updated.add(ready);
    }
    return updated;
  }

  void _pumpUploads() {
    if (!ref.mounted) return;
    while (_activeUploads < _maxConcurrentUploads && _uploadQueue.isNotEmpty) {
      final id = _uploadQueue.removeAt(0);
      final task = _uploads[id];
      if (task == null || task.cancelled) continue;
      _activeUploads++;
      unawaited(_runUpload(task));
    }
  }

  Future<void> _runUpload(_AttachmentUpload task) async {
    try {
      final uploader = ref.read(remoteAttachmentUploaderProvider);
      void onProgress(double progress) {
        if (!ref.mounted || task.cancelled) return;
        _patchAttachment(
          task.id,
          (item) => item.copyWith(
            uploadState: ShellAttachmentUpload.uploading,
            uploadProgress: progress.clamp(0, 1).toDouble(),
            clearUploadError: true,
          ),
        );
      }

      bool isCancelled() =>
          task.cancelled ||
          !ref.mounted ||
          !identical(ref.read(daemonConnectionProvider), task.connection);

      final result = task.bytes != null
          ? await uploader.uploadBytes(
              connection: task.connection,
              owner: task.owner,
              bytes: task.bytes!,
              name: task.name,
              onProgress: onProgress,
              cancelled: isCancelled,
            )
          : await uploader.upload(
              connection: task.connection,
              owner: task.owner,
              path: task.path!,
              name: task.name,
              size: task.size,
              onProgress: onProgress,
              cancelled: isCancelled,
            );
      if (!ref.mounted || task.cancelled) return;
      if (result == null) {
        _patchAttachment(
          task.id,
          (item) => item.copyWith(
            uploadState: ShellAttachmentUpload.failed,
            uploadError: DwoL10n.current.uploadCancelled,
          ),
        );
        return;
      }
      _patchAttachment(
        task.id,
        (item) => item.copyWith(
          uploadState: ShellAttachmentUpload.ready,
          uploadProgress: 1,
          remotePath: result.path,
          remoteUri: result.uri,
          clearUploadError: true,
        ),
      );
    } catch (error) {
      if (!ref.mounted || task.cancelled) return;
      _patchAttachment(
        task.id,
        (item) => item.copyWith(
          uploadState: ShellAttachmentUpload.failed,
          uploadError: _uploadErrorText(error),
        ),
      );
    } finally {
      _uploads.remove(task.id);
      _activeUploads = math.max(0, _activeUploads - 1);
      _pumpUploads();
    }
  }

  void _patchAttachment(
    String id,
    ShellAttachment Function(ShellAttachment item) update,
  ) {
    var changed = false;
    void patch(Map<int, ShellAttachment> slots) {
      for (final entry in slots.entries.toList()) {
        if (entry.value.id != id) continue;
        slots[entry.key] = update(entry.value);
        changed = true;
      }
    }

    patch(_bySlot);
    for (final slots in _slots.values) {
      patch(slots);
    }
    if (!changed) return;
    state = state.copyWith(
      attachments: [
        for (final slot in markerSlotsIn(state.text))
          if (_bySlot[slot] != null) _bySlot[slot]!,
      ],
    );
    for (final key in _drafts.keys.toList()) {
      if (key == _draftKey) continue;
      final slots = _slots[key];
      if (slots == null) continue;
      final draft = _drafts[key]!;
      _drafts[key] = draft.copyWith(
        attachments: [
          for (final slot in markerSlotsIn(draft.text))
            if (slots[slot] != null) slots[slot]!,
        ],
      );
    }
  }

  void _cancelUpload(String id) {
    final task = _uploads.remove(id);
    _uploadQueue.remove(id);
    task?.cancelled = true;
  }

  void _cancelAllUploads({String? error}) {
    final ids = _uploads.keys.toList();
    _uploadQueue.clear();
    for (final id in ids) {
      final task = _uploads.remove(id);
      if (task != null) task.cancelled = true;
    }
    if (error != null) {
      for (final id in ids) {
        _patchAttachment(
          id,
          (item) => item.copyWith(
            uploadState: ShellAttachmentUpload.failed,
            uploadError: error,
          ),
        );
      }
    }
  }

  /// Retry a failed upload (remote file or pasted image) from its failed chip.
  void retryUpload(String id) {
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    final item = _findAttachment(id);
    if (item == null || item.isFolder) return;
    final isPastedImage = item.bytes != null;
    if (!isPastedImage && (item.path == null || connection.profile.isLocal)) {
      return;
    }
    if (item.size > remoteAttachmentMaxBytes) {
      _showToast(
        item.uploadError ??
            DwoL10n.current.attachmentTooLargeRemote(
              item.name.isEmpty ? 'image' : item.name,
            ),
        isError: true,
      );
      return;
    }
    if (!isPastedImage && !connection.supports('attachment.begin')) {
      _showToast(DwoL10n.current.remoteUploadUnsupported, isError: true);
      return;
    }
    final retried = item.copyWith(
      uploadState: ShellAttachmentUpload.queued,
      uploadProgress: 0,
      clearUploadError: true,
    );
    _patchAttachment(id, (_) => retried);
    _startUploads([retried], connection);
  }

  ShellAttachment? _findAttachment(String id) {
    for (final item in _bySlot.values) {
      if (item.id == id) return item;
    }
    for (final slots in _slots.values) {
      for (final item in slots.values) {
        if (item.id == id) return item;
      }
    }
    return null;
  }

  String _uploadOwner() {
    final tabId = ref.read(composerTargetTabProvider);
    final sessionId = ref
        .read(shellControllerProvider)
        .tabs
        .where((tab) => tab.id == tabId)
        .firstOrNull
        ?.sessionId;
    if (sessionId != null && sessionId.isNotEmpty) {
      return 'session-$sessionId';
    }
    return _draftIds.putIfAbsent(
      _draftKey,
      () =>
          'draft-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}-'
          '${_random.nextInt(0x7fffffff).toRadixString(16)}',
    );
  }

  String _uploadErrorText(Object error) {
    var text = error.toString();
    for (final prefix in const [
      'DwoRpcException: ',
      'StateError: ',
      'Exception: ',
    ]) {
      if (text.startsWith(prefix)) text = text.substring(prefix.length);
    }
    return text.isEmpty ? DwoL10n.current.uploadFailed : text;
  }

  void _showToast(String message, {bool isError = false}) {
    if (!ref.mounted) return;
    ref.read(toastProvider.notifier).show(message, isError: isError);
  }
}

class _AttachmentUpload {
  _AttachmentUpload({
    required this.id,
    required this.connection,
    required this.owner,
    this.path,
    this.bytes,
    required this.name,
    required this.size,
  });

  final String id;
  final DaemonConnection connection;
  final String owner;
  final String? path;
  final Uint8List? bytes;
  final String name;
  final int size;
  bool cancelled = false;
}

/// 会话标题：消息第一行（正文空着 —— 只发了附件 —— 就用第一个附件的名字），
/// 太长截到 30 个字（跟后端按首条消息起标题一个路子）。
String _sessionTitle(String text, List<ShellAttachment> attachments) {
  final firstLine = text.split('\n').first.trim();
  final source = firstLine.isNotEmpty
      ? firstLine
      : (attachments.isEmpty ? '' : attachments.first.name);
  if (source.isEmpty) return DwoL10n.translate('新会话');
  return source.length <= 30 ? source : '${source.substring(0, 30)}…';
}

/// 当前输入条对应的 Tab。全局默认跟随 activeTab；分屏窗格在局部
/// ProviderScope 里覆盖成自己的 Tab，从而各自保留草稿与发送目标。
final composerTargetTabProvider = Provider<String?>(
  (ref) => ref.watch(shellControllerProvider.select((s) => s.activeTabId)),
);

/// 当前窗格输入条对应的工作区目录：已有会话优先取该会话 `cwd`，
/// 新会话页回落到当前选中项目的根目录。
final activeComposerCwdProvider = Provider<String?>((ref) {
  final (activeTab, tabs, projects) = ref.watch(
    shellControllerProvider.select((s) => (s.activeTab, s.tabs, s.projects)),
  );
  final tabId = ref.watch(composerTargetTabProvider);
  final tab = tabId == null
      ? activeTab
      : tabs.where((t) => t.id == tabId).firstOrNull ?? activeTab;
  final sessionId = tab?.sessionId;
  if (sessionId != null) {
    final cwd = ref
        .read(shellControllerProvider.notifier)
        .cwdForSession(sessionId);
    if (cwd != null && cwd.isNotEmpty) return cwd;
  }
  final projectId = tab?.projectId;
  if (projectId != null) {
    final project = projects.where((p) => p.id == projectId).firstOrNull;
    if (project?.pwd != null && project!.pwd!.isNotEmpty) return project.pwd;
  }
  if (sessionId == null) {
    final selectedName = ref.watch(newSessionProjectProvider);
    final project = projects.where((p) => p.name == selectedName).firstOrNull;
    if (project?.pwd != null && project!.pwd!.isNotEmpty) return project.pwd;
  }
  return null;
});

/// 当前窗格输入条里可通过 `/session` 提及的根会话清单（排除当前所在会话）。
final mentionableSessionsProvider = Provider<List<ComposerSessionRef>>((ref) {
  final (activeTab, tabs, projects, workSessions) = ref.watch(
    shellControllerProvider.select(
      (s) => (s.activeTab, s.tabs, s.projects, s.workSessions),
    ),
  );
  final controller = ref.read(shellControllerProvider.notifier);
  final tabId = ref.watch(composerTargetTabProvider);
  final tab = tabId == null
      ? activeTab
      : tabs.where((t) => t.id == tabId).firstOrNull ?? activeTab;
  final currentSessionId = tab?.sessionId;
  final seen = <String>{};
  final items = <ComposerSessionRef>[];

  for (final project in projects) {
    for (final section in project.sections) {
      for (final session in section.sessions) {
        if (session.id == currentSessionId || !seen.add(session.id)) continue;
        items.add(
          ComposerSessionRef(
            id: session.id,
            title: session.title,
            projectName: project.name,
            cwd: controller.cwdForSession(session.id) ?? project.pwd,
            running: session.running,
            finishedAgo: session.finishedAgo,
          ),
        );
      }
    }
  }
  for (final session in workSessions) {
    if (session.id == currentSessionId || !seen.add(session.id)) continue;
    items.add(
      ComposerSessionRef(
        id: session.id,
        title: session.title,
        cwd: controller.cwdForSession(session.id) ?? session.workspace,
        running: session.running,
        finishedAgo: session.finishedAgo,
      ),
    );
  }
  items.sort((a, b) {
    if (a.running != b.running) return a.running ? -1 : 1;
    final aAgo = a.finishedAgo;
    final bAgo = b.finishedAgo;
    if (aAgo != null && bAgo != null) return aAgo.compareTo(bAgo);
    if (aAgo != null) return -1;
    if (bAgo != null) return 1;
    return a.displayTitle.toLowerCase().compareTo(b.displayTitle.toLowerCase());
  });
  return items;
});

/// Each tab owns one composer across workspace, split, and mini layouts.
/// The widget tree may disappear while the tab (and its uploads) stays open.
final tabComposerScopeProvider = Provider.autoDispose
    .family<ProviderContainer, String>((ref, tabId) {
      final scope = ProviderContainer(
        parent: ref.container,
        overrides: [
          composerTargetTabProvider.overrideWithValue(tabId),
          composerProvider.overrideWith(ComposerController.new),
        ],
      );
      ref.onDispose(scope.dispose);
      final link = ref.keepAlive();
      ref.listen(shellControllerProvider.select((s) => s.tabs), (_, tabs) {
        if (!tabs.any((tab) => tab.id == tabId)) link.close();
      });
      return scope;
    });

final composerProvider = NotifierProvider<ComposerController, ComposerState>(
  ComposerController.new,
);
