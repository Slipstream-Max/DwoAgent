import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dwo_rpc/dwo_rpc.dart';

import '../protocol/acp/acp_reducer.dart';
import 'daemon_connection.dart';

export '../protocol/acp/acp_reducer.dart';

Map<String, Object?> _asMap(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : const {};

List<Object?> _asList(Object? value) =>
    value is List ? List<Object?>.from(value) : const [];

String? _nonEmpty(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Apply the authoritative "resume accepted" state locally.
///
/// `session.resume` starts or resumes a turn, but the live `turn_started`
/// event can arrive as a historical replay; [applyNativeEvent] intentionally
/// ignores `running` updates for historical events. Without this local update
/// the composer keeps rendering "send" while the daemon is already running.
bool applyResumeState(
  AcpReducer reducer,
  String sessionId,
  Map<String, Object?> result,
) {
  final accepted = result['accepted'] == true;
  final status = _nonEmpty(result['status']);
  if (!accepted && status != 'already_running' && status != 'cancelling') {
    return false;
  }
  final turnId = _nonEmpty(result['turnId']);
  reducer.apply(sessionId, {
    'sessionUpdate': 'state_update',
    'state': 'running',
    '_meta': {
      'dwo': {'turnId': ?turnId},
    },
  });
  return true;
}

String? _toBase64(Object? value) {
  if (value is String) return value;
  if (value is List) {
    final bytes = Uint8List(value.length);
    var count = 0;
    for (final item in value) {
      if (item is int && item >= 0 && item <= 255) {
        bytes[count++] = item;
      }
    }
    if (count == 0) return null;
    return base64Encode(Uint8List.sublistView(bytes, 0, count));
  }
  return null;
}

String _mapToolStatus(Object? raw) => switch (raw) {
  'pending' => 'pending',
  'completed' => 'completed',
  'failed' || 'cancelled' || 'canceled' => 'failed',
  _ => 'in_progress',
};

String _toolKindForName(String? name) => switch (name) {
  'read_file' => 'read',
  'file_edit' => 'edit',
  'run_task' || 'manage_task' => 'execute',
  'todo' || 'todo.update' || 'todo.get' => 'think',
  _ => 'other',
};

/// Non-durable live events emitted by `SessionEventHub::publish_live` reuse the
/// latest durable watermark (`seq == last_durable_seq`). They must NOT be
/// dropped when `seq == _lastSeq[sessionId]`; only older watermarks (`seq < last`)
/// are stale.
const Set<String> _liveEventKinds = {
  'assistant_delta',
  'assistant_reasoning_delta',
  'notification',
  'tool_started',
  'tool_updated',
  'terminal_output',
  'permission_resolved',
  'plan_updated',
  'usage_changed',
  'config_changed',
  'title_changed',
  'workspace_changed',
  'closing',
};

bool _isLiveEventKind(Object? kind) =>
    kind is String && _liveEventKinds.contains(kind);

void _emitSubagentUpdate(
  AcpReducer reducer,
  String sessionId,
  String childSessionId, {
  String? title,
  String? status,
  String? error,
}) {
  if (childSessionId.isEmpty) return;
  Map<String, Object?>? state;
  switch (status) {
    case 'running':
      state = {'state': 'running'};
    case 'completed' || 'idle':
      state = {'state': 'idle', 'stopReason': 'end_turn'};
    case 'cancelled' || 'canceled':
      state = {'state': 'idle', 'stopReason': 'cancelled'};
    case 'failed' || 'error':
      state = {
        'state': 'idle',
        'stopReason': 'error',
        if (error != null && error.isNotEmpty) 'error': error,
      };
  }
  reducer.apply(sessionId, {
    'sessionUpdate': 'subagent_update',
    'sessionId': childSessionId,
    if (title != null && title.isNotEmpty) 'title': title,
    'state': ?state,
  });
}

String _mapRuntimePhase(Object? raw) => switch (raw) {
  'running' || 'cancelling' => 'running',
  'compacting' => 'compacting',
  'waiting_permission' => 'requires_action',
  'idle' || 'closing' => 'idle',
  _ => 'idle',
};

const List<Map<String, Object?>> _builtinSlashCommands = [
  {
    'type': 'command',
    'name': 'cancel',
    'description': 'Cancel the running turn',
  },
  {
    'type': 'command',
    'name': 'compact',
    'description': 'Compact session context',
  },
  {
    'type': 'command',
    'name': 'resume',
    'description': 'Continue the current session when idle',
  },
  {
    'type': 'command',
    'name': 'fork',
    'description': 'Fork the current session',
  },
  {
    'type': 'command',
    'name': 'status',
    'description': 'Show current session status',
  },
];

/// Applies a single native daemon `SessionEvent` or `ClientTranscriptEvent`
/// directly into [reducer]. Shared by both live streaming (`session.event`)
/// and historical / spine turn presentation so there is only ONE reduction path.
({bool completed, bool spineTruncated, int nextStep}) applyNativeEvent(
  AcpReducer reducer,
  String sessionId,
  Map<String, Object?> raw, {
  String? filterTurnId,
  bool historical = false,
  bool allowStatus = true,
  int fallbackStep = 0,
}) {
  final spineTruncated = historical && raw['spine_truncated'] == true;
  final payload = raw['payload'] is Map ? _asMap(raw['payload']) : raw;
  final payloadTurnId = _nonEmpty(payload['turn_id']);
  if (filterTurnId != null && payloadTurnId != filterTurnId) {
    return (
      completed: false,
      spineTruncated: spineTruncated,
      nextStep: fallbackStep,
    );
  }
  final turnId = filterTurnId ?? payloadTurnId;
  // Durable transcript and spine rows carry the daemon's time. Live envelopes
  // have only a sequence number. Never stamp old history with the replay time.
  final recordedAtMs =
      (raw['recorded_at_ms'] as num?)?.toInt() ??
      (historical ? null : DateTime.now().millisecondsSinceEpoch);
  int? firstSeen(AcpToolCall? previous) =>
      (_asMap(_asMap(previous?.fields['_meta'])['dwo'])['recordedAtMs'] as num?)
          ?.toInt() ??
      recordedAtMs;
  var completed = false;
  var nextStep = fallbackStep;

  void emitMessage(
    String role,
    String id,
    Object? content, {
    Object? source,
    Object? relay,
    int? stepId,
    int? beforeStep,
    bool? forkable,
    bool? truncated,
  }) {
    reducer.apply(sessionId, {
      'sessionUpdate': role,
      'messageId': id,
      'content': content,
      '_meta': {
        'dwo': {
          'turnId': ?turnId,
          'recordedAtMs': ?recordedAtMs,
          'source': ?source,
          'relay': ?relay,
          'stepId': ?stepId,
          'beforeStep': ?beforeStep,
          'forkable': ?forkable,
          'truncated': ?truncated,
        },
      },
    });
  }

  switch (payload['kind']) {
    case 'user_prompt_submitted':
      final messageId = _nonEmpty(payload['message_id']);
      if (messageId == null) break;
      final isSessionRelay = payload['source'] == 'session';
      final relayMap = _asMap(payload['relay']);
      final beforeStep = (payload['before_step'] as num?)?.toInt();
      if (isSessionRelay) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'session_message',
          'messageId': messageId,
          if (relayMap['session_id'] is String)
            'senderSessionId': relayMap['session_id'],
          'content': payload['content'],
          '_meta': {
            'dwo': {
              'turnId': ?turnId,
              'recordedAtMs': ?recordedAtMs,
              'source': payload['source'],
              'relay': ?payload['relay'],
              'beforeStep': ?beforeStep,
              if (spineTruncated) 'truncated': true,
            },
          },
        });
      } else {
        emitMessage(
          'user_message',
          messageId,
          payload['content'],
          source: payload['source'],
          relay: payload['relay'],
          beforeStep: beforeStep,
          truncated: spineTruncated ? true : null,
        );
      }

    case 'turn_started':
      if (!historical) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'state_update',
          'state': 'running',
          '_meta': {
            'dwo': {'turnId': ?turnId},
          },
        });
      }

    case 'assistant_delta':
      final messageId = _nonEmpty(payload['message_id']);
      final delta = payload['delta'];
      if (messageId != null && delta is String && delta.isNotEmpty) {
        final stepId = (payload['step_id'] as num?)?.toInt();
        reducer.apply(sessionId, {
          'sessionUpdate': 'agent_message_chunk',
          'messageId': messageId,
          'content': {'type': 'text', 'text': delta},
          '_meta': {
            'dwo': {'turnId': ?turnId, 'stepId': ?stepId, 'recordedAtMs': ?recordedAtMs},
          },
        });
      }

    case 'assistant_reasoning_delta':
      final messageId = _nonEmpty(payload['message_id']);
      final delta = payload['delta'];
      if (messageId != null && delta is String && delta.isNotEmpty) {
        final stepId = (payload['step_id'] as num?)?.toInt();
        reducer.apply(sessionId, {
          'sessionUpdate': 'agent_thought_chunk',
          'messageId': messageId,
          'content': {'type': 'text', 'text': delta},
          '_meta': {
            'dwo': {'turnId': ?turnId, 'stepId': ?stepId, 'recordedAtMs': ?recordedAtMs},
          },
        });
      }

    case 'assistant_completed':
    case 'assistant_interrupted':
      final stepId = (payload['step_id'] as num?)?.toInt() ?? nextStep;
      nextStep = stepId + 1;
      final reasoning = payload['reasoning'] as String?;
      final thoughtId = _nonEmpty(payload['thought_message_id']);
      if (reasoning != null && reasoning.isNotEmpty && thoughtId != null) {
        emitMessage('agent_thought', thoughtId, [
          {'type': 'text', 'text': reasoning},
        ], stepId: stepId);
      }
      final text = payload['content'] as String?;
      final messageId = _nonEmpty(payload['message_id']);
      final toolCalls = _asList(payload['tool_calls']);
      if (text != null && text.isNotEmpty && messageId != null) {
        emitMessage(
          'agent_message',
          messageId,
          [
            {'type': 'text', 'text': text},
          ],
          stepId: stepId,
          forkable:
              payload['kind'] == 'assistant_completed' && toolCalls.isEmpty,
          truncated: spineTruncated ? true : null,
        );
      }
      for (final rawCall in toolCalls) {
        final call = _asMap(rawCall);
        final id = _nonEmpty(call['tool_call_id']);
        if (id == null) continue;
        final existing = reducer.session(sessionId).tools[id];
        reducer.apply(sessionId, {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': id,
          'name': call['tool_name'] ?? existing?.name,
          'title': call['tool_name'] ?? existing?.title,
          'status': existing?.status ?? call['status'] ?? 'pending',
          'rawInput': call['raw_input'] ?? existing?.fields['rawInput'],
          '_meta': {
            'dwo': {
              'turnId': ?turnId,
              'stepId': stepId,
              'recordedAtMs': ?firstSeen(existing),
            },
          },
        });
      }

    case 'tool_started':
    case 'tool_updated':
      final call = _asMap(payload['call']);
      final toolId = _nonEmpty(call['tool_call_id']);
      if (toolId == null) break;
      final stepId = (payload['step_id'] as num?)?.toInt();
      final toolName = _nonEmpty(call['tool_name']);
      final rawInput = _asMap(call['raw_input']);
      final isStarted = payload['kind'] == 'tool_started';
      final existing = reducer.session(sessionId).tools[toolId];
      final existingContent = existing?.content ?? const <Object?>[];
      final extraContent = <Object?>[];
      if (isStarted) {
        if (toolName == 'manage_task') {
          final taskId = _nonEmpty(rawInput['task_id']);
          if (taskId != null &&
              !existingContent.any(
                (item) =>
                    _asMap(item)['type'] == 'terminal' &&
                    _asMap(item)['terminalId'] == taskId,
              )) {
            extraContent.add({'type': 'terminal', 'terminalId': taskId});
          }
        }
        if (toolName == 'manage_subagent') {
          final agentId = _nonEmpty(rawInput['agent_id']);
          if (agentId != null) {
            _emitSubagentUpdate(reducer, sessionId, agentId);
            if (!existingContent.any(
              (item) =>
                  _asMap(item)['type'] == 'session' &&
                  _asMap(item)['sessionId'] == agentId,
            )) {
              extraContent.add({'type': 'session', 'sessionId': agentId});
            }
          }
        }
      }
      reducer.apply(sessionId, {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': toolId,
        'name': ?toolName,
        'title': ?toolName,
        if (isStarted || existing?.kind == null)
          'kind': _toolKindForName(toolName),
        'status': _mapToolStatus(call['status']),
        if (call['raw_input'] != null)
          'rawInput': call['raw_input']
        else if (existing?.fields['rawInput'] != null)
          'rawInput': existing!.fields['rawInput'],
        if (extraContent.isNotEmpty)
          'content': [...existingContent, ...extraContent],
        '_meta': {
          'dwo': {
            'turnId': ?turnId,
            'stepId': ?stepId,
            'recordedAtMs': ?firstSeen(existing),
          },
        },
      });

    case 'tool_completed':
      final result = _asMap(payload['result']);
      final toolId = _nonEmpty(result['tool_call_id']);
      if (toolId == null) break;
      final output = _asMap(result['output']);
      final stepId = (payload['step_id'] as num?)?.toInt();
      final failed = const {
        'error',
        'failed',
        'cancelled',
        'canceled',
        'timed_out',
        'blocked_by_policy',
      }.contains(output['status']);
      final existing = reducer.session(sessionId).tools[toolId];
      final existingContent = existing?.content ?? const <Object?>[];
      final extraContent = <Object?>[];
      final toolName =
          _nonEmpty(result['tool_name']) ??
          _nonEmpty(output['tool']) ??
          existing?.name;
      if (toolName == 'run_subagent' || toolName == 'manage_subagent') {
        final agentId = _nonEmpty(output['agent_id']);
        if (agentId != null) {
          _emitSubagentUpdate(
            reducer,
            sessionId,
            agentId,
            title: _nonEmpty(output['title']),
            status: _nonEmpty(output['status']),
            error: _nonEmpty(output['error']),
          );
          if (!existingContent.any(
            (item) =>
                _asMap(item)['type'] == 'session' &&
                _asMap(item)['sessionId'] == agentId,
          )) {
            extraContent.add({'type': 'session', 'sessionId': agentId});
          }
        }
        for (final rawAgent in _asList(output['agents'])) {
          final item = _asMap(rawAgent);
          final refId = _nonEmpty(item['agent_id']);
          if (refId == null) continue;
          _emitSubagentUpdate(
            reducer,
            sessionId,
            refId,
            title: _nonEmpty(item['title']),
            status: _nonEmpty(item['status']),
            error: _nonEmpty(item['error']),
          );
          if (!existingContent.any(
            (entry) =>
                _asMap(entry)['type'] == 'session' &&
                _asMap(entry)['sessionId'] == refId,
          )) {
            extraContent.add({'type': 'session', 'sessionId': refId});
          }
        }
      }
      if (toolName == 'a2a') {
        final refId =
            _nonEmpty(output['agent_id']) ?? _nonEmpty(output['session_id']);
        if (refId != null &&
            !existingContent.any(
              (item) =>
                  _asMap(item)['type'] == 'session' &&
                  _asMap(item)['sessionId'] == refId,
            )) {
          extraContent.add({'type': 'session', 'sessionId': refId});
        }
      }
      if (toolName == 'run_task' || toolName == 'manage_task') {
        final termId =
            _nonEmpty(output['task_id']) ?? _nonEmpty(output['terminal_id']);
        if (termId != null &&
            !existingContent.any(
              (item) =>
                  _asMap(item)['type'] == 'terminal' &&
                  _asMap(item)['terminalId'] == termId,
            )) {
          extraContent.add({'type': 'terminal', 'terminalId': termId});
        }
      }
      reducer.apply(sessionId, {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': toolId,
        'name': ?toolName,
        'title': ?toolName,
        'status': failed ? 'failed' : 'completed',
        'rawOutput': output,
        if (extraContent.isNotEmpty)
          'content': [...existingContent, ...extraContent],
        '_meta': {
          'dwo': {
            'turnId': ?turnId,
            'stepId': ?stepId,
            'recordedAtMs': ?firstSeen(existing),
            'completedAtMs': ?recordedAtMs,
          },
        },
      });

    case 'file_read':
      final toolId = _nonEmpty(payload['tool_call_id']);
      if (toolId == null) break;
      reducer.apply(sessionId, {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': toolId,
        'kind': 'read',
        'status': 'completed',
      });

    case 'file_changed':
      final toolId = _nonEmpty(payload['tool_call_id']);
      if (toolId == null) break;
      final changes = _asList(payload['changes']).map(_asMap);
      final oldContent =
          reducer.session(sessionId).tools[toolId]?.content ??
          const <Object?>[];
      reducer.apply(sessionId, {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': toolId,
        'content': [
          ...oldContent,
          {
            'type': 'diff',
            'patch': {'text': payload['patch'] ?? ''},
            'changes': [
              for (final change in changes)
                {
                  'operation': change['kind'],
                  'path':
                      change['movedTo'] ?? change['moved_to'] ?? change['path'],
                  if ((change['movedTo'] ?? change['moved_to']) != null)
                    'oldPath': change['path'],
                  'addedLines':
                      ?(change['addedLines'] ?? change['added_lines']),
                  'removedLines':
                      ?(change['removedLines'] ?? change['removed_lines']),
                },
            ],
          },
        ],
      });

    case 'terminal_opened':
      final terminalId = _nonEmpty(payload['terminal_id']);
      if (terminalId == null) break;
      reducer.apply(sessionId, {
        'sessionUpdate': 'terminal_update',
        'terminalId': terminalId,
        if (payload['command'] is String) 'command': payload['command'],
        if (payload['summary'] is String) 'summary': payload['summary'],
        if (payload['cwd'] is String) 'cwd': payload['cwd'],
      });
      final toolId = _nonEmpty(payload['tool_call_id']);
      if (toolId != null) {
        final existing = reducer.session(sessionId).tools[toolId];
        if (existing == null) {
          reducer.apply(sessionId, {
            'sessionUpdate': 'tool_call_update',
            'toolCallId': toolId,
            'kind': 'execute',
            'status': 'in_progress',
            'content': [
              {'type': 'terminal', 'terminalId': terminalId},
            ],
            '_meta': {
              'dwo': {'turnId': ?turnId, 'recordedAtMs': ?recordedAtMs},
            },
          });
        } else {
          if (!existing.content.any(
            (item) =>
                _asMap(item)['type'] == 'terminal' &&
                _asMap(item)['terminalId'] == terminalId,
          )) {
            reducer.apply(sessionId, {
              'sessionUpdate': 'tool_call_content_chunk',
              'toolCallId': toolId,
              'content': {'type': 'terminal', 'terminalId': terminalId},
            });
          }
          if (existing.status == null || existing.status == 'pending') {
            reducer.apply(sessionId, {
              'sessionUpdate': 'tool_call_update',
              'toolCallId': toolId,
              'status': 'in_progress',
            });
          }
        }
      }

    case 'terminal_output':
      final terminalId = _nonEmpty(payload['terminal_id']);
      final encoded = _toBase64(payload['data']);
      if (terminalId != null && encoded != null && encoded.isNotEmpty) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'terminal_output_chunk',
          'terminalId': terminalId,
          'data': encoded,
        });
      }

    case 'terminal_exited':
      final terminalId = _nonEmpty(payload['terminal_id']);
      if (terminalId == null) break;
      final encoded = _toBase64(payload['output']);
      final dropped = (payload['dropped_bytes'] as num?)?.toInt() ?? 0;
      if (encoded != null && encoded.isNotEmpty) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'terminal_update',
          'terminalId': terminalId,
          'output': {
            'data': encoded,
            '_meta': {
              'dwo': {'droppedBytes': dropped, 'truncated': dropped != 0},
            },
          },
        });
      }
      reducer.apply(sessionId, {
        'sessionUpdate': 'terminal_update',
        'terminalId': terminalId,
        'exitStatus': {
          if (payload['exit_code'] is num)
            'exitCode': (payload['exit_code'] as num).toInt(),
        },
      });

    case 'permission_requested':
      final perm = _asMap(payload['permission']);
      final requestId = _nonEmpty(perm['request_id']);
      if (requestId == null) break;
      final toolCallId = _nonEmpty(perm['tool_call_id']) ?? '';
      final toolName = _nonEmpty(perm['tool_name']) ?? '工具';
      reducer.addPermission(
        AcpPermission.fromWire(requestId, sessionId, {
          'title': toolName,
          'toolCall': {'toolCallId': toolCallId, 'title': toolName},
          'subject': {'toolCallId': toolCallId},
          'options': [
            {'optionId': 'allow', 'kind': 'allow_once'},
            {'optionId': 'reject', 'kind': 'reject_once'},
          ],
        }),
      );
      if (!historical) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'state_update',
          'state': 'requires_action',
          '_meta': {
            'dwo': {'turnId': ?turnId},
          },
        });
      }

    case 'permission_resolved':
      final requestId = _nonEmpty(payload['request_id']);
      if (requestId != null) {
        reducer.removePermission(sessionId, requestId);
      }

    case 'questionnaire_requested':
      final qid = _nonEmpty(payload['questionnaire_id']);
      if (qid == null) break;
      reducer.addQuestionnaire(
        AcpQuestionnaire.fromWire(qid, sessionId, {
          'questionnaireId': qid,
          'questions': _asList(payload['questions']),
        }),
      );
      if (!historical) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'state_update',
          'state': 'requires_action',
          '_meta': {
            'dwo': {'turnId': ?turnId},
          },
        });
      }

    case 'questionnaire_resolved':
      final qid = _nonEmpty(payload['questionnaire_id']);
      if (qid != null) {
        reducer.removeQuestionnaire(sessionId, qid);
      }

    case 'plan_updated':
      final plan = _asMap(payload['plan']);
      final planId = _nonEmpty(plan['id']) ?? 'default';
      if (payload['cleared'] == true) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'plan_removed',
          'planId': planId,
        });
      } else {
        reducer.apply(sessionId, {
          'sessionUpdate': 'plan_update',
          'plan': {'planId': planId, 'entries': _asList(plan['entries'])},
        });
      }

    case 'notification':
      final category = '${payload['category'] ?? 'notification'}';
      if (category == 'status' && !allowStatus) break;
      final data = Map<String, Object?>.of(_asMap(payload['data']))
        ..remove('modelContext');
      final messageId =
          _nonEmpty(payload['message_id']) ??
          'notification:$category:${reducer.session(sessionId).timeline.length}';
      if (const {
        'compaction_started',
        'compaction_completed',
        'compaction_failed',
        'compaction_cancelled',
      }.contains(category)) {
        final compactionId =
            '${data['compactionId'] ?? data['compaction_id'] ?? messageId}';
        reducer.apply(sessionId, {
          'sessionUpdate': 'compaction_update',
          'compactionId': compactionId,
          'status': switch (category) {
            'compaction_completed' => 'completed',
            'compaction_failed' => 'failed',
            'compaction_cancelled' => 'cancelled',
            _ => 'in_progress',
          },
          if (category == 'compaction_failed' && data['error'] is String)
            'error': data['error'],
          '_meta': {
            'dwo': {
              'kind': 'system_notification',
              'messageId': messageId,
              'category': category,
              'level': payload['level'] ?? 'info',
              'data': data,
              'text': payload['text'],
              'turnId': ?turnId,
            },
          },
        });
        // Manual compactions have no turn_started/turn_completed pair. Keep
        // the same phase whether we saw the start live or joined mid-pass.
        if (!historical && turnId == null) {
          final current = reducer.session(sessionId).state;
          if (category == 'compaction_started' &&
              (data['trigger'] == 'manual' || current == 'idle')) {
            reducer.apply(sessionId, {
              'sessionUpdate': 'state_update',
              'state': 'compacting',
            });
          } else if (category != 'compaction_started' &&
              current == 'compacting') {
            reducer.apply(sessionId, {
              'sessionUpdate': 'state_update',
              'state': 'idle',
            });
          }
        }
      } else {
        reducer.apply(sessionId, {
          'sessionUpdate': 'notice',
          'severity': switch (payload['level']) {
            'error' => 'error',
            'warning' => 'warning',
            _ => 'info',
          },
          'title': category,
          if (payload['text'] is String) 'description': payload['text'],
          '_meta': {
            'dwo': {
              'kind': 'system_notification',
              'messageId': messageId,
              'category': category,
              'level': payload['level'] ?? 'info',
              'data': data,
              'text': payload['text'],
              'turnId': ?turnId,
            },
          },
        });
      }

    case 'turn_completed':
      completed = true;
      if (!historical) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'state_update',
          'state': 'idle',
          'stopReason': 'end_turn',
        });
      }

    case 'turn_cancelled':
      completed = true;
      reducer.apply(sessionId, {
        'sessionUpdate': 'notice',
        'severity': 'info',
        'title': 'Turn cancelled',
        '_meta': {
          'dwo': {
            'kind': 'system_notification',
            'messageId': 'turn-cancelled:${turnId ?? sessionId}',
            'category': 'turn_cancelled',
            'level': 'info',
            'data': const <String, Object?>{},
            'turnId': ?turnId,
          },
        },
      });
      if (!historical) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'state_update',
          'state': 'idle',
          'stopReason': 'cancelled',
        });
      }

    case 'turn_failed':
      completed = true;
      final errorCode =
          _nonEmpty(payload['errorCode']) ?? _nonEmpty(payload['error_code']);
      reducer.apply(sessionId, {
        'sessionUpdate': 'notice',
        'severity': 'error',
        'title': 'Turn failed',
        if (payload['error'] is String) 'description': payload['error'],
        '_meta': {
          'dwo': {
            'kind': 'system_notification',
            'messageId': 'turn-failed:${turnId ?? sessionId}',
            'category': 'turn_failed',
            'level': 'error',
            'data': {
              'error': payload['error'] ?? 'unknown error',
              'errorKind': errorCode ?? 'turn_failed',
              'errorCode': ?errorCode,
            },
            'turnId': ?turnId,
          },
        },
      });
      if (!historical) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'state_update',
          'state': 'idle',
          'stopReason': 'error',
        });
      }

    case 'usage_changed':
      _applyUsage(reducer, sessionId, payload);

    case 'title_changed':
      if (payload['title'] is String) {
        reducer.apply(sessionId, {
          'sessionUpdate': 'session_info_update',
          'title': payload['title'],
          'updatedAt': ?payload['updated_at_ms'],
        });
      }
  }

  // Recent turns are rendered directly from the session snapshot/live view,
  // which takes precedence over detail pages. Keep their finish times too.
  if (completed && turnId != null && recordedAtMs != null) {
    final times = {..._asMap(reducer.session(sessionId).info['turnFinishedAtMs'])};
    times[turnId] = recordedAtMs;
    // Match the reducer's three-turn retention window.
    while (times.length > 3) {
      times.remove(times.keys.first);
    }
    reducer.apply(sessionId, {
      'sessionUpdate': 'session_info_update',
      'turnFinishedAtMs': times,
    });
  }
  return (
    completed: completed,
    spineTruncated: spineTruncated,
    nextStep: nextStep,
  );
}

