import 'dart:async';
import 'dart:convert';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/components/dwo_field.dart';
import 'package:dwo_desktop/design/components/dwo_row.dart' show DwoChoice;
import 'package:dwo_desktop/design/components/dwo_switch.dart';
import 'package:dwo_desktop/design/components/dwo_spinner.dart';
import 'package:dwo_desktop/features/openui/document.dart';
import 'package:dwo_desktop/features/openui/toolbar.dart';
import 'package:dwo_desktop/features/openui/view.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

const dashboard = r'''
root = Stack([CardHeader("实验仪表盘","运行数据"), summary, mode, tabs, refresh])
$mode = "a"
data = Query("metrics",{mode:$mode},{total:0,rows:[]},3)
summary = MetricIndicatorInline(data.total, "样本")
mode = Select("mode", [SelectItem("a","今日"),SelectItem("b","昨日")],"统计周期", null, $mode)
tabs = Tabs([TabItem("a","趋势",[plot]), TabItem("b","明细",[grid])])
plot = LineChart(["周一","周二","周三"], [Series("次", [3,8,5])])
grid = Table([Col("实验",data.rows.name),Col("数值",data.rows.value)])
refresh = Button("刷新",@Run(data))
''';

const survey = r'''
root = Stack([CardHeader("查看行程"), rain, form])
$tripDate = ""
$mode = "walk"
form = Form("travel", Buttons([send]), [day, travel])
day = FormControl("出行日期",Input("date","输入日期","text",{required:true},$tripDate))
travel = FormControl("出行方式",RadioGroup("mode",[RadioItem("步行","","walk"),RadioItem("公交","","bus")],null,null,$mode))
rain = SwitchGroup("rain",[SwitchItem("雨天备选","", "enabled",false)])
send = Button("确认出行",@ToAssistant("按日期精修行程",{choice:$mode}))
''';

Widget host(
  OpenUiDocument doc, {
  double width = 360,
  bool enabled = true,
  Brightness brightness = Brightness.light,
}) => MaterialApp(
  theme: dwoMaterialTheme(brightness),
  home: Scaffold(
    body: TickerMode(
      enabled: enabled,
      child: SingleChildScrollView(
        child: SizedBox(
          width: width,
          child: OpenUiView(document: doc),
        ),
      ),
    ),
  ),
);

OpenUiDocument document(
  String code, {
  ui.OpenUIToolProvider? read,
  ui.OpenUIToolProvider? write,
  void Function(ui.ActionEvent)? onSubmit,
  Future<void> Function(String)? openLink,
}) {
  final doc =
      OpenUiDocument(
          readTool: read,
          writeTool: write,
          onSubmit: onSubmit,
          openLink: openLink,
        )
        ..push(code)
        ..finish();
  addTearDown(doc.dispose);
  expect(doc.ready, isTrue, reason: code);
  return doc;
}

