import 'dart:convert';
import 'dart:typed_data';

import 'chunk_list.dart';
import 'git_diff.dart';
import 'terminal_text.dart';

final _messageText = Expando<String>('ACP text');
final _terminalText = Expando<String>('ACP terminal text');

// ACP v2 wire shapes: agent-client-protocol-schema 1.22.0, v2/client.rs,
// v2/tool_call.rs, v2/terminal.rs, v2/plan.rs.
Object? _freeze(Object? value) {
  if (value is Map) {
    return Map<String, Object?>.unmodifiable(
      value.map((key, item) => MapEntry(key.toString(), _freeze(item))),
    );
  }
  if (value is List) return List<Object?>.unmodifiable(value.map(_freeze));
  return value;
}

Map<String, Object?> _map(Object? value) =>
    value is Map ? value.cast<String, Object?>() : const {};
List<Object?> _list(Object? value) =>
    value is List ? value.cast<Object?>() : const [];
String? _string(Object? value) => value is String ? value : null;

class AcpMessage {
  final String id;
  final String role;
  final List<Object?> content;
  final Map<String, Object?> meta;
  final AcpTextDocument? thoughtDocument;
  final String? senderSessionId;
  final String? recipientSessionId;

  const AcpMessage(
    this.id,
    this.role,
    this.content,
    this.meta, {
    this.thoughtDocument,
    this.senderSessionId,
    this.recipientSessionId,
  });

  /// Model call this message belongs to inside its turn.
  ///
  /// Reasoning, answer and tool calls of one step share the number. The chat
  /// orders a turn by it instead of by arrival, so a thought snapshot that
  /// reaches the client after the answer still renders above it.
  int? get step {
    final value = _map(meta['dwo'])['stepId'];
    return value is num ? value.toInt() : null;
  }

  /// Step a steering prompt slides in front of.
  int? get beforeStep {
    final value = _map(meta['dwo'])['beforeStep'];
    return value is num ? value.toInt() : null;
  }

  String get text => _messageText[this] ??=
      thoughtDocument?.text ??
      content
          .map(_map)
          .where((block) => block['type'] == 'text')
          .map((block) => _string(block['text']) ?? '')
          .join();
}

String _contentText(Object? value) {
  final items = value is List ? value : [value];
  return items
      .map(_map)
      .where((block) => block['type'] == 'text')
      .map((block) => _string(block['text']) ?? '')
      .join();
}

/// A daemon system event (status, compaction, retry, failure, ...).
///
/// These are deliberately not [AcpMessage]s: they belong in the transcript
/// timeline for ordering and replay, but must never become assistant prose.
class AcpSystemEvent {
  const AcpSystemEvent({
    required this.id,
    required this.category,
    required this.level,
    this.turnId,
    this.step,
    this.data = const {},
    this.text,
  });

  final String id;
  final String category;
  final String level;
  final String? turnId;
  final int? step;
  final Map<String, Object?> data;

  /// Legacy display fallback from ACP. Dwo renders categories locally.
  final String? text;
}

class AcpFileChange {
  final String path;
  final String? oldPath;
  final String operation;
  final String? patch;
  final String? status;
  final Map<String, Object?> raw;

  const AcpFileChange(
    this.path,
    this.oldPath,
    this.operation,
    this.patch,
    this.status,
    this.raw,
  );
}

class AcpToolCall {
  final String id;
  final Map<String, Object?> fields;
  final List<Object?> content;
  final List<AcpFileChange> files;
  const AcpToolCall(this.id, this.fields, this.content, this.files);

  /// Step whose answer requested this call. Tools run after that step, so they
  /// sort behind its prose instead of after whatever arrived later.
  int? get step {
    final value = _map(_map(fields['_meta'])['dwo'])['stepId'];
    return value is num ? value.toInt() : null;
  }

  String? get name => _string(fields['name']) ?? _string(fields['title']);
  String? get title => _string(fields['title']) ?? _string(fields['name']);
  String? get status => _string(fields['status']);
  String? get kind => _string(fields['kind']);

  /// Referenced session IDs attached via `ToolCallContent::Session`.
  Set<String> get referencedSessionIds => {
    for (final raw in content)
      if (_map(raw)['type'] == 'session')
        ?_nonEmptyString(_map(raw)['sessionId']),
  };
}

// A terminal owns at most 64 KiB of packed, immutable bytes. Build only the
// retained suffix so streaming never constructs a larger intermediate list.
Uint8List _mergeTerminalBytes(List<int> previous, Uint8List bytes, int offset) {
  const limit = 64 * 1024;
  final end = offset + bytes.length > previous.length
      ? offset + bytes.length
      : previous.length;
  final start = end > limit ? end - limit : 0;
  final merged = Uint8List(end - start);
  if (start < previous.length) {
    merged.setRange(0, previous.length - start, previous, start);
  }
  final chunkStart = offset > start ? offset : start;
  if (chunkStart < offset + bytes.length) {
    merged.setRange(
      chunkStart - start,
      offset + bytes.length - start,
      bytes,
      chunkStart - offset,
    );
  }
  return merged.asUnmodifiableView();
}