void _applyUsage(
  AcpReducer reducer,
  String sessionId,
  Map<String, Object?> usage,
) {
  final used = (usage['used'] as num?)?.toInt();
  final size = (usage['size'] as num?)?.toInt();
  if (used == null && size == null) return;
  final compactSoft =
      (usage['compactSoftTokens'] as num?)?.toInt() ??
      (usage['compact_soft_tokens'] as num?)?.toInt();
  final rawLast = usage['last_request'] ?? usage['lastRequest'];
  Map<String, Object?>? lastRequest;
  if (rawLast is Map) {
    final map = Map<String, Object?>.from(rawLast);
    final inputTokens =
        (map['inputTokens'] as num?)?.toInt() ??
        (map['input_tokens'] as num?)?.toInt() ??
        0;
    final cachedTokens =
        (map['cachedTokens'] as num?)?.toInt() ??
        (map['cached_tokens'] as num?)?.toInt() ??
        0;
    final outputTokens =
        (map['outputTokens'] as num?)?.toInt() ??
        (map['output_tokens'] as num?)?.toInt() ??
        0;
    final durationMs =
        (map['durationMs'] as num?)?.toInt() ??
        (map['duration_ms'] as num?)?.toInt() ??
        0;
    if (inputTokens > 0 || outputTokens > 0) {
      lastRequest = {
        'inputTokens': inputTokens,
        'cachedTokens': cachedTokens,
        'outputTokens': outputTokens,
        'durationMs': durationMs,
      };
    }
  }
  reducer.apply(sessionId, {
    'sessionUpdate': 'usage_update',
    'used': ?used,
    'size': ?size,
    'compactSoftTokens': ?compactSoft,
    if (lastRequest != null)
      '_meta': {
        'dwo': {'lastRequest': lastRequest},
      },
  });
}

