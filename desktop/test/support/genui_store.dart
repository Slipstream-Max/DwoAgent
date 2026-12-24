import 'dart:convert';

import 'package:dwo_desktop/features/openui/book.dart';

/// Minimal in-memory implementation for exercising desktop and mobile views.
/// It returns distinct copies, as the actual JSON-RPC boundary does.
class TestPages {
  TestPages([this.messages = const []]);
  final List<UiValues> messages;
  final pages = <String, UiValues>{};
  int next = 0;
  int conflicts = 0;

  UiValues create(String title, String source) {
    final id = 'pg_${++next}';
    return pages[id] = {
      'pageId': id,
      'title': title,
      'source': source,
      'updatedAtMs': next,
      'revision': 1,
      'stateRevision': 0,
      'overrides': <String, Object?>{},
      'baseline': <String, Object?>{},
    };
  }

  void revise(String id, String source, {String? title}) {
    final page = pages[id]!;
    page['source'] = source;
    if (title != null) page['title'] = title;
    page['revision'] = (page['revision'] as int) + 1;
    page['updatedAtMs'] = ++next;
  }

  Future<UiValues> call(String method, UiValues input) async {
    return jsonDecode(jsonEncode(_response(method, input))) as UiValues;
  }

  UiValues _response(String method, UiValues input) {
    if (method == 'session.openui.list') return {'views': messages};
    if (method == 'session.genui.list') {
      return {
        'pages': [
          for (final page in pages.values)
            if (input['pageId'] == null || input['pageId'] == page['pageId'])
              page,
        ],
      };
    }
    UiValues message(Map input) => messages.singleWhere(
      (msg) =>
          msg['messageId'] == input['messageId'] &&
          msg['blockIndex'] == input['blockIndex'],
    );
    void patch(UiValues record, Map patch, String rev) {
      final edits = record['overrides'] as Map;
      edits.addAll(patch['set'] as Map);
      (patch['remove'] as List).forEach(edits.remove);
      if (patch['baseline'] != null) record['baseline'] = patch['baseline'];
      record['submitted'] = patch['submitted'];
      record['submittedValues'] = patch['submittedValues'];
      record[rev] = (record[rev] as int) + 1;
    }

    if (method == 'session.openui.update') {
      final p = input['patch'] as Map;
      final record = message(p);
      patch(record, p, 'revision');
      return {'applied': true, ...record};
    }
    if (method != 'session.genui.manage') throw StateError(method);
    final command = input['command'] as Map;
    if (command['action'] == 'save') {
      final src = message(command);
      final page = create(command['title'] as String, src['source'] as String);
      page['originMessageId'] = src['messageId'];
      page['originBlockIndex'] = src['blockIndex'];
      page['overrides'] = Map.of(src['overrides'] as Map);
      page['baseline'] = Map.of(src['overrides'] as Map);
      return {'page': page, 'applied': true};
    }
    final id = command['pageId'];
    final page = pages[id]!;
    if (page['revision'] != command['expectedRevision'] ||
        (command['action'] == 'edit' &&
            (command['patch'] as Map)['expectedRevision'] !=
                page['stateRevision'])) {
      conflicts++;
      return {'applied': false, 'page': page};
    }
    switch (command['action']) {
      case 'edit':
        patch(page, command['patch'] as Map, 'stateRevision');
      case 'rename':
        revise(id, page['source'] as String, title: command['title'] as String);
      case 'delete':
        pages.remove(id);
      default:
        throw StateError('Unexpected operation $command');
    }
    return {
      'applied': true,
      'page': page,
      'deleted': command['action'] == 'delete',
    };
  }
}

UiValues chatView(String body, {String message = 'm', int index = 0}) => {
  'messageId': message,
  'blockIndex': index,
  'revision': 0,
  'recordedAtMs': 1,
  'overrides': <String, Object?>{},
  'baseline': <String, Object?>{},
  'source': body,
};
