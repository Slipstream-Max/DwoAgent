import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/todo_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/model_directory.dart';
import 'package:dwo_desktop/features/shell/state/model_options.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/state/todo_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import 'shell_fixtures.dart';

Widget harness(Widget child, {Brightness brightness = Brightness.dark}) =>
    ProviderScope(
      overrides: guiFixtureOverrides,
      child: MaterialApp(
        theme: dwoMaterialTheme(
          brightness,
        ).copyWith(platform: TargetPlatform.windows),
        home: child,
        builder: (context, child) => Material(type: MaterialType.transparency, child: child),
      ),
    );

/// Deterministic content for GUI layout tests; submission tests use a fake host.
final List<Override> guiModelFixtureOverrides = guiModelFixtures();

/// 模型目录那两块浮层数据（`model.available` 的目录 + `default` 段）。
///
/// 默认目录跟 [shellModelCatalog] 同款（id 就是名字），[models] 可以换成
/// 别的形状 —— riverpod 不许同一个 provider 被覆盖两次，要换某组 fixture
/// 数据就得整份重排（见 [guiFixtures]）。[defaultModel] / [defaultReasoning]
/// 是 daemon 给新会话的默认（壳层「没挑过就显示默认」靠它）。
List<Override> guiModelFixtures({
  List<Map<String, Object?>>? models,
  String defaultModel = 'GPT 5.6 Sol',
  String defaultReasoning = 'off',
}) => [
  sessionModelDirectoryProvider.overrideWith(
    (ref) async => SessionModelDirectory(
      models: models ?? _guiModelDirectory,
      defaultModel: defaultModel,
      defaultReasoning: defaultReasoning,
    ),
  ),
  activeReasoningOptionsProvider.overrideWithValue([
    for (final value in [
      ShellReasoning.auto,
      ShellReasoning.off,
      ShellReasoning.high,
      ShellReasoning.max,
    ])
      <String, Object?>{'value': value.name, 'name': value.label},
  ]),
];

final List<Map<String, Object?>> _guiModelDirectory = [
  for (final provider in shellModelCatalog)
    for (final model in provider.models)
      <String, Object?>{'id': model, 'name': model, 'provider': provider.name},
];

final List<Override> guiFixtureOverrides = guiFixtures();

List<Override> guiFixtures({
  List<ShellChatTurn> conversation = shellChatConversation,
  List<Map<String, Object?>>? models,
  String defaultModel = 'GPT 5.6 Sol',
  String defaultReasoning = 'off',
  ShellController Function()? controller,
}) => [
  ...shellFixtures(controller: controller),
  ...guiModelFixtures(
    models: models,
    defaultModel: defaultModel,
    defaultReasoning: defaultReasoning,
  ),
  chatConversationProvider.overrideWith(
    () => ChatConversation(initial: conversation),
  ),
  shellTodoProvider.overrideWith(
    () => ShellTodoController(initial: ShellTodoView(todo: shellTodoMock)),
  ),
];
