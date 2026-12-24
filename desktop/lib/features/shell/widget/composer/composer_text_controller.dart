part of '../shell_composer.dart';

/// 把正文里那几个占位字符画成真的小缩略图 / 文件 chip。
///
/// `TextField` 的正文本来就是一串 `TextSpan`，`buildTextSpan` 往里塞 `WidgetSpan`
/// （真 widget）—— `RenderEditable` 是**按 placeholder 布局**的，光标、选中、折行都
/// 认这一格，所以这是「图片就在文本框里」唯一也是正确的那条路。
///
/// 中文输入法组字中（拼音还没上屏）那条下划线是默认实现画的，这儿自己切出组字范围
/// 加同样的下划线，别把它弄没了。
class _ComposerTextController extends TextEditingController {
  _ComposerTextController({this.onChipTap});

  final void Function(int markerIndex, bool after)? onChipTap;

  /// 槽位 → 附件。
  Map<int, ShellAttachment> _attachments = const {};

  /// 已知 skill 名（`skill codex-session` 的后一段，按长名字优先排）。
  List<String> _skills = const [];

  final Map<String, int> _slotBySkill = {};
  final Map<int, String> _skillBySlot = {};

  /// 已知可提及的会话（id → 元数据），用于渲染行内会话块与悬停卡。
  Map<String, ComposerSessionRef> _knownSessions = const {};
  final Map<String, int> _slotBySession = {};
  final Map<int, String> _sessionBySlot = {};

  String _ghostText = '';
  bool _repaintScheduled = false;

