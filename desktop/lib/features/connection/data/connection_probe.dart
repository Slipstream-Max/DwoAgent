import '../model/connection_profile.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../daemon/daemon_connection.dart';
import 'connection_repository.dart';

/// 一次“测试连接”的结果。
class ProbeResult {
  const ProbeResult.success(this.latency) : error = null;

  const ProbeResult.failure(this.error) : latency = null;

  final Duration? latency;
  final String? error;

  bool get ok => error == null;
}

/// 探测某个连接是否可用。
///
/// 通过共享连接读取能力和健康状态；聊天复用连接，进入会话时协商 ACP v2。
abstract interface class ConnectionProbe {
  Future<ProbeResult> probe({
    required ConnectionProfile profile,
    String? address,
    String? token,
  });
}

class DaemonConnectionProbe implements ConnectionProbe {
  const DaemonConnectionProbe(this.connector);
  final DaemonConnector connector;

  @override
  Future<ProbeResult> probe({
    required ConnectionProfile profile,
    String? address,
    String? token,
  }) async {
    final stopwatch = Stopwatch()..start();
    DaemonConnection? connection;
    try {
      connection = await connector.open(
        profile.copyWith(address: address),
        ConnectionCredentials(token: token),
      );
      return ProbeResult.success(stopwatch.elapsed);
    } catch (error) {
      return ProbeResult.failure(error.toString());
    } finally {
      await connection?.close();
    }
  }
}

/// 假握手：本机总是通，远程固定 12ms（与设计稿 Status Pill 一致）。
///
/// 让 UI 能先把「测试中 → 已连接 12ms → 失败」三态跑通。
class MockConnectionProbe implements ConnectionProbe {
  const MockConnectionProbe({this.latency = const Duration(milliseconds: 12)});

  final Duration latency;

  @override
  Future<ProbeResult> probe({
    required ConnectionProfile profile,
    String? address,
    String? token,
  }) async {
    await Future<void>.delayed(latency);
    if (profile.isLocal) return ProbeResult.success(latency);
    if ((address ?? profile.address ?? '').isEmpty) {
      return ProbeResult.failure(DwoL10n.translate('地址不能为空'));
    }
    if (token?.trim().isEmpty ?? true) {
      return ProbeResult.failure(DwoL10n.translate('Token 不能为空'));
    }
    return ProbeResult.success(latency);
  }
}
