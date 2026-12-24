import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../daemon/daemon_connection.dart';
import '../../protocol/acp/acp_reducer.dart';
import '../shell/data/chat_file_transfer.dart';
import 'book.dart';

const _dataLimit = 512 * 1024;

Uri _webUri(Object? value) {
  final uri = value is String ? Uri.tryParse(value) : null;
  if (uri == null ||
      !{'https', 'http'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.toString().length > 4096) {
    throw const FormatException('Invalid Genui URL');
  }
  return uri;
}

Future<void> openUiLink(String url) async {
  final uri = _webUri(url);
  if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
    throw StateError('Could not open link');
  }
}

/// Host adapters intentionally have no route to the model tool registry.
/// Session reads use the owning transcript, even if another tab is focused.
class OpenUiTools {
  const OpenUiTools(this.id, this.session, this.connection);
  final String id;
  final AcpSessionView? Function() session;
  final DaemonConnection? Function() connection;

  Future<Object?> query(String name, UiValues params) async {
    if (name == 'http_json') return _http(_webUri(params['url']));
    if (name == 'file_data') {
      final path = params['path'];
      final host = connection();
      if (host == null ||
          path is! String ||
          path.trim().isEmpty ||
          path.length > 4096) {
        throw const FormatException('Invalid file');
      }
      final bytes = BytesBuilder(copy: false);
      await RemoteChatFile(host, id, path).transfer(
        write: bytes.add,
        cancelled: () => connection() != host,
        maxBytes: _dataLimit,
      );
      return decodeViewData(bytes.takeBytes(), params['format'] ?? 'json');
    }
    final current = session();
    if (current != null && current.sessionId != id) {
      throw StateError('Wrong Genui owner');
    }
    final raw = current?.plan?['entries'];
    final tasks = raw is List ? raw.whereType<Map>() : const <Map>[];
    final requested = params['limit'];
    final limit = requested is int ? requested.clamp(1, 200) : 50;
    final agents = current?.subagents.entries.toList().reversed.take(limit);
    final terminals = current?.terminals.values.toList().reversed.take(limit);
    return switch (name) {
      'session_status' => {
        'state': current?.state ?? 'idle',
        'running': current?.isRunning ?? false,
        'tasks': tasks.length,
        'completed': tasks.where((t) => t['status'] == 'completed').length,
        'agents': current?.subagents.length ?? 0,
        'terminals':
            current?.terminals.values
                .where((t) => t.exitStatus == null)
                .length ??
            0,
      },
      'session_usage' => current?.usage ?? const <String, Object?>{},
      'session_tasks' => [
        for (final task in tasks.take(limit))
          {
            'title': task['content'] ?? task['title'] ?? '',
            'status': task['status'],
            'priority': task['priority'],
          },
      ],
      'session_agents' => [
        if (agents != null)
          for (final item in agents)
            {
              'id': item.key,
              'title': item.value['title'] ?? item.value['name'] ?? 'Agent',
              'status': _agentState(item.value),
              'model': item.value['model'],
            },
      ],
      'session_terminals' => [
        if (terminals != null)
          for (final terminal in terminals)
            {
              'id': terminal.id,
              'title':
                  terminal.summary ?? terminal.command?.split('\n').first ?? '',
              'running': terminal.exitStatus == null,
              'exitCode': terminal.exitStatus?['exitCode'],
            },
      ],
      _ => throw UnsupportedError(name),
    };
  }

  static String _agentState(UiValues item) {
    final state = item['status'] ?? item['state'];
    if (state is String) return state;
    if (state is! Map) return 'idle';
    return switch (state['stopReason']) {
      'end_turn' => 'completed',
      'error' => 'failed',
      'cancelled' => 'cancelled',
      _ => state['state'] is String ? state['state'] as String : 'idle',
    };
  }

  Future<Object?> mutate(String name, UiValues params) =>
      openUiMutation(name, params);
}

/// Device-local actions need no session or connection in a detached window.
Future<Object?> openUiMutation(String name, UiValues params) async {
  if (name != 'copy_text') throw UnsupportedError(name);
  final text = params['text'];
  if (text is! String || text.length > 32768) {
    throw const FormatException('Invalid text');
  }
  await Clipboard.setData(ClipboardData(text: text));
  return const {'copied': true};
}

// Each automatic GET uses a fresh client, without ambient cookies or redirects.
Future<Object?> _http(Uri url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  Future<Object?> fetch() async {
    final request = await client.getUrl(url);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok ||
        response.contentLength > _dataLimit) {
      throw HttpException('Invalid Genui response', uri: url);
    }
    final data = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (data.length + chunk.length > _dataLimit) {
        throw const FormatException('Response too large');
      }
      data.add(chunk);
    }
    return decodeViewData(data.takeBytes(), 'json');
  }

  try {
    return await fetch().timeout(const Duration(seconds: 10));
  } finally {
    client.close(force: true);
  }
}

Object? decodeViewData(List<int> bytes, Object format) {
  if (bytes.length > _dataLimit) throw const FormatException('File too large');
  final text = utf8.decode(bytes);
  return switch (format) {
    'json' => jsonDecode(text),
    'text' => text,
    'csv' => _records(text),
    _ => throw const FormatException('Unsupported format'),
  };
}

// The first record provides the keys. Preserve strings such as 0012 and
// quoted line breaks. Bound rows and columns before building a widget tree.
List<UiValues> _records(String text) {
  List<String>? header;
  final result = <UiValues>[];
  final row = <String>[];
  final field = StringBuffer();
  bool quoted = false, closed = false;
  for (var i = 0; i <= text.length; i++) {
    final ch = i == text.length ? '\n' : text[i];
    if (quoted) {
      if (ch != '"') {
        field.write(ch);
        continue;
      }
      if (i + 1 < text.length && text[i + 1] == '"') {
        field.write('"');
        i++;
        continue;
      }
      quoted = false;
      closed = true;
      continue;
    }
    if (ch == ',' || ch == '\r' || ch == '\n') {
      if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      if (ch != ',' && row.isEmpty && field.isEmpty && !closed) continue;
      row.add(field.toString());
      if (row.length > 128) throw const FormatException('Too many columns');
      field.clear();
      closed = false;
      if (ch == ',') continue;
      if (header == null) {
        if (row.contains('') || row.toSet().length != row.length) {
          throw const FormatException('Invalid CSV header');
        }
        header = List.of(row);
      } else {
        if (header.length != row.length || result.length >= 4096) {
          throw const FormatException('Invalid CSV data');
        }
        result.add(Map.fromIterables(header, row));
      }
      row.clear();
    } else if (ch == '"' && field.isEmpty && !closed) {
      quoted = true;
    } else if (ch == '"' || closed) {
      throw const FormatException('Invalid CSV field');
    } else {
      field.write(ch);
    }
  }
  if (quoted) throw const FormatException('Unclosed CSV field');
  return result;
}