class AcpTerminal {
  final String id;
  final Map<String, Object?> fields;
  final List<int> output;
  const AcpTerminal(this.id, this.fields, this.output);

  // Decode/replay only when output is opened. Immutable snapshots can share the
  // cached result across rebuilds without changing the wire bytes or offsets.
  String get text => _terminalText[this] ??= renderTerminalText(
    utf8.decode(output, allowMalformed: true),
  );
  String? get command => _string(fields['command']);
  String? get summary =>
      _nonEmptyString(fields['summary']) ??
      _nonEmptyString(fields['title']) ??
      _nonEmptyString(_map(_map(fields['_meta'])['dwo'])['summary']);
  Map<String, Object?>? get exitStatus =>
      fields['exitStatus'] == null ? null : _map(fields['exitStatus']);
  bool get isDetachedBackground =>
      fields['detachedBackground'] == true && exitStatus == null;
}

/// 一条终端命令是否仍在运行：视图里得有这条终端、没有退出状态，且发起它的
/// 那次调用还没结束（或当时的快照就写着 running）。
bool terminalRunRunning(
  AcpTerminal? terminal, {
  required String? toolStatus,
  required Map<String, Object?> output,
}) =>
    terminal != null &&
    terminal.exitStatus == null &&
    (toolStatus == 'in_progress' || output['status'] == 'running');

/// 一条工具调用挂在哪些终端上：content 里的 terminal 块 + 原始输出里的 id。
Set<String> toolTerminalIds(AcpToolCall tool) {
  final ids = <String>{};
  for (final content in tool.content) {
    final id = _nonEmptyString(_map(content)['terminalId']);
    if (id != null) ids.add(id);
  }
  final rawOutput = _map(tool.fields['rawOutput']);
  final outputId =
      _nonEmptyString(rawOutput['task_id']) ??
      _nonEmptyString(rawOutput['terminal_id']);
  if (outputId != null) ids.add(outputId);
  return ids;
}

class AcpPermission {
  final Object id;
  final String sessionId;
  final Map<String, Object?> params;
  const AcpPermission(this.id, this.sessionId, this.params);

  factory AcpPermission.fromWire(
    Object id,
    String sessionId,
    Map<String, Object?> params,
  ) => AcpPermission(id, sessionId, _map(_freeze(params)));

  List<Object?> get options => _list(params['options']);
  String get title => _string(params['title']) ?? '';
}

/// 问卷里的一个问题：题干 + 可选项（没有选项就是纯自由文本）。
class QuestionnaireField {
  const QuestionnaireField(this.question, this.options, this.multiple);

  final String question;
  final List<String> options;

  /// 多选：用户可以勾选多个选项（由模型在提问时指定）。
  final bool multiple;
}

/// 一张待回答的问卷（daemon 以 `elicitation/create` 的自定义模式
/// `_dwo_questionnaire` 发来）。[id] 是那次 JSON-RPC 请求的 id，回答原样带回。
class AcpQuestionnaire {
  final Object id;
  final String sessionId;
  final Map<String, Object?> params;
  const AcpQuestionnaire(this.id, this.sessionId, this.params);

  factory AcpQuestionnaire.fromWire(
    Object id,
    String sessionId,
    Map<String, Object?> params,
  ) => AcpQuestionnaire(id, sessionId, _map(_freeze(params)));

  String? get questionnaireId => _string(params['questionnaireId']);

  List<QuestionnaireField> get fields => [
    for (final raw in _list(params['questions']))
      QuestionnaireField(
        _string(_map(raw)['question']) ?? '',
        _list(_map(raw)['options']).whereType<String>().toList(),
        _map(raw)['multiple'] == true,
      ),
  ];
}

/// One first appearance in the transcript; [key] indexes messages, tools or
/// system events.
/// [id] is the original ACP messageId or toolCallId, not a synthesized key.
class AcpTimelineEntry {
  final String kind;
  final String id;
  final String key;
  final String? preview;

  const AcpTimelineEntry(this.kind, this.id, this.key, {this.preview});
}

/// An immutable snapshot. Maps, lists and raw JSON within it are frozen.
class AcpSessionView {
  final String sessionId;
  final String? state;
  final String? activeTurnId;
  final String? stopReason;
  final Map<String, AcpMessage> messages;
  final Map<String, AcpToolCall> tools;
  final Map<String, AcpSystemEvent> systemEvents;
  final List<AcpTimelineEntry> timeline;
  final Map<String, AcpTerminal> terminals;
  final Map<String, Map<String, Object?>> subagents;
  final Map<String, Object?>? plan;
  final List<Object?> commands;
  final Map<Object, AcpPermission> permissions;
  final Map<Object, AcpQuestionnaire> questionnaires;
  final Map<String, Object?> info;
  final Map<String, Object?>? usage;
  final String? activeThoughtKey;
  final String? activeMessageKey;

  bool get isRunning =>
      state == 'running' || state == 'requires_action' || state == 'compacting';

  // Manual compaction has its own phase. Automatic compaction happens inside
  // a running turn, and is represented by a notification updated in place.
  bool get isCompacting {
    if (state == 'compacting') return true;
    if (state == 'idle') return false;
    for (final entry in timeline.reversed) {
      if (entry.kind != 'system') continue;
      final category = systemEvents[entry.key]?.category;
      if (category != null && category.startsWith('compaction_')) {
        return category == 'compaction_started';
      }
    }
    return false;
  }

