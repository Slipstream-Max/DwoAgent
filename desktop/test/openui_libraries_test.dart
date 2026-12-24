import 'dart:io';

import 'package:dwo_desktop/features/openui/blocks.dart';
import 'package:dwo_desktop/features/openui/document.dart';
import 'package:dwo_desktop/features/openui/kit_functions.dart';
import 'package:dwo_desktop/features/openui/kits.dart';
import 'package:dwo_desktop/features/openui/signatures.dart';
import 'package:openui_lang/openui_lang.dart' as ui;
import 'package:flutter_test/flutter_test.dart';

const overview = r'''
root = Dashboard([filters, totals, Section("流量",[Row([plot,details])],"最近一周")])
$period = "7d"
$q = ""
filters = FilterBar([PeriodPicker($period,[{value:"7d",label:"本周"},{value:"30d",label:"本月"}]),SearchFilter($q,"查找项目"),CompareToggle("上周",true)])
totals = Kpis([Kpi("请求数",$period == "7d" ? 72 : 294,"compact",61,"up","全部终端",Trend([2,4,3,5])),Kpi("平均耗时",21,"ms",35,"down")])
plot = Card("吞吐量",[TimeSeries(["一","二","三"],[Series("请求",[3,6,4],[2,2,5])],"area")],"half")
details = Card("项目",[Table([Column("名称",["A","B"],"primary"),Column("请求",[3,4],"bar",null,null,null,"sum")],10,true,$q)],"half")
''';
const lesson = r'''
root = Col([Title("练习"),form,Text(@Upper($name)),Text(@Pow($length,2)),Svg([Rect(0,0,$length,4,"chart1")],"0 0 10 4","示意图")])
$name = "abc"
$length = 4
form = Form([Card([Input($name,"姓名","text","请填写",{required:true}),Slider($length,0,10,1,"长度")]),Button("完成",@ToAssistant("完成练习"))])
''';

Iterable<ui.ElementNode> nodes(Object? root) sync* {
  if (root is ui.ElementNode) {
    yield root;
    for (final value in root.props.values) {
      yield* nodes(value);
    }
  } else if (root is List) {
    for (final v in root) {
      yield* nodes(v);
    }
  }
}

OpenUiDocument parse(String text, {int? chunk}) {
  final doc = OpenUiDocument();
  addTearDown(doc.dispose);
  if (chunk == null) {
    doc.push(text);
  } else {
    for (var i = 0; i < text.length; i += chunk) {
      doc.push(text.substring(i, (i + chunk).clamp(0, text.length)));
    }
  }
  doc.finish();
  expect(
    doc.ready,
    isTrue,
    reason: '$text\n${doc.standard?.parseCurrent().errors.map((e) => e.code)}',
  );
  return doc;
}

