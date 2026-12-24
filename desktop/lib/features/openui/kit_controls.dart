part of 'view.dart';

Widget _kitControl(BuildContext context, _Node n, StandardUiController c) {
  final d = context.dwo;
  final key = c.fieldKey(n);
  final p = n.props, value = c.valueOf(n);
  final label = n.stringOf('label'), hint = n.stringOf('placeholder');
  final options = _options(p['options']);
  final error = c.errorFor(key);
  final required = p['rules'] is Map && (p['rules'] as Map)['required'] == true;
  void change(Object? v) => c.setFormValue(key, v);
  void choose(String v) {
    if (v == value) return;
    change(v);
    if (p['onChange'] != null) {
      unawaited(c.runAction(c.changeActionFor(key) ?? p['onChange']));
    }
  }

  Widget field(Widget child, {bool ownLabel = false}) {
    final message = error == null ? null : _validationText(context, error);
    if (label.isEmpty || ownLabel) {
      if (message == null) return child;
      return _stack([
        child,
        _caption(context, message, color: d.danger),
      ], gap: 5);
    }
    return DwoField(
      label: label,
      error: message,
      isRequired: required,
      child: child,
    );
  }

  switch (n.component) {
    case 'Checkbox':
      return field(
        _choiceRow(
          context,
          Text(
            label,
            style: DwoText.body.copyWith(
              color: d.textPrimary,
              decoration: value == true && p['lineThrough'] == true
                  ? TextDecoration.lineThrough
                  : null,
            ),
          ),
          value == true,
          () => change(value != true),
          multi: true,
        ),
        ownLabel: true,
      );
    case 'DatePicker':
      return field(
        _dateButton(
          context,
          _str(value),
          context.tr('日期'),
          change,
          minimum: DateTime.tryParse(n.stringOf('min')),
          maximum: DateTime.tryParse(n.stringOf('max')),
        ),
      );
    case 'Select':
      return field(_selectOne(context, options, value, choose, hint: hint));
    case 'RadioGroup':
      if (!const ['cards', 'pills'].contains(p['variant'])) {
        return field(
          _stack([
            for (final opt in options)
              _choiceRow(
                context,
                _stack([
                  Text(opt.label),
                  if (opt.detail.isNotEmpty) _caption(context, opt.detail),
                ], gap: 2),
                opt.key == value,
                () => choose(opt.key),
              ),
          ], gap: 0),
        );
      }
      return field(
        _chips(
          context,
          options,
          [_str(value)],
          choose,
          cards: p['variant'] == 'cards',
        ),
      );
    case 'SegmentedControl':
      return field(
        _chips(
          context,
          options,
          [_str(value)],
          choose,
          block: p['block'] == true,
        ),
      );
    case 'Slider':
      final a = _num(p['min']), b = _num(p['max'], 100);
      final lo = math.min(a, b), hi = math.max(a, b);
      final step = _num(p['step'], 1);
      final selected = _num(value, lo).clamp(lo, hi);
      final marks = _items(p['marks']).whereType<Map>();
      final range = hi - lo;
      if (!range.isFinite) return _noData(context);
      void slide(double x) {
        final v = step > 0 ? lo + ((x - lo) / step).round() * step : x;
        change(num.parse(v.clamp(lo, hi).toStringAsPrecision(12)));
      }
      return _stack([
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8,
          children: [
            if (label.isNotEmpty)
              Text(
                label,
                style: DwoText.fieldLabel.copyWith(color: d.textPrimary),
              ),
            Text(
              '${formatMetric(selected)}${n.stringOf('unit')}',
              style: DwoText.body.copyWith(
                fontFeatures: _figures,
                color: d.textPrimary,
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
            divisions: step > 0
                ? (range / step).clamp(1, 1000000).round()
                : null,
            onChanged: range > 0 ? slide : null,
          ),
        ),
        if (marks.isNotEmpty)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final mark in marks)
                DwoAction(
                  onPressed: () => slide(_num(mark['value'])),
                  child: _caption(context, _str(mark['label'])),
                ),
            ],
          ),
      ], gap: 4);
    case 'Timer':
      final running = c.ticking(key);
      final seconds = _num(value).clamp(0, 315360000).round();
      return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 7,
        runSpacing: 6,
        children: [
          if (label.isNotEmpty)
            Text(
              label,
              style: DwoText.fieldLabel.copyWith(color: d.textPrimary),
            ),
          Text(
            kitDuration(seconds, clock: true),
            style: DwoText.pageTitle.copyWith(
              color: d.textPrimary,
              fontFeatures: _figures,
            ),
          ),
          DwoIconButton(
            icon: running ? FLucideIcons.pause : FLucideIcons.play,
            semanticLabel: context.tr(running ? '暂停' : '开始'),
            variant: DwoIconButtonVariant.plain,
            onPressed: seconds == 0 ? null : () => c.toggleTimer(key),
          ),
          DwoIconButton(
            icon: FLucideIcons.rotateCcw,
            semanticLabel: context.tr('重置'),
            variant: DwoIconButtonVariant.plain,
            onPressed: () => c.toggleTimer(key, reset: true),
          ),
        ],
      );
    default:
      final numeric = p['type'] == 'number';
      return field(
        _TextInput(
          key: ValueKey(key),
          value: numeric ? c.numberDraft(key) ?? _str(value) : _str(value),
          secret: p['type'] == 'password',
          hint: hint,
          lines: n.component == 'TextArea'
              ? _num(p['rows'], 3).toInt().clamp(1, 12)
              : 1,
          keyboardType: numeric
              ? const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                )
              : null,
          onChanged: numeric ? (text) => c.editNumber(key, text) : change,
        ),
      );
  }
}

Widget _dateButton(
  BuildContext context,
  String value,
  String label,
  ValueChanged<String> update, {
  DateTime? minimum,
  DateTime? maximum,
}) {
  return DwoAction(
    radius: DwoMetrics.fieldRadius,
    onPressed: () async {
      var day = DateTime.tryParse(value) ?? DateTime.now();
      if (minimum != null && day.isBefore(minimum)) day = minimum;
      if (maximum != null && day.isAfter(maximum)) day = maximum;
      final next = await showDwoDialog<DateTime>(
        context: context,
        builder: (ctx) => DwoDialogShell(
          title: label,
          onClose: () => Navigator.pop(ctx),
          children: [
            DwoCalendarPicker(
              value: day,
              minimum: minimum,
              maximum: maximum,
              onSelected: (d) => Navigator.pop(ctx, d),
            ),
          ],
        ),
      );
      if (next != null && context.mounted) update(kitIsoDay(next));
    },
    child: _fieldBox(
      context,
      value.isEmpty ? label : value,
      FLucideIcons.calendarDays,
      placeholder: value.isEmpty,
    ),
  );
}