  const AcpSessionView({
    required this.sessionId,
    this.state,
    this.activeTurnId,
    this.stopReason,
    this.messages = const {},
    this.tools = const {},
    this.systemEvents = const {},
    this.timeline = const [],
    this.terminals = const {},
    this.subagents = const {},
    this.plan,
    this.commands = const [],
    this.permissions = const {},
    this.questionnaires = const {},
    this.info = const {},
    this.usage,
    this.activeThoughtKey,
    this.activeMessageKey,
  });

  AcpSessionView copy({
    String? state,
    String? activeTurnId,
    String? stopReason,
    Map<String, AcpMessage>? messages,
    Map<String, AcpToolCall>? tools,
    Map<String, AcpSystemEvent>? systemEvents,
    List<AcpTimelineEntry>? timeline,
    Map<String, AcpTerminal>? terminals,
    Map<String, Map<String, Object?>>? subagents,
    Map<String, Object?>? plan,
    bool clearPlan = false,
    List<Object?>? commands,
    Map<Object, AcpPermission>? permissions,
    Map<Object, AcpQuestionnaire>? questionnaires,
    Map<String, Object?>? info,
    Map<String, Object?>? usage,
    String? activeThoughtKey,
    bool clearThought = false,
    String? activeMessageKey,
    bool clearActiveMessage = false,
  }) => AcpSessionView(
    sessionId: sessionId,
    state: state ?? this.state,
    activeTurnId: activeTurnId ?? this.activeTurnId,
    stopReason: stopReason ?? this.stopReason,
    messages: messages ?? this.messages,
    tools: tools ?? this.tools,
    systemEvents: systemEvents ?? this.systemEvents,
    timeline: timeline ?? this.timeline,
    terminals: terminals ?? this.terminals,
    subagents: subagents ?? this.subagents,
    plan: clearPlan ? null : plan ?? this.plan,
    commands: commands ?? this.commands,
    permissions: permissions ?? this.permissions,
    questionnaires: questionnaires ?? this.questionnaires,
    info: info ?? this.info,
    usage: usage ?? this.usage,
    activeThoughtKey: clearThought
        ? null
        : activeThoughtKey ?? this.activeThoughtKey,
    activeMessageKey: clearActiveMessage
        ? null
        : activeMessageKey ?? this.activeMessageKey,
  );
}

/// Own one reducer per ACP connection; session IDs are scoped to that connection.
class AcpReducer {
  final Map<String, AcpSessionView> _sessions = {};

  Map<String, AcpSessionView> get current => Map.unmodifiable(_sessions);
  AcpSessionView session(String id) =>
      _sessions[id] ?? AcpSessionView(sessionId: id);

  void seed(String id, AcpSessionView view) {
    _sessions[id] = view;
  }

  void clear(String id) => _sessions.remove(id);

  void clearAll() => _sessions.clear();

