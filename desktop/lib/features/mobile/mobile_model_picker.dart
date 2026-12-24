part of 'mobile_sheets.dart';

/// Both the active session and the four defaults use this picker. The policy
/// control has its own sheet and is never part of the model update.
Future<void> showMobileModelSheet(BuildContext context) =>
    showMobileBottomSheet<void>(
      context: context,
      builder: (_) => Consumer(
        builder: (context, ref, _) {
          final controller = ref.read(shellControllerProvider.notifier);
          final directory = controller.fixtureMode
              ? _fixtureDirectory
              : ref.watch(sessionModelDirectoryProvider).asData?.value ??
                    SessionModelDirectory.empty;
          final (model, effort, inSession) = ref.watch(
            shellControllerProvider.select(
              (s) =>
                  (s.model, s.reasoning.name, s.activeTab?.sessionId != null),
            ),
          );
          final useDefault = model.isEmpty && !inSession;
          return MobileModelPickerSheet(
            title: context.tr('模型与推理'),
            models: directory.models,
            providerLabels: directory.providerLabels,
            model: useDefault ? directory.defaultModel : model,
            reasoning: useDefault ? directory.defaultReasoning : effort,
            onChanged: controller.selectModelAndReasoning,
          );
        },
      ),
    );

final _fixtureDirectory = SessionModelDirectory(
  models: [
    for (final provider in shellModelCatalog)
      for (final id in provider.models)
        {
          'provider': provider.name,
          'id': id,
          'reasoning': [
            for (final level in ShellReasoning.values) {'id': level.name},
          ],
        },
  ],
);

class MobileModelPickerSheet extends StatefulWidget {
  const MobileModelPickerSheet({
    super.key,
    required this.title,
    required this.models,
    required this.providerLabels,
    required this.model,
    required this.reasoning,
    required this.onChanged,
    this.mode,
    this.onMode,
    this.noneLabel,
  });

  final String title;
  final List<Map<String, Object?>> models;
  final Map<String, String> providerLabels;
  final String model;
  final String reasoning;
  final void Function(String model, String reasoning) onChanged;
  final String? mode;
  final ValueChanged<String>? onMode;
  final String? noneLabel;

  @override
  State<MobileModelPickerSheet> createState() => _MobileModelPickerSheetState();
}

class _MobileModelPickerSheetState extends State<MobileModelPickerSheet> {
  final _search = TextEditingController();
  final _selectedModelKey = GlobalKey();
  String _query = '';
  String? _draftModel;
  String? _draftReasoning;
  String? _draftMode;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _select(String model) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (model != (_draftModel ?? widget.model)) _draftReasoning = null;
      _draftModel = model;
      _draftMode = 'model';
    });
  }

  void _selectMode(String mode) {
    FocusScope.of(context).unfocus();
    setState(() => _draftMode = mode);
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final directory = SessionModelDirectory(
      models: widget.models,
      providerLabels: widget.providerLabels,
    );
    final mode = _draftMode ?? widget.mode ?? 'model';
    final model = _draftModel ?? widget.model;
    final entry = mode == 'model' ? directory.modelById(model) : null;
    final raw = entry?['reasoning'];
    final levels = <String>{
      if (raw is List)
        for (final option in raw.whereType<Map>())
          if (option['id'] case final String id when id.trim().isNotEmpty)
            id.trim(),
    }.toList(growable: false);
    // Switching models resets the effort to the new model's preferred level.
    // A model with no effort capability must never inherit the old wire value.
    final preferred = entry?['defaultReasoning'];
    final selected =
        _draftReasoning ?? (model == widget.model ? widget.reasoning : '');
    final effort = levels.contains(selected)
        ? selected
        : preferred is String && levels.contains(preferred)
        ? preferred
        : levels.firstOrNull ?? '';

    void save() {
      if (mode != 'model') {
        if (mode != widget.mode) widget.onMode?.call(mode);
      } else if (model != widget.model ||
          mode != (widget.mode ?? 'model') ||
          (_draftReasoning != null && effort != widget.reasoning)) {
        widget.onChanged(model, effort);
      }
      Navigator.of(context).pop();
    }

    final groups = filterModelGroups(
      _query,
      groupModels(widget.models, widget.providerLabels),
      matchProvider: true,
    );

    final footer = Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (levels.isNotEmpty) ...[
            Text(
              context.tr('推理强度'),
              style: DwoText.hint.copyWith(color: dwo.textSecondary),
            ),
            MobileSettingSegments<String>(
              values: levels,
              current: effort,
              label: (id) => DwoL10n.of(context).reasoningLabel(id),
              onChanged: (id) => setState(() => _draftReasoning = id),
            ),
          ],
          MobilePrimaryButton(
            key: const ValueKey('mobile-model-apply'),
            label: context.tr('完成'),
            height: 44,
            radius: 22,
            glow: false,
            onPressed: mode != 'model' || entry != null ? save : null,
          ),
        ],
      ),
    );

    final search = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Container(
        height: 42,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: context.isDark ? dwo.surface : dwo.rowFill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: dwo.borderSoft),
        ),
        child: Row(
          spacing: 8,
          children: [
            Icon(FLucideIcons.search, size: 16, color: dwo.textSecondary),
            Expanded(
              child: TextField(
                controller: _search,
                onChanged: (value) => setState(() => _query = value),
                cursorColor: dwo.accent,
                style: DwoText.body.copyWith(color: dwo.textPrimary),
                decoration: InputDecoration.collapsed(
                  hintText: context.tr('搜索模型或供应商…'),
                  hintStyle: DwoText.body.copyWith(color: dwo.textSecondary),
                ),
              ),
            ),
            if (_query.isNotEmpty)
              GestureDetector(
                onTap: () {
                  _search.clear();
                  setState(() => _query = '');
                },
                child: Icon(FLucideIcons.x, size: 15, color: dwo.textSecondary),
              ),
          ],
        ),
      ),
    );
    final results = Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 5,
        children: [
          if (_query.trim().isEmpty && widget.onMode != null) ...[
            if (widget.noneLabel case final label?)
              _ModelOptionRow(
                name: label,
                selected: mode == 'none',
                onTap: () => _selectMode('none'),
              ),
            _ModelOptionRow(
              name: context.tr('跟随会话'),
              selected: mode == 'session',
              onTap: () => _selectMode('session'),
            ),
          ],
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Text(
                  context.tr('未找到模型'),
                  style: DwoText.body.copyWith(color: dwo.textSecondary),
                ),
              ),
            )
          else
            for (final group in groups) ...[
              if (group.provider.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 8, 6, 2),
                  child: Text(
                    group.label.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.badge.copyWith(
                      color: dwo.textSecondary,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
              for (final (id, name) in group.entries)
                _ModelOptionRow(
                  key: mode == 'model' && id == model
                      ? _selectedModelKey
                      : null,
                  name: name,
                  subtitle: id,
                  selected: mode == 'model' && id == model,
                  onTap: () => _select(id),
                ),
            ],
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep effort and Done pinned on phones. In landscape or above an IME
        // let them scroll with the results rather than hiding the last rows.
        final compact = constraints.maxHeight < 360;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MobileSheetHeader(title: widget.title),
            search,
            const SizedBox(height: 6),
            Flexible(
              child: DwoScrollToSelected(
                selectedKey: _selectedModelKey,
                selected: (mode, model, _query.trim().isEmpty),
                child: dwoScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [results, if (compact) footer],
                  ),
                ),
              ),
            ),
            if (!compact) footer,
          ],
        );
      },
    );
  }
}