void main() {
  test('parsing programs with queries, writes or links performs no effects', () async {
    for (final code in [
      'root = Stack([Button("go", @OpenUrl("https://example.org"))])',
      'root = Stack([Button("go", @Run(fetch))])\nfetch = Query("remote", {})',
      'root = Stack([Button("go", @Run(write))])\nwrite = Mutation("remote", {})',
    ]) {
      document(
        code,
        read: (_, _) => fail('premature read'),
        write: (_, _) => fail('premature write'),
        openLink: (_) => fail('premature navigation'),
      );
    }
    await Future<void>.delayed(Duration.zero);
  });

  testWidgets(
    'standard dashboard queries once while visible, refreshes, pauses and resumes',
    (tester) async {
      final calls = <String>[];
      final doc = document(
        dashboard,
        read: (tool, args) async {
          calls.add('$tool-${args["mode"]}');
          return {
            'total': 42,
            'rows': [
              {'name': '推理', 'value': 17},
            ],
          };
        },
      );
      expect(doc.title, '实验仪表盘');
      await tester.pumpWidget(host(doc));
      await tester.pump();
      expect(calls, ['metrics-a']);
      expect(find.byType(DwoChoice), findsOneWidget);
      expect(find.byType(DwoButton), findsOneWidget);
      expect(find.text('实验仪表盘'), findsOneWidget);
      await tester.tap(find.text('明细'));
      await tester.pump();
      expect(find.text('推理'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(calls.length, 2);
      await tester.tap(find.text('刷新'));
      await tester.pump();
      expect(calls.length, 3);
      doc.standard!.setFormValue('mode', 'b');
      await tester.pump();
      expect(calls.last, 'metrics-b');
      await tester.pumpWidget(host(doc, enabled: false));
      await tester.pump(const Duration(seconds: 9));
      expect(calls.length, 4);
      await tester.pumpWidget(host(doc, brightness: Brightness.dark));
      await tester.pump();
      expect(calls.length, 5);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
      expect(calls.length, 5);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('native controls, validation and submit use the current state', (
    tester,
  ) async {
    final actions = <ui.ActionEvent>[];
    final doc = document(survey, onSubmit: actions.add);
    await tester.pumpWidget(host(doc, brightness: Brightness.dark));
    expect(find.byType(DwoInput), findsOneWidget);
    expect(find.byType(DwoSwitch), findsOneWidget);
    await tester.tap(find.text('确认出行'));
    await tester.pump();
    expect(actions, isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('请填写此项'), findsOneWidget);
    expect(doc.standard!.errorFor('date'), isNotNull);
    await tester.enterText(find.byType(EditableText), '3月8日');
    await tester.tap(find.text('公交'));
    await tester.tap(find.byType(DwoSwitch));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认出行'));
    await tester.pumpAndSettle();
    expect(actions.single.args, [
      '按日期精修行程',
      {'choice': 'bus'},
    ]);
    expect(actions.single.formState, {'date': '3月8日', 'mode': 'bus'});
    expect(doc.overrides['rain'], {'enabled': true});
    expect(doc.overrides['tripDate'], '3月8日');
    expect(tester.takeException(), isNull);
  });

  test(
    'late results are discarded, no duplicates when two panes render',
    () async {
      final jobs = <Completer<Object?>>[];
      final doc = document(
        dashboard,
        read: (_, _) {
          final r = Completer<Object?>();
          jobs.add(r);
          return r.future;
        },
      );
      final c = doc.standard!
        ..show(1, true)
        ..show(2, true);
      await Future<void>.delayed(Duration.zero);
      expect(jobs, hasLength(1));
      c.setFormValue('mode', 'b');
      await Future<void>.delayed(Duration.zero);
      expect(jobs, hasLength(2));
      jobs.last.complete({'total': 4, 'rows': []});
      await Future<void>.delayed(Duration.zero);
      jobs.first.complete({'total': 1, 'rows': []});
      await Future<void>.delayed(Duration.zero);
      expect((c.queryData['data'] as Map)['total'], 4);
      c
        ..show(1, false)
        ..show(2, false);
    },
  );

  testWidgets(
    'mutation uses latest values, success chains, failures stop actions',
    (tester) async {
      final calls = <String>[];
      final doc = document(
        r'''
root = Stack([Input("name","名字","text",null,$name),save,feedback])
$name="旧值"
update=Mutation("store", {name:$name})
save=Button("保存",Action([@Run(update),@Reset($name)]))
feedback=TextContent(update.status)
''',
        write: (tool, args) async {
          calls.add(jsonEncode(args));
          if (calls.length == 2) throw StateError('test failure');
          return {'ok': true};
        },
      );
      await tester.pumpWidget(host(doc));
      expect(calls, isEmpty);
      await tester.enterText(find.byType(EditableText), '新值');
      await tester.pump();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(calls, ['{"name":"新值"}']);
      expect(find.text('旧值'), findsOneWidget);
      expect(find.text('success'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), '保留草稿');
      await tester.pump();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('保留草稿'), findsOneWidget);
      expect(find.text('error'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'visible HTTP queries load, retry, switch source and poll without a prompt',
    (tester) async {
      final calls = <String>[];
      final doc = document(
        r'''
root = Stack([CardHeader("采样"),items,Button("切换",@Set($url,"https://b.example/metrics"))])
$url = "https://a.example/metrics"
data = Query("http_json",{url:$url},{rows:[]},2)
items = @Each(data.rows,"sample",TextContent(sample.title))
''',
        read: (name, params) async {
          calls.add(params['url'] as String);
          if (calls.length == 1) throw StateError('no data');
          return {
            'rows': [
              {'title': '吞吐量'},
              {'title': '内存'},
            ],
          };
        },
      );
      await tester.pumpWidget(host(doc, enabled: false));
      await tester.pump(const Duration(seconds: 5));
      expect(calls, isEmpty);
      await tester.pumpWidget(host(doc));
      await tester.pumpAndSettle();
      expect(find.text('读取数据'), findsNothing);
      expect(calls, ['https://a.example/metrics']);
      expect(find.textContaining('查询失败'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('重试'));
      await tester.pumpAndSettle();
      expect(find.text('吞吐量'), findsOneWidget);
      expect(find.text('内存'), findsOneWidget);
      expect(find.textContaining('查询失败'), findsNothing);
      await tester.tap(find.text('切换'));
      await tester.pumpAndSettle();
      expect(calls, [
        'https://a.example/metrics',
        'https://a.example/metrics',
        'https://b.example/metrics',
      ]);
      await tester.pump(const Duration(seconds: 2));
      expect(calls, hasLength(4));
      expect(calls.last, 'https://b.example/metrics');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      expect(calls, hasLength(4));
    },
  );

  testWidgets(
    'Dwo card, slider and editable table keep typed cells across a save',
    (tester) async {
      final doc = document(r'''
root=Stack([Card([controls]),grid,link])
controls=Stack([Slider("scale","discrete",1,5,1,[3],"范围")])
grid=EditableTable("data",[{key:"name",header:"实验"},{key:"n",header:"数量",type:"number"}],[{id:"a",values:["实验一",3]}])
link=Button("打开说明",@OpenUrl("https://example.com"))
''');
      await tester.pumpWidget(host(doc));
      expect(find.text('范围'), findsOneWidget);
      expect(find.text('保存修改'), findsOneWidget);
      await tester.enterText(find.byType(EditableText).last, '42');
      await tester.pump();
      expect(doc.overrides['data:a:n'], 42);
      await tester.tap(find.text('保存修改'));
      await tester.pumpAndSettle();
      expect(doc.overrides, {
        'data': [
          {
            'id': 'a',
            'values': ['实验一', 42],
          },
        ],
      });
      expect(find.text('42'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'link callbacks run only after click, and submit stays in the correct form',
    (tester) async {
      final links = <String>[];
      final events = <ui.ActionEvent>[];
      final doc = document(
        r'''
root=Stack([first,second,link])
first=Form("one",Buttons([Button("确认甲",@ToAssistant("甲"))]),[FormControl("第一项",Input("a","","text",null,"一"))])
second=Form("two",Buttons([Button("确认乙",@ToAssistant("乙"))]),[FormControl("第二项",Input("b","","text",{required:true},""))])
link=Button("链接",@OpenUrl("https://example.org"))
''',
        openLink: (url) async => links.add(url),
        onSubmit: events.add,
      );
      await tester.pumpWidget(host(doc));
      expect(links, isEmpty);
      await tester.tap(find.text('链接'));
      await tester.pumpAndSettle();
      expect(links, ['https://example.org']);
      expect(events, isEmpty);
      await tester.tap(find.text('确认甲'));
      await tester.pumpAndSettle();
      expect(events.single.formState, {'a': '一'});
      await tester.tap(find.text('确认乙'));
      await tester.pumpAndSettle();
      expect(events, hasLength(1));
      expect(find.text('请填写此项'), findsOneWidget);
    },
  );

  testWidgets(
    'standard accordion and modal reuse Dwo layout, without stacking duplicate dialogs',
    (tester) async {
      final doc = document(r'''
root=Stack([panels,details])
panels=Accordion([AccordionItem("one","第一组",[TextContent("甲")]),AccordionItem("two","第二组",[TextContent("乙")])])
details=Modal("数据明细",true,[TextContent("弹层内容")])
''');
      await tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: Scaffold(
            body: Column(
              children: [
                OpenUiView(document: doc),
                OpenUiView(document: doc),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('数据明细'), findsOneWidget);
      expect(find.text('弹层内容'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('甲'), findsNWidgets(2));
      await tester.tap(find.text('第二组').first);
      await tester.pumpAndSettle();
      expect(find.text('甲'), findsOneWidget);
      expect(find.text('乙'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test('a quoted legacy example in Markdown stays in the standard grammar', () {
    final doc = document(
      r'''root=Stack([TextContent("此前使用 Heading() 或 Panel()"),MetricIndicatorInline(2,"任务")])''',
    );
    expect(doc.standard, isNotNull);
    expect(doc.root!.nodesOf('children'), hasLength(2));
  });

  testWidgets('a mounted file query waits for completion and only reads once', (
    tester,
  ) async {
    final calls = <String>[];
    final doc =
        OpenUiDocument(
          readTool: (tool, args) async {
            calls.add('$tool:${args['path']}');
            return {'title': '采样完成'};
          },
          writeTool: (_, _) async => calls.add('write'),
          onSubmit: (_) => calls.add('send'),
          openLink: (_) async => calls.add('open'),
        )..push(r'''
root=Stack([CardHeader("进度"),TextContent(data.title),copy,send,link])
data=Query("file_data",{path:"reports/status.json"},{title:"等待数据"})
''');
    addTearDown(doc.dispose);
    await tester.pumpWidget(host(doc));
    await tester.pump();
    expect(calls, isEmpty);
    doc.push(r'''
write=Mutation("copy_text",{text:"结果"})
copy=Button("复制",@Run(write))
send=Button("发给助手",@ToAssistant("继续"))
link=Button("说明",@OpenUrl("https://example.org"))
''');
    await tester.pump();
    expect(calls, isEmpty);
    doc.finish();
    await tester.pumpAndSettle();
    expect(doc.ready, isTrue);
    expect(find.text('采样完成'), findsOneWidget);
    expect(find.text('读取数据'), findsNothing);
    const request = 'file_data:reports/status.json';
    expect(calls, [request]);
    // Opening a second surface shares the same request and the same result.
    doc.standard!.show('panel', true);
    await tester.pumpWidget(host(doc, enabled: false));
    await tester.pump(const Duration(minutes: 1));
    expect(calls, [request]);
    doc.standard!.show('panel', false);
    await tester.pumpWidget(host(doc));
    await tester.pumpAndSettle();
    expect(calls, [request, request]);
  });

  test(
    'a rejected program never makes a request, even if already mounted',
    () async {
      final calls = <String>[];
      final doc = OpenUiDocument(readTool: (tool, _) async => calls.add(tool))
        ..push('''
root=TextContent(data.title)
data=Query("file_data",{path:"test.json"},{title:"等待数据"})
''');
      addTearDown(doc.dispose);
      doc.standard!.show('inline', true);
      doc.finish();
      await Future<void>.delayed(Duration.zero);
      expect(doc.failed, isTrue);
      expect(calls, isEmpty);
    },
  );

  testWidgets(
    'scrolling into view starts a file query and polling recovers from a missing file',
    (tester) async {
      var reads = 0;
      final doc = document(
        '''
root=Stack([TextContent(sample.state)])
sample=Query("file_data",{path:"status.json"},{state:"等待数据"},2)
''',
        read: (_, _) async {
          if (++reads == 1) throw StateError('file has not been written yet');
          return {'state': '运行中'};
        },
      );
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  const SizedBox(height: 1200),
                  OpenUiView(document: doc),
                  const SizedBox(height: 120),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(reads, 0);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(reads, 1);
      expect(find.textContaining('查询失败'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(reads, 2);
      expect(find.text('运行中'), findsOneWidget);
      expect(find.textContaining('查询失败'), findsNothing);
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      expect(reads, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'pause freezes in-flight samples and session sources, resume reads the latest settings once',
    (tester) async {
      final jobs = <Completer<Object?>>[];
      final args = <Object?>[];
      final doc =
          OpenUiDocument(
              sources: {'dwoTasks': 1},
              readTool: (_, params) {
                final job = Completer<Object?>();
                jobs.add(job);
                args.add(params['path']);
                return job.future;
              },
            )
            ..push(r'''
root=Stack([TextContent(data.text),MetricIndicatorInline($dwoTasks,"任务"),Button("切换",@Set($path,"b.json"))])
$path="a.json"
data=Query("file_data",{path:$path},{text:"等待数据"},2)
''')
            ..finish();
      addTearDown(doc.dispose);
      await tester.pumpWidget(host(doc));
      jobs.single.complete({'text': '第一帧'});
      await tester.pumpAndSettle();
      expect(find.text('第一帧'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(jobs, hasLength(2));
      doc.setPaused(true);
      jobs.last.complete({'text': '过期帧'});
      doc.refresh({'dwoTasks': 2}, invalidateSession: true);
      doc.refresh({'dwoTasks': 7}, invalidateSession: true);
      await tester.pump(const Duration(seconds: 8));
      expect(find.text('第一帧'), findsOneWidget);
      expect(doc.sessionSources['dwoTasks'], 1);
      await tester.tap(find.text('切换'));
      await tester.pumpAndSettle();
      expect(doc.overrides['path'], 'b.json');
      expect(args, ['a.json', 'a.json']);
      doc.setPaused(false);
      await tester.pump();
      expect(doc.sessionSources['dwoTasks'], 7);
      expect(args, ['a.json', 'a.json', 'b.json']);
      jobs.last.complete({'text': '当前帧'});
      await tester.pumpAndSettle();
      expect(find.text('当前帧'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(jobs, hasLength(4));
      await tester.pumpWidget(const SizedBox.shrink());
      jobs.last.complete(null);
    },
  );

  testWidgets(
    'toolbar follows capabilities and resets all fields without submitting',
    (tester) async {
      final sent = <ui.ActionEvent>[];
      final doc = document(survey, onSubmit: sent.add);
      var popped = 0;
      Widget withActions(OpenUiDocument view) => MaterialApp(
        theme: dwoMaterialTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                OpenUiActions(document: view, openWindow: () => popped++),
                OpenUiView(document: view),
              ],
            ),
          ),
        ),
      );
      await tester.pumpWidget(withActions(doc));
      expect(find.byTooltip('暂停刷新'), findsNothing);
      expect(find.byTooltip('重置视图'), findsOneWidget);
      await tester.tap(find.byTooltip('在独立窗口打开'));
      expect(popped, 1);
      await tester.enterText(find.byType(EditableText), '明天');
      await tester.tap(find.byType(DwoSwitch));
      await tester.pumpAndSettle();
      expect(doc.modified, isTrue);
      await tester.tap(find.byTooltip('重置视图'));
      await tester.pumpAndSettle();
      expect(doc.modified, isFalse);
      expect(doc.values['date'], '');
      expect(doc.values['rain'], {'enabled': false});
      expect(find.text('明天'), findsNothing);
      expect(sent, isEmpty);
      final plain = document('root=Stack([TextContent("文字")])');
      await tester.pumpWidget(withActions(plain));
      expect(find.byTooltip('重置视图'), findsNothing);
      expect(find.byTooltip('暂停刷新'), findsNothing);
      expect(find.byTooltip('在独立窗口打开'), findsOneWidget);
      final live = OpenUiDocument(sources: const {'dwoTasks': 1})
        ..push(r'root=Stack([MetricIndicatorInline($dwoTasks,"任务")])')
        ..finish();
      addTearDown(live.dispose);
      await tester.pumpWidget(withActions(live));
      await tester.tap(find.byTooltip('暂停刷新'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('继续刷新'), findsOneWidget);
      await tester.tap(find.byTooltip('继续刷新'));
      await tester.pumpAndSettle();
      expect(live.paused, isFalse);
    },
  );

  testWidgets('a narrow pane keeps all available actions in one Dwo menu', (
    tester,
  ) async {
    final doc = document(
      dashboard,
      read: (_, _) async => {'rows': [], 'total': 1},
    );
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: dwoMaterialTheme(Brightness.dark),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 32,
              child: OpenUiActions(
                document: doc,
                compact: true,
                openWindow: () => opened++,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byTooltip('视图操作'), findsOneWidget);
    await tester.tap(find.byTooltip('视图操作'));
    await tester.pumpAndSettle();
    expect(find.text('暂停刷新'), findsOneWidget);
    expect(find.text('重置视图'), findsOneWidget);
    await tester.tap(find.text('在独立窗口打开'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.text('在独立窗口打开'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('trend point readout', () {
    final viewport = find.byKey(const ValueKey('openui-trend-viewport'));
    final tip = find.byKey(const ValueKey('openui-chart-point-tip'));
    Finder inside(String text) =>
        find.descendant(of: tip, matching: find.text(text));

    testWidgets(
      'hover keeps the plot, legend and following content still through a live update',
      (tester) async {
        var cpu = 11;
        final doc = document(r'''
root = Stack([chart, TextContent("下一个指标")])
sample = Query("metrics", {}, {cpu:0}, 2)
chart = LineChart(["10:49:47","10:49:49","10:49:51"], [Series("CPU",[3,sample.cpu,8]),Series("GPU",[0,0,2]),Series("内存",[59.7,59.8,60.1])])
''', read: (_, _) async => {'cpu': cpu});
        await tester.pumpWidget(host(doc, width: 290));
        await tester.pump();
        List<Rect> geometry() => [
          tester.getRect(find.byType(OpenUiView)),
          tester.getRect(viewport),
          for (final name in ['CPU', 'GPU', '内存', '下一个指标'])
            tester.getRect(find.text(name).last),
        ];
        final before = geometry();
        final plot = tester.getRect(viewport);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(500, 500));
        addTearDown(mouse.removePointer);
        await mouse.moveTo(plot.center);
        await tester.pump();
        expect(geometry(), before);
        expect(tip, findsOneWidget);
        for (final label in [
          '10:49:49',
          'CPU',
          '11',
          'GPU',
          '0',
          '内存',
          '59.8',
        ]) {
          expect(inside(label), findsOneWidget);
        }
        expect(find.text('10:49:49'), findsOneWidget);
        cpu = 17;
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(inside('17'), findsOneWidget);
        expect(geometry(), before);
        await mouse.moveTo(plot.topLeft + const Offset(2, 2));
        await tester.pump();
        expect(inside('10:49:47'), findsOneWidget);
        expect(
          tester.getRect(tip).left,
          greaterThan(plot.left + plot.width / 6),
        );
        expect(tester.getRect(tip).top, greaterThanOrEqualTo(plot.top));
        await mouse.moveTo(plot.bottomRight - const Offset(2, 35));
        await tester.pump();
        expect(inside('10:49:51'), findsOneWidget);
        expect(
          tester.getRect(tip).right,
          lessThan(plot.right - plot.width / 6),
        );
        expect(tester.getRect(tip).bottom, lessThan(plot.bottom));
        expect(geometry(), before);
        await mouse.moveTo(const Offset(500, 500));
        await tester.pump();
        expect(tip, findsNothing);
        expect(geometry(), before);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('saved single-series chart pins the same bubble in place', (
      tester,
    ) async {
      final doc = document(r'''
root = Stack([plot, Heading("后续")])
plot = LineChart("并发吞吐量", "并发数", "tok/s", [1, 4, 8], [1.125, 30, 60])
''');
      await tester.pumpWidget(host(doc, width: 240));
      await tester.pump();
      final after = tester.getRect(find.text('后续'));
      final tick = tester.getCenter(find.text('1'));
      final sample = tick - const Offset(0, 34);
      await tester.tapAt(sample);
      await tester.pump();
      expect(inside('并发数 1'), findsOneWidget);
      expect(inside('1.125 tok/s'), findsOneWidget);
      expect(tester.getRect(find.text('后续')), after);
      await tester.tapAt(sample);
      await tester.pump();
      expect(tip, findsNothing);
      expect(tester.getRect(find.text('后续')), after);
    });

    testWidgets(
      'a long press can scrub across a narrow plot with scaled text',
      (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.5;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final doc = document(r'''
root = Stack([plot, TextContent("下一项")])
plot = LineChart(["很长的时间标签 10:49:43","很长的时间标签 10:49:45"],[Series("连接中的并发请求数量",[1,123.45]),Series("排队请求",[0,3])],"step","时间","请求",138,"compact",true)
''');
        await tester.pumpWidget(host(doc, width: 166));
        await tester.pump();
        final plot = tester.getRect(viewport);
        final below = tester.getRect(find.text('下一项'));
        final touch = await tester.startGesture(
          plot.topLeft + const Offset(10, 8),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(inside('很长的时间标签 10:49:43'), findsOneWidget);
        await touch.moveTo(plot.centerRight - const Offset(6, 0));
        await tester.pump();
        expect(inside('很长的时间标签 10:49:45'), findsOneWidget);
        expect(inside('123.45'), findsOneWidget);
        final bubble = tester.getRect(tip);
        expect(plot.contains(bubble.topLeft), isTrue);
        expect(plot.contains(bubble.bottomRight), isTrue);
        expect(tester.getRect(find.text('下一项')), below);
        await touch.up();
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'area touch, scroll and legend toggles keep selection in the visible plot',
      (tester) async {
        final doc = document(r'''
root = Stack([plot, TextContent("下方内容")])
plot = AreaChart(["10:49:43","10:49:45","10:49:47","10:49:49","10:49:51","10:49:53","10:49:55","10:49:57"], [Series("CPU",[3,5,7,9,6,11,13,15]), Series("GPU",[1,0,2,0,1,1,3,1]), Series("内存",[59.8])],"linear","时间","占用率",138,"default",false)
''');
        await tester.pumpWidget(
          host(doc, width: 225, brightness: Brightness.dark),
        );
        await tester.pump();
        await tester.tap(find.text('GPU'));
        await tester.pumpAndSettle();
        final plot = tester.getRect(viewport);
        final bounds = tester.getRect(find.byType(OpenUiView));
        await tester.tapAt(plot.centerLeft + const Offset(4, 0));
        await tester.pump();
        expect(inside('10:49:43'), findsOneWidget);
        expect(inside('GPU'), findsNothing);
        expect(inside('59.8'), findsOneWidget);
        expect(tester.getRect(find.byType(OpenUiView)), bounds);
        await tester.dragFrom(plot.center, const Offset(-700, 0));
        await tester.pumpAndSettle();
        expect(tip, findsNothing);
        await tester.tapAt(plot.centerRight - const Offset(3, 0));
        await tester.pump();
        expect(inside('10:49:57'), findsOneWidget);
        expect(inside('15'), findsOneWidget);
        expect(inside('—'), findsOneWidget);
        expect(tester.getRect(tip).left, greaterThanOrEqualTo(plot.left));
        expect(tester.getRect(tip).right, lessThan(plot.right - 10));
        expect(tester.getRect(find.byType(OpenUiView)), bounds);
        await tester.tap(find.text('下方内容'));
        await tester.pump();
        expect(tip, findsNothing);
        expect(tester.getRect(viewport), plot);
      },
    );
  });

  testWidgets(
    'inline chart stays idle on completion, and discards late results after scrolling away',
    (tester) async {
      final jobs = <Completer<Object?>>[];
      final doc =
          OpenUiDocument(
            readTool: (_, _) {
              final job = Completer<Object?>();
              jobs.add(job);
              return job.future;
            },
          )..push(r'''
root=Stack([TextContent(sample.title),Input("note","备注"),Button("提交",@ToAssistant("submit"))])
sample=Query("file_data",{path:"result.json"},null,2)
''');
      addTearDown(doc.dispose);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final chat = Object();
      await tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  OpenUiView(document: doc, inlineClient: chat),
                  OpenUiActions(
                    document: doc,
                    onPause: (paused) => doc.setPaused(paused, inline: chat),
                  ),
                  const SizedBox(height: 1300),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(jobs, isEmpty);
      doc.finish();
      await tester.pumpAndSettle();
      expect(doc.ready, isTrue);
      expect(find.byType(DwoSpinner), findsNothing);
      expect(find.byTooltip('开始刷新'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '保留');
      await tester.pumpAndSettle();
      await tester.tap(find.text('提交'));
      await tester.pumpAndSettle();
      expect(doc.submission?.formState['note'], '保留');
      expect(jobs, isEmpty);
      await tester.tap(find.byTooltip('开始刷新'));
      await tester.pumpAndSettle();
      expect(jobs, hasLength(1));
      jobs.first.complete({'title': '有效数据'});
      await tester.pumpAndSettle();
      expect(find.text('有效数据'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(jobs, hasLength(2));
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(doc.paused, isTrue);
      jobs.last.complete({'title': '失焦后的返回'});
      await tester.pumpAndSettle();
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 8));
      expect(find.text('有效数据'), findsOneWidget);
      expect(find.text('失焦后的返回'), findsNothing);
      expect(find.byTooltip('继续刷新'), findsOneWidget);
      expect(jobs, hasLength(2));
      await tester.tap(find.byTooltip('继续刷新'));
      await tester.pumpAndSettle();
      expect(jobs, hasLength(3));
      jobs.last.complete({'title': '恢复后'});
      await tester.pumpAndSettle();
      expect(find.text('恢复后'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'saved session bindings stop on blur even without a standard query',
    (tester) async {
      final doc = OpenUiDocument(sources: {'dwoTasks': 3})
        ..push(r'''
root=Stack([Metric("任务数", $dwoTasks,"项")],"旧任务卡")
''')
        ..finish();
      addTearDown(doc.dispose);
      expect(doc.standard, isNull);
      final chat = Object();
      await tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: Scaffold(
            body: OpenUiView(document: doc, inlineClient: chat),
          ),
        ),
      );
      await tester.pumpAndSettle();
      doc.refresh({'dwoTasks': 7});
      expect(doc.sessionSources['dwoTasks'], 3);
      doc.setPaused(false, inline: chat);
      await tester.pumpAndSettle();
      expect(doc.sessionSources['dwoTasks'], 7);
      doc.unfocusChat(chat);
      doc.refresh({'dwoTasks': 9});
      await tester.pumpAndSettle();
      expect(doc.sessionSources['dwoTasks'], 7);
      doc.show('split', true);
      await tester.pumpAndSettle();
      expect(doc.sessionSources['dwoTasks'], 9);
      doc.show('split', false);
      expect(doc.paused, isTrue);
    },
  );
}