  AcpSessionView apply(String id, Map<String, Object?> wire) {
    final update = _map(_freeze(wire));
    var view = session(id);
    final timelineLength = view.timeline.length;
    final type = update['sessionUpdate'];
    // End the current preview on the explicit thought snapshot, or as soon
    // as the assistant switches to an answer/tool. Session idle is a fallback,
    // not the boundary of an individual thinking step.
    if (type == 'agent_thought' ||
        type == 'agent_message' ||
        type == 'agent_message_chunk' ||
        type == 'session_message' ||
        type == 'session_message_chunk' ||
        type == 'compaction_update' ||
        type == 'notice' ||
        type == '_dwo_system_notification' ||
        type == 'tool_call_update' ||
        type == 'tool_call_content_chunk' ||
        (type == 'state_update' && update['state'] != 'running')) {
      view = view.copy(clearThought: true);
    }
    if (type == 'agent_thought' ||
        type == 'agent_thought_chunk' ||
        type == 'agent_message' ||
        type == 'session_message' ||
        type == 'session_message_chunk' ||
        type == 'compaction_update' ||
        type == 'notice' ||
        type == '_dwo_system_notification' ||
        type == 'tool_call_update' ||
        type == 'tool_call_content_chunk' ||
        (type == 'state_update' && update['state'] != 'running')) {
      view = view.copy(clearActiveMessage: true);
    }
    if (type == 'compaction_update') {
      view = _applyCompaction(view, update);
    } else if (type == 'notice') {
      view = _applyNotice(view, update);
    } else if (type == 'subagent_update') {
      view = _applySubagent(view, update);
    } else if (type == '_dwo_system_notification') {
      view = _applySystemEvent(view, update);
    } else if (type == 'agent_message' &&
        _isSystemNotification(update['_meta'])) {
      // Compatibility with older daemons that wrapped a notification in an
      // ACP agent message. Migrate it at the reducer boundary so replay and
      // live delivery share the same model.
      final messageId = _string(update['messageId']);
      final meta = _map(update['_meta']);
      final dwo = _map(meta['dwo']);
      if (messageId != null) {
        final message = AcpMessage(
          messageId,
          'agent_message',
          _list(update['content']),
          meta,
        );
        view = _applySystemEvent(view, {
          'messageId': messageId,
          'category': dwo['category'] ?? 'notification',
          'level': dwo['level'] ?? 'info',
          'stepId': dwo['stepId'],
          'data': dwo['data'] ?? const <String, Object?>{},
          'turnId': dwo['turnId'] ?? view.activeTurnId,
          'text': message.text,
        });
      }
    } else if (type == 'state_update') {
      final state = _string(update['state']);
      if (state != null) {
        view = view.copy(
          state: state,
          activeTurnId: _string(_map(_map(update['_meta'])['dwo'])['turnId']),
          stopReason: state == 'idle' ? _string(update['stopReason']) : '',
          permissions: state == 'requires_action' ? null : const {},
        );
      }
    } else if (type == 'plan_update') {
      // ACP items replaces the entire plan, including an empty entries list.
      view = view.copy(plan: _map(update['plan']));
    } else if (type == 'plan_removed') {
      final removedId = _string(update['planId']);
      final currentId = _string(view.plan?['planId']);
      if (view.plan != null &&
          (removedId == null || currentId == null || currentId == removedId)) {
        view = view.copy(clearPlan: true);
      }
    } else if (type == 'available_commands_update') {
      view = view.copy(commands: _list(update['availableCommands']));
    } else if (type == 'session_info_update') {
      final info = Map<String, Object?>.of(view.info)..addAll(update);
      info.remove('sessionUpdate');
      view = view.copy(info: Map.unmodifiable(info));
    } else if (type == 'usage_update') {
      view = view.copy(usage: update);
    } else if (type == 'user_message' ||
        type == 'session_message' ||
        type == 'agent_message' ||
        type == 'agent_thought' ||
        type == 'user_message_chunk' ||
        type == 'session_message_chunk' ||
        type == 'agent_message_chunk' ||
        type == 'agent_thought_chunk') {
      final idValue = _string(update['messageId']);
      if (idValue != null) {
        final role = (type as String).replaceAll('_chunk', '');
        final existing = view.messages.entries.where(
          (entry) => entry.value.id == idValue && entry.value.role == role,
        );
        final key = existing.isNotEmpty
            ? existing.first.key
            : view.messages.containsKey(idValue)
            ? '$role:$idValue'
            : idValue;
        final previous = view.messages[key];
        final content = type.endsWith('_chunk')
            ? update['content'] == null
                  ? previous?.content ?? const <Object?>[]
                  : ChunkList.append<Object?>(
                      previous?.content ?? const [],
                      update['content'],
                    )
            : update.containsKey('content')
            ? _list(update['content'])
            : (previous?.content ?? const <Object?>[]);
        var meta = _mergeMessageMeta(
          previous?.meta,
          update,
          chunk: type.endsWith('_chunk'),
        );
        final dwo = _map(meta['dwo']);
        final isPromptLike =
            role == 'user_message' || role == 'session_message';
        final turnId =
            _string(dwo['turnId']) ??
            (isPromptLike ? idValue : view.activeTurnId);
        if (turnId != null) {
          meta = Map<String, Object?>.unmodifiable({
            ...meta,
            'dwo': Map<String, Object?>.unmodifiable({
              ...dwo,
              'turnId': turnId,
            }),
          });
          if (isPromptLike) view = view.copy(activeTurnId: turnId);
        }
        final senderSessionId =
            !type.endsWith('_chunk') && update.containsKey('senderSessionId')
            ? _string(update['senderSessionId'])
            : previous?.senderSessionId;
        final recipientSessionId =
            !type.endsWith('_chunk') && update.containsKey('recipientSessionId')
            ? _string(update['recipientSessionId'])
            : previous?.recipientSessionId;
        AcpTextDocument? thoughtDocument;
        if (role == 'agent_thought') {
          if (type.endsWith('_chunk')) {
            final previousDocument =
                previous?.thoughtDocument ??
                (previous == null
                    ? AcpTextDocument.empty
                    : AcpTextDocument.fromText(_contentText(previous.content)));
            thoughtDocument = update['content'] == null
                ? previousDocument
                : previousDocument.append(_contentText(update['content']));
          } else {
            thoughtDocument = AcpTextDocument.fromText(_contentText(content));
          }
        }
        final message = AcpMessage(
          idValue,
          role,
          // Thought text lives in the paged document. Keeping the original
          // per-token maps as well would retain a second full copy of long
          // reasoning streams; thought messages carry no attachment payloads.
          thoughtDocument == null ? content : const <Object?>[],
          meta,
          thoughtDocument: thoughtDocument,
          senderSessionId: senderSessionId,
          recipientSessionId: recipientSessionId,
        );
        // Text is joined lazily for a rendered snapshot. Per-chunk string
        // concatenation copied the entire thought on every incoming token.
        final messages = Map<String, AcpMessage>.of(view.messages)
          ..[key] = message;
        view = view.copy(
          activeThoughtKey: type == 'agent_thought_chunk' ? key : null,
          activeMessageKey: type == 'agent_message_chunk' ? key : null,
          messages: Map.unmodifiable(messages),
          timeline: previous == null
              ? List.unmodifiable([
                  ...view.timeline,
                  AcpTimelineEntry('message', idValue, key),
                ])
              : null,
        );
      }
    } else if (type == 'tool_call_update' ||
        type == 'tool_call_content_chunk') {
      final toolId = _string(update['toolCallId']);
      if (toolId != null) {
        final previous = view.tools[toolId];
        final fields = Map<String, Object?>.of(previous?.fields ?? const {});
        final content = type == 'tool_call_content_chunk'
            ? List<Object?>.unmodifiable([
                ...?previous?.content,
                if (update['content'] != null) update['content'],
              ])
            : update.containsKey('content')
            ? _list(update['content'])
            : (previous?.content ?? const <Object?>[]);
        if (type == 'tool_call_update') {
          final previousMeta = _map(previous?.fields['_meta']);
          final nextMeta = _map(update['_meta']);
          fields.addAll(update);
          fields.remove('content');
          fields.remove('sessionUpdate');
          // A later status/result frame refreshes `_meta.dwo.stepId` but must
          // not erase extension metadata (for example a session activity) that
          // arrived on an earlier frame for the same tool call.
          if (update.containsKey('_meta')) {
            final merged = <String, Object?>{...previousMeta, ...nextMeta};
            final previousDwo = _map(previousMeta['dwo']);
            final nextDwo = _map(nextMeta['dwo']);
            if (previousDwo.isNotEmpty || nextDwo.isNotEmpty) {
              merged['dwo'] = Map<String, Object?>.unmodifiable({
                ...previousDwo,
                ...nextDwo,
              });
            }
            fields['_meta'] = Map.unmodifiable(merged);
          }
          // A frame that carries its own `_meta` (step id) keeps it; only
          // bare updates fall back to the turn currently running.
          if (previous == null &&
              !fields.containsKey('_meta') &&
              view.activeTurnId != null) {
            fields['_meta'] = {
              'dwo': {'turnId': view.activeTurnId},
            };
          }
        }
        final files = <AcpFileChange>[];
        for (final item in content) {
          final diff = _map(item);
          if (diff['type'] != 'diff') continue;
          final patch = _string(_map(diff['patch'])['text']);
          final changes = _list(diff['changes']);
          for (var i = 0; i < changes.length; i++) {
            final change = _map(changes[i]);
            final path = _string(change['path']);
            if (path == null) continue;
            files.add(
              AcpFileChange(
                path,
                _string(change['oldPath']),
                _string(change['operation']) ?? 'modify',
                patch == null ? null : patchForFile(patch, path),
                _string(change['status']),
                change,
              ),
            );
          }
        }
        final updatedTool = AcpToolCall(
          toolId,
          Map.unmodifiable(fields),
          content,
          List.unmodifiable(files),
        );
        final tools = Map<String, AcpToolCall>.of(view.tools)
          ..[toolId] = updatedTool;
        Map<String, AcpTerminal>? detachedTerminals;
        final toolName = updatedTool.name ?? updatedTool.title;
        if (toolName == 'run_task' &&
            fields['status'] == 'completed' &&
            _map(fields['rawOutput'])['status'] == 'running') {
          final rawInput = _map(fields['rawInput']);
          final rawOutput = _map(fields['rawOutput']);
          final fallbackSummary =
              _nonEmptyString(rawInput['description']) ??
              _nonEmptyString(rawInput['summary']) ??
              _nonEmptyString(rawOutput['summary']);
          final fallbackCmd = _nonEmptyString(rawInput['command']);
          for (final termId in toolTerminalIds(updatedTool)) {
            final existing = (detachedTerminals ?? view.terminals)[termId];
            if (existing == null || existing.exitStatus != null) continue;
            final nextFields = Map<String, Object?>.of(existing.fields)
              ..['detachedBackground'] = true;
            if (existing.summary == null && fallbackSummary != null) {
              nextFields['summary'] = fallbackSummary;
            }
            if (existing.command == null && fallbackCmd != null) {
              nextFields['command'] = fallbackCmd;
            }
            (detachedTerminals ??= Map<String, AcpTerminal>.of(
              view.terminals,
            ))[termId] = AcpTerminal(
              termId,
              Map.unmodifiable(nextFields),
              existing.output,
            );
          }
        }
        Map<Object, AcpPermission>? permissions;
        if (fields['status'] == 'completed' || fields['status'] == 'failed') {
          permissions = Map<Object, AcpPermission>.of(view.permissions)
            ..removeWhere((_, request) {
              final subject = _map(request.params['subject']);
              return subject['toolCallId'] == toolId;
            });
        }
        final toolAlreadyInTimeline = view.timeline.any(
          (entry) => entry.kind == 'tool' && entry.id == toolId,
        );
        view = view.copy(
          tools: Map.unmodifiable(tools),
          terminals: detachedTerminals == null
              ? null
              : Map.unmodifiable(detachedTerminals),
          timeline: !toolAlreadyInTimeline
              ? List.unmodifiable([
                  ...view.timeline,
                  AcpTimelineEntry('tool', toolId, toolId),
                ])
              : null,
          permissions: permissions == null
              ? null
              : Map.unmodifiable(permissions),
        );
      }
    } else if (type == 'terminal_update' || type == 'terminal_output_chunk') {
      final terminalId = _nonEmptyString(update['terminalId']);
      if (terminalId != null) {
        final previous = view.terminals[terminalId];
        final fields = Map<String, Object?>.of(previous?.fields ?? const {});
        List<int> output = previous?.output ?? const [];
        if (type == 'terminal_update') {
          final previousMeta = _map(previous?.fields['_meta']);
          final nextMeta = _map(update['_meta']);
          final incomingSummary =
              _nonEmptyString(update['summary']) ??
              _nonEmptyString(update['title']) ??
              _nonEmptyString(_map(nextMeta['dwo'])['summary']);
          final previousSummary = previous?.summary;
          fields.addAll(update);
          fields.remove('sessionUpdate');
          if (update.containsKey('_meta')) {
            final merged = <String, Object?>{...previousMeta, ...nextMeta};
            final previousDwo = _map(previousMeta['dwo']);
            final nextDwo = _map(nextMeta['dwo']);
            if (previousDwo.isNotEmpty || nextDwo.isNotEmpty) {
              merged['dwo'] = Map<String, Object?>.unmodifiable({
                ...previousDwo,
                ...nextDwo,
              });
            }
            fields['_meta'] = Map.unmodifiable(merged);
          }
          final resolvedSummary = incomingSummary ?? previousSummary;
          if (resolvedSummary != null) {
            fields['summary'] = resolvedSummary;
          }
          if (fields['exitStatus'] != null) {
            fields.remove('detachedBackground');
          } else if (update.containsKey('output') ||
              view.tools.values.any(
                (tool) =>
                    (tool.name ?? tool.title) == 'run_task' &&
                    tool.status == 'completed' &&
                    _map(tool.fields['rawOutput'])['status'] == 'running' &&
                    toolTerminalIds(tool).contains(terminalId),
              )) {
            fields['detachedBackground'] = true;
          }
          if (update.containsKey('output')) {
            final rawOutput = _map(update['output']);
            final encoded = _string(rawOutput['data']);
            final bytes = encoded == null
                ? Uint8List(0)
                : base64Decode(encoded);
            output = _mergeTerminalBytes(const [], bytes, 0);
            // Keep output metadata without retaining a second, unbounded copy.
            fields['output'] = Map<String, Object?>.unmodifiable(
              Map<String, Object?>.of(rawOutput)..remove('data'),
            );
          }
        } else {
          final encoded = _string(update['data']);
          if (encoded != null) {
            final bytes = base64Decode(encoded);
            // An optional byte offset lets replayed/overlapping chunks be merged
            // without duplication. ACP chunks without offsets append in wire order.
            final offset = _map(update['_meta'])['offset'];
            if (offset is int && offset >= 0 && offset <= output.length) {
              output = _mergeTerminalBytes(output, bytes, offset);
            } else {
              output = _mergeTerminalBytes(output, bytes, output.length);
            }
          }
        }
        final terminals = Map<String, AcpTerminal>.of(view.terminals)
          ..[terminalId] = AcpTerminal(
            terminalId,
            Map.unmodifiable(fields),
            output,
          );
        view = view.copy(terminals: Map.unmodifiable(terminals));
      }
    }
    final timelineChanged = view.timeline.length != timelineLength;
    if (timelineChanged || type == 'state_update') {
      view = _retainRecentTurns(view);
      view = _retainTerminals(view);
    }
    _sessions[id] = view;
    return view;
  }

