import 'dart:async';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// These maps follow Host's Rust Project, SessionStatusSnapshot and SessionHeader
/// serialization (camelCase envelopes, snake_case record fields).
JsonObject record(
  String id, {
  String? parent,
  String title = 'Session',
  bool conversation = false,
}) => {
  'info': {
    'id': id,
    'title': title,
    'cwd': '/repo',
    'mode': 'confirm',
    'parent_session_id': parent,
    'workspace': {'kind': 'managed'},
  },
  'llm': {'model': 'provider/model', 'reasoning': 'high'},
  'has_conversation': conversation,
};

JsonObject project() => {
  'id': 'p',
  'name': 'Project',
  'pwd': '/repo',
  'defaultSectionId': 'a',
  'sections': [
    {'id': 'a', 'name': 'First', 'color': '#123456', 'order': 0},
    {'id': 'b', 'name': 'Second', 'color': '#654321', 'order': 1},
  ],
  'sessionAssignments': <JsonObject>[
    {'sessionId': 'root', 'sectionId': 'a'},
  ],
};

JsonObject secondProject() => {
  'id': 'p2',
  'name': 'Second Project',
  'pwd': '/repo2',
  'defaultSectionId': 'c',
  'sections': [
    {'id': 'c', 'name': '默认', 'color': '#123456', 'order': 0},
  ],
  'sessionAssignments': <JsonObject>[],
};

class MemoryTransport implements DwoTransport {
  final calls = <JsonObject>[];
  final projects = <JsonObject>[project()];
  final records = <String, JsonObject>{
    'root': record('root', conversation: true),
    'child': record('child', parent: 'root'),
    'work': record('work', title: 'Unassigned'),
  };

  /// `session.list` 带 `archived: true` 的那批（归档会话）。
  final archivedRecords = <JsonObject>[];

  String? failMethod;
  String? failOnceMethod;
  String? blockMethod;
  Completer<void>? blocker;
  int sequence = 0;
  bool canonicalizeModel = false;
  JsonObject? defaultSelection = {'model': 'mock/default-model', 'reasoning': 'low'};

  Iterable<JsonObject> named(String method) =>
      calls.where((c) => c['method'] == method);

