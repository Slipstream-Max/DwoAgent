import 'package:flutter_riverpod/flutter_riverpod.dart';

/// hero 那句大字里选中的项目。
///
/// 两个选择弹层选中后写这里，`NewSessionBody` 读这里 —— 跟壳层的 `ShellState`
/// （管会话树 + 浮层）分开，这俩只是 hero 的文案状态。
class NewSessionProject extends Notifier<String> {
  NewSessionProject({this.initialName = ''});

  final String initialName;

  @override
  String build() => initialName;

  void select(String name) => state = name;
}

final newSessionProjectProvider = NotifierProvider<NewSessionProject, String>(
  NewSessionProject.new,
);

/// hero 那句大字里选中的分区。
class NewSessionSection extends Notifier<String> {
  @override
  String build() => '看板分区';

  void select(String name) => state = name;
}

final newSessionSectionProvider = NotifierProvider<NewSessionSection, String>(
  NewSessionSection.new,
);
