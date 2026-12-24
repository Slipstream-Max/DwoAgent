import 'package:dwo_rpc/dwo_rpc.dart';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/daemon/daemon_repository.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';

/// 一份「照剧本回话」的 daemon —— 给 `pollBind` 这类直接走
/// `daemonRepositoryProvider` 的路径用（界面夹具那条线不碰 transport，
/// 这条补在中间层）。
///
/// 用法：`scriptedRepository({'channel.bind.poll': {'status': 'confirmed'}})`
/// 就能在界面测试里把绑定推进到某一格。
class ScriptedError {
  const ScriptedError(this.message, {this.code = 'internal_error'});

  final String code;
  final String message;
}

DaemonRepository scriptedRepository(
  Map<String, Object?> responses, {
  List<String> methods = const [],
  void Function(String method, Map<String, Object?> params)? onRequest,
  Future<void> Function()? onClose,
  bool local = false,
}) => DaemonRepository(
  DaemonConnection(
    // 「本机」那一档的行（自启动、电源计划）只对本机连接开放，测它们要看
    // `profile.isLocal`。
    profile: local
        ? const ConnectionProfile.local()
        : ConnectionProfile(
            id: 'scripted',
            name: 'scripted',
            address: 'ws://scripted:8787',
          ),
    rpc: DwoRpcClient(_ScriptedTransport(responses, onRequest, onClose)),
    capabilities: DwoCapabilities(
      protocolVersion: 4,
      requestIds: true,
      structuredErrors: true,
      eventCursor: true,
      methods: methods,
      methodSpecs: const [],
      events: const [],
    ),
  ),
);

class _ScriptedTransport implements DwoTransport {
  _ScriptedTransport(this.responses, this.onRequest, this.onClose);

  final Map<String, Object?> responses;
  final void Function(String method, Map<String, Object?> params)? onRequest;
  final Future<void> Function()? onClose;

  @override
  Future<JsonObject> request(JsonObject envelope) async {
    final method = envelope['method'] as String;
    onRequest?.call(
      method,
      Map<String, Object?>.from(envelope['params'] as Map? ?? const {}),
    );
    final result = responses[method];
    if (result is ScriptedError) {
      return {
        'jsonrpc': '2.0',
        'id': envelope['id'],
        'error': {'code': result.code, 'message': result.message},
      };
    }
    return {
      'jsonrpc': '2.0',
      'id': envelope['id'],
      if (result == null)
        'error': {
          'code': 'method_not_found',
          'message': 'scripted_repository 没给 $method 写剧本',
        }
      else
        'result': result,
    };
  }

  @override
  Future<void> close() async => await onClose?.call();

  @override
  Future<DwoRawSubscription> subscribe(JsonObject envelope) =>
      throw UnimplementedError();
}