  @override
  Future<JsonObject> request(JsonObject envelope) async {
    calls.add(envelope);
    final method = envelope['method'] as String;
    final params = Map<String, Object?>.from(envelope['params'] as Map);
    if (method == blockMethod) await blocker!.future;
    if (method == failMethod) {
      return {
        'jsonrpc': '2.0',
        'id': envelope['id'],
        'error': {
          'code': 'invalid_request',
          'message': 'section still owns sessions',
        },
      };
    }
    if (method == failOnceMethod) {
      failOnceMethod = null;
      return {
        'jsonrpc': '2.0',
        'id': envelope['id'],
        'error': {
          'code': 'invalid_request',
          'message': 'section still owns sessions',
        },
      };
    }
    final Object? result;
    switch (method) {
      case 'project.list':
        result = projects;
      case 'session.list':
        if (params['archived'] == true) {
          result = {'sessions': archivedRecords, 'nextCursor': null};
        } else {
          final ids = records.keys.toList();
          final cursor = (params['cursor'] as num?)?.toInt() ?? 0;
          result = {
            'sessions': ids.skip(cursor).take(2).map((id) {
              final info = records[id]!['info'] as Map;
              final llm = records[id]!['llm'] as Map;
              return {
                'sessionId': id,
                'title': info['title'],
                'cwd': info['cwd'],
                'parentSessionId': info['parent_session_id'],
                'status': 'idle',
                'policy': info['mode'],
                if (info.containsKey('persistent'))
                  'persistent': info['persistent'],
                'model': llm['model'],
                'reasoning': llm['reasoning'],
                'hasConversation': records[id]!['has_conversation'] == true,
              };
            }).toList(),
            'nextCursor': cursor + 2 < ids.length ? cursor + 2 : null,
          };
        }
      case 'session.get':
        result = {
          'record': records[params['sessionId']],
          'phase': 'idle',
          'activeTurnId': null,
        };
      case 'config.get':
        result = {
          'models': {
            'default': defaultSelection,
          },
        };
      case 'config.set':
        defaultSelection = (params['models'] as Map)['default'] as JsonObject;
        result = {'models': {'default': defaultSelection}};
      case 'provider.list.all':
        result = {
          'providers': <String, Object?>{},
          'presets': <String, Object?>{},
        };
      case 'model.family.list.active':
        result = {
          'families': <String, Object?>{},
          'builtinFamilies': <String, Object?>{},
          'customFamilies': <Object>[],
          'customModels': <String, Object?>{},
          'catalogRefs': <String, Object?>{},
        };
      case 'model.catalog.get':
        result = {'available': false, 'modelCount': 0};
      case 'prompt.list':
        result = {'files': <Object>[], 'prompts': <String, Object?>{}};
      case 'daemon.get':
        result = {'healthy': true, 'autostart': false};
      case 'websocket.get':
        result = <String, Object?>{};
      case 'channel.list':
        result = <Object>[];
      case 'model.list.available':
        result = {
          'default': defaultSelection,
          'models': [
            {
              'id': 'mock/default-model',
              'name': 'Mock Default',
              'provider': 'mock',
              'reasoning': [
                {'id': 'low', 'name': 'Low'},
                {'id': 'high', 'name': 'High'},
              ],
              'defaultReasoning': 'low',
            },
            {
              'id': 'mock/grok',
              'name': 'Mock Grok',
              'provider': 'mock',
              'reasoning': [
                {'id': 'low', 'name': 'Low'},
                {'id': 'medium', 'name': 'Medium'},
                {'id': 'high', 'name': 'High'},
              ],
              'defaultReasoning': 'high',
            },
            {
              'id': 'mock/plain',
              'name': 'Mock Plain',
              'provider': 'mock',
              'reasoning': <Object>[],
              'defaultReasoning': 'auto',
            },
          ],
        };
      case 'session.add':
      case 'session.prompt' when params['sessionId'] == null:
        final id = 'created-${++sequence}';
        records[id] = record(
          id,
          title: params['title'] as String? ?? 'New Session',
        );
        if (params['projectId'] != null) {
          (projects.first['sessionAssignments'] as List).add({
            'sessionId': id,
            'sectionId': params['sectionId'],
          });
        }
        if (params.containsKey('persistent')) {
          (records[id]!['info'] as Map)['persistent'] = params['persistent'];
        }
        if (params.containsKey('policyMode')) {
          (records[id]!['info'] as Map)['mode'] = params['policyMode'];
          records[id]!['llm'] = {
            'model': params['model'],
            'reasoning': params['reasoning'],
          };
        }
        result = {
          'sessionId': id,
          'usage': {},
          if (params.containsKey('policyMode')) 'session': records[id],
        };
      case 'session.set':
        final target = records[params['sessionId']]!;
        final info = target['info'] as Map;
        final llm = target['llm'] as Map;
        if (params.containsKey('title')) info['title'] = params['title'];
        if (params.containsKey('persistent')) {
          info['persistent'] = params['persistent'];
        }
        if (params.containsKey('policyMode')) info['mode'] = params['policyMode'];
        if (params.containsKey('reasoning')) {
          llm['reasoning'] = params['reasoning'];
        }
        if (params.containsKey('model')) {
          llm['model'] = canonicalizeModel
              ? 'canonical/model'
              : params['model'];
          llm['reasoning'] = 'max';
        }
        result = {'updated': true, 'session': target};
      case 'session.del':
        records.remove(params['sessionId']);
        result = {'deleted': true};
      case 'project.set':
        projects.first['name'] = params['name'];
        result = projects.first;
      case 'project.session.set':
        final assignments = projects.first['sessionAssignments'] as List;
        assignments.removeWhere(
          (a) => (a as Map)['sessionId'] == params['sessionId'],
        );
        if (params['projectId'] != null) {
          assignments.add({
            'sessionId': params['sessionId'],
            'sectionId': params['sectionId'],
          });
          result = assignments.last;
        } else {
          result = {'sessionId': params['sessionId'], 'projectId': null};
        }
      case 'project.del':
        projects.clear();
        result = {'deleted': true};
      case 'project.section.add':
        result = {'updated': true};
      case 'project.section.set':
        if (params.containsKey('position') || params.containsKey('order')) {
          result = projects.first['sections'];
        } else {
          result = {'updated': true};
        }
      case 'project.section.del':
        result = {'deleted': true};
      default:
        throw StateError('Unexpected RPC: $method');
    }
    return {'jsonrpc': '2.0', 'id': envelope['id'], 'result': result};
  }

  @override
  Future<void> close() async {}

  @override
  Future<DwoRawSubscription> subscribe(JsonObject envelope) =>
      throw UnimplementedError();
}

DaemonConnection connection(
  MemoryTransport transport, {
  String id = 'host',
  bool sessionAddConfig = false,
  bool sessionPersistent = false,
  List<String> methods = const [],
  String? pairingHostId,
  String? address,
}) => DaemonConnection(
  profile: ConnectionProfile(
    id: id,
    name: id,
    address: address ?? 'ws://$id:8787',
    pairingHostId: pairingHostId,
  ),
  rpc: DwoRpcClient(transport),
  capabilities: DwoCapabilities(
    protocolVersion: 4,
    requestIds: true,
    structuredErrors: true,
    eventCursor: true,
    sessionAddConfig: sessionAddConfig,
    sessionPersistent: sessionPersistent,
    methods: methods,
    methodSpecs: const [],
    events: const [],
  ),
);

class Link extends Notifier<DaemonConnection?> {
  @override
  DaemonConnection? build() => null;
  void set(DaemonConnection? value) => state = value;
}

final linkProvider = NotifierProvider<Link, DaemonConnection?>(Link.new);

/// 读盘卡住，专门用来复现「启动读顺序偏好」和「用户已经拖了」的竞态。
class DelayedStorage extends InMemoryStorage {
  DelayedStorage(super.seed);

  final gate = Completer<void>();

  @override
  Future<Object?> read(String key) async {
    await gate.future;
    return super.read(key);
  }
}

Future<void> drain() async {
  for (var i = 0; i < 30; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