/// Hydrates [reducer] from a full native `SessionView` returned by `session.watch`.
AcpSessionView applyNativeSessionView(
  AcpReducer reducer,
  String sessionId,
  JsonObject view, {
  bool reset = true,
}) {
  if (reset) {
    reducer.clear(sessionId);
  }
  final record = _asMap(view['record']);
  final info = _asMap(record['info']);
  if (info['title'] is String || info['cwd'] is String) {
    reducer.apply(sessionId, {
      'sessionUpdate': 'session_info_update',
      if (info['title'] is String) 'title': info['title'],
      if (info['cwd'] is String) 'cwd': info['cwd'],
    });
  }

  // 1. Replay recent transcript events (same reducer path as live streaming).
  var step = 0;
  for (final raw in _asList(view['transcript'])) {
    if (raw is! Map) continue;
    final outcome = applyNativeEvent(
      reducer,
      sessionId,
      Map<String, Object?>.from(raw),
      historical: true,
      allowStatus: false,
      fallbackStep: step,
    );
    step = outcome.nextStep;
  }

  // 2. Apply authoritative actor terminal views & close orphaned non-live terminals.
  final liveTerminals = _asList(view['live_terminal_ids'])
      .whereType<String>()
      .toSet();
  final retainedTerminals = <String>{};
  for (final raw in _asList(view['terminal_views'])) {
    final tv = _asMap(raw);
    final termId = _nonEmpty(tv['terminal_id']);
    if (termId == null) continue;
    retainedTerminals.add(termId);
    final status = _nonEmpty(tv['status']);
    final completed = status != null && status != 'running';
    final dropped = (tv['dropped_bytes'] as num?)?.toInt() ?? 0;
    final encoded = _toBase64(tv['output']) ?? '';
    reducer.apply(sessionId, {
      'sessionUpdate': 'terminal_update',
      'terminalId': termId,
      if (tv['command'] is String) 'command': tv['command'],
      if (tv['cwd'] is String) 'cwd': tv['cwd'],
      if (tv['summary'] is String) 'summary': tv['summary'],
      'output': {
        'data': encoded,
        '_meta': {
          'dwo': {
            'droppedBytes': dropped,
            'truncated': dropped != 0,
            'snapshotSeq': view['seq'],
          },
        },
      },
      'exitStatus': completed
          ? {
              if (tv['exit_code'] is num)
                'exitCode': (tv['exit_code'] as num).toInt(),
            }
          : null,
    });
  }
  for (final terminal in reducer.session(sessionId).terminals.values.toList()) {
    if (!retainedTerminals.contains(terminal.id) &&
        terminal.exitStatus == null &&
        !liveTerminals.contains(terminal.id)) {
      reducer.apply(sessionId, {
        'sessionUpdate': 'terminal_update',
        'terminalId': terminal.id,
        'exitStatus': const <String, Object?>{},
      });
    }
  }

  // 3. Apply coalesced in-flight step snapshot if a model call is mid-stream.
  if (view['active_step'] case final Map activeStepRaw) {
    final activeStep = Map<String, Object?>.from(activeStepRaw);
    final stepTurnId = _nonEmpty(activeStep['turnId']);
    final stepId = (activeStep['stepId'] as num?)?.toInt() ?? 0;
    final thoughtId = _nonEmpty(activeStep['thoughtMessageId']);
    final reasoning = activeStep['reasoning'] as String?;
    final msgId = _nonEmpty(activeStep['messageId']);
    final response = activeStep['response'] as String?;
    final hasResponse = response != null && response.isNotEmpty;
    if (thoughtId != null && reasoning != null && reasoning.isNotEmpty) {
      // While the model is still thinking (no response text yet), hydrate as a
      // live chunk so `activeThoughtKey` stays set and the thinking viewport
      // opens immediately. Once answer text has started, close the thought.
      reducer.apply(sessionId, {
        'sessionUpdate': hasResponse ? 'agent_thought' : 'agent_thought_chunk',
        'messageId': thoughtId,
        'content': hasResponse
            ? [
                {'type': 'text', 'text': reasoning},
              ]
            : {'type': 'text', 'text': reasoning},
        '_meta': {
          'dwo': {'turnId': ?stepTurnId, 'stepId': stepId},
        },
      });
    }
    if (msgId != null && hasResponse) {
      reducer.apply(sessionId, {
        'sessionUpdate': 'agent_message_chunk',
        'messageId': msgId,
        'content': {'type': 'text', 'text': response},
        '_meta': {
          'dwo': {'turnId': ?stepTurnId, 'stepId': stepId},
        },
      });
    }
  }

  // 4. Authoritative plan, pending permission, pending questionnaire, usage.
  final currentPlan = record['current_plan'];
  if (currentPlan is Map) {
    final planMap = Map<String, Object?>.from(currentPlan);
    reducer.apply(sessionId, {
      'sessionUpdate': 'plan_update',
      'plan': {
        'planId': _nonEmpty(planMap['id']) ?? 'default',
        'entries': _asList(planMap['entries']),
      },
    });
  } else if (reducer.session(sessionId).plan != null) {
    reducer.apply(sessionId, {'sessionUpdate': 'plan_removed'});
  }

  if (view['pending_permission'] case final Map permRaw) {
    applyNativeEvent(reducer, sessionId, {
      'kind': 'permission_requested',
      'permission': Map<String, Object?>.from(permRaw),
    }, historical: true);
  } else {
    reducer.clearPermissions(sessionId);
  }

  if (record['pending_questionnaire'] case final Map qRaw) {
    final qMap = Map<String, Object?>.from(qRaw);
    final qid = _nonEmpty(qMap['id']);
    if (qid != null) {
      reducer.addQuestionnaire(
        AcpQuestionnaire.fromWire(qid, sessionId, {
          'questionnaireId': qid,
          'questions': _asList(qMap['questions']),
        }),
      );
    }
  } else {
    reducer.clearQuestionnaires(sessionId);
  }

  if (view['usage'] case final Map usageRaw) {
    _applyUsage(reducer, sessionId, Map<String, Object?>.from(usageRaw));
  }

  // 5. Authoritative runtime phase & stopReason.
  final activeTurnId = _nonEmpty(view['active_turn_id']);
  final mappedState = view['phase'] == 'cancelling' &&
          activeTurnId == null &&
          reducer.session(sessionId).isCompacting
      ? 'compacting'
      : _mapRuntimePhase(view['phase']);
  String? stopReason;
  if (mappedState == 'idle') {
    final turns = _asList(view['turns']);
    if (turns.isNotEmpty) {
      final last = _asMap(turns.last);
      stopReason = switch (last['terminalStatus']) {
        'completed' => 'end_turn',
        'cancelled' => 'cancelled',
        'failed' => 'error',
        _ => null,
      };
    }
  }
  reducer.apply(sessionId, {
    'sessionUpdate': 'state_update',
    'state': mappedState,
    'stopReason': ?stopReason,
    '_meta': {
      'dwo': {'turnId': ?activeTurnId},
    },
  });

  // 6. Ensure built-in slash commands are immediately available.
  if (reducer.session(sessionId).commands.isEmpty) {
    reducer.apply(sessionId, {
      'sessionUpdate': 'available_commands_update',
      'availableCommands': _builtinSlashCommands,
    });
  }

  return reducer.session(sessionId);
}

