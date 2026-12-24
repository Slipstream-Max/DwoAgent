part of 'view.dart';

/// Visibility tracking is shared by standard queries and saved cards bound
/// directly to session variables, including offstage tabs and chat slivers.
class _OpenUiPresence extends StatefulWidget {
  const _OpenUiPresence({
    super.key,
    required this.document,
    required this.inlineClient,
    required this.child,
  });
  final OpenUiDocument document;
  final Object? inlineClient;
  final Widget child;

  @override
  State<_OpenUiPresence> createState() => _OpenUiPresenceState();
}

class _OpenUiPresenceState extends State<_OpenUiPresence> {
  ScrollPosition? _position;
  bool _active = false, _queued = false;
  bool? _visible;

  void _setVisible(bool visible) {
    if (visible == _visible) return;
    _visible = visible;
    widget.document.show(
      widget.inlineClient ?? this,
      visible,
      inline: widget.inlineClient != null,
    );
  }

  @override
  void initState() {
    super.initState();
    // Render the very first frame with a play button and a static placeholder.
    if (widget.inlineClient != null) _setVisible(false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (_position != position) {
      _position?.removeListener(_check);
      _position = position;
      position?.addListener(_check);
    }
    _active = TickerMode.valuesOf(context).enabled;
    _check();
  }

  void _check() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      bool visible = _active && box is RenderBox && box.attached && box.hasSize;
      if (visible) {
        final rect =
            box.localToGlobal(Offset.zero) &
            Size(box.size.width, box.size.height < 1 ? 1 : box.size.height);
        visible = rect.overlaps(Offset.zero & MediaQuery.sizeOf(context));
        final viewport = Scrollable.maybeOf(context)?.context
            .findRenderObject();
        if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
          visible =
              visible &&
              rect.overlaps(
                viewport.localToGlobal(Offset.zero) & viewport.size,
              );
        }
      }
      _setVisible(visible);
    });
  }

  @override
  void dispose() {
    _position?.removeListener(_check);
    _setVisible(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _check();
    return widget.child;
  }
}

