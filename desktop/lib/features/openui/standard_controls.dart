part of 'view.dart';

String _validationText(BuildContext context, String error) {
  if (DwoL10n.of(context).isEnglish) return error;
  return switch (error) {
    'This field is required.' => '请填写此项',
    'Enter a valid email address.' => '请输入有效的邮箱地址',
    'Enter a valid URL.' => '请输入有效的网址',
    'Enter a number.' => '请输入数字',
    _ when error.startsWith('Must be at least ') =>
      '至少需要 ${error.substring(17).replaceAll(' characters.', ' 个字符').replaceFirst(RegExp(r'\.$'), '')}',
    _ when error.startsWith('Must be at most ') =>
      '最多允许 ${error.substring(16).replaceAll(' characters.', ' 个字符').replaceFirst(RegExp(r'\.$'), '')}',
    _ => '请检查输入格式',
  };
}

Widget _standardControl(
  BuildContext context,
  ui.ElementNode node,
  StandardUiController c,
  Widget Function(ui.ElementNode) render,
) {
  final d = context.dwo;
  final name = node.stringOf('name');
  final value = c.valueOf(node);
  final items = node.nodesOf('items');
  void change(Object? next) => c.setFormValue(name, next);
  final hint = node.stringOf('placeholder');
  switch (node.component) {
    case 'Slider':
      final minimum = node.numOf('min').toDouble();
      final maximum = node.numOf('max', 100).toDouble();
      final lo = math.min(minimum, maximum), hi = math.max(minimum, maximum);
      final step = node.numOf('step').toDouble();
      final discrete = node.stringOf('variant') == 'discrete' && step > 0;
      final raw = value is List ? value.firstOrNull : value;
      final selected = raw is num && raw.isFinite
          ? raw.toDouble().clamp(lo, hi)
          : lo;
      if (!lo.isFinite || !hi.isFinite || !(hi - lo).isFinite) {
        return const SizedBox.shrink();
      }
      final label = node.stringOf('label');
      final shown = selected
          .toStringAsFixed(3)
          .replaceFirst(RegExp(r'\.?0+$'), '');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: DwoText.body.copyWith(color: d.textPrimary),
                ),
              ),
              Text(
                shown,
                style: DwoText.body.copyWith(
                  color: d.textSecondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              overlayColor: d.accent.withValues(alpha: .1),
              tickMarkShape: SliderTickMarkShape.noTickMark,
            ),
            child: Slider(
              min: lo,
              max: hi,
              value: selected,
              divisions: discrete
                  ? ((hi - lo) / step).clamp(1, 1000000).round()
                  : null,
              onChanged: (v) => change([v]),
            ),
          ),
        ],
      );
    case 'EditableTable':
      return _EditableGrid(node: node, controller: c);
    case 'Input':
    case 'TextArea':
      return _TextInput(
        key: ValueKey(name),
        value: value?.toString() ?? '',
        hint: hint,
        secret: node.stringOf('type') == 'password',
        lines: node.component == 'TextArea'
            ? node.numOf('rows', 3).toInt().clamp(1, 12)
            : 1,
        keyboardType: switch (node.stringOf('type')) {
          'email' => TextInputType.emailAddress,
          'number' => const TextInputType.numberWithOptions(
            signed: true,
            decimal: true,
          ),
          'url' => TextInputType.url,
          _ => null,
        },
        onChanged: change,
      );
    case 'DatePicker':
      Widget picker(String text, String label, ValueChanged<String> select) {
        return DwoAction(
          radius: DwoMetrics.fieldRadius,
          onPressed: () async {
            final date = await showDwoDialog<DateTime>(
              context: context,
              builder: (ctx) => DwoDialogShell(
                title: label,
                onClose: () => Navigator.pop(ctx),
                children: [
                  DwoCalendarPicker(
                    value: DateTime.tryParse(text) ?? DateTime.now(),
                    onSelected: (v) => Navigator.pop(ctx, v),
                  ),
                ],
              ),
            );
            if (context.mounted && date != null) {
              select(date.toIso8601String().split('T').first);
            }
          },
          child: _fieldBox(
            context,
            text.isEmpty ? label : text,
            FLucideIcons.calendarDays,
            placeholder: text.isEmpty,
          ),
        );
      }
      if (node.stringOf('mode') != 'range') {
        return picker(value?.toString() ?? '', context.tr('日期'), change);
      }
      final range = value is Map ? value : const {};
      final from = range['from']?.toString() ?? '',
          to = range['to']?.toString() ?? '';
      void update(String a, String b) {
        final reverse = b.isNotEmpty && a.compareTo(b) > 0;
        change({'from': reverse ? b : a, 'to': reverse ? a : b});
      }
      final widgets = [
        picker(from, context.tr('开始日期'), (v) => update(v, to)),
        picker(to, context.tr('结束日期'), (v) => update(from, v)),
      ];
      return LayoutBuilder(
        builder: (_, size) => size.maxWidth < 284
            ? Column(spacing: 8, children: widgets)
            : Row(
                spacing: 8,
                children: [
                  for (final widget in widgets) Expanded(child: widget),
                ],
              ),
      );
    case 'Select':
      final options = {
        for (final item in items)
          item.stringOf('value'): item.stringOf('label'),
      };
      final titles = <String, String>{};
      for (final e in options.entries) {
        final repeated = options.values.where((v) => v == e.value).length > 1;
        titles[repeated ? '${e.value} · ${e.key}' : e.value] = e.key;
      }
      final selected = titles.entries
          .where((e) => e.value == value)
          .firstOrNull
          ?.key;
      return LayoutBuilder(
        builder: (context, c) => DwoChoice(
          options: titles.keys.toList(),
          value: selected ?? '',
          onSelected: (label) => change(titles[label]),
          width: c.maxWidth.clamp(150.0, 320.0),
          child: _fieldBox(
            context,
            selected ?? (hint.isEmpty ? context.tr('请选择一项') : hint),
            FLucideIcons.chevronDown,
            placeholder: selected == null,
          ),
        ),
      );
    case 'SwitchGroup':
    case 'CheckBoxGroup':
      final flags = {
        for (final item in items)
          item.stringOf('name'): item.props['defaultChecked'] == true,
      };
      if (value is Map) {
        for (final k in flags.keys) {
          if (value[k] is bool) flags[k] = value[k] as bool;
        }
      }
      return Column(
        children: [
          for (final item in items)
            Builder(
              builder: (context) {
                final key = item.stringOf('name');
                final checked = flags[key] ?? false;
                void toggle(bool v) => change({...flags, key: v});
                final label = _choiceText(context, item);
                if (node.component == 'SwitchGroup') {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(
                      spacing: 10,
                      children: [
                        Expanded(child: label),
                        DwoSwitch(value: checked, onChanged: toggle),
                      ],
                    ),
                  );
                }
                return _choiceRow(
                  context,
                  label,
                  checked,
                  () => toggle(!checked),
                  multi: true,
                );
              },
            ),
        ],
      );
    default:
      final multi =
          node.stringOf(
            'type',
            node.component == 'Chips' ? 'multiple' : 'single',
          ) ==
          'multiple';
      final chosen = value is List
          ? value.whereType<String>().toSet()
          : <String>{if (value is String) value};
      Widget option(ui.ElementNode item) {
        final key = item.stringOf('value');
        final on = chosen.contains(key);
        final disabled = item.props['disabled'] == true;
        void select() {
          if (multi) {
            final next = {...chosen};
            if (!next.remove(key)) next.add(key);
            change(next.toList());
          } else {
            change(key);
          }
        }

        final content = _choiceText(context, item);
        if (node.component == 'RadioGroup') {
          return _choiceRow(context, content, on, select);
        }
        final card = node.component == 'OptionCards';
        return Opacity(
          opacity: disabled ? 0.5 : 1,
          child: DwoAction(
            selected: on,
            onPressed: disabled ? null : select,
            radius: DwoMetrics.rowRadius,
            child: Container(
              padding: EdgeInsets.symmetric(
                vertical: card ? 12 : 7,
                horizontal: card ? 14 : 10,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(DwoMetrics.rowRadius),
                border: Border.all(color: on ? d.accent : d.border),
                color: on ? d.accent.withValues(alpha: .1) : d.inputFill,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  if (item.nodeOf('topContent') case final child?)
                    render(child),
                  content,
                ],
              ),
            ),
          ),
        );
      }
      return node.component == 'Chips'
          ? Wrap(
              spacing: 6,
              runSpacing: 6,
              children: items.map(option).toList(),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: node.component == 'RadioGroup' ? 0 : 8,
              children: items.map(option).toList(),
            );
  }
}

