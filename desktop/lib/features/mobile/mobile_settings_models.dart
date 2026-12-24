part of 'mobile_settings.dart';

String _modelName(WidgetRef ref, String model) {
  if (model.isEmpty) return DwoL10n.translate('选择模型');
  final entry = ref
      .read(settingsControllerProvider.notifier)
      .availableModels
      .where((m) => m['id'] == model)
      .firstOrNull;
  final name = entry?['name'];
  return name is String && name.isNotEmpty ? name : model.split('/').last;
}

Future<void> _pickPolicy(
  BuildContext context,
  WidgetRef ref,
  SettingsPolicyMode current,
) async {
  final next = await showMobileBottomSheet<SettingsPolicyMode>(
    context: context,
    builder: (sheet) => SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MobileSheetHeader(title: context.tr('默认权限策略')),
          for (final mode in const [
            SettingsPolicyMode.confirm,
            SettingsPolicyMode.fullAccess,
          ])
            ListTile(
              leading: Icon(
                mode == SettingsPolicyMode.confirm
                    ? FLucideIcons.shieldCheck
                    : FLucideIcons.shield,
                size: 20,
              ),
              title: Text(
                context.tr(mode.label),
                style: DwoText.rowTitle.copyWith(
                  color: context.dwo.textPrimary,
                ),
              ),
              subtitle: Text(
                context.tr(mode.description),
                style: DwoText.hint.copyWith(color: context.dwo.textSecondary),
              ),
              trailing: current == mode
                  ? Icon(FLucideIcons.check, color: context.dwo.accent)
                  : null,
              onTap: () => Navigator.of(sheet).pop(mode),
            ),
          const SizedBox(height: 14),
        ],
      ),
    ),
  );
  if (next != null && next != current && context.mounted) {
    await ref.read(settingsControllerProvider.notifier).setPolicyMode(next);
  }
}

Widget _defaultModelRow(
  BuildContext context,
  WidgetRef ref,
  SettingsSnapshot settings,
) => _modelPickerRow(
  context,
  ref,
  settings,
  key: 'default',
  icon: FLucideIcons.box,
  title: DwoL10n.current.isEnglish ? 'Main session' : '主会话',
  model: settings.defaultModel,
  reasoning: settings.defaultReasoning,
  onChanged: ref
      .read(settingsControllerProvider.notifier)
      .setDefaultModelAndReasoning,
);

Widget _modelPickerRow(
  BuildContext context,
  WidgetRef ref,
  SettingsSnapshot settings, {
  required String key,
  required IconData icon,
  required String title,
  required String model,
  required String reasoning,
  required void Function(String, String) onChanged,
  ValueChanged<String>? onMode,
  String? noneLabel,
  bool isEnabled = true,
}) {
  final mode = onMode == null
      ? null
      : !isEnabled
      ? 'none'
      : model.isEmpty
      ? 'session'
      : 'model';
  final detail = switch (mode) {
    'none' => context.tr('无'),
    'session' => context.tr('跟随会话'),
    _ => [
      _modelName(ref, model),
      if (reasoning.isNotEmpty) DwoL10n.of(context).reasoningLabel(reasoning),
    ].join('  '),
  };
  final models = ref.read(settingsControllerProvider.notifier).availableModels;
  return _SettingsRow(
    key: ValueKey('mobile-model-$key'),
    icon: icon,
    title: context.tr(title),
    detail: detail,
    onTap: () => showMobileBottomSheet<void>(
      context: context,
      builder: (sheetContext) => MobileModelPickerSheet(
        title: sheetContext.tr(title),
        model: model,
        reasoning: reasoning,
        models: models,
        providerLabels: settings.providerLabels,
        mode: mode,
        noneLabel: noneLabel,
        onMode: onMode,
        onChanged: onChanged,
      ),
    ),
  );
}

class _MobileDefaultsPage extends ConsumerWidget {
  const _MobileDefaultsPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(settingsControllerProvider);
    final settings = data.asData?.value;
    if (settings == null) {
      return _SettingsScaffold(
        title: '默认模型',
        host: true,
        body: Center(
          child: data.hasError
              ? TextButton(
                  onPressed: () => ref.invalidate(settingsControllerProvider),
                  child: Text(context.tr('重试')),
                )
              : DwoStepSpinner(size: 18, color: context.dwo.accent),
        ),
      );
    }
    final controller = ref.read(settingsControllerProvider.notifier);
    final percent = (settings.compressRatio * 100).round();
    final dwo = context.dwo;

    return _SettingsScaffold(
      title: '默认模型',
      host: true,
      children: [
        const _GroupLabel('会话'),
        ManagementGate(
          method: 'config.set',
          scope: 'settings',
          child: _SettingsCard(
            rows: [
              _defaultModelRow(context, ref, settings),
              _modelPickerRow(
                context,
                ref,
                settings,
                key: 'subagent',
                icon: FLucideIcons.gitFork,
                title: '子会话模型',
                model: settings.subagentModel,
                reasoning: settings.subagentReasoning,
                onChanged: controller.setSubagentModelAndReasoning,
                onMode: (_) => controller.setSubagentModelAndReasoning('', ''),
              ),
            ],
          ),
        ),
        const _GroupLabel('辅助任务'),
        _SettingsCard(
          rows: [
            ManagementGate(
              method: 'config.set',
              scope: 'settings',
              child: _modelPickerRow(
                context,
                ref,
                settings,
                key: 'title',
                icon: FLucideIcons.pencil,
                title: '标题生成',
                model: settings.titleModel,
                reasoning: settings.titleReasoning,
                isEnabled: settings.titleGenerationEnabled,
                noneLabel: context.tr('无（截取前 10 字）'),
                onChanged: controller.setTitleModelAndReasoning,
                onMode: controller.setTitleMode,
              ),
            ),
            _modelPickerRow(
              context,
              ref,
              settings,
              key: 'prediction',
              icon: FLucideIcons.messageSquare,
              title: '会话预测',
              model: settings.inputPredictionModel,
              reasoning: settings.inputPredictionReasoning,
              isEnabled: settings.inputPredictionEnabled,
              noneLabel: context.tr('无'),
              onChanged: (model, reasoning) async {
                if (!settings.inputPredictionEnabled) {
                  await controller.setInputPredictionEnabled(true);
                }
                if (context.mounted) {
                  await controller.setInputPredictionModelAndReasoning(
                    model,
                    reasoning,
                  );
                }
              },
              onMode: controller.setInputPredictionMode,
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(5, 12, 5, 18),
          child: Text(
            context.tr('选择「跟随会话」会沿用当前会话的模型和推理强度。'),
            style: DwoText.hint.copyWith(color: dwo.textSecondary),
          ),
        ),
        const _GroupLabel('上下文'),
        ManagementGate(
          method: 'config.set',
          scope: 'settings',
          child: _SettingsCard(
            rows: [
              _SettingsRow(
                icon: FLucideIcons.layers,
                title: context.tr('压缩触发比例'),
                trailing: DwoStepper(
                  value: '$percent%',
                  onMinus: percent > 5
                      ? () => controller.setCompressRatioPercent(percent - 5)
                      : null,
                  onPlus: percent <= 95
                      ? () => controller.setCompressRatioPercent(percent + 5)
                      : null,
                  onSubmitted: controller.setCompressRatio,
                ),
              ),
              _SettingsRow(
                icon: FLucideIcons.slidersHorizontal,
                title: context.tr('后台压缩'),
                trailing: DwoSwitch(
                  key: const ValueKey('background-compaction'),
                  value: settings.backgroundCompaction,
                  onChanged: controller.setBackgroundCompaction,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