  void _scheduleRepaint() {
    if (_repaintScheduled) return;
    _repaintScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _repaintScheduled = false;
      if (hasListeners) notifyListeners();
    });
  }

  void syncAttachments(Map<int, ShellAttachment> next, {bool notify = true}) {
    var same = _attachments.length == next.length;
    if (same) {
      for (final entry in next.entries) {
        final prev = _attachments[entry.key];
        if (prev == null ||
            prev.id != entry.value.id ||
            prev.uploadState != entry.value.uploadState ||
            prev.uploadProgress != entry.value.uploadProgress ||
            prev.uploadError != entry.value.uploadError ||
            prev.remotePath != entry.value.remotePath) {
          same = false;
          break;
        }
      }
    }
    if (same) return;
    _attachments = Map.unmodifiable(next);
    if (notify) _scheduleRepaint();
  }

  void syncSkills(List<String> next) {
    var same = _skills.length == next.length;
    if (same) {
      for (var i = 0; i < next.length; i++) {
        if (_skills[i] != next[i]) {
          same = false;
          break;
        }
      }
    }
    if (same) return;
    _skills = List.unmodifiable(next);
    _scheduleRepaint();
  }

  void syncSessions(List<ComposerSessionRef> next, {bool notify = true}) {
    final map = <String, ComposerSessionRef>{
      for (final entry in _knownSessions.entries) entry.key: entry.value,
      for (final session in next) session.id: session,
    };
    var same = _knownSessions.length == map.length;
    if (same) {
      for (final entry in map.entries) {
        final prev = _knownSessions[entry.key];
        if (prev == null ||
            prev.title != entry.value.title ||
            prev.projectName != entry.value.projectName ||
            prev.cwd != entry.value.cwd ||
            prev.running != entry.value.running) {
          same = false;
          break;
        }
      }
    }
    if (same) return;
    _knownSessions = Map.unmodifiable(map);
    if (notify) _scheduleRepaint();
  }

  String markerForSkill(String skillName) {
    final existing = _slotBySkill[skillName];
    if (existing != null) return skillMarkerFor(existing);
    final slot = _slotBySkill.length;
    _slotBySkill[skillName] = slot;
    _skillBySlot[slot] = skillName;
    return skillMarkerFor(slot);
  }

  String markerForSession(ComposerSessionRef session) {
    _knownSessions = Map.unmodifiable({..._knownSessions, session.id: session});
    final existing = _slotBySession[session.id];
    if (existing != null) return sessionMarkerFor(existing);
    final slot = _slotBySession.length;
    _slotBySession[session.id] = slot;
    _sessionBySlot[slot] = session.id;
    return sessionMarkerFor(slot);
  }

  /// 把编辑器内部文本里的技能 / 会话单字符占位还原成 `/skill <name>`、`/session <id>`。
  String expandDirectives(String editorText) {
    if (_skillBySlot.isEmpty && _sessionBySlot.isEmpty) return editorText;
    final buffer = StringBuffer();
    for (var i = 0; i < editorText.length; i++) {
      final code = editorText.codeUnitAt(i);
      if (isSkillMarkerCode(code)) {
        final skill = _skillBySlot[slotOfSkillMarker(code)];
        if (skill != null) {
          buffer.write('$_skillTextPrefix$skill');
        }
        continue;
      }
      if (isSessionMarkerCode(code)) {
        final sessionId = _sessionBySlot[slotOfSessionMarker(code)];
        if (sessionId != null) {
          buffer.write('$_sessionTextPrefix$sessionId');
        }
        continue;
      }
      buffer.writeCharCode(code);
    }
    return buffer.toString();
  }

  /// 把完整写出的 `/skill <knownName>` 与 `/session <id>` 折成单字符占位，同步换算光标位置。
  ///
  /// [allowAtCursor] 为 false 时（用户正在键盘输入）：只有光标已经越过名称
  /// （比如敲下了空格）才折成 chip，避免输入一半时过早截断更长前缀。
  ({String text, int cursor}) collapseDirectives(
    String rawText, {
    required int cursor,
    required bool allowAtCursor,
  }) {
    final hasSkill = _skills.isNotEmpty && rawText.contains(_skillTextPrefix);
    final hasSession = rawText.contains(_sessionTextPrefix);
    if (!hasSkill && !hasSession) {
      return (text: rawText, cursor: cursor.clamp(0, rawText.length));
    }
    final buffer = StringBuffer();
    var nextCursor = cursor.clamp(0, rawText.length);
    var delta = 0;
    var i = 0;
    while (i < rawText.length) {
      if (hasSkill) {
        final skill = _skillMentionIn(rawText, i);
        if (skill != null) {
          final matchEnd = i + _skillTextPrefix.length + skill.length;
          final cursorTouching =
              !allowAtCursor && cursor >= i && cursor <= matchEnd;
          if (!cursorTouching) {
            final marker = markerForSkill(skill);
            buffer.write(marker);
            if (cursor >= matchEnd) {
              delta -= (matchEnd - i) - marker.length;
            } else if (cursor > i) {
              delta -= (cursor - i) - marker.length;
            }
            i = matchEnd;
            continue;
          }
        }
      }
      if (hasSession) {
        final session = _sessionMentionIn(
          rawText,
          i,
          allowSynthetic: allowAtCursor,
        );
        if (session != null) {
          final matchEnd = i + _sessionTextPrefix.length + session.id.length;
          final cursorTouching =
              !allowAtCursor && cursor >= i && cursor <= matchEnd;
          if (!cursorTouching) {
            final marker = markerForSession(session);
            buffer.write(marker);
            if (cursor >= matchEnd) {
              delta -= (matchEnd - i) - marker.length;
            } else if (cursor > i) {
              delta -= (cursor - i) - marker.length;
            }
            i = matchEnd;
            continue;
          }
        }
      }
      buffer.writeCharCode(rawText.codeUnitAt(i));
      i += 1;
    }
    nextCursor = (cursor + delta).clamp(0, buffer.length);
    return (text: buffer.toString(), cursor: nextCursor);
  }

  set ghostText(String value) {
    if (_ghostText == value) return;
    _ghostText = value;
    _scheduleRepaint();
  }

  Widget _wrapChip(int index, Widget child) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 1.5),
    child: Builder(
      builder: (chipContext) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapUp: onChipTap == null
            ? null
            : (details) {
                final renderBox = chipContext.findRenderObject() as RenderBox?;
                final width = renderBox != null && renderBox.hasSize
                    ? renderBox.size.width
                    : 24.0;
                onChipTap!(index, details.localPosition.dx >= width / 2);
              },
        child: child,
      ),
    ),
  );

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final spans = <InlineSpan>[];
    final composing = withComposing && value.composing.isValid
        ? value.composing
        : null;
    final composingStyle =
        style?.merge(const TextStyle(decoration: TextDecoration.underline)) ??
        const TextStyle(decoration: TextDecoration.underline);

    // 一段普通文本：跟组字范围交叠就切开，中间那段加下划线（默认实现就是这么画的）。
    void emit(int start, int end) {
      if (end <= start) return;
      if (composing == null ||
          end <= composing.start ||
          start >= composing.end) {
        spans.add(TextSpan(text: text.substring(start, end)));
        return;
      }
      final a = math.max(start, math.min(end, composing.start));
      final b = math.max(a, math.min(end, composing.end));
      spans.add(TextSpan(text: text.substring(start, a)));
      spans.add(TextSpan(style: composingStyle, text: text.substring(a, b)));
      spans.add(TextSpan(text: text.substring(b, end)));
    }

    var runStart = 0;
    var i = 0;
    while (i < text.length) {
      final code = text.codeUnitAt(i);
      if (isMarkerCode(code)) {
        emit(runStart, i);
        runStart = i + 1;
        final item = _attachments[slotOfMarker(code)];
        if (item != null) {
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _wrapChip(i, ComposerInlineAttachment(item: item)),
            ),
          );
        } else {
          // 未登记的私用区字符仍保留 1 个零宽字符占坑，绝不改变后续字符下标。
          spans.add(const TextSpan(text: '\u200B'));
        }
        i += 1;
        continue;
      }
      if (isSkillMarkerCode(code)) {
        emit(runStart, i);
        runStart = i + 1;
        final skill = _skillBySlot[slotOfSkillMarker(code)];
        if (skill != null) {
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _wrapChip(i, ComposerSkillChip(name: skill)),
            ),
          );
        } else {
          spans.add(const TextSpan(text: '\u200B'));
        }
        i += 1;
        continue;
      }
      if (isSessionMarkerCode(code)) {
        emit(runStart, i);
        runStart = i + 1;
        final sessionId = _sessionBySlot[slotOfSessionMarker(code)];
        if (sessionId != null) {
          final session =
              _knownSessions[sessionId] ??
              ComposerSessionRef(id: sessionId, title: sessionId);
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _wrapChip(i, ComposerSessionChip(session: session)),
            ),
          );
        } else {
          spans.add(const TextSpan(text: '\u200B'));
        }
        i += 1;
        continue;
      }
      i += 1;
    }
    emit(runStart, text.length);
    if (_ghostText.isNotEmpty) {
      spans.add(
        TextSpan(
          text: _ghostText,
          style: style?.copyWith(
            color: context.dwo.textSecondary.withValues(alpha: 0.55),
          ),
        ),
      );
    }
    return TextSpan(style: style, children: spans);
  }

  String? _skillMentionIn(String source, int index) {
    if (index > 0) {
      final prev = source.codeUnitAt(index - 1);
      if (!_isSpace(prev) && !isInlineChipCode(prev)) return null;
    }
    if (!source.startsWith(_skillTextPrefix, index)) return null;
    final nameStart = index + _skillTextPrefix.length;
    for (final name in _skills) {
      if (!source.startsWith(name, nameStart)) continue;
      final end = nameStart + name.length;
      if (end < source.length && _isSkillNameChar(source.codeUnitAt(end))) {
        continue;
      }
      return name;
    }
    return null;
  }

  ComposerSessionRef? _sessionMentionIn(
    String source,
    int index, {
    required bool allowSynthetic,
  }) {
    if (index > 0) {
      final prev = source.codeUnitAt(index - 1);
      if (!_isSpace(prev) && !isInlineChipCode(prev)) return null;
    }
    if (!source.startsWith(_sessionTextPrefix, index)) return null;
    final idStart = index + _sessionTextPrefix.length;
    var end = idStart;
    while (end < source.length && _isSkillNameChar(source.codeUnitAt(end))) {
      end += 1;
    }
    if (end == idStart) return null;
    final id = source.substring(idStart, end);
    final known = _knownSessions[id];
    if (known != null) return known;
    if (allowSynthetic && id.startsWith('session-') && id.length > 8) {
      return ComposerSessionRef(id: id, title: id);
    }
    return null;
  }

  static bool _isSpace(int code) =>
      code == 0x20 || code == 0x09 || code == 0x0a || code == 0x0d;

  /// skill 名里允许的字符（数字 / 小写 / 连字符 / 下划线）—— 拿来卡名字的右边界。
  static bool _isSkillNameChar(int code) =>
      (code >= 0x30 && code <= 0x39) ||
      (code >= 0x61 && code <= 0x7a) ||
      (code >= 0x41 && code <= 0x5a) ||
      code == 0x2d ||
      code == 0x5f;
}

