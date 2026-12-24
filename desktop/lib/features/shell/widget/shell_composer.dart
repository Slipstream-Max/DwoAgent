import 'dart:async';
import 'dart:math' as math;

import 'package:dwo_speech/dwo_speech.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/client_platform.dart';
import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../data/workspace_path_searcher.dart';
import '../model/composer_models.dart';
import '../model/shell_models.dart';
import '../popup/shell_popup_trigger.dart';
import '../state/model_options.dart';
import '../state/composer_state.dart';
import '../state/chat_runtime.dart';
import '../state/shell_controller.dart';
import '../../settings/model/settings_models.dart' show SettingsSection;
import '../../settings/state/settings_controller.dart';
import '../../speech/local_speech.dart';
import 'composer_action_button.dart';
import 'composer_attachments.dart';
import 'composer_drop_target.dart';
import '../dialog/edit_rewind_dialog.dart';
import 'policy_style.dart';

part 'composer/composer_slash_rows.dart';
part 'composer/composer_text_controller.dart';
part 'composer/composer_input_layout.dart';
part 'composer/composer_dictation.dart';

/// skill / session 指令前缀：正文里是 `/skill x`、`/session id`。
const _skillNamePrefix = 'skill ';
const _skillTextPrefix = '/skill ';
const _sessionTextPrefix = '/session ';
const _fileScopePrefix = 'file ';
const _sessionScopePrefix = 'session ';
const _skillScopePrefix = 'skill ';

/// 无需参数即可执行的命令，浮层里按 Enter 直接执行。
const _immediateCommands = {
  'cancel',
  'compact',
  'resume',
  'btw',
  'fork',
  'status',
};

/// 一级 `/` 菜单里内置命令的固定展示顺序。
const _builtinCommandOrder = [
  'resume',
  'compact',
  'status',
  'btw',
  'fork',
  'cancel',
];

bool _isSkillCommand(Map<String, Object?> command) =>
    '${command['name']}'.startsWith(_skillNamePrefix);

/// 桌面输入条空着时高 46，正文通栏排版，碰到右侧按钮就在文末增加一行滚动空间。
/// 空态和聊天页共用这一条（设计稿两处的 `Composer` 完全同构）。
///
/// 附件**就在正文里**：粘一张图不是另开一排缩略图，而是在光标处插一个不显示的占位
/// 字符，画的时候由 [buildTextSpan] 换成真的小缩略图 / 文件 chip（`WidgetSpan`）——
/// 跟文字、跟光标排在同一行里。退格删掉那一格附件就没了，剪切粘贴到别处附件也跟着
/// 走（见 `composer_models.dart` 里 [markerFor] 那段）。
///
/// 键盘：**Enter 发送、Shift+Enter 换行、Ctrl/Cmd+V 粘贴**（剪贴板里是图片 / 文件
/// 就挂成附件，否则照常粘文本）。这三个都自己吃掉按键 —— Windows 的引擎会按
/// 「框架有没有处理这个键」决定要不要再往输入框里插一次（`flutter_windows_view.cc`
/// 里那个 `handled`），自己处理才不会一次进来两个换行、或者粘两遍。
class ShellComposer extends ConsumerStatefulWidget {
  const ShellComposer({
    super.key,
    this.hint = 'Dwo Anything',
    this.mini = false,
  });

  final String hint;
  final bool mini;

  @override
  ConsumerState<ShellComposer> createState() => _ShellComposerState();
}