/// Native DWO session runtime over pure JSON-RPC 2.0 (`session.watch` +
/// `session.event`), replacing the legacy ACP wire client.
class NativeSessionStore {
  NativeSessionStore(this.connection, {this.coalesceDeltas = false})
    : endpointId = 'desktop-${DateTime.now().microsecondsSinceEpoch}' {
    _subscription = connection.transport.sessionEvents.listen(
      _onSessionEvent,
      onError: _onTransportError,
      onDone: () => _onTransportError(StateError('Session stream closed')),
    );
  }

  final DaemonConnection connection;
  final bool coalesceDeltas;
  final String endpointId;
  final AcpReducer reducer = AcpReducer();

  late final StreamSubscription<JsonObject> _subscription;
  final _changes = StreamController<AcpSessionView>.broadcast();
  final _disconnects = StreamController<Object>.broadcast();
  final _watching = <String>{};
  final _fetchingCommands = <String>{};
  final _detached = <String>{};
  // RPC replies and notifications are delivered on separate async paths.
  // Each watch owns its buffer, even if a tab closes and reopens mid-request.
  final _opening = <String, List<JsonObject>>{};
  final _lastSeq = <String, int>{};
  final _snapshotStepRevision =
      <String, ({String? turnId, int stepId, int revision})>{};
  bool _disposed = false;