Widget _choiceRow(
  BuildContext context,
  Widget label,
  bool on,
  VoidCallback select, {
  bool multi = false,
}) => DwoAction(
  selected: on,
  onPressed: select,
  child: Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      spacing: 9,
      children: [
        Icon(
          multi
              ? (on ? FLucideIcons.squareCheck : FLucideIcons.square)
              : (on ? FLucideIcons.circleDot : FLucideIcons.circle),
          size: 16,
          color: on ? context.dwo.accent : context.dwo.textSecondary,
        ),
        Expanded(child: label),
      ],
    ),
  ),
);

Widget _choiceText(BuildContext context, ui.ElementNode item) {
  final title = item.stringOf(
    'label',
    item.stringOf('title', item.stringOf('name')),
  );
  final detail = item.stringOf('description', item.stringOf('subtitle'));
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    spacing: 3,
    children: [
      Text(title, style: DwoText.body.copyWith(color: context.dwo.textPrimary)),
      if (detail.isNotEmpty)
        Text(
          detail,
          style: DwoText.hint.copyWith(color: context.dwo.textSecondary),
        ),
    ],
  );
}

Widget _fieldBox(
  BuildContext context,
  String text,
  IconData icon, {
  required bool placeholder,
}) {
  final d = context.dwo;
  return Container(
    height: DwoMetrics.fieldHeight,
    padding: DwoMetrics.fieldPadding,
    decoration: BoxDecoration(
      color: d.inputFill,
      borderRadius: BorderRadius.circular(DwoMetrics.fieldRadius),
      border: Border.all(color: d.borderSoft),
    ),
    child: Row(
      spacing: 6,
      children: [
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.body.copyWith(
              color: placeholder ? d.textSecondary : d.textPrimary,
            ),
          ),
        ),
        Icon(icon, size: DwoMetrics.editorValueChevron, color: d.textSecondary),
      ],
    ),
  );
}
