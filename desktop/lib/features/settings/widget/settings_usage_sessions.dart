part of 'settings_usage.dart';

/// Day lookups, sorting and pagination only update the session section.
class _UsageSessionSection extends ConsumerStatefulWidget {
  const _UsageSessionSection({
    required this.periodQuery,
    required this.dayQuery,
    required this.period,
    required this.periodMessage,
    required this.onClear,
    required this.modelColor,
  });

  final UsagePeriodKey? periodQuery;
  final UsageDaySessionsKey? dayQuery;
  final UsageSummary? period;
  final String periodMessage;
  final VoidCallback? onClear;
  final Color Function(BuildContext, String) modelColor;

  @override
  ConsumerState<_UsageSessionSection> createState() =>
      _UsageSessionSectionState();
}

class _UsageSessionSectionState extends ConsumerState<_UsageSessionSection> {
  int _page = 0;
  _SessionOrder _order = _SessionOrder.usage;
  List<SessionUsageItem>? _source;
  List<SessionUsageItem> _sorted = [];
  int _total = 0;

  @override
  void didUpdateWidget(_UsageSessionSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.periodQuery != oldWidget.periodQuery ||
        widget.dayQuery != oldWidget.dayQuery) {
      _page = 0;
    }
  }

  int _compare(SessionUsageItem a, SessionUsageItem b) {
    final byTime = b.lastAtMs.compareTo(a.lastAtMs);
    final byUsage = b.totalTokens.compareTo(a.totalTokens);
    final primary = _order == _SessionOrder.usage ? byUsage : byTime;
    final secondary = _order == _SessionOrder.usage ? byTime : byUsage;
    return primary != 0
        ? primary
        : secondary != 0
        ? secondary
        : a.sessionId.compareTo(b.sessionId);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = DwoL10n.of(context);
    final dayQuery = widget.dayQuery;
    final selectedDate = dayQuery?.date;
    final dayAsync = dayQuery == null
        ? null
        : ref.watch(usageDaySessionsProvider(dayQuery));
    final sessionSource = dayQuery == null
        ? widget.period?.sessions
        : dayAsync?.value?.sessions;
    final sessionMessage = dayQuery == null
        ? widget.periodMessage
        : l10n.t(dayAsync!.isLoading ? '正在加载模型用量…' : '模型用量数据暂时读不出来');
    if (!identical(_source, sessionSource)) {
      _source = sessionSource;
      _sorted = [...?sessionSource]..sort(_compare);
      _total = _sorted.fold(0, (sum, session) => sum + session.totalTokens);
    }
    final sessions = _sorted;
    final pages = math.max(1, (sessions.length + _pageSize - 1) ~/ _pageSize);
    final page = math.min(_page, pages - 1);
    final visible = sessions.skip(page * _pageSize).take(_pageSize);
    final colors = <String, Color>{
      for (final session in visible)
        for (final model in session.models)
          model.model: widget.modelColor(context, model.model),
    };
    return _UsageSection(
      title: l10n.t('按会话'),
      subtitle:
          selectedDate ??
          (sessionSource == null
              ? null
              : l10n.isEnglish
              ? '${sessions.length} ${sessions.length == 1 ? 'session' : 'sessions'}'
              : '${sessions.length} 个会话'),
      action: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 6,
        children: [
          if (widget.onClear != null)
            DwoButton(
              key: const ValueKey('usage-clear-date'),
              label: l10n.t('清除日期筛选'),
              icon: FLucideIcons.rotateCcw,
              size: DwoButtonSize.compact,
              onPressed: widget.onClear,
            ),
          _UsageTabs<_SessionOrder>(
            value: _order,
            options: [
              (_SessionOrder.usage, l10n.t('用量从高到低')),
              (_SessionOrder.recent, l10n.t('时间从新到旧')),
            ],
            onChanged: (value) {
              if (_order == value) return;
              setState(() {
                _order = value;
                _sorted.sort(_compare);
                _page = 0;
              });
            },
          ),
        ],
      ),
      child: sessionSource == null || sessions.isEmpty
          ? _UsageMessage(
              text: sessionSource == null
                  ? sessionMessage
                  : l10n.t(
                      selectedDate != null ? '当日没有会话调用记录' : '当前时间范围内还没有会话用量记录。',
                    ),
            )
          : _UsageSessions(
              sessions: visible,
              totalTokens: _total,
              colors: colors,
              pager: pages <= 1
                  ? null
                  : _UsagePager(
                      label: '${page + 1} / $pages',
                      labelKey: const ValueKey('usage-session-page'),
                      previousLabel: l10n.t('会话上一页'),
                      nextLabel: l10n.t('会话下一页'),
                      previous: page > 0
                          ? () => setState(() => _page = page - 1)
                          : null,
                      next: page + 1 < pages
                          ? () => setState(() => _page = page + 1)
                          : null,
                    ),
            ),
    );
  }
}

