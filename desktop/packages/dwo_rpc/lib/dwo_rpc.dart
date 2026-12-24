library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/windows_pipe.dart';

part 'src/connection.dart';
part 'src/endpoint.dart';

typedef JsonObject = Map<String, Object?>;

abstract interface class DwoTransport {
  Future<JsonObject> request(JsonObject envelope);

  Future<DwoRawSubscription> subscribe(JsonObject envelope);

  Future<void> close();
}

final class DwoRawSubscription {
  const DwoRawSubscription(this.response, this.events);

  final JsonObject response;
  final Stream<JsonObject> events;
}

final class DwoRpcException implements Exception {
  const DwoRpcException(this.code, this.message, [this.data]);

  final String code;
  final String message;
  final Object? data;

  @override
  String toString() => 'DwoRpcException($code): $message';
}

final class DwoMethodSpec {
  const DwoMethodSpec({
    required this.name,
    required this.operation,
    required this.sideEffect,
    this.localOnly = false,
    this.agentAllowed = false,
    this.event,
  });

  factory DwoMethodSpec.fromJson(JsonObject json) => DwoMethodSpec(
        name: json.string('name'),
        operation: json.string('operation'),
        sideEffect: json.boolean('sideEffect'),
        localOnly: json['localOnly'] == true,
        agentAllowed: json['agentAllowed'] == true,
        event: json['event'] as String?,
      );

  final String name;
  final String operation;
  final bool sideEffect;
  final bool localOnly;
  final bool agentAllowed;
  final String? event;
}

final class DwoCapabilities {
  const DwoCapabilities({
    required this.protocolVersion,
    required this.requestIds,
    required this.structuredErrors,
    required this.eventCursor,
    this.sessionAddConfig = false,
    this.sessionPersistent = false,
    required this.methods,
    required this.methodSpecs,
    required this.events,
  });

  factory DwoCapabilities.fromJson(JsonObject json) => DwoCapabilities(
        protocolVersion: json.integer('protocolVersion'),
        requestIds: json.boolean('requestIds'),
        structuredErrors: json.boolean('structuredErrors'),
        eventCursor: json.boolean('eventCursor'),
        sessionAddConfig: json['sessionAddConfig'] == true,
        sessionPersistent: json['sessionPersistent'] == true,
        methods: json.stringList('methods'),
        methodSpecs:
            json.objectList('methodSpecs').map(DwoMethodSpec.fromJson).toList(),
        events: json.stringList('events'),
      );

  final int protocolVersion;
  final bool requestIds;
  final bool structuredErrors;
  final bool eventCursor;
  final bool sessionAddConfig;
  final bool sessionPersistent;
  final List<String> methods;
  final List<DwoMethodSpec> methodSpecs;
  final List<String> events;
}

final class DwoEvent {
  const DwoEvent({
    required this.seq,
    required this.name,
    required this.params,
    this.isReplay = false,
  });

  factory DwoEvent.fromReplay(JsonObject json) => DwoEvent(
        seq: json.integer('seq'),
        name: json.string('event'),
        params: json.object('params'),
        isReplay: true,
      );

  factory DwoEvent.fromEnvelope(JsonObject json) {
    if (json['jsonrpc'] != '2.0') {
      throw const FormatException('Invalid Dwo event envelope');
    }
    final payload = json.object('params');
    return DwoEvent(
      seq: payload.integer('seq'),
      name: json.string('method'),
      params: payload.object('params'),
    );
  }

  final int seq;
  final String name;
  final JsonObject params;

  /// Events recovered from the subscription cursor can describe past activity.
  final bool isReplay;
}

final class DwoEventReplay {
  const DwoEventReplay({
    this.bootId,
    required this.cursor,
    required this.nextCursor,
    required this.oldestCursor,
    required this.truncated,
    required this.events,
  });