  AcpSessionView _applyCompaction(
    AcpSessionView view,
    Map<String, Object?> update,
  ) {
    final compactionId = _nonEmptyString(update['compactionId']);
    if (compactionId == null) return view;
    final previous = view.systemEvents[compactionId];
    final dwo = _map(_map(update['_meta'])['dwo']);
    final status = _string(update['status']);
    final (mappedCategory, mappedLevel) = switch (status) {
      'completed' => ('compaction_completed', 'success'),
      'failed' => ('compaction_failed', 'error'),
      'cancelled' => ('compaction_cancelled', 'warning'),
      'in_progress' => ('compaction_started', 'info'),
      _ => (
        previous?.category ?? 'compaction_started',
        previous?.level ?? 'info',
      ),
    };
    final category = _nonEmptyString(dwo['category']) ?? mappedCategory;
    final level = _nonEmptyString(dwo['level']) ?? mappedLevel;
    final nextData = <String, Object?>{
      ...?previous?.data,
      'compactionId': compactionId,
      ..._map(dwo['data']),
    };
    if (update.containsKey('summary')) {
      if (update['summary'] == null) {
        nextData.remove('summary');
      } else {
        final summary = _contentText(update['summary']);
        if (summary.isEmpty) {
          nextData.remove('summary');
        } else {
          nextData['summary'] = summary;
        }
      }
    }
    if (update.containsKey('error')) {
      final error = _nonEmptyString(update['error']);
      if (error == null) {
        nextData.remove('error');
      } else {
        nextData['error'] = error;
      }
    }
    final event = AcpSystemEvent(
      id: compactionId,
      category: category,
      level: level,
      turnId:
          _nonEmptyString(dwo['turnId']) ??
          previous?.turnId ??
          view.activeTurnId,
      step: dwo['stepId'] is num
          ? (dwo['stepId'] as num).toInt()
          : previous?.step,
      data: Map.unmodifiable(nextData),
      text:
          _nonEmptyString(dwo['text']) ??
          _nonEmptyString(nextData['error']) ??
          _nonEmptyString(nextData['summary']) ??
          previous?.text,
    );
    return view.copy(
      systemEvents: Map.unmodifiable({
        ...view.systemEvents,
        compactionId: event,
      }),
      timeline: previous == null
          ? List.unmodifiable([
              ...view.timeline,
              AcpTimelineEntry('system', compactionId, compactionId),
            ])
          : null,
    );
  }