  Stream<AcpSessionView> get states => _changes.stream;
  Stream<Object> get disconnects => _disconnects.stream;
  void Function(String sessionId)? onPromptRewind;
  Map<String, AcpSessionView> get current => reducer.current;
  AcpSessionView session(String id) => reducer.session(id);

  /// Atomically watches [sessionId] and hydrates its transcript, spine, active
  /// step, terminal views, pending approvals, usage, and phase in ONE RPC RTT.
  Future<JsonObject> watch(
    String sessionId, {
    int turns = 3,
    int spineLimit = 100,
    String? afterTurnId,
    int? sinceSeq,
    AcpSessionView? seedView,
  }) async {
    if (_disposed) throw StateError('Session store is closed');
    _detached.remove(sessionId);
    _watching.add(sessionId);
    if (seedView != null) {
      reducer.seed(sessionId, seedView);
    }
    final buffered = _opening[sessionId] = <JsonObject>[];
    late final JsonObject view;
    try {
      view = await connection.rpc.sessionWatch(
        sessionId,
        coalesceDeltas: coalesceDeltas,
        turns: turns,
        spineLimit: spineLimit,
        afterTurnId: afterTurnId,
        sinceSeq: sinceSeq,
      );
    } catch (_) {
      if (identical(_opening[sessionId], buffered)) {
        _opening.remove(sessionId);
        _watching.remove(sessionId);
      }
      rethrow;
    }
    if (!identical(_opening[sessionId], buffered)) return view;
    _opening.remove(sessionId);
    final seq = (view['seq'] as num?)?.toInt();
    if (seq != null) _lastSeq[sessionId] = seq;
    if (view['active_step'] case final Map activeStepRaw) {
      final activeStep = Map<String, Object?>.from(activeStepRaw);
      final revision = (activeStep['revision'] as num?)?.toInt();
      final stepId = (activeStep['stepId'] as num?)?.toInt();
      if (revision != null && stepId != null) {
        _snapshotStepRevision[sessionId] = (
          turnId: _nonEmpty(activeStep['turnId']),
          stepId: stepId,
          revision: revision,
        );
      } else {
        _snapshotStepRevision.remove(sessionId);
      }
    } else {
      _snapshotStepRevision.remove(sessionId);
    }
    applyNativeSessionView(
      reducer,
      sessionId,
      view,
      reset: seedView == null || view['spine_reset'] == true,
    );
    for (final event in buffered) {
      _applyStreamEvent(sessionId, event);
    }
    _emit(reducer.session(sessionId));
    unawaited(_refreshCommands(sessionId));
    return view;
  }