  factory DwoEventReplay.fromJson(JsonObject json) => DwoEventReplay(
        bootId: json['bootId'] as String?,
        cursor: json.integer('cursor'),
        nextCursor: json.integer('nextCursor'),
        oldestCursor: json.integer('oldestCursor'),
        truncated: json.boolean('truncated'),
        events: json.objectList('events').map(DwoEvent.fromReplay).toList(),
      );

  final String? bootId;
  final int cursor;
  final int nextCursor;
  final int oldestCursor;
  final bool truncated;
  final List<DwoEvent> events;
}

final class DwoEventSubscription {
  const DwoEventSubscription(this.replay, this.events);

  final DwoEventReplay replay;
  final Stream<DwoEvent> events;
}

final class DwoSessionPage {
  const DwoSessionPage({required this.sessions, required this.nextCursor});

  factory DwoSessionPage.fromJson(JsonObject json) {
    final cursor = json['nextCursor'];
    if (cursor != null && (cursor is! int || cursor < 0)) {
      throw const FormatException(
          'nextCursor must be a non-negative integer or null');
    }
    return DwoSessionPage(
      sessions: json.objectList('sessions'),
      nextCursor: cursor as int?,
    );
  }

  final List<JsonObject> sessions;
  final int? nextCursor;
}

final class DwoRpcClient {
  DwoRpcClient(this.transport);

  final DwoTransport transport;
  int _requestCounter = 0;

  Future<JsonObject> call(
    String method, {
    JsonObject params = const {},
    String? requestId,
  }) async {
    final id = requestId ?? _nextRequestId();
    return _asObject(await callValue(method, params: params, requestId: id));
  }

  Future<Object?> callValue(
    String method, {
    JsonObject params = const {},
    String? requestId,
  }) async {
    final id = requestId ?? _nextRequestId();
    final response = await transport.request(_request(id, method, params));
    return _resultValue(response, id);
  }

  Future<DwoCapabilities> capabilities({bool compact = false}) async =>
      DwoCapabilities.fromJson(await call('dwo.capabilities', params: {
        if (compact) 'compact': true,
      }));

  Future<JsonObject> hostBootstrap() => call('host.bootstrap');

  Future<JsonObject> watchSessionProgress(String id) =>
      call('session.progress.watch', params: {'sessionId': id});

  Future<void> unwatchSessionProgress() async {
    await callValue('session.progress.unwatch');
  }

  Future<JsonObject> clientPrefsGet() => call('client.prefs.get');

  Future<JsonObject> clientPrefsSet(JsonObject params, {String? requestId}) =>
      call('client.prefs.set', params: params, requestId: requestId);

  Future<JsonObject> onboardingGet() => call('onboarding.get');

  Future<JsonObject> onboardingSet(JsonObject params, {String? requestId}) =>
      call('onboarding.set', params: params, requestId: requestId);

  Future<JsonObject> daemonGet({bool healthOnly = false}) =>
      call('daemon.get', params: {if (healthOnly) 'healthOnly': true});

  Future<JsonObject> daemonSet(JsonObject params, {String? requestId}) =>
      call('daemon.set', params: params, requestId: requestId);

  Future<JsonObject> daemonStop({String? requestId}) =>
      call('daemon.stop', requestId: requestId);

  Future<JsonObject> websocketGet() => call('websocket.get');

  /// Read every page, preserving the list-returning convenience API.
  Future<List<JsonObject>> sessions({bool all = true, int limit = 100}) async {
    final sessions = <JsonObject>[];
    final seen = <int>{};
    int? cursor;
    do {
      final page = await sessionsPage(all: all, cursor: cursor, limit: limit);
      sessions.addAll(page.sessions);
      final next = page.nextCursor;
      if (next != null &&
          (!seen.add(next) || (cursor != null && next <= cursor))) {
        throw const FormatException('session.list cursor did not advance');
      }
      cursor = next;
    } while (cursor != null);
    return sessions;
  }