  AcpSessionView _applyNotice(
    AcpSessionView view,
    Map<String, Object?> update,
  ) {
    final dwo = _map(_map(update['_meta'])['dwo']);
    final id =
        _nonEmptyString(dwo['messageId']) ?? 'notice:${view.timeline.length}';
    final severity = _nonEmptyString(update['severity']) ?? 'info';
    final category = _nonEmptyString(dwo['category']) ?? 'notice';
    final level = _nonEmptyString(dwo['level']) ?? severity;
    final title = _nonEmptyString(update['title']);
    final description = _nonEmptyString(update['description']);
    final text = _nonEmptyString(dwo['text']) ?? description ?? title;
    final data = <String, Object?>{
      'title': ?title,
      'description': ?description,
      ..._map(dwo['data']),
    };
    return _applySystemEvent(view, {
      'messageId': id,
      'category': category,
      'level': level,
      'turnId': _nonEmptyString(dwo['turnId']) ?? view.activeTurnId,
      'stepId': dwo['stepId'],
      'data': data,
      'text': text,
    });
  }

  AcpSessionView _applySubagent(
    AcpSessionView view,
    Map<String, Object?> update,
  ) {
    final subagentId = _nonEmptyString(update['sessionId']);
    if (subagentId == null) return view;
    final previous = view.subagents[subagentId];
    final next = Map<String, Object?>.of(previous ?? const {});
    for (final entry in update.entries) {
      if (entry.key == 'sessionUpdate') continue;
      if (entry.key == '_meta') {
        if (entry.value == null) {
          next.remove('_meta');
        } else {
          final merged = Map<String, Object?>.of(_map(previous?['_meta']));
          for (final metaEntry in _map(entry.value).entries) {
            if (metaEntry.value == null) {
              merged.remove(metaEntry.key);
            } else {
              merged[metaEntry.key] = metaEntry.value;
            }
          }
          next['_meta'] = Map.unmodifiable(merged);
        }
        continue;
      }
      if (entry.value == null) {
        next.remove(entry.key);
      } else {
        next[entry.key] = entry.value;
      }
    }
    final subagents = Map<String, Map<String, Object?>>.of(view.subagents)
      ..[subagentId] = Map.unmodifiable(next);
    return view.copy(subagents: Map.unmodifiable(subagents));
  }

