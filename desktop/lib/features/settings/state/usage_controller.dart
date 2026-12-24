import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../model/usage_models.dart';

/// 调用 `usage.*` RPC 的薄封装；单测可覆写该 provider。
typedef UsageRpcCaller = Future<Map<String, Object?>> Function(
  String method, [
  Map<String, Object?> params,
]);

final usageRpcCallerProvider = Provider<UsageRpcCaller?>((ref) {
  final connection = ref.watch(daemonConnectionProvider);
  if (connection == null) return null;
  final repo = DaemonRepository(connection);
  return (method, [params = const {}]) => repo.object(method, params);
});

/// 年度热力图和顶部汇总，不读取整年的会话细节。
final usageOverviewProvider = FutureProvider.autoDispose<UsageSummary?>((
  ref,
) async {
  final call = ref.watch(usageRpcCallerProvider);
  if (call == null) return null;
  return UsageSummary.fromJson(await call('usage.get'));
});

/// 结束日期为 daemon 的日历日期（`YYYY-MM-DD`）。趋势图和热力图只关心区间，
/// 选中某一天不该让它们的查询键变化，否则图表会重新加载并重播进场动画。
typedef UsagePeriodKey = ({int days, String endDate});

final usagePeriodProvider = FutureProvider.autoDispose
    .family<UsageSummary?, UsagePeriodKey>((ref, query) async {
      final call = ref.watch(usageRpcCallerProvider);
      if (call == null) return null;
      final data = await call('usage.period.get', {
        'days': query.days,
        'endDate': query.endDate,
      });
      return UsageSummary.fromJson(data);
    });

/// 下钻到某一天时只有「按会话」列表需要按日重算，趋势图沿用整段区间。
typedef UsageDaySessionsKey = ({int days, String endDate, String date});

final usageDaySessionsProvider = FutureProvider.autoDispose
    .family<UsageSummary?, UsageDaySessionsKey>((ref, query) async {
      final call = ref.watch(usageRpcCallerProvider);
      if (call == null) return null;
      final data = await call('usage.period.get', {
        'days': query.days,
        'endDate': query.endDate,
        'date': query.date,
      });
      return UsageSummary.fromJson(data);
    });