class _StandardSurface extends StatelessWidget {
  const _StandardSurface({
    super.key,
    required this.controller,
    required this.document,
  });
  final StandardUiController controller;
  final OpenUiDocument document;

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final c = controller;
    final doc = document;
    final theme = Theme.of(context);
    c.palette = ui.OpenUIThemeData(
      colors: ui.OpenUIColorScheme(
        primary: d.accent,
        surface: d.surface,
        onSurface: d.textPrimary,
        textMuted: d.textSecondary,
        border: d.border,
        grid: d.borderSoft,
        success: d.chatDiffAddText,
        warning: d.warning,
        danger: d.danger,
        info: d.accent,
      ),
      cardRadius: DwoMetrics.tileRadius,
      chartPalette: [
        d.accent,
        d.chatDiffAddText,
        d.warning,
        d.danger,
        d.textSecondary,
      ],
      skeletonBuilder: (context) => doc.paused
          ? Center(
              child: Text(
                context.tr('暂无数据'),
                style: DwoText.hint.copyWith(color: d.textSecondary),
              ),
            )
          : const Center(child: DwoSpinner()),
      errorBuilder: (context, _) => Text(
        context.tr('无法显示此视图'),
        style: DwoText.body.copyWith(color: d.textSecondary),
      ),
    );
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final locked = !doc.ready || doc.sending || c.busy;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            ExcludeFocus(
              excluding: locked,
              child: IgnorePointer(
                ignoring: locked,
                child: Theme(
                  data: theme.copyWith(
                    colorScheme: theme.colorScheme.copyWith(
                      primary: d.accent,
                      surface: d.surface,
                      onSurface: d.textPrimary,
                      outline: d.border,
                    ),
                    dividerColor: d.borderSoft,
                    textTheme: theme.textTheme.apply(
                      fontFamily: DwoText.body.fontFamily,
                      bodyColor: d.textPrimary,
                      displayColor: d.textPrimary,
                    ),
                    sliderTheme: theme.sliderTheme.copyWith(
                      activeTrackColor: d.accent,
                      thumbColor: d.accent,
                      inactiveTrackColor: d.rowFill,
                    ),
                  ),
                  child: DefaultTextStyle(
                    style: DwoText.body.copyWith(color: d.textPrimary),
                    child: ChatMediaOrigin(
                      remote: doc.remote,
                      sessionId: doc.sessionId,
                      child: ui.OpenUIRenderer(
                        key: ValueKey(doc.resetVersion),
                        library: c.library,
                        controller: c,
                        registry: _dwoRegistry(c, doc),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            for (final e in c.failures.entries)
              Row(
                spacing: 6,
                children: [
                  Icon(FLucideIcons.circleAlert, size: 14, color: d.warning),
                  Expanded(
                    child: Text(
                      '${context.tr("查询失败")} · ${e.value}',
                      style: DwoText.hint.copyWith(color: d.textSecondary),
                    ),
                  ),
                  DwoIconButton.small(
                    icon: FLucideIcons.refreshCw,
                    semanticLabel: context.tr('重试'),
                    onPressed: doc.paused
                        ? null
                        : () => c.refreshQueries(e.key),
                  ),
                ],
              ),
            if (doc.sending || doc.sendFailed || doc.submission != null)
              Text(
                context.tr(
                  doc.sending
                      ? '正在发送…'
                      : doc.sendFailed
                      ? '发送失败，点击重试'
                      : '已发送到会话',
                ),
                style: DwoText.hint.copyWith(
                  color: doc.sendFailed ? d.danger : d.textSecondary,
                ),
              ),
          ],
        );
      },
    );
  }
}

ui.ComponentRegistry _dwoRegistry(StandardUiController c, OpenUiDocument doc) {
  final media = _mediaBuilders(c, doc);
  if (c.advanced) {
    return ui.ComponentRegistry(
      builders: {
        for (final name in c.kit.signatures.keys)
          c.kit.parserName(name): (context, n, render) =>
              c.kit == OpenUiKit.dashboard
              ? _dashboard(context, name, n, c, render)
              : _intelligent(context, name, n, c, render),
        ...media,
      },
    );
  }
  return ui.ComponentRegistry(
    builders: {
      ...media,
      for (final name in ['CardHeader', 'InlineHeader', 'TextContent', 'Label'])
        name: (context, n, render) {
          final d = context.dwo;
          final header = ['CardHeader', 'InlineHeader'].contains(name);
          final text = n.stringOf(
            'title',
            n.stringOf('heading', n.stringOf('text')),
          );
          final detail = n.stringOf('subtitle', n.stringOf('description'));
          final size = n.stringOf('size');
          final base = header
              ? DwoText.sectionTitle
              : name == 'Label'
              ? DwoText.fieldLabel
              : size.startsWith('large')
              ? DwoText.rowValue
              : size.startsWith('small')
              ? DwoText.bodySmall
              : DwoText.body;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              if (text.isNotEmpty)
                Text(
                  text,
                  style: base.copyWith(
                    color: d.textPrimary,
                    fontWeight: size.endsWith('heavy') ? FontWeight.w600 : null,
                  ),
                ),
              if (detail.isNotEmpty)
                Text(
                  detail,
                  style: DwoText.bodySmall.copyWith(color: d.textSecondary),
                ),
            ],
          );
        },
      for (final name in [
        'MetricIndicatorInline',
        'MetricIndicatorWithStrikethrough',
      ])
        name: (context, n, render) => _standardMetric(context, n),
      'Accordion': (context, n, render) =>
          _ViewAccordion(items: n.nodesOf('items'), render: render),
      'AccordionItem': (context, n, render) =>
          _ViewAccordion(items: [n], render: render),
      'Modal': (context, n, render) =>
          _ViewModal(controller: c, node: n, render: render),
      for (final name in ['LineChart', 'AreaChart'])
        name: (context, n, render) =>
            _StandardTrend(node: n, palette: c.effectiveTheme.chartPalette),
      'Table': (context, n, render) {
        final cols = n.nodesOf('columns');
        if (cols.isEmpty ||
            cols.any((col) => col.component == '__QueryError')) {
          return const SizedBox.shrink();
        }
        if (cols.any((col) => col.component == '__Skeleton')) {
          return c.effectiveTheme.skeletonBuilder!(context);
        }
        final columns = [
          for (final col in cols)
            switch (col.props['data']) {
              null => const <Object?>[],
              final List data => data,
              final data => [data],
            },
        ];
        final length = columns.fold<int>(
          0,
          (max, col) => math.max(max, col.length),
        );
        Object cell(List data, int i) {
          if (i >= data.length) return '';
          final value = data[i];
          if (value is ui.ElementNode) return render(value);
          return value ?? '';
        }

        return _Table(
          headers: [for (final col in cols) col.stringOf('label')],
          rows: [
            for (var i = 0; i < length; i++)
              [for (final data in columns) cell(data, i)],
          ],
        );
      },
      'Tabs': (context, n, render) => _ViewTabs(
        key: ValueKey(n.componentId),
        items: n.nodesOf('items'),
        render: render,
      ),
      'Card': (context, n, render) {
        // Keep the library's layout semantics inside our shared card surface.
        if (n.nodesOf('children').isEmpty) return const SizedBox.shrink();
        final child = render(ui.ElementNode('Stack', n.props, n.statementId));
        return n.stringOf('variant') == 'clear'
            ? child
            : DwoGlassCard(
                padding: const EdgeInsets.all(14),
                fill: n.stringOf('variant') == 'sunk'
                    ? context.dwo.rowFill
                    : null,
                child: child,
              );
      },
      'Form': (context, n, render) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          for (final f in n.nodesOf('fields')) render(f),
          if (n.nodeOf('buttons') case final buttons?)
            Align(alignment: Alignment.centerRight, child: render(buttons)),
        ],
      ),
      'FormControl': (context, n, render) {
        final field = n.nodeOf('input');
        if (field == null) return const SizedBox.shrink();
        final rules = field.props['rules'];
        final error = c.errorFor(field.stringOf('name'));
        return DwoField(
          label: n.stringOf('label'),
          isRequired: rules is Map && rules['required'] == true,
          hint: n.props['hint'] as String?,
          error: error == null ? null : _validationText(context, error),
          child: render(field),
        );
      },
      for (final name in StandardUiController.controls)
        name: (context, n, render) => _standardControl(context, n, c, render),
      'Button': (context, n, render) {
        final label = n.stringOf('label');
        final variant = n.stringOf('variant', 'primary');
        final action = c.buttonAction(n);
        return DwoButton(
          label: label,
          variant: n.stringOf('type') == 'destructive'
              ? DwoButtonVariant.danger
              : variant == 'primary'
              ? DwoButtonVariant.primary
              : variant == 'tertiary'
              ? DwoButtonVariant.glass
              : DwoButtonVariant.secondary,
          size: switch (n.stringOf('size')) {
            'extra-small' => DwoButtonSize.compact,
            'small' => DwoButtonSize.small,
            _ => DwoButtonSize.regular,
          },
          onPressed: c.isStreaming || c.busy || action == null
              ? null
              : () {
                  FocusScope.of(context).unfocus();
                  unawaited(c.runAction(action));
                },
        );
      },
    },
  );
}