  Map<String, Object?> _mergeMessageMeta(
    Map<String, Object?>? previous,
    Map<String, Object?> update, {
    required bool chunk,
  }) {
    if (!update.containsKey('_meta')) {
      return previous ?? const <String, Object?>{};
    }
    if (chunk) {
      return previous ?? _map(update['_meta']);
    }
    final raw = update['_meta'];
    if (raw == null) return const <String, Object?>{};
    final next = Map<String, Object?>.of(previous ?? const {});
    for (final entry in _map(raw).entries) {
      if (entry.value == null) {
        next.remove(entry.key);
      } else {
        next[entry.key] = entry.value;
      }
    }
    return Map.unmodifiable(next);
  }

  AcpSessionView _applySystemEvent(
    AcpSessionView view,
    Map<String, Object?> update,
  ) {
    final id = _string(update['messageId']);
    if (id == null || id.isEmpty) return view;
    final previous = view.systemEvents[id];
    final rawStep =
        update['stepId'] ?? _map(_map(update['_meta'])['dwo'])['stepId'];
    final event = AcpSystemEvent(
      id: id,
      category: _string(update['category']) ?? 'notification',
      level: _string(update['level']) ?? 'info',
      turnId: _string(update['turnId']) ?? previous?.turnId,
      step: rawStep is num ? rawStep.toInt() : previous?.step,
      data: Map.unmodifiable(_map(update['data'])),
      text: _string(update['text']) ?? previous?.text,
    );
    return view.copy(
      systemEvents: Map.unmodifiable({...view.systemEvents, id: event}),
      timeline: previous == null
          ? List.unmodifiable([
              ...view.timeline,
              AcpTimelineEntry('system', id, id),
            ])
          : null,
    );
  }

