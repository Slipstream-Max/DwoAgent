import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:dwo_desktop/features/board/state/board_rules_state.dart';
import 'package:dwo_desktop/features/shell/state/new_session_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'management_mock_data.dart';

/// Explicit UI fixtures. Production providers never select these implicitly.
///
/// [controller] 换掉壳层那台 fixture 控制器（riverpod 不许同一个 provider 被
/// 覆盖两次，要换得整份重排 —— 跟 `managementFixtures` 的 `settings` 同一
/// 套路）：比如 Work 范围要摆一条**跑着**的未分类会话，就换一台塞了
/// `workSessions` 的。
List<Override> shellFixtures({ShellController Function()? controller}) => [
  shellControllerProvider.overrideWith(
    controller ?? () => _FixtureShellController(),
  ),
  newSessionProjectProvider.overrideWith(
    () => NewSessionProject(initialName: 'dwoagent'),
  ),
  boardRulesProvider('dwoagent')
      .overrideWith(() => _FixtureBoardRules('dwoagent')),
];

final List<Override> shellFixtureOverrides = shellFixtures();

class _FixtureShellController extends ShellController {
  _FixtureShellController() : super(fixtureMode: true);
}

class _FixtureBoardRules extends BoardRulesText {
  _FixtureBoardRules(super.projectId);

  @override
  String build() => boardRuleText;

  @override
  Future<bool> save(String text) async {
    state = text;
    return true;
  }
}
