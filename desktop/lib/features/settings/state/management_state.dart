import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../../l10n/dwo_l10n.dart';

/// Merge bursts into one trailing refresh. A new connection or query scope
/// starts its own queue immediately, even if the previous RPC is still blocked.
class ManagementRefresh {
  int _generation = 0;
  Future<void>? _active;
  bool _pending = false;

  void invalidate() {
    _generation++;
    _active = null;
    _pending = false;
  }

  bool isCurrent(int generation) => generation == _generation;

  Future<void> run(Future<void> Function(int generation) load) {
    final active = _active;
    if (active != null) {
      _pending = true;
      return active;
    }
    final generation = _generation;
    return _active = Future.microtask(() async {
      try {
        while (isCurrent(generation)) {
          _pending = false;
          await load(generation);
          if (!_pending) break;
        }
      } finally {
        if (isCurrent(generation)) _active = null;
      }
    });
  }
}

class ManagementStatus {
  const ManagementStatus({this.loading = false, this.busy = false, this.error});
  final bool loading;
  final bool busy;
  final String? error;
}

class ManagementStatusController extends Notifier<ManagementStatus> {
  ManagementStatusController(this.scope);
  final String scope;
  @override
  ManagementStatus build() => const ManagementStatus();
  void set(ManagementStatus value) => state = value;
}

final managementStatusProvider =
    NotifierProvider.family<
      ManagementStatusController,
      ManagementStatus,
      String
    >(ManagementStatusController.new);

final managementSupportsProvider = Provider.family<bool, String>((ref, method) {
  final fixture = ref.watch(managementFixtureProvider);
  return fixture?.supports(method) ??
      ref.watch(daemonConnectionProvider)?.supports(method) ??
      false;
});

/// Test-only command boundary. Production never provides this provider; fixture
/// tests can exercise controller/UI behavior without a socket or daemon call.
class ManagementFixture {
  const ManagementFixture({required this.methods, required this.execute});
  final Set<String> methods;
  final Future<bool> Function(String method, Map<String, Object?> params)
  execute;
  bool supports(String method) => methods.contains(method);
}

final managementFixtureProvider = Provider<ManagementFixture?>((ref) => null);

/// 同一个 management scope 的写命令排队执行。
///
/// 以前是「busy 就直接返回 false」：快速改两个设置、或者连着拨两个任务开关时，
/// 第二个会被静默丢掉（而调用方往往已经乐观改了 UI，只好再回滚）。排队之后
/// 两次都真正落到 daemon，后一次看到的是前一次写完的状态。
class ManagementCommandQueue {
  Future<void> _tail = Future.value();

  Future<bool> run(Future<bool> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

final managementCommandQueueProvider =
    Provider.family<ManagementCommandQueue, String>(
      (ref, scope) => ManagementCommandQueue(),
    );

/// Commands publish errors, never optimistic success. The connection is captured
/// before any await so a result from a previous host cannot update the new host.
class ManagementClient {
  ManagementClient(this.ref, this.scope);
  final Ref ref;
  final String scope;

  bool supports(String method) =>
      ref.read(managementFixtureProvider)?.supports(method) ??
      ref.read(daemonConnectionProvider)?.supports(method) ??
      false;

  Future<bool> command(
    String method,
    Map<String, Object?> params, {
    Future<void> Function()? reload,
    void Function(Object? value)? onResult,
    void Function(Object error)? onError,
  }) {
    final fixture = ref.read(managementFixtureProvider);
    final connection = ref.read(daemonConnectionProvider);
    final queue = ref.read(managementCommandQueueProvider(scope));
    return queue.run(
      () => _command(
        method,
        params,
        fixture: fixture,
        connection: connection,
        reload: reload,
        onResult: onResult,
        onError: onError,
      ),
    );
  }

  Future<bool> _command(
    String method,
    Map<String, Object?> params, {
    required ManagementFixture? fixture,
    required DaemonConnection? connection,
    Future<void> Function()? reload,
    void Function(Object? value)? onResult,
    void Function(Object error)? onError,
  }) async {
    // 排队期间换了主机：这条命令不再属于当前连接，别落到新主机上。
    if (!ref.mounted ||
        (fixture == null && ref.read(daemonConnectionProvider) != connection)) {
      return false;
    }
    final status = ref.read(managementStatusProvider(scope).notifier);
    status.set(const ManagementStatus(busy: true));
    try {
      if (fixture != null) {
        if (!fixture.supports(method)) {
          throw UnsupportedError(
            DwoL10n.current.isEnglish
                ? 'Fixture does not support $method'
                : 'fixture 不支持 $method',
          );
        }
        final success = await fixture.execute(method, params);
        if (success) await reload?.call();
        return success;
      }
      if (connection == null) {
        throw StateError(DwoL10n.translate('尚未连接 daemon'));
      }
      if (!connection.supports(method)) {
        throw UnsupportedError(DwoL10n.current.daemonUnsupported(method));
      }
      final value = await ref
          .read(daemonRepositoryProvider)
          .value(method, params)
          .timeout(const Duration(seconds: 8));
      if (!ref.mounted || ref.read(daemonConnectionProvider) != connection) {
        return false;
      }
      onResult?.call(value);
      // A management write already emits a daemon event.  Do not force a
      // connection revision here: settings pages are mounted forms, and a
      // revision bump rebuilds the whole settings provider on every Enter.
      // Callers that need fresh remote inventory provide an explicit `reload`.
      await reload?.call();
      return true;
    } catch (error) {
      if (ref.mounted &&
          (fixture != null ||
              ref.read(daemonConnectionProvider) == connection)) {
        fail(error, onError: onError);
      }
      return false;
    } finally {
      if (ref.mounted &&
          (fixture != null ||
              ref.read(daemonConnectionProvider) == connection)) {
        final error = ref.read(managementStatusProvider(scope)).error;
        status.set(ManagementStatus(error: error));
      }
    }
  }

  void fail(Object error, {void Function(Object error)? onError}) {
    if (!ref.mounted) return;
    ref
        .read(managementStatusProvider(scope).notifier)
        .set(ManagementStatus(error: error.toString()));
    if (onError != null) {
      onError(error);
    } else {
      ref.read(toastProvider.notifier).show(error.toString(), isError: true);
    }
  }
}