  Future<void> unwatch(String sessionId) async {
    _detached.add(sessionId);
    _watching.remove(sessionId);
    _opening.remove(sessionId);
    _lastSeq.remove(sessionId);
    _snapshotStepRevision.remove(sessionId);
    reducer.clear(sessionId);
    if (_disposed) return;
    try {
      await connection.rpc.sessionUnwatch(sessionId);
    } catch (_) {
      // Connection may already be closing; local view is detached.
    }
  }

  Future<JsonObject> prompt(
    String sessionId,
    String text, {
    List<Map<String, Object?>>? blocks,
  }) async {
    final trimmed = text.trim();
    if (blocks == null || blocks.length <= 1) {
      switch (trimmed) {
        case '/cancel':
          return connection.rpc.sessionCancel(
            sessionId,
            turnId: reducer.session(sessionId).activeTurnId,
          );
        case '/compact':
          return connection.rpc.sessionCompact(
            sessionId,
            endpointId: endpointId,
          );
        case '/resume':
          final result = await connection.rpc.sessionResume(
            sessionId,
            endpointId: endpointId,
          );
          if (!_disposed && applyResumeState(reducer, sessionId, result)) {
            _emit(reducer.session(sessionId));
          }
          return result;
        case '/status':
          return _showLocalStatus(sessionId);
      }
    }
    return connection.rpc.sessionPrompt(
      sessionId: sessionId,
      endpointId: endpointId,
      message: blocks ?? text,
    );
  }