  AcpSessionView _retainRecentTurns(AcpSessionView view) {
    final starts = <int>[];
    final seen = <String>{};
    for (final (index, entry) in view.timeline.indexed) {
      final id = switch (entry.kind) {
        'system' => view.systemEvents[entry.key]?.turnId,
        'message' => _string(
          _map(_map(view.messages[entry.key]?.meta)['dwo'])['turnId'],
        ),
        'tool' => _string(
          _map(_map(view.tools[entry.id]?.fields['_meta'])['dwo'])['turnId'],
        ),
        _ => null,
      };
      if (id != null && seen.add(id)) starts.add(index);
    }
    if (starts.length <= 3) return view;
    final timeline = view.timeline.sublist(starts[starts.length - 3]);
    final messageKeys = {
      for (final entry in timeline)
        if (entry.kind == 'message') entry.key,
    };
    final toolIds = {
      for (final entry in timeline)
        if (entry.kind == 'tool') entry.id,
    };
    final systemIds = {
      for (final entry in timeline)
        if (entry.kind == 'system') entry.key,
    };
    return view.copy(
      timeline: List.unmodifiable(timeline),
      messages: Map.unmodifiable({
        for (final entry in view.messages.entries)
          if (messageKeys.contains(entry.key)) entry.key: entry.value,
      }),
      tools: Map.unmodifiable({
        for (final entry in view.tools.entries)
          if (toolIds.contains(entry.key)) entry.key: entry.value,
      }),
      systemEvents: Map.unmodifiable({
        for (final entry in view.systemEvents.entries)
          if (systemIds.contains(entry.key)) entry.key: entry.value,
      }),
    );
  }

  /// Terminal state is a child of the tool timeline: keep terminals referenced
  /// by tools inside the three-turn window, plus still-running detached
  /// background terminals (bounded to 64) until their exit arrives.
  AcpSessionView _retainTerminals(AcpSessionView view) {
    if (view.terminals.isEmpty) return view;
    final keep = <String>{};
    for (final tool in view.tools.values) {
      keep.addAll(toolTerminalIds(tool));
      final rawInput = _map(tool.fields['rawInput']);
      final inputId =
          _nonEmptyString(rawInput['task_id']) ??
          _nonEmptyString(rawInput['terminal_id']);
      if (inputId != null) keep.add(inputId);
    }
    final liveDetached = view.terminals.values
        .where((terminal) => terminal.isDetachedBackground)
        .map((terminal) => terminal.id)
        .toList();
    for (final id in liveDetached.skip(
      liveDetached.length > 64 ? liveDetached.length - 64 : 0,
    )) {
      keep.add(id);
    }
    final terminals = Map<String, AcpTerminal>.of(view.terminals)
      ..removeWhere((id, _) => !keep.contains(id));
    if (terminals.length == view.terminals.length) return view;
    return view.copy(terminals: Map.unmodifiable(terminals));
  }

  AcpSessionView addPermission(AcpPermission permission) {
    final view = session(permission.sessionId);
    final permissions = Map<Object, AcpPermission>.of(view.permissions)
      ..[permission.id] = permission;
    return _sessions[permission.sessionId] = view.copy(
      permissions: Map.unmodifiable(permissions),
    );
  }

  AcpSessionView removePermission(String id, Object requestId) {
    final view = session(id);
    final permissions = Map<Object, AcpPermission>.of(view.permissions)
      ..remove(requestId);
    return _sessions[id] = view.copy(
      permissions: Map.unmodifiable(permissions),
    );
  }

  AcpSessionView clearPermissions(String id) {
    final view = session(id);
    return _sessions[id] = view.copy(permissions: const {});
  }

  /// `/status` is a transient snapshot, not transcript history: drop every
  /// status notification so switching back to this session (or rebuilding the
  /// pane) cannot resurrect a strip the user already closed. Other
  /// notifications stay.
  AcpSessionView dismissStatuses(String id) {
    final view = session(id);
    final statusIds = {
      for (final entry in view.systemEvents.entries)
        if (entry.value.category == 'status') entry.key,
    };
    if (statusIds.isEmpty) return view;
    return _sessions[id] = view.copy(
      systemEvents: Map.unmodifiable({
        for (final entry in view.systemEvents.entries)
          if (!statusIds.contains(entry.key)) entry.key: entry.value,
      }),
      timeline: List.unmodifiable([
        for (final entry in view.timeline)
          if (!(entry.kind == 'system' && statusIds.contains(entry.key))) entry,
      ]),
    );
  }

  AcpSessionView addQuestionnaire(AcpQuestionnaire questionnaire) {
    final view = session(questionnaire.sessionId);
    final questionnaires = Map<Object, AcpQuestionnaire>.of(
      view.questionnaires,
    );
    if (questionnaire.questionnaireId case final qid?) {
      questionnaires.removeWhere(
        (_, existing) => existing.questionnaireId == qid,
      );
    }
    questionnaires[questionnaire.id] = questionnaire;
    return _sessions[questionnaire.sessionId] = view.copy(
      questionnaires: Map.unmodifiable(questionnaires),
    );
  }

  AcpSessionView removeQuestionnaire(String id, Object requestId) {
    final view = session(id);
    final questionnaires = Map<Object, AcpQuestionnaire>.of(view.questionnaires)
      ..remove(requestId);
    return _sessions[id] = view.copy(
      questionnaires: Map.unmodifiable(questionnaires),
    );
  }

  AcpSessionView clearQuestionnaires(String id) {
    final view = session(id);
    return _sessions[id] = view.copy(questionnaires: const {});
  }
}

String? _nonEmptyString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

bool _isSystemNotification(Object? meta) =>
    _map(_map(meta)['dwo'])['kind'] == 'system_notification';