void main() {
  test('public catalogs have separate schemas, including colliding names', () {
    expect(dashboardSignatures, hasLength(46));
    expect(intelligentSignatures, hasLength(51));
    for (final kit in OpenUiKit.values) {
      expect(kit.library.byName, isNot(contains('HtmlView')));
      expect(kit.library.byName, isNot(contains('WebView')));
    }
    expect(kitFunctions, hasLength(60));
    for (final k in [OpenUiKit.dashboard, OpenUiKit.intelligent]) {
      for (final e in k.signatures.entries) {
        expect(
          k.library.byName[k.parserName(e.key)]?.props.map((p) => p.name),
          e.value
              .split(' ')
              .where((s) => s.isNotEmpty)
              .map((s) => s.replaceAll('?', '')),
        );
      }
    }
  });
  test(
    'fences select independently and variable changes update the subtree',
    () {
      final blocks = splitOpenUi(
        '正文\n~~~openui\n$overview\n~~~\n中间\n~~~openui\n$lesson\n~~~\n结束',
      )!;
      final sources = blocks.map((e) => e.source).whereType<String>().toList();
      expect(sources.map(OpenUiKit.detect), [
        OpenUiKit.dashboard,
        OpenUiKit.intelligent,
      ]);
      final a = parse(sources[0], chunk: 11), b = parse(sources[1], chunk: 7);
      final ac = a.standard!, bc = b.standard!;
      expect(ac.compare, isTrue);
      expect(
        nodes(a.root).map((n) => n.component),
        containsAll([
          'KitCard',
          'Section',
          'Kpi',
          'Table',
          'Column',
          'TimeSeries',
          'Series',
        ]),
      );
      final period = nodes(a.root)
          .firstWhere((n) => n.component == 'PeriodPicker');
      expect(ac.fieldKey(period), 'period');
      ac.setFormValue('period', '30d');
      expect(
        nodes(a.root).firstWhere((n) => n.component == 'Kpi').props['value'],
        294,
      );
      expect(
        nodes(b.root).map((n) => n.component),
        containsAll(['KitForm', 'KitCard', 'Input', 'Slider', 'Rect']),
      );
      expect(
        bc.fieldKey(nodes(b.root).firstWhere((n) => n.component == 'Input')),
        'name',
      );
      bc.setFormValue('name', 'hello');
      bc.setFormValue('length', 7);
      expect(
        nodes(b.root)
            .where((n) => n.component == 'Text')
            .map((n) => n.props['text']),
        ['HELLO', 49],
      );
      expect(
        nodes(b.root).firstWhere((n) => n.component == 'Rect').props['width'],
        7,
      );
      expect(b.overrides, {'name': 'hello', 'length': 7});
      expect(a.overrides, {'period': '30d'});
      b.reset();
      expect(b.overrides, isEmpty);
      expect(
        nodes(b.root).firstWhere((n) => n.component == 'Rect').props['width'],
        4,
      );
    },
  );
  test('calendar, custom dates and formatting', () {
    expect(
      kitDateRange('7d', now: DateTime(2024, 3, 1))?['start'],
      '2024-02-24',
    );
    expect(kitDateRange('2024-02-29..2024-03-01')?['days'], 2);
    expect(kitDateRange('2023-02-29..2023-03-01'), isNull);
    expect(formatMetric(.823, 'ratio'), '82.3%');
    expect(formatMetric(30, {'prefix': '#', 'suffix': ' 件'}), '#30 件');
  });
  test('aliases do not rewrite string contents or old Stack programs', () {
    expect(
      OpenUiKit.detect(r'root = Stack([TextContent("root = Col([Card(")])'),
      OpenUiKit.general,
    );
    expect(
      OpenUiKit.intelligent.prepare(r'root = Col([Card([Text("Card(")])])'),
      r'root = Col([KitCard([Text("Card(")])])',
    );
  });

  test('the bundled Agent references describe the exact public signatures', () {
    for (final (file, defs) in [
      ('dashboard', dashboardSignatures),
      ('intelligent', intelligentSignatures),
      ('functions', kitFunctionSignatures),
    ]) {
      final text = File('../resources/skills/dwo-openui/references/$file.md')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      for (final e in defs.entries) {
        final signature =
            '${file == 'functions' ? '@' : ''}${e.key}(${e.value.split(' ').join(', ')})';
        expect(text.split('\n'), contains(signature));
      }
    }
  });
  test('all shipped skill examples parse as written and also in chunks', () {
    for (final path in [
      'SKILL.md',
      'references/dashboard.md',
      'references/intelligent.md',
    ]) {
      final text = File('../resources/skills/dwo-openui/$path')
          .readAsStringSync();
      final blocks = splitOpenUi(text)!;
      final sources = blocks.map((e) => e.source).whereType<String>().toList();
      expect(sources, isNotEmpty);
      for (final code in sources) {
        final doc = parse(code, chunk: 17);
        final result = doc.standard!.parseCurrent();
        expect(
          result.errors.where((e) => !e.warning).map((e) => e.code),
          isEmpty,
          reason: code,
        );
        expect(nodes(doc.root), isNotEmpty);
      }
    }
  });
  test('queries respect the existing chat play gate, react to filter edits and reset', () async {
    final requests = <Map<String, Object?>>[];
    final doc =
        OpenUiDocument(
            readTool: (name, params) async {
              requests.add(params);
              return {'amount': requests.length * 10};
            },
          )
          ..push(r'''root = Dashboard([FilterBar([DateRangeFilter($days)]),Kpis([Kpi("数量",stats.amount)])])
$days = "7d"
range = @DateRange($days)
stats = Query("metrics",{days:range.days},{amount:0})''')
          ..finish();
    addTearDown(doc.dispose);
    final client = Object();
    doc.show(client, true, inline: true);
    await Future<void>.delayed(Duration.zero);
    expect(requests, isEmpty);
    doc.setPaused(false, inline: client);
    await Future<void>.delayed(Duration.zero);
    expect(requests.single['days'], 7);
    doc.standard!.setFormValue('days', '30d');
    await Future<void>.delayed(Duration.zero);
    expect(requests.last['days'], 30);
    expect(nodes(doc.root).last.props['value'], 20);
    doc.unfocusChat(client);
    doc.standard!.setFormValue('days', '90d');
    await Future<void>.delayed(Duration.zero);
    expect(requests, hasLength(2));
    doc.reset();
    expect(doc.overrides, isEmpty);
  });
  test(
    'all extra functions execute and the important edge cases round trip',
    () {
      const list = [1, 2, 3];
      const data = [
        {'group': 'a', 'num': 2, 'date': '2024-05-01'},
        {'group': 'a', 'num': 4, 'date': '2024-05-02'},
      ];
      final samples = <String, List<Object?>>{
        'DateRange': ['7d'],
        'MixColor': ['#000', '#fff', .5],
        'GroupBy': [data, 'group', 'num'],
        'Pivot': [data, 'date', 'group', 'num'],
        'Top': [data, 'num', 1],
        'Between': [data, 'num', 2, 3],
        'Bucket': [data, 'date', 'day', 'num'],
        'Cumulative': [list, ''],
        'MovingAvg': [list, '', 2],
        'Change': [120, 100],
        'Histogram': [list, 2],
        'Stats': [list],
        'Now': [],
        'FormatDate': ['2024-01-01', 'iso'],
        'AddDays': ['2024-02-28', 1],
        'DaysBetween': ['2024-02-28', '2024-03-01'],
        'Today': [],
        'AddMonths': ['2024-01-31', 1],
        'MonthsBetween': ['2024-01-01', '2024-04-01'],
        'StartOf': ['2024-04-07', 'week'],
        'Append': [list, 4],
        'Prepend': [list, 0],
        'Concat': [
          list,
          [5],
        ],
        'Remove': [data, 'num', '2'],
        'RemoveAt': [list, -1],
        'Update': [data, 'num', '2', 'num', 8],
        'Toggle': [list, '1'],
        'Includes': [list, '2'],
        'Find': [data, 'num', '4'],
        'IndexOf': [list, '3'],
        'Take': [list, -1],
        'Slice': ['ab', 0, 1],
        'Unique': [
          [
            1,
            '1',
            {'a': 1, 'b': 2},
            {'b': 2, 'a': 1},
          ],
        ],
        'Reverse': [list],
        'Range': [0, 3],
        'Pick': [list],
        'Shuffle': [list],
        'Flatten': [
          [list, list],
        ],
        'Chunk': [list, 2],
        'Pow': [2, 3],
        'Sqrt': [9],
        'Random': [1, 2, true],
        'Clamp': [10, 0, 8],
        'Percent': [3, 4],
        'Lerp': [1, 3, .5],
        'Allocate': [
          100,
          [1, 1, 1],
        ],
        'Payment': [100, 0, 2],
        'Convert': [1, 'km', 'm'],
        'Format': [600, 'number', 1],
        'Join': [list, '-'],
        'Plural': [1, 'apple'],
        'Pad': [9, 2],
        'Upper': ['a'],
        'Lower': ['B'],
        'Trim': [' a '],
        'Capitalize': ['new york'],
        'Split': [' a, b ,'],
        'Replace': ['aba', 'a', 'x'],
        'Duration': [245, 'clock'],
        'Default': ['', '未设置'],
      };
      expect(samples.keys.toSet(), kitFunctionSignatures.keys.toSet());
      final result = <String, dynamic>{};
      for (final f in kitFunctions) {
        final args = samples[f.name]!;
        result[f.name] = f.fn({
          for (final (i, x) in args.indexed) f.params[i].name: x,
        });
        expect(result[f.name], isNotNull, reason: f.name);
      }
      expect(result['GroupBy'], [
        {'key': 'a', 'value': 6},
      ]);
      expect(result['MovingAvg'], [1, 1.5, 2.5]);
      expect(result['Histogram'], [
        {'key': '1', 'value': 1},
        {'key': '2', 'value': 2},
      ]);
      expect(result['Allocate'], [33.34, 33.33, 33.33]);
      expect(result['Convert'], 1000);
      expect(result['MixColor'], '#808080');
      expect(result['Toggle'], [2, 3]);
      expect(result['Unique'], hasLength(2));
      expect(result['IndexOf'], 2);
      expect(result['Format'], '600');
      expect(result['Duration'], '4:05');
      expect(result['AddDays'], '2024-02-29');
      expect(result['AddMonths'], '2024-02-29');
      expect(result['StartOf'], '2024-04-01');
    },
  );

  test('nested media survives chunk boundaries and leaves examples intact', () {
    const source = r'''
root = Stack([Card([Mermaid("graph TD\nA-->B"),Tabs([TabItem("a","流程",[RawSvg("<svg/>")])])]), CodeBlock("dart","Mermaid(x) RawSvg( )")])
''';
    final doc = parse(source, chunk: 1);
    expect(doc.standard!.parseCurrent().errors, isEmpty);
    expect(
      nodes(doc.root)
          .where((n) => n.component == 'CodeBlock')
          .map((n) => n.props['codeString']),
      ['graph TD\nA-->B', '<svg/>', 'Mermaid(x) RawSvg( )'],
    );
  });
}
