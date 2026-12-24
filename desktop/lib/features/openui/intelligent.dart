part of 'view.dart';

Widget _intelligent(
  BuildContext context,
  String name,
  _Node n,
  StandardUiController c,
  _Render render,
) {
  final p = n.props, d = context.dwo;
  final children = _nodes(p['children']);
  final text = _str(p['text']);
  final label = n.stringOf('label');
  final icon = _icon(p['icon']);
  final action = c.buttonAction(n);
  final VoidCallback? press =
      action == null || p['disabled'] == true || c.busy || c.isStreaming
      ? null
      : () {
          FocusScope.of(context).unfocus();
          unawaited(c.runAction(action));
        };
  if (boundProps.containsKey(name)) return _kitControl(context, n, c);
  switch (name) {
    case 'Col':
    case 'Row':
    case 'Box':
      return _layout(context, n, children, render);
    case 'Card':
      return DwoGlassCard(
        fill: p['variant'] == 'soft' ? d.rowFill : null,
        padding: EdgeInsets.all(_space(p['padding'], 14)),
        child: _stack(children.map(render).toList(), gap: _space(p['gap'], 10)),
      );
    case 'Form':
      final fields = p['children'] is String ? _nodes(p['fields']) : children;
      return _stack(fields.map(render).toList(), gap: 14);
    case 'Grid':
      return _columns(
        children.map(render).toList(),
        columns: _num(p['columns'], 2).toInt().clamp(1, 12),
        minWidth: _num(
          p['minChildWidth'],
          children.any((child) => child.component == 'KitCard') ? 158 : 112,
        ).clamp(30, 960),
        gap: _space(p['gap'], 10),
      );
    case 'Carousel':
      return _CarouselView(
        itemWidth: _num(p['itemWidth'], 240).clamp(48, 1200),
        gap: _space(p['gap'], 10),
        children: children.map(render).toList(),
      );
    case 'Divider':
      return const DwoDivider();
    case 'Spacer':
      return const SizedBox(height: 12, width: 12);
    case 'Popover':
      return _KitPopover(n: n, render: render);
    case 'Title':
      final style = switch (p['size']) {
        'sm' => DwoText.tileTitle,
        'lg' => DwoText.dialogTitle,
        'xl' || '2xl' => DwoText.pageTitle,
        '3xl' => DwoText.brand,
        _ => DwoText.sectionTitle,
      };
      return Text(
        text,
        style: style.copyWith(color: _color(context, p['color'])),
      );
    case 'Text':
      final base = switch (p['size']) {
        'xs' => DwoText.hint,
        'sm' => DwoText.bodySmall,
        'lg' => DwoText.rowTitle,
        _ => DwoText.body,
      };
      final style = base.copyWith(
        color: _color(
          context,
          p['color'],
          DefaultTextStyle.of(context).style.color,
        ),
        fontWeight: switch (p['weight']) {
          'medium' => FontWeight.w500,
          'semibold' => FontWeight.w600,
          _ => FontWeight.w400,
        },
        fontStyle: p['italic'] == true ? FontStyle.italic : null,
        decoration: p['lineThrough'] == true
            ? TextDecoration.lineThrough
            : null,
        fontFeatures: p['tabularNums'] == true ? _figures : null,
      );
      final lines = p['maxLines'] is num
          ? _num(p['maxLines']).toInt().clamp(1, 256)
          : null;
      if (p['text'] case final List runs) {
        return Text.rich(
          TextSpan(
            children: [
              for (final run in runs)
                if (run is _Node)
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: render(run),
                  )
                else
                  TextSpan(text: _str(run)),
            ],
          ),
          style: style,
          maxLines: lines,
          overflow: lines == null ? null : TextOverflow.ellipsis,
        );
      }
      return Text(
        text,
        style: style,
        maxLines: lines,
        overflow: lines == null ? null : TextOverflow.ellipsis,
      );
    case 'Label':
      return Text(
        text,
        style: DwoText.fieldLabel.copyWith(color: d.textPrimary),
      );
    case 'Caption':
      return _caption(
        context,
        text,
        color: _color(context, p['color'], d.textSecondary),
      );
    case 'Badge':
      return Align(
        widthFactor: 1,
        heightFactor: 1,
        alignment: Alignment.centerLeft,
        child: _tag(
          context,
          text,
          color: _color(context, p['color'], d.textSecondary),
          icon: icon,
        ),
      );
    case 'Quote':
      return Container(
        padding: const EdgeInsets.only(left: 12, top: 3, bottom: 3),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: d.border, width: 3)),
        ),
        child: _stack([
          Text(text, style: DwoText.body.copyWith(color: d.textPrimary)),
          if (n.stringOf('cite').isNotEmpty)
            _caption(context, n.stringOf('cite')),
        ], gap: 4),
      );
    case 'Link':
      return Align(
        widthFactor: 1,
        heightFactor: 1,
        alignment: Alignment.centerLeft,
        child: DwoAction(
          onPressed: () => unawaited(
            c.runAction(ui.ActionValue('OpenUrl', [n.stringOf('url')])),
          ),
          child: Text(
            text,
            style: DwoText.body.copyWith(
              color: d.accent,
              decoration: TextDecoration.underline,
              decorationColor: d.accent,
            ),
          ),
        ),
      );
    case 'Icon':
      return Icon(
        _icon(p['name']) ?? FLucideIcons.circleQuestionMark,
        color: _color(context, p['color']),
        size: switch (p['size']) {
          'sm' => 14,
          'lg' => 22,
          'xl' => 28,
          _ => 17,
        },
      );
    case 'Button':
      final button = DwoButton(
        label: label,
        icon: icon,
        onPressed: press,
        size: switch (p['size']) {
          'sm' => DwoButtonSize.compact,
          'lg' => DwoButtonSize.regular,
          _ => DwoButtonSize.small,
        },
        tone: switch (p['color']) {
          'success' => DwoButtonTone.success,
          'danger' => DwoButtonTone.danger,
          _ => null,
        },
        variant: switch (p['variant']) {
          'ghost' => DwoButtonVariant.ghost,
          'outline' => DwoButtonVariant.outline,
          'soft' => DwoButtonVariant.secondary,
          _ when p['color'] == 'danger' => DwoButtonVariant.danger,
          _ => DwoButtonVariant.primary,
        },
      );
      if (p['block'] == true) {
        return SizedBox(width: double.infinity, child: button);
      }
      return Align(alignment: Alignment.centerLeft, child: button);
    case 'IconButton':
      return Align(
        alignment: Alignment.centerLeft,
        child: DwoIconButton(
          icon: icon ?? FLucideIcons.circleQuestionMark,
          semanticLabel: label.isEmpty ? n.stringOf('icon') : label,
          onPressed: press,
          color: p['variant'] == 'solid' ? d.accent : null,
          variant: p['variant'] == 'outline'
              ? DwoIconButtonVariant.glass
              : DwoIconButtonVariant.plain,
        ),
      );
    case 'Pressable':
      final selected = p['selected'] == true;
      final radius = _radius(p['radius']);
      return DwoAction(
        onPressed: press,
        radius: radius,
        selected: selected,
        child: Container(
          padding: EdgeInsets.all(_space(p['padding'])),
          decoration: BoxDecoration(
            color: _color(
              context,
              p['background'],
              selected ? d.accent.withValues(alpha: .1) : d.rowFill,
            ),
            border: Border.all(color: selected ? d.accent : Colors.transparent),
            borderRadius: BorderRadius.circular(radius),
          ),
          child: _stack(children.map(render).toList()),
        ),
      );
    case 'ListItem':
      return _stack([
        Text(
          n.stringOf('title'),
          style: DwoText.body.copyWith(
            color: d.textPrimary,
            fontWeight: FontWeight.w500,
          ),
        ),
        if (n.stringOf('description').isNotEmpty)
          Text(
            n.stringOf('description'),
            style: DwoText.bodySmall.copyWith(color: d.textSecondary),
          ),
        for (final child in children) render(child),
      ], gap: 4);
    case 'List':
      return _intelligentList(context, n, render);
    case 'Table':
      final headers = _strings(p['columns']);
      final rows = [
        for (final cells in _items(p['rows']).whereType<List>())
          [
            for (var i = 0; i < headers.length; i++)
              if (_at(cells, i) case final _Node cell)
                render(cell)
              else
                _str(_at(cells, i)),
          ],
      ];
      return headers.isEmpty
          ? _noData(context)
          : _Table(headers: headers, rows: rows);
    case 'Flashcard':
      return _Flashcard(
        key: ValueKey((
          n.componentId,
          p['front'] is String ? p['front'] : null,
        )),
        n: n,
        render: render,
      );
    case 'Celebration':
      return _Celebration(when: p['when'] == true && !c.isStreaming);
    case 'Chart':
      return _intelligentChart(context, n, c);
    case 'Svg':
      return _drawing(context, n, render);
    case 'YouTube':
      final id = _videoId(n.stringOf('video'));
      if (id == null) return _caption(context, context.tr('无效的视频地址'));
      final title = n.stringOf('title').trim();
      return Align(
        alignment: Alignment.centerLeft,
        child: DwoButton(
          label: title.isEmpty ? 'YouTube' : 'YouTube · $title',
          icon: FLucideIcons.externalLink,
          size: DwoButtonSize.small,
          onPressed: c.isStreaming || c.busy
              ? null
              : () => unawaited(
                  c.runAction(
                    ui.ActionValue('OpenUrl', [
                      'https://www.youtube.com/watch?v=$id',
                    ]),
                  ),
                ),
        ),
      );
    default:
      // Shapes are normally consumed by Svg. Draw a standalone shape in a
      // bounded viewport too, instead of silently rendering an empty row.
      return _drawing(
        context,
        _Node('Svg', {
          'viewBox': '0 0 300 180',
          'children': [n],
        }, n.statementId),
        render,
      );
  }
}

