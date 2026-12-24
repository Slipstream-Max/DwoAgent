import 'dart:ui' show PointerDeviceKind;

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/usage_controller.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';

final _today = DateTime.utc(2026, 11, 22);
final _oldest = _today.subtract(const Duration(days: 364));
const _claude = 'anthropic/claude-opus';
const _gemini = 'gemini/gemini-pro';
const _calls = [
  (date: '2026-04-01', session: '年度历史会话', model: _gemini, tokens: 5000000),
  (date: '2026-10-26', session: '跨期会话', model: _claude, tokens: 500000),
  (date: '2026-11-12', session: '上一周的会话', model: _gemini, tokens: 800000),
  (date: '2026-11-18', session: '资料整理', model: _claude, tokens: 90000),
  (date: '2026-11-19', session: '样式调整', model: _gemini, tokens: 80000),
  (date: '2026-11-19', session: '接口排查', model: _gemini, tokens: 70000),
  (date: '2026-11-20', session: '组件重构', model: _claude, tokens: 60000),
  (date: '2026-11-21', session: '跨期会话', model: _claude, tokens: 100000),
  (date: '2026-11-21', session: '新增说明', model: _gemini, tokens: 10000),
  (date: '2026-11-22', session: '最近一次会话', model: _gemini, tokens: 9000),
  (date: '2026-11-22', session: '跨期会话', model: _gemini, tokens: 200000),
];

String _date(DateTime value) => value.toIso8601String().substring(0, 10);

int _sum(Iterable<int> values) => values.fold(0, (sum, value) => sum + value);

Map<String, Object?> _fixture(String method, Map<String, Object?> params) {
  final overview = method == 'usage.get';
  final end = overview
      ? _today
      : DateTime.parse('${params['endDate']}T00:00:00Z');
  final length = overview ? 365 : params['days']! as int;
  final start = end.subtract(Duration(days: length - 1));
  final from = _date(start.isBefore(_oldest) ? _oldest : start);
  final to = _date(end);
  final selected = params['date'];
  final range = _calls
      .where(
        (call) =>
            call.date.compareTo(from) >= 0 && call.date.compareTo(to) <= 0,
      )
      .toList();
  final slice = range
      .where((call) => selected == null || selected == call.date)
      .toList();
  final totals = _sum(range.map((call) => call.tokens));
  final calledOn = {for (final call in range) call.date};
  final models = {for (final call in range) call.model};

  return {
    'range': overview ? '1y' : '${length}d',
    'fromDate': from,
    'toDate': to,
    'selectedDate': ?selected,
    'totals': {
      'totalTokens': totals,
      'inputTokens': totals,
      'cachedTokens': totals * 7 ~/ 10,
      'requestCount': range.length,
      'activeDays': calledOn.length,
      'streakDays': 5,
    },
    'daily': [
      for (var offset = 0; offset < length; offset++)
        if (_date(start.add(Duration(days: offset))) case final date
            when date.compareTo(from) >= 0)
          {
            'date': date,
            'totalTokens': _sum(
              range.where((c) => c.date == date).map((c) => c.tokens),
            ),
            'requestCount': range.where((c) => c.date == date).length,
          },
    ],
    if (!overview) ...{
      'dailyModels': [
        for (final date in calledOn)
          for (final model in models)
            if (_sum(
                  range
                      .where((c) => c.date == date && c.model == model)
                      .map((c) => c.tokens),
                )
                case final tokens when tokens > 0)
              {'date': date, 'model': model, 'totalTokens': tokens},
      ],
      'sessions': [
        for (final title in slice.map((call) => call.session).toSet())
          _session(
            title,
            slice.where((call) => call.session == title).toList(),
          ),
      ],
    },
  };
}

Map<String, Object?> _session(
  String title,
  List<({String date, String session, String model, int tokens})> calls,
) => {
  'sessionId': title,
  'title': title,
  'lastAtMs': DateTime.parse('${calls.last.date}T00:00:00Z')
      .millisecondsSinceEpoch,
  'lastUsageDate': calls.last.date,
  'totalTokens': _sum(calls.map((c) => c.tokens)),
  'requestCount': calls.length,
  'models': [
    for (final model in calls.map((c) => c.model).toSet())
      {
        'model': model,
        'totalTokens': _sum(
          calls.where((c) => c.model == model).map((c) => c.tokens),
        ),
      },
  ],
};

