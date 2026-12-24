import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/features/connection/data/connection_repository.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:flutter_test/flutter_test.dart';

const guiTestTokens = ConnectionCredentials(token: 'connection-test-token');

Future<void> eventually(
  bool Function() condition,
  String reason, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final elapsed = Stopwatch()..start();
  while (!condition()) {
    if (elapsed.elapsed >= timeout) fail('Timed out: $reason');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class GuiHostRequest {
  GuiHostRequest(this.path, this.socket, this.message);

  final String path;
  final WebSocket socket;
  final Map<String, dynamic> message;
  String get method => message['method'] as String;
  Map<String, dynamic> get params =>
      Map<String, dynamic>.from(message['params'] as Map? ?? {});

  void _send(Map<String, Object?> frame) {
    if (socket.readyState != WebSocket.open) return;
    try {
      socket.add(jsonEncode(frame));
    } catch (_) {
      // Test socket may close concurrently during disconnect races.
    }
  }

  void reply(Object? result) =>
      _send({'jsonrpc': '2.0', 'id': message['id'], 'result': result});

  void reject({
    String? code,
    String errorMessage = 'Rejected by test host',
    Object? data,
  }) => _send({
    'jsonrpc': '2.0',
    'id': message['id'],
    'error': {
      'code': code ?? 'invalid_params',
      'message': errorMessage,
      'data': ?data,
    },
  });
}

class FakeGuiHost {
  FakeGuiHost({this.name = 'host'});

  final String name;
  late final HttpServer _server;
  final requests = <GuiHostRequest>[];
  final unexpected = <String>[];
  final handshakes = <({String path, String? authorization})>[];
  final sockets = <String, List<WebSocket>>{'/dwo': []};
  final closedSockets = <WebSocket>{};
  final heldMethods = <String>{};
  final heldTurnKinds = <String>{};
  final _held = <GuiHostRequest>[];
  final rejectedMethods = <String>{};
  final sessions = <String, Map<String, Object?>>{};
  final histories = <String, List<Map<String, Object?>>>{};
  final phases = <String, String>{};
  int protocolVersion = 4;
  bool sessionPersistent = false;
  bool healthy = true;
  final extraMethods = <String>{};
  Map<String, Object?>? settingsSnapshot;
  String websocketToken = 'websocket-test-token';
  String bootId = 'fake-boot-1';
  bool _stopping = false;
  bool completePrompts = true;
  int cursor = 7;
  int _created = 0;
  int _nextEventSeq = 100;
  Object? Function(GuiHostRequest)? sessionList;
  Object? Function(GuiHostRequest)? projectList;
  Object? Function(GuiHostRequest)? sessionHistory;
  Object? Function(GuiHostRequest)? sessionSpine;
  Object? Function(GuiHostRequest)? sessionSearch;
  Object? Function(GuiHostRequest)? sessionViewOverride;
  void Function(GuiHostRequest)? onSessionWatch;
  void Function(GuiHostRequest)? onSessionEdit;
  int editRewindTurns = 0;
  final turnIndexes = <String, List<Map<String, Object?>>>{};
  final turnSpines = <String, List<Map<String, Object?>>>{};
  final hasMoreSpine = <String, bool>{};
  final sessionSeqs = <String, int>{};
  final spineResetOnView = <String, bool>{};
  Map<String, Object?> clientPrefs = {
    'pinnedSessionIds': <String>[],
    'projectOrder': <String>[],
    'boardOrder': <String, List<String>>{},
  };
  Map<String, Object?> onboardingState = {'done': true, 'skipped': false};
  int _uploadSeq = 0;
  final _activeUploads = <String, ({String owner, String name, List<int> bytes})>{};
  final uploadedAttachments = <String, List<int>>{};

  ConnectionProfile profile([String? id]) => ConnectionProfile(
    id: id ?? name,
    name: name,
    address: 'ws://127.0.0.1:${_server.port}',
  );

  void addSession(String id, {String phase = 'running', String? text}) {
    phases[id] = phase;
    sessions[id] = {
      'info': <String, Object?>{
        'id': id,
        'title': '$name $id',
        'cwd': '/workspace/$name/$id',
        'mode': 'full_access',
      },
      'llm': {'model': 'test-model', 'reasoning': 'off'},
      'context': {'messages': <Object>[]},
    };
    histories[id] = [
      {
        'recorded_at_ms': 1,
        'payload': {
          'kind': 'assistant_completed',
          'message_id': 'answer-$id',
          'thought_message_id': 'thought-$id',
          'turn_id': 'turn-$id-0',
          'content': text ?? '$name history',
          'reasoning': null,
          'tool_calls': <Object>[],
          'step_id': 0,
        },
      },
    ];
  }

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      final path = request.uri.path;
      final authorization = request.headers.value('authorization');
      handshakes.add((path: path, authorization: authorization));
      if (path != '/' || authorization != 'Bearer ${guiTestTokens.token}') {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      sockets['/dwo']!.add(socket);
      socket.listen((data) {
        final frame = jsonDecode(data as String) as Map<String, dynamic>;
        final call = GuiHostRequest('/dwo', socket, frame);
        requests.add(call);
        if (heldMethods.contains(call.method) ||
            (call.method == 'session.turn.list' &&
                heldTurnKinds.contains(turnListKind(call)))) {
          _held.add(call);
          return;
        }
        respond(call);
      }, onDone: () => closedSockets.add(socket));
    });
  }

  static String turnListKind(GuiHostRequest call) {
    final params = call.params;
    final mode = params['mode'];
    if (mode == 'search' || params['query'] != null) return 'search';
    if (mode == 'history' || params['aroundTurnId'] != null) return 'history';
    if (mode == 'spine' || params['beforeTurnId'] != null) return 'spine';
    return 'view';
  }

  List<GuiHostRequest> calls(String method) =>
      requests.where((call) => call.method == method).toList();

  List<GuiHostRequest> turnCalls(String kind) => requests
      .where(
        (call) =>
            call.method == 'session.turn.list' && turnListKind(call) == kind,
      )
      .toList();

  Future<GuiHostRequest> waitFor(String method, {int count = 1}) async {
    await eventually(
      () => calls(method).length >= count,
      '$name $method #$count',
    );
    return calls(method)[count - 1];
  }

  Future<GuiHostRequest> waitForTurn(String kind, {int count = 1}) async {
    await eventually(
      () => turnCalls(kind).length >= count,
      '$name session.turn.list($kind) #$count',
    );
    return turnCalls(kind)[count - 1];
  }

  void release(String method) {
    heldMethods.remove(method);
    for (final call in List.of(_held)) {
      if (call.method != method) continue;
      _held.remove(call);
      respond(call);
    }
  }

  void releaseTurn(String kind) {
    heldTurnKinds.remove(kind);
    for (final call in List.of(_held)) {
      if (call.method != 'session.turn.list' || turnListKind(call) != kind) {
        continue;
      }
      _held.remove(call);
      respond(call);
    }
  }

  Map<String, Object?> _resolveStagedImageBlock(Map<String, Object?> block) {
    if (block['type'] == 'image' &&
        (block['data'] == null || block['data'] == '') &&
        block['uri'] is String) {
      final staged = uploadedAttachments[block['uri'] as String];
      if (staged != null) {
        return {
          ...block,
          'data': base64Encode(staged),
          'uri': null,
        }..remove('uri');
      }
    }
    return block;
  }

  Map<String, Object?> _buildSessionView(String id, Map<String, dynamic> params) {
    final reset = spineResetOnView[id] ?? false;
    final afterTurnId = params['afterTurnId'] as String?;
    var spine = turnSpines[id];
    if (spine != null && afterTurnId != null && !reset) {
      final order = [
        for (final t in turnIndexes[id] ?? const <Map<String, Object?>>[])
          if (t['turnId'] is String) t['turnId'] as String,
      ];
      final anchorIdx = order.indexOf(afterTurnId);
      if (anchorIdx >= 0) {
        final afterIds = order.sublist(anchorIdx + 1).toSet();
        spine = [
          for (final ev in spine)
            if (afterIds.contains((ev['payload'] as Map?)?['turn_id'])) ev,
        ];
      }
    }
    final transcript = <Map<String, Object?>>[
      for (final entry in histories[id] ?? const <Map<String, Object?>>[])
        ..._toNativeTranscriptEvents(id, entry),
    ];
    final seq = sessionSeqs[id] ?? _nextEventSeq;
    return {
      'record': sessions[id],
      'turns': turnIndexes[id] ?? <Object>[],
      'spine': ?spine,
      if (hasMoreSpine[id] == true) 'has_more_spine': true,
      if (reset) 'spine_reset': true,
      'transcript': transcript,
      'seq': seq,
      'phase': phases[id] ?? 'idle',
      if (phases[id] == 'running') 'active_turn_id': 'turn-$id',
    };
  }

  void respond(GuiHostRequest call) {
    if (_stopping || call.socket.readyState != WebSocket.open) return;
    if (rejectedMethods.contains(call.method)) {
      call.reject();
      return;
    }
    final params = call.params;
    switch (call.method) {
      case 'dwo.capabilities':
        call.reply({
          'protocolVersion': protocolVersion,
          'requestIds': true,
          'structuredErrors': true,
          'eventCursor': true,
          if (sessionPersistent) 'sessionPersistent': true,
          'methods': [
            'daemon.get',
            'event.subscribe',
            'config.get',
            'client.prefs.get',
            'client.prefs.set',
            'onboarding.get',
            'onboarding.set',
            'provider.list.all',
            'model.list.available',
            'model.family.list.active',
            'model.catalog.get',
            'prompt.list',
            'websocket.get',
            'channel.list',
            'skill.list',
            'session.list',
            'session.get',
            'session.add',
            'session.set',
            'session.del',
            'session.watch',
            'session.unwatch',
            'session.prompt',
            'session.cancel',
            'session.compact',
            'session.resume',
            'session.respond',
            'session.turn.list',
            'session.prompt.edit',
            'session.prompt.suggest',
            'attachment.begin',
            'attachment.chunk',
            'attachment.finish',
            'attachment.abort',
            ...extraMethods,
          ],
          'methodSpecs': <Object>[],
          'events': [
            'config.changed',
            'client.prefs.changed',
            'provider.changed',
            'model.changed',
            'prompt.changed',
            'daemon.changed',
            'session.notified',
            'session.event',
          ],
        });
      case 'daemon.get':
        final daemon = settingsSnapshot?['daemon'];
        call.reply({
          'healthy': healthy,
          'autostart': false,
          'powerPolicy': {
            'enabled': false,
            'supported': true,
            'platform': 'windows',
          },
          if (daemon is Map) ...Map<String, Object?>.from(daemon),
        });
      case 'client.prefs.get':
        call.reply(clientPrefs);
      case 'client.prefs.set':
        clientPrefs = {...clientPrefs, ...params};
        call.reply(clientPrefs);
      case 'onboarding.get':
        call.reply(onboardingState);
      case 'onboarding.set':
        onboardingState = {...onboardingState, ...params};
        call.reply(onboardingState);
      case 'skill.list':
        call.reply({
          'skills': [
            {
              'name': 'review',
              'description': '$name command',
              'managed': true,
              'enabled': true,
            },
          ],
          'disabled': <String>[],
          'disabledSkills': <Object>[],
        });
      case 'websocket.token.get':
        call.reply({'token': websocketToken});
      case 'config.get':
        call.reply(
          settingsSnapshot?['config'] is Map
              ? Map<String, Object?>.from(settingsSnapshot!['config'] as Map)
              : <String, Object?>{},
        );
      case 'provider.list.all':
        call.reply({
          'providers': settingsSnapshot?['providers'] ?? <String, Object?>{},
          'presets':
              settingsSnapshot?['providerPresets'] ?? <String, Object?>{},
        });
      case 'model.list.available':
        call.reply({
          'default': null,
          'models': settingsSnapshot?['availableModels'] ?? <Object>[],
        });
      case 'model.family.list.active':
        call.reply({
          'families': settingsSnapshot?['families'] ?? <String, Object?>{},
          'builtinFamilies':
              settingsSnapshot?['builtinFamilies'] ?? <String, Object?>{},
          'customFamilies': settingsSnapshot?['customFamilies'] ?? <Object>[],
          'customModels':
              settingsSnapshot?['customModels'] ?? <String, Object?>{},
          'catalogRefs':
              settingsSnapshot?['catalogRefs'] ?? <String, Object?>{},
        });
      case 'model.catalog.get':
        call.reply(
          settingsSnapshot?['catalogMeta'] ??
              {'available': false, 'modelCount': 0},
        );
      case 'prompt.list':
        final prompts = settingsSnapshot?['prompts'] is Map
            ? Map<String, Object?>.from(settingsSnapshot!['prompts'] as Map)
            : <String, Object?>{};
        call.reply({'files': prompts.keys.toList(), 'prompts': prompts});
      case 'websocket.get':
        call.reply(settingsSnapshot?['websocket'] ?? <String, Object?>{});
      case 'channel.list':
        final rawChannels = settingsSnapshot?['channels'];
        if (rawChannels is Map) {
          call.reply([
            for (final entry in rawChannels.entries)
              {
                'name': entry.key,
                if (entry.value is Map)
                  ...Map<String, Object?>.from(entry.value as Map),
              },
          ]);
        } else {
          call.reply(<Object>[]);
        }
      case 'event.subscribe':
        call.reply({
          'bootId': bootId,
          'cursor': params['cursor'] ?? 0,
          'nextCursor': cursor,
          'oldestCursor': 1,
          'truncated': false,
          'events': <Object>[],
        });
      case 'project.list':
        call.reply(projectList?.call(call) ?? <Object>[]);
      case 'session.list':
        call.reply(
          sessionList?.call(call) ??
              {
                'sessions': [
                  for (final id in sessions.keys)
                    {
                      'sessionId': id,
                      'title': (sessions[id]!['info'] as Map)['title'],
                      'cwd': (sessions[id]!['info'] as Map)['cwd'],
                      'model': (sessions[id]!['llm'] as Map)['model'],
                      'reasoning': (sessions[id]!['llm'] as Map)['reasoning'],
                      'policy': (sessions[id]!['info'] as Map)['mode'],
                      if (sessionPersistent)
                        'persistent':
                            (sessions[id]!['info'] as Map)['persistent'] ==
                            true,
                      'status': phases[id],
                      'hasConversation': histories[id]?.isNotEmpty == true,
                    },
                ],
                'nextCursor': null,
              },
        );
      case 'session.get':
        final id = params['sessionId'] as String;
        call.reply({
          'record': sessions[id],
          'phase': phases[id],
          if (phases[id] == 'running') 'activeTurnId': 'turn-$id',
          'a2a': {
            'autoWakeSuppressed': false,
            'pendingMessages': <Object>[],
            'waitingContacts': <Object>[],
            'outboundWaiting': <Object>[],
            'todoReplies': <Object>[],
          },
        });
      case 'session.watch':
        if (onSessionWatch != null) {
          onSessionWatch!(call);
          return;
        }
        if (sessionViewOverride != null) {
          call.reply(sessionViewOverride!(call));
          return;
        }
        final id = params['sessionId'] as String;
        call.reply(_buildSessionView(id, params));
      case 'session.unwatch':
        call.reply({'unwatched': true});
      case 'session.turn.list':
        switch (turnListKind(call)) {
          case 'search':
            call.reply(
              sessionSearch?.call(call) ??
                  {
                    'invalidRegex': false,
                    'truncated': false,
                    'totalMatches': 0,
                    'turns': <Object>[],
                  },
            );
          case 'history':
            call.reply(sessionHistory?.call(call) ?? <Object>[]);
          case 'spine':
            call.reply(
              sessionSpine?.call(call) ??
                  {'spine': <Object>[], 'has_more': false},
            );
          default:
            if (sessionViewOverride != null) {
              call.reply(sessionViewOverride!(call));
              return;
            }
            final id = params['sessionId'] as String;
            call.reply(_buildSessionView(id, params));
        }
      case 'session.add':
        final from = params['fromSessionId'];
        if (from is String && from.isNotEmpty) {
          final id = 'forked-${++_created}';
          addSession(id, phase: 'idle');
          call.reply({
            'sessionId': id,
            'title': (sessions[id]!['info'] as Map)['title'],
          });
        } else {
          final id = 'created-${++_created}';
          addSession(id, phase: 'idle');
          final title = params['title'];
          if (title is String && title.trim().isNotEmpty) {
            (sessions[id]!['info'] as Map)['title'] = title;
          }
          call.reply({'sessionId': id});
        }
      case 'session.set':
        if (sessionPersistent && params['persistent'] is bool) {
          final info = sessions[params['sessionId']]!['info'] as Map;
          info['persistent'] = params['persistent'];
        }
        call.reply({'updated': true, 'session': sessions[params['sessionId']]});
      case 'session.del':
        sessions.remove(params['sessionId']);
        call.reply({'deleted': true});
      case 'attachment.begin':
        final uploadId = 'upload-${++_uploadSeq}';
        _activeUploads[uploadId] = (
          owner: '${params['owner'] ?? 'draft'}',
          name: '${params['name'] ?? 'attachment'}',
          bytes: <int>[],
        );
        call.reply({
          'uploadId': uploadId,
          'chunkSize': 512 * 1024,
          'maxBytes': 50 * 1024 * 1024,
        });
      case 'attachment.chunk':
        final uploadId = params['uploadId'] as String;
        final active = _activeUploads[uploadId];
        if (active == null) {
          call.reject(errorMessage: 'unknown uploadId $uploadId');
          break;
        }
        final decoded = base64Decode(params['data'] as String);
        active.bytes.addAll(decoded);
        call.reply({'received': active.bytes.length});
      case 'attachment.finish':
        final uploadId = params['uploadId'] as String;
        final active = _activeUploads.remove(uploadId);
        if (active == null) {
          call.reject(errorMessage: 'unknown uploadId $uploadId');
          break;
        }
        final path = '/fake/attachments/${active.owner}/$uploadId-${active.name}';
        final uri = 'file://$path';
        uploadedAttachments[uri] = active.bytes;
        call.reply({
          'path': path,
          'uri': uri,
          'name': active.name,
          'size': active.bytes.length,
          'owner': active.owner,
        });
      case 'attachment.abort':
        _activeUploads.remove(params['uploadId']);
        call.reply({'aborted': true});
      case 'session.prompt':
        final id = params['sessionId'] as String? ?? 'created-${++_created}';
        if (params['sessionId'] == null) {
          addSession(id);
          if (sessionPersistent && params['persistent'] is bool) {
            (sessions[id]!['info'] as Map)['persistent'] = params['persistent'];
          }
          histories[id]!.clear();
        }
        final rawMsg = params['message'];
        final content = rawMsg is List
            ? [
                for (final block in rawMsg.cast<Map>())
                  _resolveStagedImageBlock(Map<String, Object?>.from(block)),
              ]
            : [
                {'type': 'text', 'text': '$rawMsg'},
              ];
        final idx = (histories[id] ?? []).length;
        final messageId = 'user-$idx';
        final turnId = 'turn-$id-$idx';
        final payload = <String, Object?>{
          'kind': 'user_prompt_submitted',
          'message_id': messageId,
          'turn_id': turnId,
          'origin': params['endpointId'] ?? 'test',
          'content': content,
        };
        histories.putIfAbsent(id, () => []).add({
          'recorded_at_ms': idx + 1,
          'payload': payload,
        });
        sessionEvent(id, payload, socket: call.socket);
        if (completePrompts) {
          phases[id] = 'idle';
          sessionEvent(
            id,
            {'kind': 'turn_completed', 'turn_id': turnId},
            socket: call.socket,
          );
        }
        call.reply({'sessionId': id, 'turnId': turnId, 'messageId': messageId});
      case 'session.prompt.edit':
        if (editRewindTurns > 0 && params['confirmRewind'] != true) {
          call.reject(
            code: 'confirmation_required',
            errorMessage:
                'editing this prompt rewinds $editRewindTurns turn(s); '
                'confirmation required',
            data: {'removedTurns': editRewindTurns},
          );
          break;
        }
        if (onSessionEdit case final editHook?) {
          editHook(call);
        } else {
          final id = params['sessionId'] as String;
          final messageId = params['messageId'] as String;
          final turnId = params['turnId'] as String;
          final rawMsg = params['message'];
          final content = rawMsg is List
              ? [
                  for (final block in rawMsg.cast<Map>())
                    _resolveStagedImageBlock(Map<String, Object?>.from(block)),
                ]
              : [
                  {'type': 'text', 'text': '$rawMsg'},
                ];
          histories[id] = [
            ...?histories[id]?.where(
              (entry) =>
                  entry['messageId'] != messageId &&
                  (entry['payload'] as Map?)?['message_id'] != messageId,
            ),
            {
              'recorded_at_ms': 1,
              'payload': {
                'kind': 'user_prompt_submitted',
                'message_id': messageId,
                'turn_id': turnId,
                'origin': 'test',
                'content': content,
              },
            },
          ];
          turnIndexes[id] = [
            ...?turnIndexes[id]?.where((entry) => entry['turnId'] != turnId),
            {'turnId': turnId, 'startedAtMs': 1},
          ];
        }
        call.reply({
          'sessionId': params['sessionId'],
          'turnId': params['turnId'],
          'messageId': params['messageId'],
        });
      case 'session.cancel':
      case 'session.compact':
      case 'session.resume':
      case 'session.respond':
        call.reply({'ok': true});
      default:
        unexpected.add('${call.path}: ${call.method}');
        call.reject();
    }
  }

  /// Pushes a native `session.event` frame over pure JSON-RPC 2.0.
  void sessionEvent(
    String id,
    Map<String, Object?> payload, {
    WebSocket? socket,
    int? seq,
  }) {
    final nextSeq = seq ?? (++_nextEventSeq);
    sessionSeqs[id] = nextSeq;
    (socket ?? sockets['/dwo']!.last).add(
      jsonEncode({
        'jsonrpc': '2.0',
        'method': 'session.event',
        'params': {'session_id': id, 'seq': nextSeq, 'payload': payload},
      }),
    );
  }

  /// Convenience helper for existing tests: converts either a native payload or
  /// a legacy test update map into native `session.event` frame(s).
  void update(String id, Map<String, Object?> update, {WebSocket? socket}) {
    for (final ev in _toNativeTranscriptEvents(id, update)) {
      sessionEvent(
        id,
        Map<String, Object?>.from(ev['payload'] as Map),
        socket: socket,
      );
    }
  }

  List<Map<String, Object?>> _toNativeTranscriptEvents(
    String id,
    Map<String, Object?> entry,
  ) {
    if (entry['payload'] is Map) return [entry];
    if (entry['kind'] is String) {
      return [
        {'recorded_at_ms': 1, 'payload': entry},
      ];
    }
    final type = entry['sessionUpdate'];
    final dwo = ((entry['_meta'] as Map?)?['dwo'] as Map?) ?? const {};
    final turnId = (dwo['turnId'] as String?) ?? 'turn-$id';
    switch (type) {
      case 'user_message':
        return [
          {
            'recorded_at_ms': 1,
            'payload': {
              'kind': 'user_prompt_submitted',
              'message_id': entry['messageId'] ?? 'user-msg',
              'turn_id': turnId,
              'origin': 'test',
              'content': entry['content'] ?? const <Object>[],
              if (dwo['source'] != null) 'source': dwo['source'],
              if (dwo['relay'] != null) 'relay': dwo['relay'],
              if (dwo['beforeStep'] != null) 'before_step': dwo['beforeStep'],
            },
          },
        ];
      case 'agent_message':
      case 'agent_message_chunk':
        final text = _extractText(entry['content']);
        return [
          {
            'recorded_at_ms': 1,
            'payload': type == 'agent_message_chunk'
                ? {
                    'kind': 'assistant_delta',
                    'message_id': entry['messageId'] ?? 'agent-msg',
                    'turn_id': turnId,
                    'step_id': (dwo['stepId'] as num?)?.toInt() ?? 0,
                    'revision': 1,
                    'delta': text,
                  }
                : {
                    'kind': 'assistant_completed',
                    'message_id': entry['messageId'] ?? 'agent-msg',
                    'thought_message_id': 'thought-${entry['messageId'] ?? 'msg'}',
                    'turn_id': turnId,
                    'content': text,
                    'reasoning': null,
                    'tool_calls': <Object>[],
                    'step_id': (dwo['stepId'] as num?)?.toInt() ?? 0,
                  },
          },
        ];
      case 'state_update':
        final st = entry['state'];
        if (st == 'running') {
          return [
            {
              'recorded_at_ms': 1,
              'payload': {'kind': 'turn_started', 'turn_id': turnId},
            },
          ];
        }
        if (st == 'idle') {
          final reason = entry['stopReason'];
          if (reason == 'cancelled') {
            return [
              {
                'recorded_at_ms': 1,
                'payload': {'kind': 'turn_cancelled', 'turn_id': turnId},
              },
            ];
          }
          return [
            {
              'recorded_at_ms': 1,
              'payload': {'kind': 'turn_completed', 'turn_id': turnId},
            },
          ];
        }
        return const [];
      case 'session_info_update':
        return [
          {
            'recorded_at_ms': 1,
            'payload': {
              'kind': 'title_changed',
              'title': entry['title'] ?? '',
              'updated_at_ms': 1,
            },
          },
        ];
      case 'plan_update':
        final plan = (entry['plan'] as Map?) ?? const {};
        final entries = (plan['entries'] as List?) ?? const [];
        return [
          {
            'recorded_at_ms': 1,
            'payload': {
              'kind': 'plan_updated',
              'turn_id': turnId,
              'plan': {
                'id': plan['planId'] ?? plan['id'] ?? 'plan-1',
                'entries': entries,
              },
              'cleared': entries.isEmpty,
            },
          },
        ];
      case 'usage_update':
        return [
          {
            'recorded_at_ms': 1,
            'payload': {
              'kind': 'usage_changed',
              'used': entry['used'] ?? 0,
              'size': entry['size'] ?? 0,
            },
          },
        ];
      default:
        return const [];
    }
  }

  static String _extractText(Object? content) {
    if (content is String) return content;
    if (content is Map && content['text'] is String) {
      return content['text'] as String;
    }
    if (content is List) {
      return content
          .whereType<Map>()
          .where((b) => b['type'] == 'text')
          .map((b) => '${b['text'] ?? ''}')
          .join();
    }
    return '';
  }

  void event(
    int seq, {
    String name = 'config.changed',
    Map<String, Object?> params = const {},
  }) {
    cursor = seq;
    sockets['/dwo']!.last.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'method': name,
        'params': {'seq': seq, 'params': params},
      }),
    );
  }

  Future<void> drop(String path) async {
    await sockets['/dwo']!.last.close(
      WebSocketStatus.goingAway,
      'test disconnect',
    );
  }

  Future<void> stop() async {
    _stopping = true;
    await Future.wait([
      for (final socket in sockets.values.expand((value) => value))
        socket.close(),
    ]);
    await _server.close(force: true);
  }
}