double? _length(Object? value, double limit) {
  if (value == null) return null;
  final raw = _str(value).trim();
  final fraction = raw.endsWith('%');
  if (fraction && !limit.isFinite) return null;
  final n = kitNumber(raw.replaceFirst(RegExp(r'(?:px|%)$'), ''));
  if (n == null) return null;
  final v = fraction ? limit * n / 100 : n.toDouble();
  return v.clamp(0.0, math.min(2048.0, limit));
}

Widget _layout(
  BuildContext context,
  _Node n,
  List<_Node> children,
  _Render render,
) {
  final p = n.props, d = context.dwo;
  final horizontal = n.component == 'Row' || p['direction'] == 'row';
  final gap = _space(p['gap'], n.component == 'Col' ? 12 : 8);
  final align = switch (p['align']) {
    'start' => CrossAxisAlignment.start,
    'end' => CrossAxisAlignment.end,
    'center' => CrossAxisAlignment.center,
    'stretch' when !horizontal => CrossAxisAlignment.stretch,
    _ => horizontal ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
  };
  final justify = switch (p['justify']) {
    'end' => MainAxisAlignment.end,
    'center' => MainAxisAlignment.center,
    'between' => MainAxisAlignment.spaceBetween,
    _ => MainAxisAlignment.start,
  };
  Widget row(BoxConstraints box) {
    final count = children.length;
    if (count == 0) return const SizedBox.shrink();
    final wraps =
        p['wrap'] == true || box.maxWidth < (count - 1) * gap + count * 54;
    if (wraps) {
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: switch (justify) {
          MainAxisAlignment.end => WrapAlignment.end,
          MainAxisAlignment.center => WrapAlignment.center,
          MainAxisAlignment.spaceBetween => WrapAlignment.spaceBetween,
          _ => WrapAlignment.start,
        },
        children: children.map(render).toList(),
      );
    }

    final available = math.max(0.0, box.maxWidth - gap * (count - 1));
    final fixed = <int, double>{};
    for (final (i, child) in children.indexed) {
      final w = _length(child.props['width'], available);
      if (w != null) {
        fixed[i] = w;
        continue;
      }
      if (const [
        'Icon',
        'IconButton',
        'Badge',
        'Label',
        'Button',
      ].contains(child.component)) {
        final label = child.stringOf('label', _str(child.props['text']));
        final estimate = TextPainter(
          text: TextSpan(text: label, style: DwoText.body),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final measured = estimate.width;
        estimate.dispose();
        fixed[i] = switch (child.component) {
          'Icon' => 28,
          'IconButton' => 32,
          'Button' => measured + (child.props['icon'] != null ? 56 : 32),
          'Badge' => measured + (child.props['icon'] != null ? 43 : 20),
          _ => measured + 24,
        };
      }
    }
    final used = fixed.values.fold<double>(0, (a, b) => a + b);
    if (used > available - (count - fixed.length) * 32) fixed.clear();
    return Row(
      spacing: gap,
      crossAxisAlignment: align,
      mainAxisAlignment: justify,
      children: [
        for (final (i, child) in children.indexed)
          if (child.component == 'Spacer')
            const Spacer()
          else if (fixed[i] case final w?)
            SizedBox(width: w, child: render(child))
          else
            Flexible(
              fit: FlexFit.tight,
              flex: _num(child.props['flex'], 1).round().clamp(1, 100),
              child: render(child),
            ),
      ],
    );
  }

  final content = horizontal
      ? LayoutBuilder(builder: (_, b) => row(b))
      : Column(
          mainAxisAlignment: justify,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: align,
          spacing: gap,
          children: children.map(render).toList(),
        );
  if (n.component != 'Box') return content;
  final background = _color(context, p['background'], Colors.transparent);
  final ink = background.a > .6
      ? background.computeLuminance() > .42
            ? Colors.black
            : Colors.white
      : d.textPrimary;
  return LayoutBuilder(
    builder: (_, box) {
      final w = _length(p['width'], box.maxWidth);
      final h = _length(p['height'], box.maxHeight);
      final child = Container(
        width: w,
        height: h,
        padding: EdgeInsets.all(_space(p['padding'], 0)),
        decoration: BoxDecoration(
          color: background,
          border: p['border'] == true ? Border.all(color: d.borderSoft) : null,
          borderRadius: BorderRadius.circular(_radius(p['radius'])),
        ),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: ink),
          child: h == null
              ? content
              : SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: math.max(
                        0,
                        h - 2 * _space(p['padding'], 0) - 2,
                      ),
                    ),
                    child: content,
                  ),
                ),
        ),
      );
      return w == null
          ? child
          : Align(alignment: Alignment.centerLeft, child: child);
    },
  );
}

