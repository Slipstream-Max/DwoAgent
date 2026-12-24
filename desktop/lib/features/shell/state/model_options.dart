import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_repository.dart';
import '../../settings/model/model_choices.dart';
import 'model_directory.dart';
import 'shell_controller.dart';

export '../../settings/model/model_choices.dart' show modelDisplayName;

final activeReasoningOptionsProvider = Provider<List<Map<String, Object?>>>((
  ref,
) {
  final model = ref.watch(shellControllerProvider.select((s) => s.model));
  final directory =
      ref.watch(sessionModelDirectoryProvider).asData?.value ??
      SessionModelDirectory.empty;
  final selected = directory.modelById(model);
  return (selected?['reasoning'] as List? ?? []).whereType<Map>().map((raw) {
    final choice = jsonObject(raw);
    return {'value': choice['id'], 'name': choice['name'] ?? choice['id']};
  }).toList();
});

/// 壳层当前模型的显示名 —— 状态栏药丸和模型面板顶行共用：
/// `deepseek/deepseek-flash` 这类 id 在这儿换成目录里的名字。
///
/// 还没挂会话、也没挑过模型（崭新会话）时退回 **daemon 的默认模型** ——
/// 跟建会话时实际会用到的那个一致，药丸别空着只剩「· 档位」。
final activeModelDisplayNameProvider = Provider<String>((ref) {
  final model = ref.watch(shellControllerProvider.select((s) => s.model));
  final hasSession = ref.watch(
    shellControllerProvider.select((s) => s.activeTab?.sessionId != null),
  );
  final directory =
      ref.watch(sessionModelDirectoryProvider).asData?.value ??
      SessionModelDirectory.empty;
  final effective = model.isEmpty && !hasSession
      ? directory.defaultModel
      : model;
  return modelDisplayName(directory.models, effective);
});

/// 壳层当前模型的 id（不是显示名）：上下文预算要拿它去查窗口 / 压缩线。
///
/// 跟 [activeModelDisplayNameProvider] 同一套「崭新会话退回 daemon 默认」的
/// 规则，只是这里给出的仍然是 `provider/model` 那种 id。
final activeModelIdProvider = Provider<String>((ref) {
  final (tab, fallbackModel, _, _) = ref.watch(
    shellControllerProvider.select(
      (s) => (s.activeTab, s.model, s.reasoning, s.policy),
    ),
  );
  final model = tab == null
      ? fallbackModel
      : ref.read(shellControllerProvider.notifier).configForTab(tab).model;
  if (model.isNotEmpty) return model;
  if (tab?.sessionId != null) return model;
  final directory =
      ref.watch(sessionModelDirectoryProvider).asData?.value ??
      SessionModelDirectory.empty;
  return directory.defaultModel;
});