  Future<void> cancel(String sessionId) async {
    await connection.rpc.sessionCancel(
      sessionId,
      turnId: reducer.session(sessionId).activeTurnId,
    );
  }

  Future<void> compact(String sessionId) async {
    await connection.rpc.sessionCompact(sessionId, endpointId: endpointId);
  }

  Future<void> resume(String sessionId) async {
    final result = await connection.rpc.sessionResume(
      sessionId,
      endpointId: endpointId,
    );
    if (!_disposed && applyResumeState(reducer, sessionId, result)) {
      _emit(reducer.session(sessionId));
    }
  }

  Future<void> respondPermission(
    AcpPermission permission, {
    required bool allow,
  }) async {
    await connection.rpc.sessionRespondPermission(
      sessionId: permission.sessionId,
      endpointId: endpointId,
      requestId: '${permission.id}',
      allowed: allow,
    );
    if (!_disposed) {
      _emit(reducer.removePermission(permission.sessionId, permission.id));
    }
  }

  Future<void> respondQuestionnaire(
    AcpQuestionnaire questionnaire, {
    List<String>? answers,
  }) async {
    await connection.rpc.sessionRespondQuestionnaire(
      sessionId: questionnaire.sessionId,
      endpointId: endpointId,
      questionnaireId: questionnaire.questionnaireId ?? '${questionnaire.id}',
      answers: answers,
      skip: answers == null,
    );
    if (!_disposed) {
      _emit(
        reducer.removeQuestionnaire(questionnaire.sessionId, questionnaire.id),
      );
    }
  }