Widget _intelligentList(BuildContext context, _Node n, _Render render) {
  final items = _items(n.props['items'])
      .expand((e) => e is List ? e : [e])
      .toList();
  final timeline = n.props['timeline'] == true;
  final d = context.dwo;
  final markers = [
    for (final (i, entry) in items.indexed)
      if (entry is _Node && entry.stringOf('marker').isNotEmpty)
        entry.stringOf('marker')
      else
        switch (n.props['marker']) {
          'none' => '',
          'number' => '${i + 1}.',
          _ => '•',
        },
  ];
  final width = markers.any((e) => e.length > 2 && _icon(e) == null)
      ? 58.0
      : 24.0;
  return _stack([
    for (final (i, entry) in items.indexed)
      Stack(
        children: [
          if (timeline && i < items.length - 1)
            Positioned(
              top: 23,
              bottom: 0,
              left: width / 2,
              child: ColoredBox(
                color: d.border,
                child: const SizedBox(width: 1),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              if (markers[i].isNotEmpty || timeline)
                SizedBox(
                  width: width,
                  child: Center(
                    child: _icon(markers[i]) != null
                        ? Icon(_icon(markers[i]), size: 16, color: d.accent)
                        : Text(
                            markers[i],
                            style: DwoText.bodySmall.copyWith(
                              color: d.textSecondary,
                            ),
                          ),
                  ),
                ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                    bottom: i == items.length - 1 ? 0 : 12,
                  ),
                  child: _slot(entry, render),
                ),
              ),
            ],
          ),
        ],
      ),
  ], gap: 0);
}

// Keep the video ID only. A tap uses the same external URL action as Link.
String? _videoId(String input) {
  final v = input.trim();
  final id = RegExp(r'^[\w-]{11}$');
  if (id.hasMatch(v)) return v;
  final url = Uri.tryParse(v);
  if (url == null ||
      !{'https', 'http'}.contains(url.scheme) ||
      url.userInfo.isNotEmpty) {
    return null;
  }
  final host = url.host.toLowerCase().replaceFirst(
    RegExp(r'^(www|m|music)\.'),
    '',
  );
  final path = url.pathSegments;
  final candidate = switch (host) {
    'youtu.be' => path.firstOrNull,
    'youtube.com' || 'youtube-nocookie.com' =>
      path.firstOrNull == 'watch'
          ? url.queryParameters['v']
          : path.length >= 2 && {'shorts', 'embed', 'live'}.contains(path.first)
          ? path[1]
          : null,
    _ => null,
  };
  return candidate != null && id.hasMatch(candidate) ? candidate : null;
}
