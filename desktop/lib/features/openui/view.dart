import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:openui_lang/openui_lang.dart' as ui;

import '../../design/components/dwo_action.dart';
import '../../design/components/dwo_button.dart';
import '../../design/components/dwo_control.dart';
import '../../design/components/dwo_field.dart';
import '../../design/components/dwo_dialog.dart';
import '../../design/components/dwo_icon_button.dart';
import '../../design/components/dwo_popup.dart';
import 'icons.g.dart';
import '../tasks/widget/task_editor_widgets.dart' show DwoCalendarPicker;
import '../../design/components/dwo_row.dart' show DwoChoice, DwoRow;
import '../../design/components/dwo_spinner.dart';
import '../../design/components/dwo_surface.dart';
import '../../design/components/dwo_switch.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_metrics.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../shell/widget/chat_markdown.dart';
import '../shell/widget/chat_markdown_image.dart';
import '../shell/widget/chat_markdown_mermaid.dart';
import '../shell/widget/chat_media_viewer.dart';
import 'document.dart';
import 'kit_functions.dart';
import 'kits.dart';
import 'standard.dart';

part 'data_views.dart';
part 'media.dart';
part 'kit_widgets.dart';
part 'kit_controls.dart';
part 'drawings.dart';
part 'learning.dart';
part 'intelligent.dart';
part 'dashboard.dart';
part 'dashboard_filters.dart';
part 'dashboard_table.dart';
part 'plots.dart';
part 'axis_charts.dart';
part 'composition_charts.dart';
part 'comparison_charts.dart';
part 'matrix.dart';
part 'maps.dart';
part 'standard_view.dart';
part 'standard_controls.dart';
part 'editable_grid.dart';
part 'standard_trend.dart';
part 'standard_layout.dart';

/// All presentation surfaces share the same document and visual vocabulary.
class OpenUiView extends StatelessWidget {
  const OpenUiView({super.key, required this.document, this.inlineClient});
  final OpenUiDocument document;