  void dismissStatuses(String sessionId) {
    if (_disposed) return;
    final before = reducer.session(sessionId);
    final next = reducer.dismissStatuses(sessionId);
    if (!identical(before, next)) _emit(next);
  }

  Future<JsonObject> _showLocalStatus(String sessionId) async {
    final snapshot = await connection.rpc.sessionGet(sessionId);
    if (_disposed || _detached.contains(sessionId)) return snapshot;
    final record = _asMap(snapshot['record']);
    final info = _asMap(record['info']);
    final llm = _asMap(record['llm']);
    final text = [
      'Session: ${info['title'] ?? ''}',
      'ID: ${info['id'] ?? sessionId}',
      'Cwd: ${info['cwd'] ?? ''}',
      'Policy: ${info['mode'] ?? ''}',
      'Model: ${llm['model'] ?? ''}',
      'Reasoning: ${llm['reasoning'] ?? 'default'}',
      'State: ${snapshot['phase'] ?? 'idle'}',
    ].join('\n');
    final next = reducer.apply(sessionId, {
      'sessionUpdate': 'notice',
      'severity': 'info',
      'title': 'status',
      'description': text,
      '_meta': {
        'dwo': {
          'kind': 'system_notification',
          'messageId': 'status-${DateTime.now().microsecondsSinceEpoch}',
          'category': 'status',
          'level': 'info',
          'data': snapshot,
          'text': text,
        },
      },
    });
    _emit(next);
    return snapshot;
  }

  Future<void> _refreshCommands(String sessionId) async {
    if (_disposed || !connection.supports('skill.list')) return;
    if (!_fetchingCommands.add(sessionId)) return;
    try {
      final result = await connection.rpc.call(
        'skill.list',
        params: {'sessionId': sessionId},
      );
      if (_disposed || _detached.contains(sessionId)) return;
      final disabled = _asList(result['disabled']).whereType<String>().toSet();
      final commands = <Map<String, Object?>>[..._builtinSlashCommands];
      for (final raw in _asList(result['skills'])) {
        final item = _asMap(raw);
        final name = _nonEmpty(item['name']);
        if (name == null ||
            disabled.contains(name) ||
            item['enabled'] == false ||
            RegExp(r'\s').hasMatch(name)) {
          continue;
        }
        commands.add({
          'type': 'command',
          'name': name,
          'description': item['description'] is String
              ? item['description']
              : 'Use skill \$$name',
          'input': {'hint': 'optional prompt'},
        });
      }
      final next = reducer.apply(sessionId, {
        'sessionUpdate': 'available_commands_update',
        'availableCommands': commands,
      });
      _emit(next);
    } catch (_) {
      // Built-in commands are already installed; skill list failure is non-fatal.
    } finally {
      _fetchingCommands.remove(sessionId);
    }
  }

  void _onSessionEvent(JsonObject event) {
    if (_disposed) return;
    final sessionId =
        _nonEmpty(event['session_id']) ?? _nonEmpty(event['sessionId']);
    if (sessionId == null ||
        !_watching.contains(sessionId) ||
        _detached.contains(sessionId)) {
      return;
    }
    final buffered = _opening[sessionId];
    if (buffered != null) {
      buffered.add(event);
      return;
    }
    // A watch is ordered. An edit on another endpoint truncates the log,
    // then writes the replacement prompt at its original sequence number.
    // It can reuse both the message id and the text. Only inspect live
    // delivery here, never duplicates buffered during a fresh snapshot.
    final seq = (event['seq'] as num?)?.toInt();
    final last = _lastSeq[sessionId];
    if (seq != null &&
        last != null &&
        seq <= last &&
        _asMap(event['payload'])['kind'] == 'user_prompt_submitted') {
      onPromptRewind?.call(sessionId);
      return;
    }
    if (_applyStreamEvent(sessionId, event)) _emit(reducer.session(sessionId));
  }

  bool _applyStreamEvent(String sessionId, JsonObject event) {
    final payload = event['payload'] is Map ? _asMap(event['payload']) : event;
    final kind = payload['kind'];
    final isLive = _isLiveEventKind(kind);
    final seq = (event['seq'] as num?)?.toInt();
    final last = _lastSeq[sessionId];
    if (seq != null && last != null) {
      // Live events reuse the latest durable `seq` (`SessionEventHub::publish_live`);
      // only discard live frames from an older watermark (`seq < last`), while
      // durable events deduplicate strictly (`seq <= last`).
      if (isLive ? seq < last : seq <= last) {
        return false;
      }
    }
    if (seq != null && (last == null || seq > last)) {
      _lastSeq[sessionId] = seq;
    }
    if (kind == 'assistant_delta' || kind == 'assistant_reasoning_delta') {
      final snap = _snapshotStepRevision[sessionId];
      if (snap != null) {
        final evTurnId = _nonEmpty(payload['turn_id']);
        final evStepId = (payload['step_id'] as num?)?.toInt();
        final evRevision = (payload['revision'] as num?)?.toInt();
        if (evTurnId == snap.turnId &&
            evStepId == snap.stepId &&
            evRevision != null &&
            evRevision <= snap.revision) {
          return false;
        }
        if (evTurnId != snap.turnId ||
            (evStepId != null && evStepId > snap.stepId)) {
          _snapshotStepRevision.remove(sessionId);
        }
      }
    } else if (!isLive) {
      _snapshotStepRevision.remove(sessionId);
    }
    applyNativeEvent(reducer, sessionId, event);
    return true;
  }

  void _onTransportError(Object error) {
    if (_disposed) return;
    if (!_disconnects.isClosed) _disconnects.add(error);
  }

  void _emit(AcpSessionView view) {
    if (!_disposed && !_changes.isClosed) {
      _changes.add(view);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    onPromptRewind = null;
    _watching.clear();
    _detached.clear();
    _opening.clear();
    _lastSeq.clear();
    _snapshotStepRevision.clear();
    await _subscription.cancel();
    await _changes.close();
    await _disconnects.close();
  }
}