class _ViewTabs extends StatefulWidget {
  const _ViewTabs({super.key, required this.items, required this.render});
  final List<ui.ElementNode> items;
  final Widget Function(ui.ElementNode) render;
  @override
  State<_ViewTabs> createState() => _ViewTabsState();
}

class _ViewTabsState extends State<_ViewTabs> {
  String? selected;
  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final d = context.dwo;
    final current =
        widget.items
            .where((n) => n.stringOf('value') == selected)
            .firstOrNull ??
        widget.items.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          primary: false,
          child: Container(
            padding: DwoMetrics.segmentedPadding,
            decoration: BoxDecoration(
              color: d.glassTrack,
              borderRadius: BorderRadius.circular(DwoMetrics.segmentedRadius),
            ),
            child: Row(
              spacing: DwoMetrics.segmentGap,
              children: [
                for (final item in widget.items)
                  DwoAction(
                    selected: item == current,
                    onPressed: () =>
                        setState(() => selected = item.stringOf('value')),
                    radius: DwoMetrics.shellSegmentItemRadius,
                    child: Container(
                      height: DwoMetrics.shellSegmentItemHeight,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: item == current ? d.surface : Colors.transparent,
                        borderRadius: BorderRadius.circular(
                          DwoMetrics.shellSegmentItemRadius,
                        ),
                      ),
                      child: Text(
                        item.stringOf('trigger'),
                        style: DwoText.body.copyWith(
                          color: item == current
                              ? d.textPrimary
                              : d.textSecondary,
                          fontWeight: item == current
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        KeyedSubtree(
          key: ValueKey(current.stringOf('value')),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              for (final item in current.nodesOf('content'))
                widget.render(item),
            ],
          ),
        ),
      ],
    );
  }
}