  Future<DwoSessionPage> sessionsPage({
    bool all = true,
    int? cursor,
    int limit = 100,
  }) async {
    if (limit <= 0) {
      throw ArgumentError.value(limit, 'limit', 'must be positive');
    }
    if (cursor != null && cursor < 0) {
      throw ArgumentError.value(cursor, 'cursor', 'must be non-negative');
    }
    return DwoSessionPage.fromJson(await call('session.list', params: {
      'all': all,
      'limit': limit,
      if (cursor != null) 'cursor': cursor,
    }));
  }

  Future<JsonObject> sessionGet(String sessionId) =>
      call('session.get', params: {'sessionId': sessionId});

  Future<List<String>> sessionArtifacts(String sessionId) async {
    final result = await call('session.artifacts', params: {'sessionId': sessionId});
    return List<String>.from(result['paths'] as List, growable: false);
  }

  Future<JsonObject> sessionAdd(JsonObject params, {String? requestId}) =>
      call('session.add', params: params, requestId: requestId);

  Future<JsonObject> sessionSet(
    String sessionId,
    JsonObject params, {
    String? requestId,
  }) =>
      call(
        'session.set',
        params: {'sessionId': sessionId, ...params},
        requestId: requestId,
      );

  Future<JsonObject> sessionDel(String sessionId, {String? requestId}) =>
      call('session.del',
          params: {'sessionId': sessionId}, requestId: requestId);

  Future<JsonObject> sessionWatch(
    String sessionId, {
    int? turns,
    int? spineLimit,
    String? afterTurnId,
    int? sinceSeq,
    bool coalesceDeltas = false,
  }) =>
      call('session.watch', params: {
        'sessionId': sessionId,
        if (coalesceDeltas) 'coalesceDeltas': true,
        if (turns != null) 'turns': turns,
        if (spineLimit != null) 'spineLimit': spineLimit,
        if (afterTurnId != null && afterTurnId.isNotEmpty)
          'afterTurnId': afterTurnId,
        if (sinceSeq != null) 'sinceSeq': sinceSeq,
      });

  Future<JsonObject> sessionUnwatch(String sessionId) =>
      call('session.unwatch', params: {'sessionId': sessionId});

  Future<JsonObject> sessionPrompt({
    String? sessionId,
    required String endpointId,
    required Object message,
    String? title,
    String? cwd,
    String? projectId,
    String? sectionId,
    String? policyMode,
    String? model,
    String? reasoning,
    bool? persistent,
    String? requestId,
  }) =>
      call(
        'session.prompt',
        params: {
          if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
          'endpointId': endpointId,
          'message': message,
          if (title != null) 'title': title,
          if (cwd != null) 'cwd': cwd,
          if (projectId != null) 'projectId': projectId,
          if (sectionId != null) 'sectionId': sectionId,
          if (policyMode != null) 'policyMode': policyMode,
          if (persistent != null) 'persistent': persistent,
          if (model != null) 'model': model,
          if (reasoning != null) 'reasoning': reasoning,
        },
        requestId: requestId,
      );

  /// Cancellation is scoped by session / turn. Unlike prompt and respond, the
  /// backend CancelParam deliberately has no endpointId field.
  Future<JsonObject> sessionCancel(String sessionId, {String? turnId}) =>
      call('session.cancel', params: {
        'sessionId': sessionId,
        if (turnId != null && turnId.isNotEmpty) 'turnId': turnId,
      });

  Future<JsonObject> sessionCompact(
    String sessionId, {
    required String endpointId,
  }) =>
      call('session.compact', params: {
        'sessionId': sessionId,
        'endpointId': endpointId,
      });

  Future<JsonObject> sessionResume(
    String sessionId, {
    required String endpointId,
  }) =>
      call('session.resume', params: {
        'sessionId': sessionId,
        'endpointId': endpointId,
      });

  Future<JsonObject> sessionRespondPermission({
    required String sessionId,
    required String endpointId,
    required String requestId,
    required bool allowed,
    String? reason,
  }) =>
      call('session.respond', params: {
        'kind': 'permission',
        'sessionId': sessionId,
        'endpointId': endpointId,
        'requestId': requestId,
        'allowed': allowed,
        if (reason != null) 'reason': reason,
      });

