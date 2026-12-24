import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../settings/state/management_state.dart';
import '../../../l10n/dwo_l10n.dart';

/// The string interface is retained for the existing board editor. Only an
/// acknowledged write changes its saved value; failures use the shared toast.
class BoardRulesText extends Notifier<String> {
  BoardRulesText(this.projectId);
  final String projectId;
  int _generation = 0;
  ManagementClient get _remote => ManagementClient(ref, 'rules:$projectId');

  @override
  String build() {
    ref.listen(daemonConnectionProvider, (_, next) {
      _generation++;
      state = '';
      unawaited(refresh());
    });
    Future.microtask(refresh);
    return '';
  }

  Future<void> refresh() async {
    final generation = ++_generation;
    if (!ref.mounted) return;
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    try {
      if (!_remote.supports('project.rule.get')) {
        throw UnsupportedError(DwoL10n.translate('当前 daemon 不支持项目规则'));
      }
      final result = await DaemonRepository(connection)
          .object('project.rule.get', {'projectId': projectId});
      if (ref.mounted &&
          ref.read(daemonConnectionProvider) == connection &&
          generation == _generation) {
        state = result['content'] as String? ?? '';
      }
    } catch (error) {
      if (ref.mounted &&
          ref.read(daemonConnectionProvider) == connection &&
          generation == _generation) {
        _remote.fail(error);
      }
    }
  }

  Future<bool> save(String text) => _remote.command('project.rule.set', {
    'projectId': projectId,
    'content': text,
  }, reload: refresh);
}

final boardRulesProvider =
    NotifierProvider.family<BoardRulesText, String, String>(BoardRulesText.new);