/// 输入条外面那层：768 宽的条居中、底下留 [DwoMetrics.shellComposerWrapBottom]，
/// 两侧留 [DwoMetrics.shellComposerSideInset]。
///
/// 稿子 `Composer Wrap` 高 56 = 输入条 46 + 底下 10。空态和会话对话共用这一层
/// ——（设计稿两处的 `Composer` 完全同构）。
///
/// 两侧那圈留白是给窄窗的（窗口能缩到屏宽 1/3）：宽到放得下 768 时它不改变
/// 任何尺寸，窄了就把条收进来、不贴着窗口边。
class ShellComposerWrap extends StatelessWidget {
  const ShellComposerWrap({super.key, this.child = const ShellComposer()});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(
      bottom: DwoMetrics.shellComposerWrapBottom,
      left: DwoMetrics.shellComposerSideInset,
      right: DwoMetrics.shellComposerSideInset,
    ),
    child: Center(child: child),
  );
}

class _MobileComposerToolbar extends ConsumerWidget {
  const _MobileComposerToolbar();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final (policy, reasoning) = ref.watch(
      shellControllerProvider.select((s) => (s.policy, s.reasoning)),
    );
    final name = ref.watch(activeModelDisplayNameProvider);
    final canReason =
        ref.read(shellControllerProvider.notifier).fixtureMode ||
        ref.watch(activeReasoningOptionsProvider).isNotEmpty;
    Widget picker(
      String key,
      String label,
      MobilePolicySheetOpener? open, {
      IconData? icon,
      String? effort,
    }) {
      return InkWell(
        key: ValueKey(key),
        onTap: open == null ? null : () => open(context),
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5),
          child: SizedBox(
            height: 42,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                if (icon != null)
                  Icon(
                    icon,
                    size: 15,
                    color: shellPolicyColor(context, policy),
                  ),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.rowTitle.copyWith(
                      fontSize: 13,
                      color: dwo.textPrimary,
                    ),
                  ),
                ),
                if (effort != null && effort.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 72),
                    child: Text(
                      effort,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.bodySmall.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                Icon(
                  FLucideIcons.chevronUp,
                  size: 13,
                  color: dwo.textSecondary,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Material(
      type: MaterialType.transparency,
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 112),
            child: picker(
              'mobile-composer-policy',
              context.tr(policy.label),
              ref.watch(mobilePolicySheetOpenerProvider),
              icon: shellPolicyIcon(policy),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: picker(
                'mobile-chat-model-trigger',
                name.isEmpty ? context.tr('模型') : name,
                ref.watch(mobileModelSheetOpenerProvider),
                effort: canReason
                    ? DwoL10n.of(context).reasoningLabel(reasoning.name)
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