class _UsageSessions extends StatelessWidget {
  const _UsageSessions({
    required this.sessions,
    required this.totalTokens,
    required this.colors,
    this.pager,
  });
  final Iterable<SessionUsageItem> sessions;
  final int totalTokens;
  final Map<String, Color> colors;
  final Widget? pager;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (index, session) in sessions.indexed) ...[
        if (index > 0) const DwoDivider(indent: 18, endIndent: 18),
        _UsageSessionRow(
          key: ValueKey('usage-session-${session.sessionId}'),
          session: session,
          totalTokens: totalTokens,
          colors: colors,
        ),
      ],
      if (pager case final control?) ...[
        const DwoDivider(indent: 18, endIndent: 18),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          child: Align(alignment: Alignment.centerRight, child: control),
        ),
      ],
    ],
  );
}

class _UsageSessionRow extends StatelessWidget {
  const _UsageSessionRow({
    super.key,
    required this.session,
    required this.totalTokens,
    required this.colors,
  });
  final SessionUsageItem session;
  final int totalTokens;
  final Map<String, Color> colors;

  @override
  Widget build(BuildContext context) {
    final l10n = DwoL10n.of(context);
    final title = session.title.isEmpty ? session.sessionId : session.title;
    final tokens = session.totalTokens;
    final share = totalTokens > 0 ? tokens / totalTokens : 0.0;
    final tokensByModel = [
      for (final m in session.models)
        if (m.totalTokens > 0)
          (model: m.model, color: colors[m.model]!, tokens: m.totalTokens),
    ];
    final primaryColor = tokensByModel.firstOrNull?.color ?? context.dwo.accent;
    final recent =
        _calendarDate(session.lastUsageDate) ??
        (session.lastAtMs > 0
            ? DateTime.fromMillisecondsSinceEpoch(session.lastAtMs)
            : null);
    // 会话名跟设置页行标题同一档：14 / w600。
    final heading = DwoText.rowTitle.copyWith(
      color: context.dwo.textPrimary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            spacing: 8,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: primaryColor,
                  shape: BoxShape.circle,
                ),
              ),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: heading,
                ),
              ),
              Text('${formatUsageTokens(tokens)} Tokens', style: heading),
              _UsageTip(
                rich: TextSpan(
                  text: l10n.t('占所选时间内总用量'),
                  style: _usageText(context, primary: true),
                ),
                child: SizedBox(
                  width: 38,
                  child: Text(
                    _pct(share),
                    textAlign: TextAlign.right,
                    style: _usageText(context),
                  ),
                ),
              ),
            ],
          ),
          _UsageTip(
            rich: WidgetSpan(
              child: _UsageDetail(
                title: title,
                tokens: tokens,
                values: tokensByModel,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: Container(
                height: 9,
                color: context.dwo.rowFill,
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: share,
                  child: DwoReveal(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(5),
                      child: Row(
                        children: [
                          for (final value in tokensByModel)
                            Expanded(
                              flex: value.tokens,
                              child: ColoredBox(
                                color: value.color,
                                child: const SizedBox.expand(),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                [
                  '${formatUsageCount(session.requestCount)} ${l10n.t('次调用')}',
                  if (recent != null)
                    '${l10n.t('最近使用')} ${_shortDate(context, recent)}',
                ].join(' · '),
                style: _usageText(context),
              ),
              for (final value in tokensByModel)
                _UsageModelLabel(
                  name:
                      '${_shortModel(value.model)} ${_pct(tokens > 0 ? value.tokens / tokens : 0)}',
                  color: value.color,
                  dotSize: 6,
                ),
              if (session.deleted || session.archived)
                Text(
                  l10n.t(session.deleted ? '已删除' : '已归档'),
                  style: _usageText(context),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