void main() {
  setUpAll(loadDwoFonts);

  testWidgets('模型用量的趋势和会话共用时段，年热力图可钻取单日', (tester) async {
    final rpcCalls = <(String, Map<String, Object?>)>[];
    final container = ProviderContainer(
      overrides: [
        ...managementGuiFixtureOverrides,
        usageRpcCallerProvider.overrideWithValue((
          method, [
          params = const {},
        ]) async {
          rpcCalls.add((method, Map.of(params)));
          return _fixture(method, params);
        }),
      ],
    );
    addTearDown(container.dispose);

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1280, 1040) * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('本机'));
    await tap(find.text('设置'));
    await tap(find.text(SettingsSection.usage.label));

    expect(find.text('总 Token 消耗'), findsOneWidget);
    expect(find.text('70%'), findsOneWidget);
    expect(find.text('近一年'), findsOneWidget);
    expect(find.text('模型 Token 用量趋势'), findsOneWidget);
    expect(rpcCalls.map((call) => call.$1), ['usage.get', 'usage.period.get']);
    expect(rpcCalls.first.$2, isEmpty);
    expect(rpcCalls.last.$2, {'days': 30, 'endDate': '2026-11-22'});
    expect(find.text('800K Tokens'), findsNWidgets(2));
    expect(find.text('年度历史会话'), findsNothing);

    final chart = find.byKey(const ValueKey('usage-bar-2026-11-21'));
    final trendPosition = tester.getTopLeft(chart);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(chart));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.text('2026-11-21'), findsOneWidget);
    expect(tester.getTopLeft(chart), trendPosition);
    await mouse.removePointer();
    await tester.pumpAndSettle();

    await tap(find.text('7 天'));
    expect(rpcCalls.last.$2, {'days': 7, 'endDate': '2026-11-22'});
    expect(find.text('300K Tokens'), findsOneWidget);
    expect(find.text('上一周的会话'), findsNothing);
    final page = find.byKey(const ValueKey('usage-session-page'));
    final grid = find.byKey(const ValueKey('usage-heatmap-grid'));
    final heatmapBeforePaging = tester.widget<CustomPaint>(grid);
    final trendBeforePaging = tester.widget(chart);
    expect(tester.widget<Text>(page).data, '1 / 2');
    await tap(find.byTooltip('会话下一页'));
    expect(find.text('跨期会话'), findsNothing);
    expect(find.text('最近一次会话'), findsOneWidget);
    expect(tester.widget<Text>(page).data, '2 / 2');
    await tap(find.text('时间从新到旧'));
    expect(tester.widget<Text>(page).data, '1 / 2');
    expect(find.text('最近一次会话'), findsOneWidget);
    expect(tester.widget(grid), same(heatmapBeforePaging));
    expect(tester.widget(chart), same(trendBeforePaging));

    await tap(find.byTooltip('上一时间段'));
    expect(rpcCalls.last.$2, {'days': 7, 'endDate': '2026-11-15'});
    expect(find.text('上一周的会话'), findsOneWidget);
    expect(find.text('跨期会话'), findsNothing);
    await tap(find.byTooltip('下一时间段'));
    expect(find.text('300K Tokens'), findsOneWidget);

    await tester.ensureVisible(grid);
    await tester.pumpAndSettle();
    final painter = tester.widget<CustomPaint>(grid).painter!;
    final cells = painter.semanticsBuilder!(tester.getSize(grid));
    expect(cells, hasLength(365));
    expect(cells.last.properties.label, startsWith('2026-11-22'));
    final origin = tester.getTopLeft(grid);
    final saturday = origin + cells[363].rect.center;
    final sunday = origin + cells.last.rect.center;
    final heatmapMouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await heatmapMouse.addPointer(location: saturday);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('2026-11-21  ', findRichText: true),
      findsOneWidget,
    );
    await heatmapMouse.moveTo(sunday);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('2026-11-22  ', findRichText: true),
      findsOneWidget,
    );
    await heatmapMouse.removePointer();
    await tester.pumpAndSettle();

    await tester.longPressAt(saturday);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('2026-11-21  ', findRichText: true),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    // Neither the first week's empty slots nor the space between days can drill down.
    final beforeSelection = rpcCalls.length;
    await tester.tapAt(origin + const Offset(2, 2));
    await tester.tapAt((saturday + sunday) / 2);
    await tester.pumpAndSettle();
    expect(rpcCalls.length, beforeSelection);
    await tester.tapAt(saturday);
    await tester.pumpAndSettle();
    expect(rpcCalls.last.$2, {
      'days': 7,
      'endDate': '2026-11-22',
      'date': '2026-11-21',
    });
    expect(find.text('100K Tokens'), findsOneWidget);
    expect(find.text('最近一次会话'), findsNothing);
    expect(find.byKey(const ValueKey('usage-bar-2026-11-22')), findsOneWidget);
    await tap(find.byKey(const ValueKey('usage-clear-date')));
    expect(find.text('300K Tokens'), findsOneWidget);
    final count = rpcCalls.length;
    final trendBeforeMetric = tester.widget(chart);
    await tap(find.text('调用数'));
    expect(rpcCalls.length, count);
    expect(tester.widget(chart), same(trendBeforeMetric));
    expect(find.text('300K Tokens'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