  /// Presence alone must not activate a chart embedded in a chat.
  final Object? inlineClient;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: document,
    builder: (context, _) {
      final content = _content(context);
      if (!document.ready || (!document.live && document.standard == null)) {
        return content;
      }
      return _OpenUiPresence(
        key: ValueKey((document, inlineClient)),
        document: document,
        inlineClient: inlineClient,
        child: content,
      );
    },
  );

  Widget _content(BuildContext context) {
    if (document.failed) {
      return Text(
        context.tr('无法显示此视图'),
        style: DwoText.body.copyWith(color: context.dwo.textSecondary),
      );
    }
    if (document.standard case final controller?) {
      return _StandardSurface(
        key: ObjectKey(controller),
        controller: controller,
        document: document,
      );
    }
    final root = document.root;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (root != null)
          ExcludeFocus(
            excluding: !document.ready || document.sending,
            child: IgnorePointer(
              ignoring: !document.ready || document.sending,
              child: _render(context, root),
            ),
          ),
        if (!document.ready) const Center(child: DwoSpinner()),
      ],
    );
  }

  Widget _render(BuildContext context, ui.ElementNode node) {
    final d = context.dwo;
    final p = node.props;
    final title = p['title'] as String? ?? '';
    final detail = p['detail'] as String?;
    final name = p['name'] as String? ?? '';
    final value = document.fieldValue(node);
    final children = node.nodesOf('children');
    Widget child(int i, ui.ElementNode n) => KeyedSubtree(
      key: ValueKey((i, n.componentId ?? n.statementId)),
      child: _render(context, n),
    );
    void change(Object next) => document.change(name, next);
    switch (node.component) {
      case 'Stack':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [for (final (i, n) in children.indexed) child(i, n)],
        );
      case 'Panel':
        return DwoGlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, n) in children.indexed) ...[
                if (i > 0)
                  if (n.component == 'Table')
                    const SizedBox(height: 10)
                  else
                    const DwoDivider(),
                child(i, n),
              ],
            ],
          ),
        );
      case 'Heading':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 5,
          children: [
            Text(title, style: DwoText.rowTitle.copyWith(color: d.textPrimary)),
            if (detail != null)
              Text(
                detail,
                style: DwoText.bodySmall.copyWith(color: d.textSecondary),
              ),
          ],
        );
      case 'Grid':
        return _Grid(
          children: [for (final (i, n) in children.indexed) child(i, n)],
        );
      case 'Metric':
        return _Metric(
          title: title,
          value: value as num,
          unit: p['unit'] as String,
          icon: p['icon'] as String?,
        );
      case 'LineChart':
        return _LineChart(
          title: title,
          axis: p['axis'] as String,
          unit: p['unit'] as String,
          x: (p['x'] as List).cast<num>(),
          y: (p['y'] as List).cast<num>(),
        );
      case 'Table':
        final target = p['target'] as String?;
        return _Table(
          headers: (p['headers'] as List).cast<String>(),
          rows: (p['rows'] as List).cast<List>(),
          selected: p['selected'] as String?,
          onSelected: target == null ? null : (s) => document.change(target, s),
        );
      case 'Select':
        return LayoutBuilder(
          builder: (context, c) {
            final scale = MediaQuery.textScalerOf(context);
            final stacked = c.maxWidth < scale.scale(218);
            final limit = stacked ? c.maxWidth : c.maxWidth * .61;
            final label = value as String;
            final choice = DwoChoice(
              options: (p['options'] as List).cast<String>(),
              value: label,
              onSelected: change,
              width: math.max(184, math.min(limit, 300)),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: limit),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: DwoMetrics.taskChipGap,
                  children: [
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.rowValue.copyWith(color: d.textPrimary),
                      ),
                    ),
                    Icon(
                      FLucideIcons.chevronDown,
                      size: DwoMetrics.editorValueChevron,
                      color: d.textSecondary,
                    ),
                  ],
                ),
              ),
            );
            if (stacked) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: DwoField(label: title, hint: detail, child: choice),
              );
            }
            return DwoRow(label: title, description: detail, child: choice);
          },
        );
      case 'Stepper':
        final current = value as int;
        final min = p['min'] as int;
        final max = p['max'] as int;
        return DwoRow(
          label: title,
          child: DwoStepper(
            value: '$current',
            onMinus: current > min ? () => change(current - 1) : null,
            onPlus: current < max ? () => change(current + 1) : null,
            onSubmitted: (s) =>
                change((int.tryParse(s) ?? current).clamp(min, max)),
          ),
        );
      case 'Switch':
        return DwoRow(
          label: title,
          child: DwoSwitch(value: value as bool, onChanged: change),
        );
      case 'Input':
        return Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 4),
          child: DwoField(
            label: title,
            child: _TextInput(
              value: value as String,
              hint: detail,
              onChanged: change,
            ),
          ),
        );
      case 'RadioGroup':
        return Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 10),
          child: DwoField(
            label: title,
            isRequired: true,
            error: document.missing(name) ? context.tr('请选择一项') : null,
            child: Column(
              children: [
                for (final option in (p['options'] as List).cast<String>())
                  DwoAction(
                    label: option,
                    selected: value == option,
                    onPressed: () => change(option),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(
                        spacing: 9,
                        children: [
                          Icon(
                            value == option
                                ? FLucideIcons.circleDot
                                : FLucideIcons.circle,
                            size: 16,
                            color: value == option ? d.accent : d.textSecondary,
                          ),
                          Expanded(
                            child: Text(
                              option,
                              style: DwoText.body.copyWith(
                                color: d.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      case 'Notice':
        final active = p['active'] == true;
        return Row(
          spacing: 8,
          children: [
            Icon(
              active ? FLucideIcons.bellRing : FLucideIcons.bell,
              size: 16,
              color: active ? d.accent : d.textSecondary,
            ),
            Expanded(
              child: Text(
                title,
                style: DwoText.body.copyWith(
                  color: active ? d.textPrimary : d.textSecondary,
                ),
              ),
            ),
            Text(
              context.tr(active ? '已满足' : '等待中'),
              style: DwoText.hint.copyWith(color: d.textSecondary),
            ),
          ],
        );
      case 'Button':
        final submitted = document.submission;
        if (submitted != null) {
          return Semantics(
            liveRegion: true,
            child: DwoGlassCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  Text(
                    context.tr(document.onSend == null ? '本地提交预览' : '已发送到会话'),
                    style: DwoText.rowTitle.copyWith(color: d.textPrimary),
                  ),
                  for (final entry in submitted.formState.entries)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 12,
                      children: [
                        Expanded(
                          child: Text(
                            document.fieldLabel(entry.key),
                            style: DwoText.bodySmall.copyWith(
                              color: d.textSecondary,
                            ),
                          ),
                        ),
                        Flexible(
                          child: Text(
                            switch (entry.value) {
                              true => context.tr('开'),
                              false => context.tr('关'),
                              '' || null => '—',
                              final v => '$v',
                            },
                            textAlign: TextAlign.end,
                            style: DwoText.body.copyWith(color: d.textPrimary),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          );
        }
        return Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          runSpacing: 6,
          children: [
            if (document.onSend != null)
              Text(
                context.tr(
                  document.sendFailed
                      ? '发送失败，点击重试'
                      : document.sending
                      ? '正在发送…'
                      : '提交后发送到此会话',
                ),
                style: DwoText.hint.copyWith(
                  color: document.sendFailed ? d.danger : d.textSecondary,
                ),
              ),
            LayoutBuilder(
              builder: (context, c) {
                final compact =
                    title.characters.length *
                            MediaQuery.textScalerOf(context).scale(14) +
                        40 >
                    c.maxWidth;
                final button = DwoButton(
                  label: compact ? context.tr('提交') : title,
                  variant: DwoButtonVariant.primary,
                  onPressed: document.ready && !document.sending
                      ? () {
                          FocusScope.of(context).unfocus();
                          document.submit(p['action'] as ui.ActionValue);
                        }
                      : null,
                );
                return compact
                    ? Tooltip(message: title, child: button)
                    : button;
              },
            ),
          ],
        );
      default:
        return const SizedBox.shrink();
    }
  }
}

class _TextInput extends StatefulWidget {
  const _TextInput({
    super.key,
    required this.value,
    required this.hint,
    required this.onChanged,
    this.lines = 1,
    this.secret = false,
    this.keyboardType,
  });
  final int lines;
  final bool secret;
  final TextInputType? keyboardType;
  final String value;
  final String? hint;
  final ValueChanged<String> onChanged;

  @override
  State<_TextInput> createState() => _TextInputState();
}

class _TextInputState extends State<_TextInput> {
  late final _controller = TextEditingController(text: widget.value);

  @override
  void didUpdateWidget(_TextInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_controller.text != widget.value) _controller.text = widget.value;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DwoInput(
    controller: _controller,
    hint: widget.hint,
    lines: widget.lines,
    keyboardType: widget.keyboardType,
    obscureText: widget.secret,
    onChanged: widget.onChanged,
  );
}
