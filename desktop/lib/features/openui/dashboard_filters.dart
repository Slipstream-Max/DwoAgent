part of 'view.dart';

Widget _filter(BuildContext context, _Node n, StandardUiController c) {
  final p = n.props;
  final key = c.fieldKey(n);
  final value = c.valueOf(n);
  final options = _options(p['options']);
  final label = n.stringOf('label');
  void change(Object? v) => c.setFormValue(key, v);
  Widget field(Widget child) =>
      label.isEmpty ? child : DwoField(label: label, child: child);
  switch (n.component) {
    case 'PeriodPicker':
    case 'ChipFilter':
      return field(_chips(context, options, [_str(value)], change));
    case 'SelectFilter':
      return field(_selectOne(context, options, value, change));
    case 'MultiSelectFilter':
      final current = _strings(value);
      return field(
        _MultiSelect(options: options, current: current, change: change),
      );
    case 'SearchFilter':
      return _TextInput(
        key: ValueKey(key),
        value: _str(value),
        hint: n.stringOf('placeholder', context.tr('搜索')),
        onChanged: change,
      );
    case 'CompareToggle':
      final base = label.isEmpty ? context.tr('上一周期') : label;
      return _selectOne(
        context,
        [
          (key: 'off', label: context.tr('不对比'), detail: ''),
          if (options.isEmpty)
            (key: 'previous', label: base, detail: '')
          else
            ...options,
        ],
        value,
        change,
      );
    case 'DateRangeFilter':
      final preset = _str(value);
      final items = options.where((e) => kitDateRange(e.key) != null).toList();
      final range = kitDateRange(preset);
      final custom = preset.contains('..') && range != null;
      return field(
        _selectOne(
          context,
          [
            if (items.isNotEmpty)
              ...items
            else ...[
              (key: '7d', label: context.tr('最近 7 天'), detail: ''),
              (key: '30d', label: context.tr('最近 30 天'), detail: ''),
              (key: '90d', label: context.tr('最近 90 天'), detail: ''),
              (key: '12m', label: context.tr('最近 12 个月'), detail: ''),
              (key: 'ytd', label: context.tr('今年至今'), detail: ''),
            ],
            (
              key: 'custom',
              label: custom
                  ? preset.replaceAll('..', ' – ')
                  : context.tr('自定义日期范围'),
              detail: '',
            ),
          ],
          custom ? 'custom' : preset,
          (v) async {
            if (v != 'custom') {
              change(v);
              return;
            }
            final today = kitIsoDay(DateTime.now());
            var from = _str(range?['start'], today),
                to = _str(range?['end'], today);
            final result = await showDwoDialog<String>(
              context: context,
              builder: (ctx) => StatefulBuilder(
                builder: (ctx, setState) => DwoDialogShell(
                  title: ctx.tr('自定义日期范围'),
                  onClose: () => Navigator.pop(ctx),
                  children: [
                    DwoField(
                      label: ctx.tr('开始日期'),
                      child: _dateButton(
                        ctx,
                        from,
                        ctx.tr('开始日期'),
                        (date) => setState(() {
                          from = date;
                          if (from.compareTo(to) > 0) to = from;
                        }),
                      ),
                    ),
                    DwoField(
                      label: ctx.tr('结束日期'),
                      child: _dateButton(
                        ctx,
                        to,
                        ctx.tr('结束日期'),
                        (date) => setState(() => to = date),
                        minimum: DateTime.tryParse(from),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: DwoButton(
                        label: ctx.tr('确定'),
                        variant: DwoButtonVariant.primary,
                        onPressed: () => Navigator.pop(ctx, '$from..$to'),
                      ),
                    ),
                  ],
                ),
              ),
            );
            if (result != null && context.mounted) change(result);
          },
        ),
      );
  }
  return const SizedBox.shrink();
}

class _MultiSelect extends StatefulWidget {
  const _MultiSelect({
    required this.options,
    required this.current,
    required this.change,
  });
  final List<_Option> options;
  final List<String> current;
  final ValueChanged<List<String>> change;
  @override
  State<_MultiSelect> createState() => _MultiSelectState();
}

class _MultiSelectState extends State<_MultiSelect> {
  final _anchor = GlobalKey<DwoAnchoredPopupState>();
  @override
  Widget build(BuildContext context) {
    final selected = widget.options
        .where((o) => widget.current.contains(o.key))
        .map((o) => o.label)
        .toList();
    return LayoutBuilder(
      builder: (_, b) {
        final width = b.maxWidth.clamp(184.0, 340.0);
        return DwoAnchoredPopup(
          key: _anchor,
          width: width,
          alignLeft: true,
          estimatedHeight: 274,
          popupBuilder: (ctx, close) {
            final current = widget.current.toSet();
            var query = '';
            return StatefulBuilder(
              builder: (ctx, setPopupState) {
                final items = widget.options
                    .where((o) => o.label.toLowerCase().contains(query))
                    .toList();
                return DwoPopupPanel(
                  width: width,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    child: _stack([
                      if (widget.options.length > 8)
                        DwoInput(
                          hint: ctx.tr('搜索'),
                          onChanged: (v) =>
                              setPopupState(() => query = v.toLowerCase()),
                        ),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: math.min(
                            236,
                            MediaQuery.sizeOf(ctx).height * .44,
                          ),
                        ),
                        child: ListView.builder(
                          shrinkWrap: true,
                          primary: false,
                          itemCount: items.length + 1,
                          itemBuilder: (ctx, i) {
                            final option = i == 0 ? null : items[i - 1];
                            return _choiceRow(
                              ctx,
                              Text(
                                option?.label ?? ctx.tr('全部'),
                                style: DwoText.bodySmall.copyWith(
                                  color: ctx.dwo.textPrimary,
                                ),
                              ),
                              option == null
                                  ? current.isEmpty
                                  : current.contains(option.key),
                              () {
                                setPopupState(() {
                                  if (option == null) {
                                    current.clear();
                                  } else if (!current.remove(option.key)) {
                                    current.add(option.key);
                                  }
                                });
                                widget.change(current.toList());
                              },
                              multi: true,
                            );
                          },
                        ),
                      ),
                    ], gap: 6),
                  ),
                );
              },
            );
          },
          child: DwoAction(
            onPressed: () => _anchor.currentState?.toggle(),
            child: _fieldBox(
              context,
              selected.isEmpty ? context.tr('全部') : selected.join('、'),
              FLucideIcons.chevronDown,
              placeholder: false,
            ),
          ),
        );
      },
    );
  }
}
