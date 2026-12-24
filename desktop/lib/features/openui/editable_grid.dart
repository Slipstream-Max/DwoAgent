part of 'view.dart';

/// The Flutter package's table edits cells under name:row:column and
/// publishes the assembled rows under the table name on Save. Keep those
/// keys so an in-progress edit survives switching panes and devices.
class _EditableGrid extends StatelessWidget {
  const _EditableGrid({required this.node, required this.controller});
  final ui.ElementNode node;
  final StandardUiController controller;

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final name = node.stringOf('name');
    final namespace = name.isEmpty ? node.statementId : name;
    final rawColumns = node.props['columns'];
    final rawRows = controller.valueOf(node);
    if (rawColumns is! List || rawRows is! List) return const SizedBox.shrink();
    final cols = rawColumns.whereType<Map>().toList();
    final rows = rawRows.whereType<Map>().toList();
    if (cols.isEmpty) return const SizedBox.shrink();
    String id(int row) => '${rows[row]["id"] ?? row}';
    String key(int row, int col) =>
        '$namespace:${id(row)}:${cols[col]["key"] ?? col}';
    Object? cellValue(int row, int col) {
      final field = key(row, col);
      if (controller.hasFormValue(field)) return controller.formValue(field);
      final values = rows[row]['values'];
      return values is List && col < values.length ? values[col] : null;
    }

    void save() {
      final edits = <String, Object?>{};
      final result = [
        for (var r = 0; r < rows.length; r++)
          {
            'id': rows[r]['id'] ?? '$r',
            'values': [for (var i = 0; i < cols.length; i++) cellValue(r, i)],
          },
      ];
      for (var r = 0; r < rows.length; r++) {
        for (var i = 0; i < cols.length; i++) {
          edits[key(r, i)] = null;
        }
      }
      controller.saveTable(name, result, edits.keys);
    }

    Widget cell(int row, int col) {
      final column = cols[col];
      final field = key(row, col);
      final value = cellValue(row, col);
      void change(Object? v) => controller.setFormValue(field, v);
      final type = column['type'];
      if (type == 'select') {
        final options = column['options'];
        final choices = {
          if (options is List)
            for (final o in options.whereType<Map>())
              '${o['label'] ?? o['value'] ?? ''}': o['value'],
        };
        final label = choices.entries
            .where((e) => e.value == value)
            .firstOrNull
            ?.key;
        return DwoChoice(
          options: choices.keys.toList(),
          value: label ?? '',
          onSelected: (s) => change(choices[s]),
          child: _fieldBox(
            context,
            label ?? context.tr('请选择一项'),
            FLucideIcons.chevronDown,
            placeholder: label == null,
          ),
        );
      }
      if (type == 'date-single') {
        final date = ui.ElementNode('DatePicker', {
          'name': field,
          'value': value,
        }, field);
        return _standardControl(
          context,
          date,
          controller,
          (_) => const SizedBox.shrink(),
        );
      }
      return _TextInput(
        key: ValueKey(field),
        value: '${value ?? ''}',
        hint: null,
        keyboardType: switch (type) {
          'number' => const TextInputType.numberWithOptions(
            signed: true,
            decimal: true,
          ),
          'url' => TextInputType.url,
          _ => null,
        },
        onChanged: (s) {
          final number = type == 'number' ? num.tryParse(s) : null;
          change(
            number != null && number.isFinite && number.toString() == s
                ? number
                : s,
          );
        },
      );
    }

    final dirty = controller.formState.keys.any(
      (k) => k.startsWith('$namespace:'),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        LayoutBuilder(
          builder: (context, box) {
            final widths = [
              for (final col in cols)
                (double.tryParse('${col["width"]}') ??
                        (col['type'] == 'date-single' ? 155.0 : 132.0))
                    .clamp(100.0, 400.0),
            ];
            final needed =
                widths.fold<double>(0, (v, w) => v + w) + 8 * (cols.length - 1);
            final extra = box.hasBoundedWidth
                ? math.max(0.0, box.maxWidth - needed) / cols.length
                : 0.0;
            Widget line(int? i) => Row(
              spacing: 8,
              children: [
                for (var j = 0; j < cols.length; j++)
                  SizedBox(
                    width: widths[j] + extra,
                    child: i == null
                        ? Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              '${cols[j]['header'] ?? ''}',
                              style: DwoText.fieldLabel.copyWith(
                                color: d.textSecondary,
                              ),
                            ),
                          )
                        : cell(i, j),
                  ),
              ],
            );
            return SingleChildScrollView(
              primary: false,
              scrollDirection: Axis.horizontal,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  line(null),
                  for (var i = 0; i < rows.length; i++) line(i),
                ],
              ),
            );
          },
        ),
        if (name.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: DwoButton(
              label: context.tr('保存修改'),
              size: DwoButtonSize.small,
              onPressed: dirty ? save : null,
            ),
          ),
      ],
    );
  }
}