  Future<JsonObject> sessionRespondQuestionnaire({
    required String sessionId,
    required String endpointId,
    String? questionnaireId,
    List<String>? answers,
    bool? skip,
  }) =>
      call('session.respond', params: {
        'kind': 'questionnaire',
        'sessionId': sessionId,
        'endpointId': endpointId,
        if (questionnaireId != null) 'questionnaireId': questionnaireId,
        if (answers != null) 'answers': answers,
        'skip': skip ?? answers == null,
      });

  /// Read one versioned range relative to the session on the paired host.
  Future<JsonObject> workspaceRead({
    required String sessionId,
    required String path,
    required int offset,
    required int length,
    String? version,
  }) =>
      call('workspace.read', params: {
        'sessionId': sessionId,
        'path': path,
        'offset': offset,
        'length': length,
        if (version != null) 'version': version,
      });

  /// Start a desktop attachment upload. [owner] is either `session-<id>` for
  /// an existing session or `draft-<id>` before the first message creates one.
  Future<JsonObject> attachmentBegin({
    required String owner,
    required String name,
    required int size,
    String? requestId,
  }) =>
      call(
        'attachment.begin',
        params: {'owner': owner, 'name': name, 'size': size},
        requestId: requestId,
      );

  Future<JsonObject> attachmentChunk({
    required String uploadId,
    required int offset,
    required String data,
    String? requestId,
  }) =>
      call(
        'attachment.chunk',
        params: {'uploadId': uploadId, 'offset': offset, 'data': data},
        requestId: requestId,
      );

  Future<JsonObject> attachmentFinish(
    String uploadId, {
    String? requestId,
  }) =>
      call(
        'attachment.finish',
        params: {'uploadId': uploadId},
        requestId: requestId,
      );

  Future<JsonObject> attachmentAbort(
    String uploadId, {
    String? requestId,
  }) =>
      call(
        'attachment.abort',
        params: {'uploadId': uploadId},
        requestId: requestId,
      );

  Future<JsonObject> sessionTurnList(
    String sessionId, {
    int turns = 3,
    int? spineLimit,
    String? afterTurnId,
    int? sinceSeq,
  }) =>
      call('session.turn.list', params: {
        'sessionId': sessionId,
        'turns': turns,
        if (spineLimit != null) 'spineLimit': spineLimit,
        if (afterTurnId != null && afterTurnId.isNotEmpty)
          'afterTurnId': afterTurnId,
        if (sinceSeq != null) 'sinceSeq': sinceSeq,
      });

  Future<JsonObject> sessionTurnSpine(
    String sessionId, {
    String? beforeTurnId,
    int limit = 100,
  }) =>
      call('session.turn.list', params: {
        'sessionId': sessionId,
        'mode': 'spine',
        if (beforeTurnId != null && beforeTurnId.isNotEmpty)
          'beforeTurnId': beforeTurnId,
        'limit': limit,
      });

  Future<JsonObject> sessionPromptSuggest({
    required String sessionId,
    required String expectedTurnId,
    String? model,
    String? reasoning,
  }) =>
      call('session.prompt.suggest', params: {
        'sessionId': sessionId,
        'expectedTurnId': expectedTurnId,
        if (model != null && model.isNotEmpty) 'model': model,
        if (reasoning != null && reasoning.isNotEmpty) 'reasoning': reasoning,
      });

  Future<JsonObject> sessionPromptEdit({
    required String sessionId,
    required String turnId,
    required String messageId,
    required Object message,
    bool confirmRewind = false,
  }) =>
      call('session.prompt.edit', params: {
        'sessionId': sessionId,
        'turnId': turnId,
        'messageId': messageId,
        'message': message,
        'confirmRewind': confirmRewind,
      });

  Future<JsonObject> sessionFork(
    String sessionId, {
    String? turnId,
    int? turn,
    String? messageId,
  }) =>
      call('session.add', params: {
        'fromSessionId': sessionId,
        if (turnId != null) 'turnId': turnId,
        if (turn != null) 'turn': turn,
        if (messageId != null) 'messageId': messageId,
      });