class _ModelOptionRow extends StatelessWidget {
  const _ModelOptionRow({
    super.key,
    required this.name,
    this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = context.isDark;
    return Material(
      color: selected
          ? dwo.accent.withValues(alpha: isDark ? 0.16 : 0.10)
          : (isDark ? dwo.surface.withValues(alpha: 0.65) : Colors.white),
      borderRadius: BorderRadius.circular(13),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: selected
                  ? dwo.accent.withValues(alpha: 0.5)
                  : dwo.borderSoft,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.rowTitle.copyWith(
                        fontSize: 14.5,
                        color: selected ? dwo.accent : dwo.textPrimary,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    if (subtitle case final sub? when sub != name)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.hint.copyWith(
                            fontSize: 12,
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (selected)
                Icon(FLucideIcons.check, size: 17, color: dwo.accent),
            ],
          ),
        ),
      ),
    );
  }
}

/// Keep the available levels from the selected model. Wider sets scroll instead
/// of squeezing effort names or dropping options on narrow phones.
class MobileSettingSegments<T> extends StatefulWidget {
  const MobileSettingSegments({
    super.key,
    required this.values,
    required this.current,
    required this.label,
    required this.onChanged,
  });
  final List<T> values;
  final T current;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  State<MobileSettingSegments<T>> createState() =>
      _MobileSettingSegmentsState<T>();
}

class _MobileSettingSegmentsState<T> extends State<MobileSettingSegments<T>> {
  final _selectedKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final values = widget.values;
    final current = widget.current;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(99),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = math.max(52.0, constraints.maxWidth / values.length);
          return DwoScrollToSelected(
            selectedKey: _selectedKey,
            selected: (current, constraints.maxWidth),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final value in values)
                    Semantics(
                      key: current == value ? _selectedKey : null,
                      selected: current == value,
                      button: true,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: current == value
                            ? null
                            : () => widget.onChanged(value),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          constraints: BoxConstraints(minWidth: width),
                          padding: const EdgeInsets.symmetric(
                            vertical: 9,
                            horizontal: 4,
                          ),
                          decoration: BoxDecoration(
                            color: current == value ? dwo.glassFill : null,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            widget.label(value),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: DwoText.bodySmall.copyWith(
                              color: dwo.textPrimary,
                              fontWeight: current == value
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
