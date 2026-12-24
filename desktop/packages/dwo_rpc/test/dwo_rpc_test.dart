import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dwo_rpc/dwo_rpc.dart';

final class FakeTransport implements DwoTransport {
  JsonObject? lastRequest;

  @override
  Future<JsonObject> request(JsonObject envelope) async {
    lastRequest = envelope;
    return {
      'jsonrpc': '2.0',
      'id': envelope['id'],
      'result': <String, Object?>{'healthy': true},
    };
  }

  @override
  Future<DwoRawSubscription> subscribe(JsonObject envelope) async {
    lastRequest = envelope;
    return DwoRawSubscription(
      {
        'jsonrpc': '2.0',
        'id': envelope['id'],
        'result': <String, Object?>{
          'cursor': 0,
          'nextCursor': 1,
          'oldestCursor': 1,
          'truncated': false,
          'events': [
            {
              'seq': 1,
              'event': 'config.changed',
              'params': <String, Object?>{},
            },
          ],
        },
      },
      Stream.value({
        'jsonrpc': '2.0',
        'method': 'config.changed',
        'params': {
          'seq': 2,
          'params': {'source': 'profile'},
        },
      }),
    );
  }

  @override
  Future<void> close() async {}
}

final class ErrorTransport implements DwoTransport {
  @override
  Future<JsonObject> request(JsonObject envelope) async => {
        'jsonrpc': '2.0',
        'id': envelope['id'],
        'error': <String, Object?>{
          'code': 'invalid_params',
          'message': 'websocket.bind must be an IP address',
          'data': <String, Object?>{'field': 'bind'},
        },
      };

  @override
  Future<DwoRawSubscription> subscribe(JsonObject envelope) =>
      throw UnimplementedError();

  @override
  Future<void> close() async {}
}

Future<void> main() async {
  final transport = FakeTransport();
  final client = DwoRpcClient(transport);
  final status = await client.daemonGet();
  assert(status['healthy'] == true);
  assert(!transport.lastRequest!.containsKey('route'));

  final subscription = await client.subscribeEvents(cursor: 0);
  assert(subscription.replay.events.single.seq == 1);
  assert(subscription.replay.events.single.isReplay);
  final event = await subscription.events.first;
  assert(!event.isReplay);
  assert(event.seq == 2);
  assert(event.name == 'config.changed');
  assert(event.params['source'] == 'profile');

  await client.call(
    'schedule.add',
    params: {
      'projectId': 'project-dwoagent',
      'entry': {'name': 'daily-brief'},
    },
    requestId: 'schedule-add-1',
  );
  assert(transport.lastRequest?['method'] == 'schedule.add');
  assert(transport.lastRequest?['id'] == 'schedule-add-1');

  // A missing capability must keep the control hidden on older hosts.
  final caps = <String, Object?>{
    'protocolVersion': 4,
    'requestIds': true,
    'structuredErrors': true,
    'eventCursor': true,
    'methods': ['session.set'],
    'methodSpecs': [],
    'events': [],
  };
  assert(!DwoCapabilities.fromJson(caps).sessionPersistent);
  caps['sessionPersistent'] = true;
  assert(DwoCapabilities.fromJson(caps).sessionPersistent);
  for (final value in <bool?>[null, false, true]) {
    await client.sessionPrompt(
      endpointId: 'desktop-test',
      message: 'hello',
      persistent: value,
    );
    final params = transport.lastRequest?['params'] as JsonObject;
    assert(params.containsKey('persistent') == (value != null));
    assert(params['persistent'] == value);
  }

  await client.sessionPromptSuggest(
    sessionId: 'session-1',
    expectedTurnId: 'turn-1',
    model: 'deepseek/deepseek-flash',
    reasoning: 'max',
  );
  final suggestionParams = transport.lastRequest?['params'] as JsonObject;
  assert(transport.lastRequest?['method'] == 'session.prompt.suggest');
  assert(suggestionParams['sessionId'] == 'session-1');
  assert(suggestionParams['expectedTurnId'] == 'turn-1');
  assert(suggestionParams['model'] == 'deepseek/deepseek-flash');
  assert(suggestionParams['reasoning'] == 'max');

  // The same JSON is parsed by the real Rust CancelParam/SessionRespondParam
  // in dwo-host. Changing either side without the other breaks the contract.
  final contracts = jsonDecode(
    File.fromUri(
      Platform.script.resolve('session_request_contract.json'),
    ).readAsStringSync(),
  ) as List<dynamic>;
  for (final raw in contracts) {
    final contract = raw as JsonObject;
    switch (contract['name']) {
      case 'cancel':
        await client.sessionCancel('session-1');
      case 'cancel-current-turn':
        await client.sessionCancel('session-1', turnId: 'turn-1');
      case 'questionnaire-default-skip':
        await client.sessionRespondQuestionnaire(
          sessionId: 'session-1',
          endpointId: 'desktop-test',
        );
      case 'questionnaire-skip':
        await client.sessionRespondQuestionnaire(
          sessionId: 'session-1',
          endpointId: 'desktop-test',
          questionnaireId: 'questionnaire-1',
          skip: true,
        );
      case 'questionnaire-answer':
        await client.sessionRespondQuestionnaire(
          sessionId: 'session-1',
          endpointId: 'desktop-test',
          questionnaireId: 'questionnaire-1',
          answers: ['answer'],
        );
      default:
        throw StateError('Unknown request contract: ${contract['name']}');
    }
    assert(transport.lastRequest?['method'] == contract['method']);
    assert(
      jsonEncode(transport.lastRequest?['params']) ==
          jsonEncode(contract['params']),
      'Dart request differs from shared contract: ${contract['name']}',
    );
  }

  await client.sessionTurnList(
    'session-1',
    turns: 0,
    spineLimit: 100,
    afterTurnId: 'turn-1',
    sinceSeq: 7,
  );
  final turnParams = transport.lastRequest?['params'] as JsonObject;
  assert(transport.lastRequest?['method'] == 'session.turn.list');
  assert(turnParams['sessionId'] == 'session-1');
  assert(turnParams['spineLimit'] == 100);
  assert(turnParams['afterTurnId'] == 'turn-1');
  assert(turnParams['sinceSeq'] == 7);

  final errorClient = DwoRpcClient(ErrorTransport());
  try {
    await errorClient.call(
      'websocket.set',
      params: {'enabled': true, 'bind': 'localhost', 'port': 8787},
    );
    throw StateError('structured RPC error was not thrown');
  } on DwoRpcException catch (error) {
    assert(error.code == 'invalid_params');
    assert(error.message.contains('websocket.bind'));
    assert((error.data as JsonObject)['field'] == 'bind');
  }
}