  Future<Object?> sessionTurnHistory(
    String sessionId,
    String turnId, {
    int radius = 2,
  }) =>
      callValue('session.turn.list', params: {
        'sessionId': sessionId,
        'aroundTurnId': turnId,
        'radius': radius,
      });

  Future<JsonObject> sessionTurnSearch(
    String sessionId, {
    required String query,
    bool matchCase = false,
    bool wholeWord = false,
    bool useRegex = false,
  }) =>
      call('session.turn.list', params: {
        'sessionId': sessionId,
        'query': query,
        'matchCase': matchCase,
        'wholeWord': wholeWord,
        'useRegex': useRegex,
      });

  /// Read missed management events without replacing the live subscription.
  Future<DwoEventReplay> readEvents({
    required int cursor,
    String? bootId,
    int limit = 256,
    bool sessionState = false,
  }) async =>
      DwoEventReplay.fromJson(await call('event.read', params: {
        'cursor': cursor,
        if (bootId != null) 'bootId': bootId,
        'limit': limit,
        if (sessionState) 'sessionState': true,
      }));

  Future<DwoEventSubscription> subscribeEvents({
    int? cursor,
    String? bootId,
    int limit = 50,
    String? event,
    bool sessionState = false,
  }) async {
    final id = _nextRequestId();
    final raw = await transport.subscribe(
      _request(id, 'event.subscribe', {
        if (cursor != null) 'cursor': cursor,
        if (bootId != null) 'bootId': bootId,
        'limit': limit,
        if (event != null) 'event': event,
        if (sessionState) 'sessionState': true,
      }),
    );
    final replay = DwoEventReplay.fromJson(_result(raw.response, id));
    final events = raw.events
        .where((frame) => frame['method'] != null)
        .map(DwoEvent.fromEnvelope)
        .where((value) => event == null || value.name == event);
    return DwoEventSubscription(replay, events);
  }

  Future<void> close() => transport.close();

  JsonObject _request(String id, String method, JsonObject params) => {
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      };

  Object? _resultValue(JsonObject response, String requestId) {
    if (response['jsonrpc'] != '2.0' || response['id'] != requestId) {
      throw const FormatException('Dwo response does not match the request');
    }
    final error = response['error'];
    if (error is Map) {
      final value = Map<String, Object?>.from(error);
      throw DwoRpcException(
        value.string('code'),
        value.string('message'),
        value['data'],
      );
    }
    return response['result'];
  }

  JsonObject _result(JsonObject response, String requestId) =>
      _asObject(_resultValue(response, requestId));

  JsonObject _asObject(Object? value) {
    if (value is Map) return Map<String, Object?>.from(value);
    throw const FormatException('RPC result is not an object');
  }

  String _nextRequestId() =>
      'flutter-${DateTime.now().microsecondsSinceEpoch}-${_requestCounter++}';
}

extension on JsonObject {
  String string(String key) {
    final value = this[key];
    if (value is String) return value;
    throw FormatException('$key must be a string');
  }

  int integer(String key) {
    final value = this[key];
    if (value is int) return value;
    throw FormatException('$key must be an integer');
  }

  bool boolean(String key) {
    final value = this[key];
    if (value is bool) return value;
    throw FormatException('$key must be a boolean');
  }

  JsonObject object(String key) {
    final value = this[key];
    if (value is Map) return Map<String, Object?>.from(value);
    throw FormatException('$key must be an object');
  }

  List<JsonObject> objectList(String key) {
    final value = this[key];
    if (value is! List) throw FormatException('$key must be an array');
    return value.map((item) {
      if (item is! Map) throw FormatException('$key must contain objects');
      return Map<String, Object?>.from(item);
    }).toList();
  }

  List<String> stringList(String key) {
    final value = this[key];
    if (value is! List || value.any((item) => item is! String)) {
      throw FormatException('$key must be an array of strings');
    }
    return value.cast<String>();
  }
}