class _ShellComposerState extends ConsumerState<ShellComposer>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _ComposerTextController _field;
  final _fieldFocus = FocusNode();
  final _draftScroll = ScrollController(keepScrollOffset: false);
  final _textFieldKey = GlobalKey();
  TextSelection? _lastSelection;
  Dictation? _take;
  bool _checkingSpeech = false;
  bool _sendDictation = false;

  /// 斜杠命令浮层钉在输入条上：`LayerLink` 是那根「锚」，浮层本体走
  /// `OverlayEntry` + `CompositedTransformFollower` 贴在输入条**上方**，
  /// 盖在聊天内容上 —— 不占输入条自己的布局（输入条不会因为弹名单变高）。
  final _commandLink = LayerLink();
  late final DwoAnimatedPopupEntry _commandPopup = DwoAnimatedPopupEntry(
    vsync: this,
  );
  List<_SlashPopupEntry> _displayedEntries = const [];
  _SlashPopupMode _displayedMode = _SlashPopupMode.root;
  String _displayedSubQuery = '';
  String? _displayedWorkspaceName;

  /// 命令列表超过一屏时在里面滚；键盘上下选要把选中行带进视野。
  final _commandScroll = ScrollController();

  int _commandIndex = 0;
  List<_SlashPopupEntry> _entries = const [];
  _SlashPopupMode _popupMode = _SlashPopupMode.root;
  String _popupSubQuery = '';
  String? _popupWorkspaceName;
  bool _popupVisible = false;
  int? _dismissedTriggerStart;
  final Map<String, GlobalKey> _commandRowKeys = {};

  /// 工作区文件 / 文件夹搜索状态（daemon `workspace.list`）。
  Timer? _fileSearchTimer;
  int _fileSearchSeq = 0;
  String? _fileSearchKey;
  bool _fileSearchLoading = false;
  WorkspacePathSearchResult _fileSearchResult =
      const WorkspacePathSearchResult();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _field = _ComposerTextController(onChipTap: _handleChipTap);
    _field.addListener(_rememberSelection);
    _field.syncAttachments(
      ref.read(composerProvider.notifier).slotAttachments,
      notify: false,
    );
    _field.syncSessions(ref.read(mentionableSessionsProvider), notify: false);
    final initialText = ref.read(composerProvider).text;
    final collapsed = _field.collapseDirectives(
      initialText,
      cursor: initialText.length,
      allowAtCursor: true,
    );
    _field.value = TextEditingValue(
      text: collapsed.text,
      selection: TextSelection.collapsed(offset: collapsed.cursor),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ref.read(composerProvider).edit != null) {
        _focusEditorAtEnd();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _take?.cancel();
    _fileSearchTimer?.cancel();
    _commandPopup.dispose();
    _commandScroll.dispose();
    _draftScroll.dispose();
    _field.removeListener(_rememberSelection);
    _fieldFocus.dispose();
    _field.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached ||
        (state == AppLifecycleState.inactive &&
            _take?.phase == DictationPhase.listening)) {
      _take?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final mobile = ref.watch(mobileClientProvider);
    final dwo = context.dwo;
    final inputStyle = DwoText.shellComposerHint.copyWith(
      color: dwo.textPrimary,
      height: widget.mini ? 1.5 : null,
    );
    final lineHeight =
        (MediaQuery.textScalerOf(context).scale(inputStyle.fontSize!) *
                inputStyle.height!)
            .roundToDouble();
    // 光标会对齐物理像素，留出一个逻辑像素容纳缩放后的舍入误差。
    final caretBottom =
        math.max(DwoMetrics.shellComposerActionSize, lineHeight) + 1;
    // 输入条自己的底：`composerFill`（亮色纯白、暗色是玻璃轨道压在工作区底
    // 上的**不透明实底**），和普通输入框一样，背景内容不会透出来，也不做
    // 背景模糊。
    final fill = dwo.composerFill;
    final draft = ref.watch(composerProvider);
    final take = _take;
    ref.listen(composerTargetTabProvider, (_, _) => _take?.cancel());
    ref.listen(daemonConnectionProvider, (_, _) => _take?.cancel());
    ref.listen(
      composerProvider.select((s) => (s.text, s.sending, s.edit)),
      (_, _) => _take?.cancel(),
    );
    final query = draft.text;
    final commands = ref.watch(activeSlashCommandsProvider);
    final activeSession = ref.watch(activeAcpSessionProvider);
    final workspaceCwd = ref.watch(activeComposerCwdProvider);
    final mentionableSessions = ref.watch(mentionableSessionsProvider);
    final predictionEnabled = ref.watch(
      settingsControllerProvider.select(
        (settings) => settings.asData?.value.inputPredictionEnabled ?? false,
      ),
    );
    final suggestion = ref.watch(
      nextInputSuggestionsProvider.select(
        (suggestions) =>
            activeSession == null ? null : suggestions[activeSession.sessionId],
      ),
    );
    final l10n = DwoL10n.of(context);
    // 写全的 `/skill 名字` 画成小块：名字按长的排前面，免短的截掉长的头
    // （`pencil` / `pencil-cli`）。
    _field.syncSkills(
      [
        for (final command in commands)
          if ('${command['name']}'.startsWith(_skillNamePrefix))
            '${command['name']}'.substring(_skillNamePrefix.length),
      ]..sort((a, b) => b.length.compareTo(a.length)),
    );
    _field.syncSessions(mentionableSessions);
    // 正文里那几个占位字符换成真的小图 / chip —— 附件就画在文本框里。
    _field.syncAttachments({
      for (final item in draft.attachments)
        if (item.marker.isNotEmpty)
          slotOfMarker(item.marker.codeUnitAt(0)): item,
    });
    // 斜杠在**词头或行内块后面**触发：开头、空白后，或紧贴已插入的文件/图片/技能/会话块后；
    // 网址与路径里的 `/` 不会误触。注意必须按 `_field.text` 取偏移（与 `_field.selection` 同坐标系）。
    final rawTrigger = draft.sending || take != null
        ? null
        : _slashTriggerAt(_field.text);
    if (rawTrigger == null || rawTrigger.start != _dismissedTriggerStart) {
      _dismissedTriggerStart = null;
    }
    final trigger =
        rawTrigger != null && rawTrigger.start == _dismissedTriggerStart
        ? null
        : rawTrigger;
    _syncFileSearch(
      trigger: trigger,
      sessionId: activeSession?.sessionId,
      cwd: workspaceCwd,
    );
    _popupMode = trigger?.mode ?? _SlashPopupMode.root;
    _popupSubQuery = trigger?.subQuery ?? '';
    _popupWorkspaceName = _workspaceBasename(
      _fileSearchResult.root.isNotEmpty ? _fileSearchResult.root : workspaceCwd,
    );
    _entries = trigger == null
        ? const []
        : _buildPopupEntries(
            trigger: trigger,
            commands: commands,
            sessions: mentionableSessions,
            l10n: l10n,
          );
    _popupVisible = _shouldShowPopup(trigger);
    final value = _field.value;
    final cursorAtEnd =
        value.selection.isValid &&
        value.selection.isCollapsed &&
        value.selection.extentOffset == value.text.length;
    final typedPrefixMatches =
        suggestion != null &&
        suggestion.text.startsWith(query) &&
        suggestion.text.length > query.length;
    final ghostText =
        predictionEnabled &&
            activeSession?.state == 'idle' &&
            activeSession?.stopReason == 'end_turn' &&
            suggestion?.turnId == activeSession?.activeTurnId &&
            draft.edit == null &&
            !_popupVisible &&
            trigger == null &&
            cursorAtEnd &&
            typedPrefixMatches
        ? suggestion.text.substring(query.length)
        : '';
    _field.ghostText = ghostText;
    _commandIndex = _commandIndex.clamp(0, math.max(0, _entries.length - 1));
    // 浮层的挂 / 摘 / 刷新放到**帧后**：build 里不能直接动 Overlay。
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncCommandPopup());
    // 文本从外面变（发送之后清空、切换 Tab、历史消息进入编辑态、外部直接挂路径）
    // 才回灌给输入框；用户自己在输入框里打字 / 插块产生的变化不重复覆盖光标。
    ref.listen(composerProvider.select((state) => state.text), (_, text) {
      if (_field.expandDirectives(_field.text) == text) return;
      _field.syncAttachments(
        ref.read(composerProvider.notifier).slotAttachments,
        notify: false,
      );
      final collapsed = _field.collapseDirectives(
        text,
        cursor: text.length,
        allowAtCursor: true,
      );
      _field.value = TextEditingValue(
        text: collapsed.text,
        selection: TextSelection.collapsed(offset: collapsed.cursor),
      );
    });
    ref.listen(composerProvider.select((state) => state.edit?.messageId), (
      previous,
      next,
    ) {
      if (next == null || next == previous) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusEditorAtEnd();
      });
    });
    ref.listen(activeAcpSessionProvider, (previous, next) {
      if (next == null) return;
      final suggestions = ref.read(nextInputSuggestionsProvider.notifier);
      if (next.state == 'running' || next.state == 'requires_action') {
        suggestions.clear(next.sessionId);
        return;
      }
      if (previous?.sessionId == next.sessionId &&
          (previous?.state == 'running' ||
              previous?.state == 'requires_action')) {
        _maybePredict(next);
      }
    });
    ref.listen(settingsControllerProvider, (previous, next) {
      final enabled = next.asData?.value.inputPredictionEnabled ?? false;
      if (!enabled && activeSession != null) {
        ref
            .read(nextInputSuggestionsProvider.notifier)
            .clear(activeSession.sessionId);
      }
    });

    // 投放区就是这一条：从资源管理器拖文件进来，只有落在输入条上才算（见
    // [ComposerDropTarget]）。
    final input = _ComposerInputLayout(
      scroll: _draftScroll,
      mini: widget.mini,
      lineHeight: lineHeight,
      actions: mobile
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.mini) ...[
                  const _MiniModelPicker(),
                  const SizedBox(width: DwoMetrics.shellComposerTextGap),
                ],
                _microphone(mobile, draft),
                const SizedBox(width: DwoMetrics.shellComposerActionsGap),
                ComposerActionButton(onSubmit: _submit),
              ],
            ),
      heightLimit: widget.mini
          ? math.max(
              DwoMetrics.shellComposerActionSize,
              MediaQuery.sizeOf(context).height -
                  (draft.edit == null ? 98 : 132),
            )
          : double.infinity,
      child: Shortcuts(
        shortcuts: mobile
            ? const <ShortcutActivator, Intent>{
                SingleActivator(LogicalKeyboardKey.keyV, control: true):
                    _PasteIntent(),
                SingleActivator(LogicalKeyboardKey.keyV, meta: true):
                    _PasteIntent(),
              }
            : const <ShortcutActivator, Intent>{
                SingleActivator(LogicalKeyboardKey.enter): _SubmitIntent(),
                SingleActivator(LogicalKeyboardKey.numpadEnter):
                    _SubmitIntent(),
                SingleActivator(LogicalKeyboardKey.enter, shift: true):
                    _NewlineIntent(),
                SingleActivator(LogicalKeyboardKey.numpadEnter, shift: true):
                    _NewlineIntent(),
                SingleActivator(LogicalKeyboardKey.keyV, control: true):
                    _PasteIntent(),
                SingleActivator(LogicalKeyboardKey.keyV, meta: true):
                    _PasteIntent(),
              },
        child: Actions(
          actions: <Type, Action<Intent>>{
            _SubmitIntent: CallbackAction<_SubmitIntent>(
              onInvoke: (_) {
                // Protect CJK IME candidate confirmation from accidental submit.
                if (_field.value.composing.isValid &&
                    !_field.value.composing.isCollapsed) {
                  return null;
                }
                if (!_popupVisible || _entries.isEmpty) {
                  _submit();
                } else {
                  _activateEntry(_entries[_commandIndex], execute: true);
                }
                return null;
              },
            ),
            _NewlineIntent: CallbackAction<_NewlineIntent>(
              onInvoke: (_) {
                _insert('\n');
                return null;
              },
            ),
            _PasteIntent: CallbackAction<_PasteIntent>(
              onInvoke: (_) {
                unawaited(_paste());
                return null;
              },
            ),
          },
          child: Focus(
            canRequestFocus: false,
            onKeyEvent: (_, event) {
              if (event is! KeyDownEvent) {
                return KeyEventResult.ignored;
              }
              if (!mobile &&
                  event.logicalKey == LogicalKeyboardKey.keyM &&
                  HardwareKeyboard.instance.isControlPressed) {
                _startDictation();
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.escape) {
                if (_popupVisible) {
                  final activeTrigger = _slashTriggerAt(_field.text);
                  setState(() {
                    _dismissedTriggerStart = activeTrigger?.start;
                  });
                  return KeyEventResult.handled;
                }
                if (draft.edit != null) {
                  ref.read(composerProvider.notifier).cancelEdit();
                  return KeyEventResult.handled;
                }
                if (ghostText.isNotEmpty && activeSession != null) {
                  ref
                      .read(nextInputSuggestionsProvider.notifier)
                      .clear(activeSession.sessionId);
                  return KeyEventResult.handled;
                }
              }
              if (!_popupVisible || _entries.isEmpty) {
                final atEnd =
                    _field.selection.isCollapsed &&
                    _field.selection.baseOffset == _field.text.length;
                if ((event.logicalKey == LogicalKeyboardKey.tab ||
                        (event.logicalKey == LogicalKeyboardKey.arrowRight &&
                            atEnd)) &&
                    ghostText.isNotEmpty &&
                    activeSession != null) {
                  _insert(ghostText);
                  ref
                      .read(nextInputSuggestionsProvider.notifier)
                      .clear(activeSession.sessionId);
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
                  event.logicalKey == LogicalKeyboardKey.arrowUp) {
                final up = event.logicalKey == LogicalKeyboardKey.arrowUp;
                setState(
                  () => _commandIndex =
                      (_commandIndex + (up ? -1 : 1)) % _entries.length,
                );
                // 选中行走出了可视区就把列表滚一下（帧后等新布局）。
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => _revealCommand(up: up),
                );
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.tab) {
                _activateEntry(_entries[_commandIndex], execute: false);
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: Semantics(
              label: context.tr('消息输入框'),
              child: TextField(
                key: _textFieldKey,
                contextMenuBuilder: dwoEditableContextMenu,
                controller: _field,
                focusNode: _fieldFocus,
                // 桌面端整段正文和尾部空行在同一视口内滚动。
                minLines: 1,
                maxLines: mobile ? DwoMetrics.shellComposerMaxLines : null,
                scrollPadding: mobile
                    ? const EdgeInsets.all(20)
                    : EdgeInsets.only(bottom: caretBottom),
                cursorColor: dwo.accent,
                cursorWidth: 1.4,
                style: inputStyle,
                onChanged: _handleFieldChanged,
                decoration: InputDecoration.collapsed(
                  // 小窗的提示行比实际正文高，输入后不再为它保留高度。
                  maintainHintSize: !widget.mini,
                  hintText: ghostText.isEmpty ? widget.hint : '',
                  hintStyle: DwoText.shellComposerHint.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final compact = mobile && MediaQuery.sizeOf(context).width < 380;
    final composer = CompositedTransformTarget(
      link: _commandLink,
      child: ComposerDropTarget(
        onDropPaths: take == null ? _handleDroppedPaths : (_) {},
        // 输入条是**不透明实底**：不做背景模糊，滚动内容既不会透出来，
        // 也不会在底下变成毛玻璃。圆角裁剪留着，管住四角的底色。
        //
        // 投影画在 `ClipRRect` **外面**：裁剪层会把露在外面的影子一起裁掉，
        // 所以这里先铺一层同圆角的 `BoxDecoration`（不填色，只画影子），
        // 再让裁剪层盖上去。
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(
              mobile ? 27 : DwoMetrics.shellComposerRadius,
            ),
            boxShadow: mobile ? [dwo.selectedShadow] : [dwo.floatingShadow],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(
              mobile ? 27 : DwoMetrics.shellComposerRadius,
            ),
            // 整张卡都算输入框的点击区：点正文周围的空白 / 右侧工具的空档
            // 也算「点在输入框里」，不会点了没反应、字却跑到别处。
            // `TextFieldTapRegion` 同时让这些点击不被当成「点外面」而失焦。
            child: TextFieldTapRegion(
              child: MouseRegion(
                // 整张卡都像输入框一样给文字光标；回形针 / 动作键自己的
                // MouseRegion 会在悬上去时换成手型。
                cursor: take == null
                    ? SystemMouseCursors.text
                    : SystemMouseCursors.basic,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTapUp: take == null ? _handleSurfaceTapUp : null,
                  child: Container(
                    width: mobile
                        ? double.infinity
                        : DwoMetrics.shellComposerWidth,
                    constraints: BoxConstraints(
                      minHeight: mobile
                          ? (compact ? 52 : 54)
                          : DwoMetrics.shellComposerHeight,
                    ),
                    padding: mobile
                        ? EdgeInsets.symmetric(
                            horizontal: compact ? 5 : 7,
                            vertical: compact ? 1 : 2,
                          )
                        : DwoMetrics.shellComposerPadding,
                    // **不能写 `alignment`**：`Container` 有了它就套一层 `Align`，而
                    // `Align` 会撑满父级给的高度（Column 里那是「剩下的全部」）——
                    // 输入条会一路长到顶到天上去。内容本来就贴在盒子顶上（Column
                    // 默认从上面排），不用它。
                    decoration: BoxDecoration(
                      color: fill,
                      borderRadius: BorderRadius.circular(
                        mobile ? 27 : DwoMetrics.shellComposerRadius,
                      ),
                      border: mobile
                          ? Border.all(
                              color: context.isDark
                                  ? dwo.border
                                  : const Color(0x284D6989),
                              width: 0.9,
                            )
                          : null,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (draft.edit != null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Row(
                                  children: [
                                    Icon(
                                      FLucideIcons.pencil,
                                      size: 14,
                                      color: dwo.accent,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        context.tr('正在编辑消息，发送后从这里继续'),
                                        style: DwoText.shellChatFoot.copyWith(
                                          color: dwo.textSecondary,
                                        ),
                                      ),
                                    ),
                                    DwoIconButton.small(
                                      icon: FLucideIcons.x,
                                      color: dwo.textSecondary,
                                      onPressed: () => ref
                                          .read(composerProvider.notifier)
                                          .cancelEdit(),
                                    ),
                                  ],
                                ),
                              ),
                            if (take != null)
                              _RecordingRow(
                                take: take,
                                mobile: mobile,
                                onSend: () {
                                  _sendDictation = true;
                                  take.finish();
                                },
                              )
                            else
                              Row(
                                crossAxisAlignment: mobile
                                    ? CrossAxisAlignment.center
                                    : CrossAxisAlignment.end,
                                children: [
                                  _ComposerAttachButton(
                                    mobile: mobile,
                                    onAttach: _pickFiles,
                                    onSlash: _triggerSlashCommand,
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(child: input),
                                  if (mobile) ...[
                                    _microphone(mobile, draft),
                                    ComposerActionButton(onSubmit: _submit),
                                  ],
                                ],
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (!mobile) return composer;
    final controller = ref.read(composerProvider.notifier);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!draft.sending &&
            draft.edit == null &&
            controller.hasFailedMobilePrompt)
          Row(
            children: [
              Expanded(
                child: TextButton.icon(
                  key: const ValueKey('mobile-recover-prompt'),
                  icon: const Icon(FLucideIcons.undo2, size: 16),
                  label: Text(
                    l10n.isEnglish ? 'Append unsent message' : '追加未发送的消息',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: controller.recoverMobilePrompt,
                ),
              ),
              IconButton(
                icon: const Icon(FLucideIcons.x, size: 16),
                tooltip: l10n.isEnglish ? 'Discard unsent message' : '丢弃未发送的消息',
                onPressed: () => controller.recoverMobilePrompt(discard: true),
              ),
            ],
          ),
        composer,
        const _MobileComposerToolbar(),
      ],
    );
  }

  /// 斜杠命令浮层：可见时挂上或原地刷新（切换 `/file`、`/session`、`/skill`
  /// 二级视图不闪烁），不可见时 90ms 淡出摘掉。
  void _syncCommandPopup() {
    if (!mounted) return;
    if (_popupVisible) {
      _displayedEntries = _entries;
      _displayedMode = _popupMode;
      _displayedSubQuery = _popupSubQuery;
      _displayedWorkspaceName = _popupWorkspaceName;
      if (!_commandPopup.isOpen) {
        _commandPopup.show(Overlay.of(context), _buildCommandPopup);
      } else {
        _commandPopup.markNeedsBuild();
      }
    } else if (_commandPopup.isOpen) {
      _commandPopup.hide(onClosed: () => _displayedEntries = const []);
    }
  }

  void _syncFileSearch({
    required _SlashTrigger? trigger,
    required String? sessionId,
    required String? cwd,
  }) {
    final inFileMode = trigger?.mode == _SlashPopupMode.file;
    final inRootDirect =
        trigger != null &&
        trigger.mode == _SlashPopupMode.root &&
        trigger.subQuery.isNotEmpty &&
        !trigger.subQuery.contains(RegExp(r'\s'));
    if (!inFileMode && !inRootDirect) {
      if (_fileSearchTimer != null ||
          _fileSearchKey != null ||
          _fileSearchLoading) {
        _fileSearchTimer?.cancel();
        _fileSearchTimer = null;
        _fileSearchKey = null;
        _fileSearchSeq++;
        _fileSearchLoading = false;
        _fileSearchResult = const WorkspacePathSearchResult();
      }
      return;
    }

    final query = trigger!.subQuery;
    final key = '${sessionId ?? ''}|${cwd ?? ''}|${trigger.mode.name}|$query';
    if (key == _fileSearchKey) return;
    _fileSearchKey = key;
    _fileSearchTimer?.cancel();
    final seq = ++_fileSearchSeq;
    final searcher = ref.read(workspacePathSearcherProvider);
    final limit = inFileMode ? 50 : 8;
    _fileSearchLoading = inFileMode;
    if (!inFileMode) {
      _fileSearchResult = const WorkspacePathSearchResult();
    }
    final delay = inFileMode && query.isEmpty
        ? Duration.zero
        : Duration(milliseconds: inFileMode ? 50 : 60);
    _fileSearchTimer = Timer(delay, () async {
      final result = await searcher.search(
        sessionId: sessionId,
        cwd: cwd,
        query: query,
        limit: limit,
      );
      if (!mounted || seq != _fileSearchSeq) return;
      setState(() {
        _fileSearchLoading = false;
        _fileSearchResult = result;
      });
    });
  }

  static String? _workspaceBasename(String? path) {
    if (path == null || path.trim().isEmpty) return null;
    final normalized = path.trim().replaceAll(RegExp(r'[\\/]+$'), '');
    if (normalized.isEmpty) return path.trim();
    return normalized.split(RegExp(r'[\\/]')).last;
  }

  _SlashTrigger? _lastTrigger;

  void _rememberSelection() {
    final selection = _field.selection;
    if (selection.isValid) {
      final length = _field.text.length;
      _lastSelection = TextSelection(
        baseOffset: selection.baseOffset.clamp(0, length),
        extentOffset: selection.extentOffset.clamp(0, length),
      );
    }
    if (!mounted) return;
    final nextTrigger = _slashTriggerAt(_field.text);
    final triggerChanged =
        (nextTrigger?.start != _lastTrigger?.start) ||
        (nextTrigger?.end != _lastTrigger?.end) ||
        (nextTrigger?.query != _lastTrigger?.query);
    if (triggerChanged) {
      _lastTrigger = nextTrigger;
      setState(() {});
    }
  }

  TextSelection _effectiveSelection([TextSelection? snapshot]) {
    final length = _field.text.length;
    final raw = snapshot != null && snapshot.isValid
        ? snapshot
        : _field.selection.isValid
        ? _field.selection
        : _lastSelection;
    if (raw == null || !raw.isValid) {
      return TextSelection.collapsed(offset: length);
    }
    return TextSelection(
      baseOffset: raw.baseOffset.clamp(0, length),
      extentOffset: raw.extentOffset.clamp(0, length),
    );
  }

  void _focusEditorAtEnd() {
    if (!mounted) return;
    _fieldFocus.requestFocus();
    _field.selection = TextSelection.collapsed(offset: _field.text.length);
  }

  void _handleChipTap(int markerIndex, bool after) {
    if (!mounted) return;
    final offset = (markerIndex + (after ? 1 : 0)).clamp(0, _field.text.length);
    _fieldFocus.requestFocus();
    _field.selection = TextSelection.collapsed(offset: offset);
  }

  void _handleSurfaceTapUp(TapUpDetails details) {
    if (!mounted) return;
    _fieldFocus.requestFocus();
    final renderEditable = _findRenderEditable(
      _textFieldKey.currentContext?.findRenderObject(),
    );
    if (renderEditable != null &&
        renderEditable.hasSize &&
        _field.text.isNotEmpty) {
      final rect =
          renderEditable.localToGlobal(Offset.zero) & renderEditable.size;
      // 文末的滚动留白也可以直接点击续写。
      if (details.globalPosition.dy >= rect.bottom && _draftScroll.hasClients) {
        _field.selection = TextSelection.collapsed(offset: _field.text.length);
        return;
      }
      final clamped = Offset(
        details.globalPosition.dx.clamp(
          rect.left + 0.5,
          math.max(rect.left + 0.5, rect.right - 0.5),
        ),
        details.globalPosition.dy.clamp(
          rect.top + 0.5,
          math.max(rect.top + 0.5, rect.bottom - 0.5),
        ),
      );
      final position = renderEditable.getPositionForPoint(clamped);
      _field.selection = TextSelection.collapsed(
        offset: position.offset.clamp(0, _field.text.length),
      );
      return;
    }
    if (!_field.selection.isValid) {
      _field.selection = TextSelection.collapsed(offset: _field.text.length);
    }
  }

  void _handleFieldChanged(String rawEditorText) {
    final currentValue = _field.value;
    final rawCursor = currentValue.selection.isValid
        ? currentValue.selection.extentOffset
        : rawEditorText.length;
    final composing = currentValue.composing;
    if (!composing.isValid || composing.isCollapsed) {
      final collapsed = _field.collapseDirectives(
        rawEditorText,
        cursor: rawCursor,
        allowAtCursor: false,
      );
      if (collapsed.text != rawEditorText) {
        _field.value = TextEditingValue(
          text: collapsed.text,
          selection: TextSelection.collapsed(offset: collapsed.cursor),
        );
        ref
            .read(composerProvider.notifier)
            .setText(_field.expandDirectives(collapsed.text));
        return;
      }
    }
    ref
        .read(composerProvider.notifier)
        .setText(_field.expandDirectives(rawEditorText));
  }

  void _maybePredict(AcpSessionView? session) {
    final shell = ref.read(shellControllerProvider);
    final settings = ref.read(settingsControllerProvider).asData?.value;
    if (session?.state != 'idle' ||
        session?.stopReason != 'end_turn' ||
        session?.activeTurnId == null ||
        shell.activeTab?.sessionId != session?.sessionId ||
        shell.activeTabId != ref.read(composerTargetTabProvider) ||
        settings?.inputPredictionEnabled != true) {
      return;
    }
    ref
        .read(nextInputSuggestionsProvider.notifier)
        .predictOnce(session!.sessionId, session.activeTurnId!);
  }

  Widget _microphone(bool mobile, ComposerState draft) => _ComposerTool(
    key: const ValueKey('composer-mic'),
    mobile: mobile,
    label: context.tr('开始听写'),
    icon: FLucideIcons.mic,
    onPressed: draft.sending ? null : _startDictation,
  );

  Future<void> _startDictation() async {
    if (_checkingSpeech ||
        _take != null ||
        ref.read(composerProvider).sending) {
      return;
    }
    if (!_field.value.composing.isCollapsed) return;
    final speech = ref.read(localSpeechProvider);
    final tab = ref.read(composerTargetTabProvider);
    final host = ref.read(daemonConnectionProvider);
    final before = _field.text;
    final selection = _effectiveSelection();
    final mobile = ref.read(mobileClientProvider);
    final focused = _fieldFocus.hasFocus;
    bool sameDraft() =>
        mounted &&
        tab == ref.read(composerTargetTabProvider) &&
        identical(host, ref.read(daemonConnectionProvider)) &&
        before == _field.text &&
        !ref.read(composerProvider).sending;

    _checkingSpeech = true;
    try {
      await speech.check();
      if (!mounted || !sameDraft()) return;
      if (speech.phase != ModelPhase.ready) {
        _fieldFocus.unfocus();
        final manage = await showSpeechModel(
          context,
          speech,
          allowManage: !widget.mini,
        );
        if (mounted && manage) {
          if (mobile) {
            await ref.read(mobileSpeechSettingsOpenerProvider)?.call(context);
          } else {
            ref
                .read(shellControllerProvider.notifier)
                .openSettings(SettingsSection.speech);
          }
        }
        return;
      }
    } finally {
      _checkingSpeech = false;
    }
    final take = speech.start();
    if (take == null) {
      showDwoToast(context, context.tr('另一个输入框正在听写'));
      return;
    }
    _fieldFocus.unfocus();
    setState(() {
      _take = take;
      _sendDictation = false;
    });
    final text = await take.result;
    if (!mounted || _take != take) return;
    setState(() => _take = null);
    if (!sameDraft()) return;
    if (!mobile && focused && !_sendDictation) _fieldFocus.requestFocus();
    if (take.cancelled) return;
    if (take.error != null || text.isEmpty) {
      final message = switch (take.error) {
        SpeechError.permission => '请在系统设置中允许 DwoAgent 使用麦克风。',
        SpeechError.noMicrophone => '未找到可用的麦克风，请连接麦克风或检查系统输入设备。',
        SpeechError.microphone => '无法使用麦克风，请检查设备是否被占用后重试。',
        SpeechError.recognition => '识别失败，请在设置中检查本地语音模型。',
        null => '未识别到语音，请再试一次。',
      };
      showDwoToast(context, context.tr(message), isError: take.error != null);
      return;
    }
    // A marker owns an attachment or command. Never drop one when replacing
    // selected text, even if the selection includes the entire draft.
    final at = selection.textInside(before).codeUnits.any(isInlineChipCode)
        ? TextSelection.collapsed(offset: selection.end)
        : selection;
    _insert(text, at: at);
    if (_sendDictation && ref.read(composerProvider).canSend && host != null) {
      _submit();
    }
  }

  /// 从回形针菜单插入 `/` 并聚焦弹出斜杠命令菜单。
  void _triggerSlashCommand() {
    _dismissedTriggerStart = null;
    final selection = _effectiveSelection();
    final current = _field.text;
    final start = selection.start;
    final needsSpace =
        start > 0 &&
        !_isWhitespaceCode(current.codeUnitAt(start - 1)) &&
        !isInlineChipCode(current.codeUnitAt(start - 1));
    _fieldFocus.requestFocus();
    _insert(needsSpace ? ' /' : '/', at: selection);
  }

  /// 点「添加文件」：记录当前光标位置 → 开系统对话框挑文件 / 文件夹 →
  /// 插回原光标处并自动带尾随空格，焦点紧跟在空格后继续打字。
  Future<void> _pickFiles() async {
    final target = _effectiveSelection();
    final markers = await ref.read(composerProvider.notifier).pickMarkers();
    if (!mounted) return;
    if (markers != null && markers.isNotEmpty) {
      _insertBlock(markers, at: target);
      return;
    }
    _fieldFocus.requestFocus();
  }

  /// 从资源管理器拖文件 / 文件夹松手在输入条上：在当前光标处插入文件块并自动带空格。
  void _handleDroppedPaths(List<String> paths) {
    final target = _effectiveSelection();
    final markers = ref.read(composerProvider.notifier).registerPaths(paths);
    if (markers == null || markers.isEmpty) return;
    _insertBlock(markers, at: target);
  }

  /// 键盘上下选：选中行滚出可视区就把列表带一下（直接跳，不带动画）。
  ///
  /// 内置命令和技能行高度不同（技能多一行说明），所以不按固定行高算，
  /// 直接让那一行自己露出来。
  void _revealCommand({required bool up}) {
    if (_entries.isEmpty) return;
    final key = _commandRowKeys[_entries[_commandIndex].id];
    final target = key?.currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      duration: Duration.zero,
      alignmentPolicy: up
          ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
          : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
  }

  /// 浮层本体：定宽卡片，支持一级 `/` 菜单与 `/file`、`/session`、`/skill`
  /// 三个二级搜索视图之间原地平滑切换。
  ///
  /// 外面这层 `Positioned` 是**必须的**：Overlay 的 theater 给不定位的孩子
  /// 全屏紧约束，浮层会被撑成一整屏（位置、命中全乱）；只写 left/top 就能
  /// 拿到松约束 —— 真正贴哪儿由 follower 说了算。
  Widget _buildCommandPopup(BuildContext overlayContext) {
    final dwo = overlayContext.dwo;
    final miniListHeight = widget.mini
        ? MediaQuery.sizeOf(overlayContext).height -
              (_commandLink.leaderSize?.height ??
                  DwoMetrics.shellComposerHeight) -
              40
        : DwoMetrics.shellComposerCommandListMaxHeight;
    final l10n = DwoL10n.of(overlayContext);
    final mode = _popupVisible ? _popupMode : _displayedMode;
    final entries = _popupVisible ? _entries : _displayedEntries;
    final subQuery = _popupVisible ? _popupSubQuery : _displayedSubQuery;
    final workspaceName = _popupVisible
        ? _popupWorkspaceName
        : _displayedWorkspaceName;
    if (mode == _SlashPopupMode.root && entries.isEmpty) {
      return const SizedBox.shrink();
    }
    final index = entries.isEmpty
        ? 0
        : math.min(_commandIndex, entries.length - 1);

    Widget header(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 2),
      child: Text(
        label,
        style: DwoText.badge.copyWith(color: dwo.textSecondary),
      ),
    );

    Widget subPickerHeader({
      required IconData icon,
      required String title,
      String? trailing,
    }) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
      child: Row(
        spacing: 6,
        children: [
          Icon(icon, size: 13, color: dwo.accent),
          Text(
            title,
            style: DwoText.badge.copyWith(
              color: dwo.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (trailing != null && trailing.isNotEmpty)
            Expanded(
              child: Text(
                '· $trailing',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.badge.copyWith(color: dwo.textSecondary),
              ),
            )
          else
            const Spacer(),
          Text(
            'Esc',
            style: DwoText.mono.copyWith(
              fontSize: 10.5,
              color: dwo.textSecondary,
            ),
          ),
        ],
      ),
    );

    Widget emptyHint(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      child: Text(
        text,
        style: DwoText.shellMenuDesc.copyWith(color: dwo.textSecondary),
      ),
    );

    Widget row(_SlashPopupEntry entry) {
      final rowIndex = entries.indexWhere(
        (candidate) => identical(candidate, entry),
      );
      final selected = rowIndex == index;
      final key = _commandRowKeys.putIfAbsent(
        entry.id,
        () => GlobalKey(debugLabel: 'slash-${entry.id}'),
      );
      void onHover() {
        if (_commandIndex != rowIndex) {
          setState(() => _commandIndex = rowIndex);
        }
      }

      void onPressed() => _activateEntry(entry, execute: false);

      return _SlashRow(
        key: key,
        kind: entry.kind,
        selected: selected,
        onHover: onHover,
        onPressed: onPressed,
        child: switch (entry.kind) {
          _SlashEntryKind.scope => _SlashCommandRow(
            kind: entry.kind,
            name: l10n.slashCommandName(entry.commandName!),
            hint: entry.description,
            icon: _scopeIcon(entry.scopeMode!),
            badge: entry.badge,
            selected: selected,
          ),
          _SlashEntryKind.builtin => _SlashCommandRow(
            kind: entry.kind,
            name: l10n.slashCommandName(entry.commandName!),
            hint: l10n.slashCommandDescription(
              entry.commandName!,
              entry.description,
            ),
            icon: _commandIcon(entry.commandName!),
            selected: selected,
          ),
          _SlashEntryKind.skill => _SlashCommandRow(
            kind: entry.kind,
            icon: FLucideIcons.box,
            name: entry.commandName!.substring(_skillNamePrefix.length),
            hint: l10n.slashCommandDescription(
              entry.commandName!,
              entry.description,
            ),
            selected: selected,
          ),
          _SlashEntryKind.file => _SlashFileRow(
            entry: entry.fileEntry!,
            selected: selected,
          ),
          _SlashEntryKind.session => _SlashSessionRow(
            session: entry.sessionRef!,
            selected: selected,
          ),
          _SlashEntryKind.browseFiles => _SlashCommandRow(
            kind: entry.kind,
            name: l10n.t('浏览系统文件…'),
            hint: '',
            icon: FLucideIcons.folderOpen,
            selected: selected,
          ),
        },
      );
    }

    Widget? stickyHeader;
    Widget? stickyFooter;
    final List<Widget> content;
    switch (mode) {
      case _SlashPopupMode.root:
        final scopes = entries
            .where((e) => e.kind == _SlashEntryKind.scope)
            .toList();
        final builtins = entries
            .where((e) => e.kind == _SlashEntryKind.builtin)
            .toList();
        final skills = entries
            .where((e) => e.kind == _SlashEntryKind.skill)
            .toList();
        final files = entries
            .where((e) => e.kind == _SlashEntryKind.file)
            .toList();
        final sessions = entries
            .where((e) => e.kind == _SlashEntryKind.session)
            .toList();
        content = <Widget>[];
        void addGroup(String title, List<_SlashPopupEntry> group) {
          if (group.isEmpty) return;
          if (content.isNotEmpty) content.add(const SizedBox(height: 6));
          content.add(header(title));
          for (final item in group) {
            content.add(row(item));
          }
        }
        addGroup(overlayContext.tr('命令'), builtins);
        addGroup(overlayContext.tr('引用'), scopes);
        addGroup(overlayContext.tr('文件'), files);
        addGroup(overlayContext.tr('技能'), skills);
        addGroup(overlayContext.tr('会话'), sessions);
      case _SlashPopupMode.file:
        final files = entries
            .where((e) => e.kind == _SlashEntryKind.file)
            .toList();
        final browse = entries
            .where((e) => e.kind == _SlashEntryKind.browseFiles)
            .toList();
        stickyHeader = subPickerHeader(
          icon: FLucideIcons.folderSearch,
          title: overlayContext.tr('文件'),
          trailing: workspaceName,
        );
        content = <Widget>[
          if (_fileSearchLoading && files.isEmpty)
            emptyHint(overlayContext.tr('搜索中…'))
          else if (files.isEmpty)
            emptyHint(
              !_fileSearchResult.supported
                  ? overlayContext.tr('当前 daemon 不支持工作区搜索')
                  : (workspaceName == null
                        ? overlayContext.tr('当前未选择工作目录')
                        : overlayContext.tr('没有匹配的文件或文件夹')),
            )
          else
            for (final item in files) row(item),
        ];
        if (browse.isNotEmpty) {
          stickyFooter = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Divider(height: 1, thickness: 1, color: dwo.borderSoft),
              ),
              for (final item in browse) row(item),
            ],
          );
        }
      case _SlashPopupMode.session:
        stickyHeader = subPickerHeader(
          icon: FLucideIcons.messageSquare,
          title: overlayContext.tr('会话'),
          trailing: subQuery.isEmpty ? null : subQuery,
        );
        content = <Widget>[
          if (entries.isEmpty)
            emptyHint(overlayContext.tr('没有匹配的会话'))
          else
            for (final item in entries) row(item),
        ];
      case _SlashPopupMode.skill:
        stickyHeader = subPickerHeader(
          icon: FLucideIcons.box,
          title: overlayContext.tr('技能'),
          trailing: subQuery.isEmpty ? null : subQuery,
        );
        content = <Widget>[
          if (entries.isEmpty)
            emptyHint(overlayContext.tr('没有匹配的技能'))
          else
            for (final item in entries) row(item),
        ];
    }

    return Positioned(
      left: 0,
      top: 0,
      child: CompositedTransformFollower(
        link: _commandLink,
        showWhenUnlinked: false,
        // 浮层的左下角贴输入条的左上角，再让出 [shellPopupGap] 的间距。
        targetAnchor: Alignment.topLeft,
        followerAnchor: Alignment.bottomLeft,
        offset: const Offset(0, -DwoMetrics.shellPopupGap),
        child: DwoPopupTransition(
          animation: _commandPopup.animation,
          slideOffset: const Offset(0, 6),
          child: GestureDetector(
            // 整张浮层吃掉点击：点在卡片空白处不该穿到下面的聊天内容上。
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: Container(
              width: math.max(
                240.0,
                math.min(
                  DwoMetrics.shellComposerCommandPanelWidth,
                  MediaQuery.sizeOf(overlayContext).width - 24,
                ),
              ),
              decoration: BoxDecoration(
                color: dwo.menu,
                borderRadius: BorderRadius.circular(
                  DwoMetrics.shellPopupRadius,
                ),
                border: Border.all(
                  color: dwo.menuBorder,
                  width: DwoMetrics.shellPopupBorderWidth,
                ),
                boxShadow: DwoMetrics.shellPopupShadow,
              ),
              child: Padding(
                padding: const EdgeInsets.all(
                  DwoMetrics.shellPopupGroupPadding,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ?stickyHeader,
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: math.max(
                          0,
                          math.min(
                                DwoMetrics.shellComposerCommandListMaxHeight,
                                miniListHeight,
                              ) -
                              (stickyHeader != null || stickyFooter != null
                                  ? 48
                                  : 0),
                        ),
                      ),
                      child: dwoScrollView(
                        controller: _commandScroll,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: content,
                        ),
                      ),
                    ),
                    ?stickyFooter,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  IconData _scopeIcon(_SlashPopupMode mode) => switch (mode) {
    _SlashPopupMode.file => FLucideIcons.folderSearch,
    _SlashPopupMode.session => FLucideIcons.messageSquare,
    _SlashPopupMode.skill => FLucideIcons.box,
    _SlashPopupMode.root => FLucideIcons.command,
  };

  IconData _commandIcon(String name) => switch (name) {
    'compact' => FLucideIcons.archive,
    'resume' => FLucideIcons.play,
    'btw' => FLucideIcons.messageCircleQuestionMark,
    'fork' => FLucideIcons.gitFork,
    'status' => FLucideIcons.gauge,
    'cancel' => FLucideIcons.circleStop,
    _ => FLucideIcons.command,
  };

  /// 光标所在的斜杠词：`/` 前面必须是开头、空白或行内块（文件/图片/技能/会话 chip），
  /// 避免网址 / 路径里的 `/` 误触；同时不跨行、也不跨过前面的行内块。
  ///
  /// 识别 `/file `、`/session `、`/skill ` 三个限定前缀，进入对应的二级搜索模式。
  _SlashTrigger? _slashTriggerAt(String text) {
    final selection = _field.selection;
    if (!selection.isValid || !selection.isCollapsed) return null;
    final cursor = selection.extentOffset;
    if (cursor < 0 || cursor > text.length) return null;
    for (var i = cursor - 1; i >= 0; i--) {
      final code = text.codeUnitAt(i);
      // 一个斜杠词不跨行，也不会跨过已经成形的附件/技能/会话块。
      if (code == 0x0A || code == 0x0D || isInlineChipCode(code)) return null;
      if (code != 0x2F) continue;
      if (i > 0) {
        final prev = text.codeUnitAt(i - 1);
        if (!_isWhitespaceCode(prev) && !isInlineChipCode(prev)) continue;
      }
      final query = text.substring(i + 1, cursor);
      final lower = query.toLowerCase();
      final (
        _SlashPopupMode mode,
        String subQuery,
      ) = lower.startsWith(_fileScopePrefix)
          ? (_SlashPopupMode.file, query.substring(_fileScopePrefix.length))
          : lower.startsWith(_sessionScopePrefix)
          ? (
              _SlashPopupMode.session,
              query.substring(_sessionScopePrefix.length),
            )
          : lower.startsWith(_skillScopePrefix)
          ? (_SlashPopupMode.skill, query.substring(_skillScopePrefix.length))
          : (_SlashPopupMode.root, query);
      return _SlashTrigger(
        start: i,
        end: cursor,
        query: query,
        mode: mode,
        subQuery: subQuery,
      );
    }
    return null;
  }

  static bool _isWhitespaceCode(int code) =>
      code == 0x20 ||
      code == 0x09 ||
      code == 0x0A ||
      code == 0x0D ||
      code == 0xA0 ||
      code == 0x3000;

  bool _shouldShowPopup(_SlashTrigger? trigger) {
    if (trigger == null) return false;
    return switch (trigger.mode) {
      _SlashPopupMode.root => _entries.isNotEmpty,
      _SlashPopupMode.file => true,
      _SlashPopupMode.session => true,
      _SlashPopupMode.skill =>
        _entries.isNotEmpty || !trigger.subQuery.contains(RegExp(r'\s')),
    };
  }

  List<_SlashPopupEntry> _buildPopupEntries({
    required _SlashTrigger trigger,
    required List<Map<String, Object?>> commands,
    required List<ComposerSessionRef> sessions,
    required DwoL10n l10n,
  }) {
    final skills = commands.where(_isSkillCommand).toList();
    final builtins =
        <Map<String, Object?>>[
          for (final c in commands)
            if (!_isSkillCommand(c) && c['name'] != 'btw') c,
          if (!widget.mini &&
              trigger.start == 0 &&
              _canRunImmediately('btw') &&
              ref.read(composerProvider.notifier).btwSource != null)
            const {
              'name': 'btw',
              'description':
                  'Ask a side question. Closing the tab discards the chat.',
            },
        ]..sort((a, b) {
          final ai = _builtinCommandOrder.indexOf('${a['name']}');
          final bi = _builtinCommandOrder.indexOf('${b['name']}');
          if (ai >= 0 && bi >= 0) return ai.compareTo(bi);
          if (ai >= 0) return -1;
          if (bi >= 0) return 1;
          return 0;
        });

    switch (trigger.mode) {
      case _SlashPopupMode.file:
        return [
          for (final entry in _fileSearchResult.entries)
            _SlashPopupEntry.file(entry),
          const _SlashPopupEntry.browseFiles(),
        ];
      case _SlashPopupMode.session:
        return [
          for (final session in _matchingSessions(sessions, trigger.subQuery))
            _SlashPopupEntry.session(session),
        ];
      case _SlashPopupMode.skill:
        return [
          for (final command in _matchingSkills(skills, trigger.subQuery, l10n))
            _SlashPopupEntry.skill(command),
        ];
      case _SlashPopupMode.root:
        if (trigger.subQuery.contains(RegExp(r'\s'))) {
          return const [];
        }
        final needle = trigger.subQuery.toLowerCase();
        final allScopes = <_SlashPopupEntry>[
          _SlashPopupEntry.scope(
            name: 'file',
            mode: _SlashPopupMode.file,
            description: l10n.t('搜索工作区文件或文件夹'),
          ),
          if (skills.isNotEmpty)
            _SlashPopupEntry.scope(
              name: 'skill',
              mode: _SlashPopupMode.skill,
              description: l10n.t('选择已安装技能'),
              badge: '${skills.length}',
            ),
          _SlashPopupEntry.scope(
            name: 'session',
            mode: _SlashPopupMode.session,
            description: l10n.t('提及另一个会话'),
            badge: sessions.isEmpty ? null : '${sessions.length}',
          ),
        ];
        final matchedScopes = [
          for (final scope in allScopes)
            if (needle.isEmpty ||
                _matchesKeys(needle, [
                  scope.commandName!,
                  l10n.slashCommandName(scope.commandName!),
                ]))
              scope,
        ];
        final matchedBuiltins = [
          for (final command in builtins)
            if (needle.isEmpty ||
                _matchesKeys(needle, [
                  '${command['name']}',
                  l10n.slashCommandName('${command['name']}'),
                ]))
              _SlashPopupEntry.builtin(command),
        ];
        if (needle.isEmpty) {
          return [...matchedBuiltins, ...matchedScopes];
        }
        // 非空查询时同时直达匹配文件、技能与会话；敲 `/file ` / `/skill ` / `/session `
        // 则限定到对应二级浮层。
        final matchedFiles = [
          for (final entry in _fileSearchResult.entries.take(8))
            _SlashPopupEntry.file(entry),
        ];
        final matchedSkills = [
          for (final command in _matchingSkills(skills, needle, l10n))
            _SlashPopupEntry.skill(command),
        ];
        final matchedSessions = [
          for (final session in _matchingSessions(sessions, needle).take(5))
            _SlashPopupEntry.session(session),
        ];
        return [
          ...matchedBuiltins,
          ...matchedScopes,
          ...matchedFiles,
          ...matchedSkills,
          ...matchedSessions,
        ];
    }
  }

  static bool _matchesKeys(String needle, List<String> keys) => keys.any((key) {
    final value = key.toLowerCase();
    return value.startsWith(needle) || value.contains(needle);
  });

  List<Map<String, Object?>> _matchingSkills(
    List<Map<String, Object?>> skills,
    String typed,
    DwoL10n l10n,
  ) {
    final needle = typed.trim().toLowerCase();
    if (needle.isEmpty) return skills;
    final prefix = <Map<String, Object?>>[];
    final contains = <Map<String, Object?>>[];
    for (final command in skills) {
      final name = '${command['name']}';
      final shortName = name.substring(_skillNamePrefix.length);
      final desc = l10n.slashCommandDescription(
        name,
        '${command['description'] ?? ''}',
      );
      final shortLower = shortName.toLowerCase();
      if (shortLower.startsWith(needle)) {
        prefix.add(command);
      } else if (shortLower.contains(needle) ||
          name.toLowerCase().contains(needle) ||
          l10n.slashCommandName(name).toLowerCase().contains(needle) ||
          desc.toLowerCase().contains(needle)) {
        contains.add(command);
      }
    }
    return [...prefix, ...contains];
  }

  List<ComposerSessionRef> _matchingSessions(
    List<ComposerSessionRef> sessions,
    String typed,
  ) {
    final needle = typed.trim().toLowerCase();
    if (needle.isEmpty) return sessions;
    final prefix = <ComposerSessionRef>[];
    final contains = <ComposerSessionRef>[];
    for (final session in sessions) {
      final titleLower = session.displayTitle.toLowerCase();
      final idLower = session.id.toLowerCase();
      final projectLower = (session.projectName ?? '').toLowerCase();
      final cwdLower = (session.cwd ?? '').toLowerCase();
      if (titleLower.startsWith(needle) || idLower.startsWith(needle)) {
        prefix.add(session);
      } else if (titleLower.contains(needle) ||
          idLower.contains(needle) ||
          projectLower.contains(needle) ||
          cwdLower.contains(needle)) {
        contains.add(session);
      }
    }
    return [...prefix, ...contains];
  }

  bool _canRunImmediately(String name) {
    final draft = ref.read(composerProvider);
    return _immediateCommands.contains(name) &&
        draft.edit == null &&
        draft.attachments.isEmpty &&
        !draft.sending;
  }

  void _submit() {
    unawaited(
      ref
          .read(composerProvider.notifier)
          .submit(
            confirmEditRewind: (turns) async {
              if (!mounted) return false;
              final choice = await showEditRewindDialog(
                context,
                laterTurnCount: turns,
              );
              return mounted && choice == EditRewindChoice.edit;
            },
          ),
    );
  }

  /// 激活当前选中的浮层项。
  void _activateEntry(_SlashPopupEntry entry, {required bool execute}) {
    final editorText = _field.text;
    final trigger = _slashTriggerAt(editorText);
    switch (entry.kind) {
      case _SlashEntryKind.scope:
        _enterScope(entry.scopeMode!, trigger);
      case _SlashEntryKind.builtin:
        final name = entry.commandName!;
        final logicalText = _field.expandDirectives(editorText);
        if (execute && logicalText.trim() == '/$name') {
          setState(() => _commandIndex = 0);
          _submit();
          return;
        }
        if (execute &&
            trigger != null &&
            editorText.substring(0, trigger.start).trim().isEmpty &&
            editorText.substring(trigger.end).trim().isEmpty &&
            _canRunImmediately(name)) {
          _runCommand(name);
          return;
        }
        _insertCommand(name, trigger);
      case _SlashEntryKind.skill:
        _insertCommand(entry.commandName!, trigger);
      case _SlashEntryKind.file:
        final marker = ref
            .read(composerProvider.notifier)
            .registerWorkspaceEntry(entry.fileEntry!);
        if (marker != null && marker.isNotEmpty) {
          _insertBlock(
            marker,
            replaceStart: trigger?.start,
            replaceEnd: trigger?.end,
          );
        } else if (trigger != null) {
          final next = editorText.replaceRange(trigger.start, trigger.end, '');
          _setFieldText(next, trigger.start);
          _fieldFocus.requestFocus();
        }
        setState(() => _commandIndex = 0);
      case _SlashEntryKind.session:
        final marker = _field.markerForSession(entry.sessionRef!);
        _insertBlock(
          marker,
          replaceStart: trigger?.start,
          replaceEnd: trigger?.end,
        );
        setState(() => _commandIndex = 0);
      case _SlashEntryKind.browseFiles:
        if (trigger != null) {
          final next = editorText.replaceRange(trigger.start, trigger.end, '');
          _setFieldText(next, trigger.start);
        }
        setState(() => _commandIndex = 0);
        unawaited(_pickFiles());
    }
  }

  /// 选中 `/file`、`/session`、`/skill` 限定项：替换为 `/<scope> ` 并停留在浮层里
  /// 直接切到对应的二级搜索视图。
  void _enterScope(_SlashPopupMode mode, _SlashTrigger? trigger) {
    final prefix = switch (mode) {
      _SlashPopupMode.file => '/$_fileScopePrefix',
      _SlashPopupMode.session => '/$_sessionScopePrefix',
      _SlashPopupMode.skill => '/$_skillScopePrefix',
      _SlashPopupMode.root => '/',
    };
    final current = _field.text;
    final selection = _effectiveSelection();
    final start = (trigger?.start ?? selection.start).clamp(0, current.length);
    final end = (trigger?.end ?? selection.end).clamp(start, current.length);
    final nextText = current.replaceRange(start, end, prefix);
    _dismissedTriggerStart = null;
    _setFieldText(nextText, start + prefix.length);
    _fieldFocus.requestFocus();
    setState(() => _commandIndex = 0);
  }

  /// 内置命令：回车即执行，不先写进输入框。
  void _runCommand(String name) {
    final text = '/$name';
    _setFieldText(text, text.length);
    setState(() => _commandIndex = 0);
    _submit();
  }

  /// 把光标所在的那个斜杠词替换成技能块（或 `/name`）并自动留出尾随空格，前后正文原样保留。
  void _insertCommand(String name, _SlashTrigger? trigger) {
    final value = _field.value;
    final start = trigger?.start ?? value.text.length;
    final end = trigger?.end ?? value.text.length;
    final token = name.startsWith(_skillNamePrefix)
        ? _field.markerForSkill(name.substring(_skillNamePrefix.length))
        : '/$name';
    _insertBlock(token, replaceStart: start, replaceEnd: end);
    setState(() => _commandIndex = 0);
  }

  void _setFieldText(String editorText, int cursor) {
    _field.syncAttachments(
      ref.read(composerProvider.notifier).slotAttachments,
      notify: false,
    );
    _field.value = TextEditingValue(
      text: editorText,
      selection: TextSelection.collapsed(offset: cursor),
    );
    ref
        .read(composerProvider.notifier)
        .setText(_field.expandDirectives(editorText));
  }

  /// 粘贴：剪贴板里有图片 / 文件就在光标处插占位块并自动补空格，没有才照常粘文本。
  Future<void> _paste() async {
    final target = _effectiveSelection();
    final markers = await ref.read(composerProvider.notifier).paste();
    if (!mounted || markers == '') return;
    if (markers != null) {
      _insertBlock(markers, at: target);
      return;
    }
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    _insert(text, at: target);
  }

  /// 在指定位置插入行内块（文件 chip、图片缩略图、技能 chip 或斜杠命令），并确保块后
  /// 自动带一个空格、光标停在空格之后，方便直接继续输入或再敲 `/` 调起斜杠菜单。
  void _insertBlock(
    String block, {
    TextSelection? at,
    int? replaceStart,
    int? replaceEnd,
  }) {
    final current = _field.text;
    final selection = _effectiveSelection(at);
    final start = (replaceStart ?? selection.start).clamp(0, current.length);
    final end = (replaceEnd ?? selection.end).clamp(start, current.length);
    final hasTrailingSpace =
        end < current.length && current.codeUnitAt(end) == 0x20;
    final inserted = hasTrailingSpace ? block : '$block ';
    final nextText = current.replaceRange(start, end, inserted);
    final nextCursor = hasTrailingSpace
        ? start + block.length + 1
        : start + inserted.length;
    _setFieldText(nextText, nextCursor);
    _fieldFocus.requestFocus();
  }

  /// 往光标处塞一段普通文本（换行、预测补全、纯文本粘贴回退都走这儿）。
  void _insert(String text, {TextSelection? at}) {
    final current = _field.text;
    final selection = _effectiveSelection(at);
    final start = selection.start.clamp(0, current.length);
    final end = selection.end.clamp(start, current.length);
    final nextText = current.replaceRange(start, end, text);
    _setFieldText(nextText, start + text.length);
  }
}

class _MiniModelPicker extends ConsumerWidget {
  const _MiniModelPicker();
  static const width = 84.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final model = ref.watch(activeModelDisplayNameProvider);
    return ShellPopupTrigger(
      popup: ShellPopup.model,
      semanticLabel: context.tr('模型'),
      builder: (context, state) {
        final color = state.open || state.hovered
            ? context.dwo.textPrimary
            : context.dwo.textSecondary;
        return Container(
          width: width,
          height: DwoMetrics.shellComposerActionSize,
          padding: const EdgeInsets.only(left: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            spacing: 3,
            children: [
              Flexible(
                child: Text(
                  model.isEmpty ? context.tr('模型') : model,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.shellMenuMeta.copyWith(color: color),
                ),
              ),
              Icon(
                state.open ? FLucideIcons.chevronDown : FLucideIcons.chevronUp,
                size: 13,
                color: color,
              ),
            ],
          ),
        );
      },
    );
  }
}
