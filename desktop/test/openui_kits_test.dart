import 'package:dwo_desktop/features/openui/kits.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/chat_media_viewer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

import 'openui_libraries_test.dart' show lesson, nodes, overview;
import 'openui_standard_test.dart' show document, host;

const board = r'''
root = Dashboard([filters, stats, Section("试验概览",[Row([a,b]),Row([table]),Row([heat])],"按周更新")])
$q = ""
$period = "7d"
$teams = []
$compare = "a"
$status = "all"
$part = "a"
$range = "30d"
opts = [{value:"a",label:"组 A"},{value:"b",label:"组 B"}]
filters = FilterBar([DateRangeFilter($range),ChipFilter($part,opts,"版块"),PeriodPicker($period,["7d","30d"]),SelectFilter($status,["all","done"],"状态"),MultiSelectFilter($teams,opts,"组别"),SearchFilter($q,"搜索实验"),CompareToggle("对比",true,$compare,opts)])
stats = Kpis([Kpi("运行任务",12,"number",10,"up","当前",Trend([2,1,3],[3,4,3])),Kpi("完成率",62,"percent",60,"up",null,Progress(100)),Kpi("分组",24,null,null,null,null,Split(["A","B"],[11,13])),Kpi("可用性","正常",null,null,null,null,States(["good","bad","warning",null]),"good")])
a = Card("进度",[Goal("训练",78,100,"number",0.7,"up",62),KeyValues([KeyValue("通过",26),KeyValue("等待",4,"number",6,"down")])],"third")
b = Card("变化",[Stat(23,"duration",32,"down","耗时"),TimeSeries(labels,[one,two],"line","number",false,[Reference("目标",10)],"up",[Marker("v2","B")],"step","C")],"two-thirds")
labels = ["A","B","C"]
one = Series("甲",[3,7,12],[2,3,6],"line",[1,2,7],[8,8,14])
two = Series("乙",[2,4,5],null,"bar")
table = Card("明细",[Table([Column("名称",["云台","桌面","移动"],"primary"),Column("数量",[7,4,5],"number",null,null,null,"sum"),Column("组别",["本地","本地","远程"],"badge",null,{"本地":"good"}),Column("趋势",[[1,2],[0,3],[2,3]],"sparkline")],2,true,$q,"组别")],"full")
heat = Card("分布",[Heatmap(["周一","周一","周二"],["A","B","A"],[2,3,4],null,true,0),StatusTimeline(["甲","乙","乙"],["一","一","二"],["good","warning","bad"]),Cohorts(["甲","乙"],["Q1","Q1"],[80,52],[10,20],"percent","people",true)])
''';
const plots = r'''
root = Dashboard([Section("图表",[Row([a,b]),Row([c,d]),Row([e,f]),Row([g,h]),Row([i,j]),Row([k,l]),Row([m,o]),Row([world,us])])])
labels = ["甲","乙","丙","丁"]
vals = [20,30,40,50]
prev = [22,26,32,38]
ss = [Series("当前",vals,prev),Series("对照",prev)]
a = Card("横向",[Bars(labels,ss,"number","horizontal","percent")])
b = Card("纵向",[Bars(labels,ss,"number","vertical",true)])
c = Card("分布",[Distribution(labels,[1,2,3,4],[2,3,4,5],[4,5,6,7],[6,7,8,9],vals)])
d = Card("差异",[Dumbbell(labels,prev,vals,"number","之前","现在")])
e = Card("区间",[Intervals(labels,vals,[10,22,34,48],[28,35,44,54],null,32)])
f = Card("排行",[Leaderboard(labels,vals,"compact",prev,"up",3)])
g = Card("环图",[Donut(labels,vals,"number","样本",prev)])
h = Card("分段",[SegmentedBar(labels,vals),Treemap(labels,vals,null,prev,["西","东","西","东"])])
i = Card("瀑布",[Waterfall(labels,[20,16,-8,3])])
j = Card("流向",[Flow(["浏览","浏览","点击"],["跳出","点击","购买"],[12,48,28])])
k = Card("转化",[Funnel(labels,[800,600,390,220],null,null,"funnel")])
l = Card("散点",[Scatter(labels,vals,prev,"温度","压力",null,null,[1,2,3,5],["A","B","B","A"],[Reference("界限",30,"x"),Reference("均值",25)],"订单")])
m = Card("分面",[SmallMultiples(labels,ss,"area","compact",2)])
o = Card("时间序列",[TimeSeries(labels,ss,"area","number","percent")])
world = Card("世界",[GeoMap("world",["中国","US","GBR"],[23,10,8])])
us = Card("地区",[PointMap("us",["New York","Seattle"],[40.71,47.61],[-74.0,-122.33],[245,120],"number")])
''';
const lessonKit = r'''
root = Col([head,content,card,form,footer,figure,Chart("bar",[{day:"周一",a:2},{day:"周二",a:5}],"day",["a"]),YouTube("___________","视频示例"),Celebration(false)])
$n = 3
$q = "测试"
$date = "2025-12-01"
$switch = false
$kind = "A"
$choice = "B"
$mode = "a"
$more = ""
$count = 5
head = Row([Icon("map-pin"),Title("今日练习"),Spacer(),Badge("前三题","info","star")])
content = Box([Markdown("**介绍**"),Text(["长度 ",$n,Badge("厘米")]),Label("距离"),Caption("物理"),Math("x^2+y^2"),Code("print(3)","python"),Link("链接","https://example.org")],"col",2,2,"surface","md",true)
card = Card([Grid([Flashcard("问题","答案","翻开"),Pressable([Text("多一个")],@Set($n,$n+1))],2),Divider(),Carousel([Quote("引言","作者"),Image("data:image/svg+xml,%3Csvg%20xmlns%3D%22http%3A//www.w3.org/2000/svg%22%20width%3D%2210%22%20height%3D%2210%22%3E%3C/svg%3E","插图")]),Popover("展开",Text("说明文字"))])
form = Form("survey",[Input($q,"问题"),TextArea($more,"补充"),Checkbox($switch,"打开"),DatePicker($date,"日期","2025-01-01","2026-01-01"),RadioGroup($kind,["A","B"],"题目","cards"),SegmentedControl($mode,["a","b"]),Select($choice,["A","B"],"方向"),Slider($n,0,10,1,"长度","cm"),Timer($count,"倒计时"),Button("提交",@ToAssistant("提交答卷")),IconButton("plus",@Set($n,$n+1),"加一")])
footer = Col([List([ListItem("测量","计算长度","ruler"),"然后记录"],"number",true),Table(["A","B"],[["1",2]])])
figure = Svg([G([Rect(1,2,30,20,"chart1"),Circle(40,40,10,"good"),Ellipse(70,30,12,6,"warning"),Line(0,0,90,50,"ink"),Path("M4 25 L18 22 L10 30 Z","chart1"),Polygon("40 0 50 10 60 0","ink"),Polyline("0 42 15 44 22 39","none","accent"),SvgText("数值",72,45,8)],"translate(0 1)")],"0 0 100 55","图例")
''';
void main() {
  test(
    'all public components survive argument resolution, including nested cards',
    () {
      for (final kit in [OpenUiKit.dashboard, OpenUiKit.intelligent]) {
        final all = <String>{};
        for (final code
            in kit == OpenUiKit.dashboard ? [board, plots] : [lessonKit]) {
          final doc = document(code);
          final result = doc.standard!.parseCurrent();
          expect(result.errors.map((e) => e.code), isEmpty);
          all.addAll(nodes(doc.root).map((e) => e.component));
        }
        expect(
          kit.signatures.keys.map(kit.parserName).toSet().difference(all),
          isEmpty,
        );
      }
    },
  );

  for (final (index, source) in [board, plots, lessonKit].indexed) {
    for (final width in [302.0, 1060.0]) {
      testWidgets('library $index at $width logical pixels', (t) async {
        t.view.physicalSize = Size(width + 40, 4000);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final doc = document(source);
        await t.pumpWidget(
          ProviderScope(
            child: host(
              doc,
              width: width,
              brightness: width < 340 ? Brightness.dark : Brightness.light,
            ),
          ),
        );
        await t.pump(const Duration(milliseconds: 150));
        expect(t.takeException(), isNull);
        expect(find.text('无法显示此视图'), findsNothing);
        if (index == 0) {
          expect(find.text('试验概览'), findsOneWidget);
          expect(find.text('完成率'), findsOneWidget);
          expect(find.text('桌面'), findsOneWidget);
        }
        if (index == 1) {
          expect(find.text('散点'), findsOneWidget);
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 180)),
          );
          await t.pump();
          expect(t.takeException(), isNull);
        }
        if (index == 2) {
          expect(find.text('今日练习'), findsOneWidget);
          expect(find.byType(ChatMarkdown), findsOneWidget);
          expect(find.byType(ChatMediaPreview), findsAtLeastNWidgets(2));
          expect(find.text('YouTube · 视频示例'), findsOneWidget);
        }
      });
    }
  }
  testWidgets('input edits, validation, reactive SVG, submission and reset', (
    t,
  ) async {
    ui.ActionEvent? sent;
    final doc = document(lesson, onSubmit: (e) => sent = e);
    await t.pumpWidget(ProviderScope(child: host(doc, width: 390)));
    await t.pumpAndSettle();
    expect(find.text('ABC'), findsOneWidget);
    await t.enterText(find.byType(EditableText), '');
    await t.pumpAndSettle();
    await t.tap(find.text('完成'));
    await t.pumpAndSettle();
    expect(sent, isNull);
    expect(find.text('请填写此项'), findsOneWidget);
    await t.enterText(find.byType(EditableText), '李');
    await t.pump();
    expect(doc.values['name'], '李');
    final slider = find.byType(Slider);
    await t.tapAt(
      t.getTopLeft(slider) +
          Offset(t.getSize(slider).width * .8, t.getSize(slider).height * .5),
    );
    await t.pumpAndSettle();
    expect(doc.values['length'], greaterThan(4));
    final media = t.widget<ChatMediaPreview>(find.byType(ChatMediaPreview));
    expect(media.code, contains('width="${doc.values['length']}"'));
    await t.tap(find.text('完成'));
    await t.pumpAndSettle();
    expect(sent?.formState, containsPair('name', '李'));
    doc.reset();
    await t.pumpAndSettle();
    expect(find.text('ABC'), findsOneWidget);
  });
  testWidgets('time series hover does not reflow the rest of the dashboard', (
    t,
  ) async {
    final doc = document(overview);
    t.view.physicalSize = const Size(960, 1120);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(host(doc, width: 900));
    await t.pumpAndSettle();
    final before = t.getRect(find.text('项目'));
    final plot = find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.label?.startsWith('TimeSeries') == true,
    );
    final pointer = await t.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    await pointer.moveTo(t.getCenter(plot));
    await t.pump();
    expect(
      find.byKey(const ValueKey('openui-chart-point-tip')),
      findsOneWidget,
    );
    expect(t.getRect(find.text('项目')), before);
    await pointer.removePointer();
    await t.tap(find.text('本月'));
    await t.pumpAndSettle();
    expect(doc.values['period'], '30d');
    await t.enterText(find.byType(EditableText), 'B');
    await t.pumpAndSettle();
    expect(find.text('A'), findsNothing);
    expect(
      find.byWidgetPredicate((w) => w is Text && w.data == 'B'),
      findsOneWidget,
    );
  });

  testWidgets('timers need a gesture and stop when hidden', (t) async {
    final doc = document(
      r'''root = Col([Timer($remaining,"倒计时"),Text($remaining)])
$remaining = 3''',
    );
    await t.pumpWidget(host(doc));
    await t.pump(const Duration(seconds: 2));
    expect(doc.values['remaining'], 3);
    final c = doc.standard!;
    c.toggleTimer('remaining');
    await t.pump(const Duration(seconds: 1));
    expect(doc.values['remaining'], 2);
    await t.pumpWidget(host(doc, enabled: false));
    await t.pump();
    expect(c.ticking('remaining'), isFalse);
    await t.pump(const Duration(seconds: 2));
    expect(doc.values['remaining'], 2);
    await t.pumpWidget(host(doc));
    await t.pump();
    c.toggleTimer('remaining', reset: true);
    await t.pump();
    expect(doc.values['remaining'], 3);
  });

  testWidgets('general library shares media and markdown including Mermaid', (
    t,
  ) async {
    final doc = document(r'''
root = Stack([MarkDownRenderer("## 图解\n公式 $x$"),Mermaid("graph TD\nA-->B"),RawSvg("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"90\" height=\"45\"><rect width=\"10\" height=\"20\"/></svg>"),CodeBlock("dart","int x = 1;")])
''');
    await t.pumpWidget(ProviderScope(child: host(doc)));
    await t.pumpAndSettle();
    expect(find.byType(ChatMarkdown), findsOneWidget);
    expect(find.byType(ChatMediaPreview), findsAtLeastNWidgets(2));
  });
  testWidgets(
    'video links open externally only after a tap and discard untrusted URL parts',
    (t) async {
      final opened = <String>[];
      final doc = document(
        r'''
root = Col([YouTube("https://youtu.be/___________?foo=bar","介绍"),YouTube("https://youtube.com.evil.test/watch?v=___________"),YouTube("javascript:alert(0)")])
''',
        openLink: (url) async {
          opened.add(url);
        },
      );
      await t.pumpWidget(host(doc));
      await t.pumpAndSettle();
      expect(opened, isEmpty);
      expect(find.text('无效的视频地址'), findsNWidgets(2));
      await t.tap(find.text('YouTube · 介绍'));
      await t.pumpAndSettle();
      expect(opened, ['https://www.youtube.com/watch?v=___________']);
    },
  );

  testWidgets(
    'old embedded content does not run or suppress adjacent native controls',
    (t) async {
      final doc = document(r'''
root = Col([Title("原生内容"),HtmlView("<script>alert(1)</script>",120,"过期网页"),Button("保留操作",@Set($n,1))])
$n = 0
''');
      await t.pumpWidget(host(doc));
      await t.pumpAndSettle();
      expect(find.text('原生内容'), findsOneWidget);
      expect(find.text('运行'), findsNothing);
      expect(find.text('过期网页'), findsNothing);
      expect(find.textContaining('alert(1)'), findsNothing);
      await t.tap(find.text('保留操作'));
      await t.pumpAndSettle();
      expect(doc.values['n'], 1);
    },
  );

  testWidgets(
    'segmented changes see current value, actions in popovers refresh',
    (t) async {
      final doc = document(r'''
root = Col([SegmentedControl($mode,["练习","休息"],false,@Set($amount,$mode == "休息" ? 5 : 25)),Pressable([Text("加一")],@Set($amount,$amount+1)),Popover("查看",Col([Text($amount),Button("再加一",@Set($amount,$amount+1))]))])
$amount = 25
$mode = "练习"
''');
      await t.pumpWidget(host(doc));
      await t.pumpAndSettle();
      await t.tap(find.text('休息'));
      await t.pumpAndSettle();
      expect(doc.values['mode'], '休息');
      expect(doc.values['amount'], 5);
      await t.tap(find.text('加一'));
      await t.pumpAndSettle();
      expect(doc.values['amount'], 6);
      await t.tapAt(t.getCenter(find.text('查看')));
      await t.pumpAndSettle();
      expect(find.text('6'), findsOneWidget);
      await t.tap(find.text('再加一'));
      await t.pumpAndSettle();
      expect(doc.values['amount'], 7);
      expect(find.text('7'), findsOneWidget);
      await t.tapAt(const Offset(1, 1));
      await t.pumpAndSettle();
    },
  );

  testWidgets('a stationary pointer reads the latest chart sample', (t) async {
    final doc = document(r'''
root = Dashboard([Section("负载",[Row([Card("当前",[TimeSeries(["A","B","C"],[Series("内存",[1,$dwoRunning,9])])])])])])
''');
    final c = doc.standard!;
    c.refreshSources({'dwoRunning': 6});
    await t.pumpWidget(host(doc));
    await t.pumpAndSettle();
    final chart = find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.label?.startsWith('TimeSeries') == true,
    );
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(chart));
    await t.pumpAndSettle();
    Finder tip(String v) => find.descendant(
      of: find.byKey(const ValueKey('openui-chart-point-tip')),
      matching: find.text(v),
    );
    expect(tip('6'), findsOneWidget);
    c.refreshSources({'dwoRunning': 7});
    await t.pumpAndSettle();
    expect(tip('7'), findsOneWidget);
    expect(tip('6'), findsNothing);
    await mouse.removePointer();
  });

  testWidgets('an independent form validates and submits its own controls', (
    t,
  ) async {
    ui.ActionEvent? answer;
    final doc = document(r'''
root = Col([Form([Input($name,"姓名"),Button("保存",@ToAssistant("保存姓名"))]),Form([Input($city,"城市","text",null,{required:true}),Button("确认")])])
$name = "甲"
$city = ""
''', onSubmit: (e) => answer = e);
    await t.pumpWidget(host(doc));
    await t.pumpAndSettle();
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(answer?.formState, {'name': '甲'});
    expect(find.text('请填写此项'), findsNothing);
  });

  testWidgets(
    'CSV chart infers measures, keeps ids out and supports long action labels',
    (t) async {
      final doc = document(r'''
root = Col([Chart("line",items), Chart("donut",items,null,["price"],"number"), Row([Button("按所选方案重新生成完整日程",@ToAssistant("确定"),"outline","success","md","check"),Button("我想重新选择其他方案",@ToAssistant("取消"),"ghost","danger")])])
items = [{id:"0001",category:"周一",price:"¥1,345",quantity:"1.5K",year:"2025"},{id:"0002",category:"周二",price:"¥112",quantity:"120",year:"2026"}]
''');
      t.view.physicalSize = const Size(320, 1380);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(host(doc, width: 284));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final plot = find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            w.properties.label == 'TimeSeries · 周一 · 周二 · price · quantity',
      );
      expect(plot, findsOneWidget);
      expect(find.textContaining('1,345'), findsOneWidget);
      expect(find.text('我想重新选择其他方案'), findsOneWidget);
    },
  );

  testWidgets(
    'partial numeric edits stay local and cannot submit a stale number',
    (t) async {
      ui.ActionEvent? sent;
      final doc = document(r'''
root = Col([Form([Input($count,"预算","number"),Button("确认",@ToAssistant("确认"))])])
$count = 12
''', onSubmit: (e) => sent = e);
      await t.pumpWidget(host(doc));
      await t.pumpAndSettle();
      final input = find.byType(EditableText);
      await t.enterText(input, '-');
      await t.pumpAndSettle();
      expect(doc.overrides, isNot(contains('count')));
      await t.tap(find.text("确认"));
      await t.pumpAndSettle();
      expect(sent, isNull);
      expect(find.text("请输入数字"), findsOneWidget);
      await t.enterText(input, '');
      await t.pumpAndSettle();
      expect(doc.values['count'], isNull);
      await t.enterText(input, '1,204.');
      await t.pumpAndSettle();
      expect(t.widget<EditableText>(input).controller.text, '1,204.');
      expect(doc.values['count'], 1204);
      await t.enterText(input, '1,204.2');
      await t.pumpAndSettle();
      await t.tap(find.text("确认"));
      await t.pumpAndSettle();
      expect(sent?.formState, {'count': 1204.2});
      doc.reset();
      await t.pumpAndSettle();
      expect(t.widget<EditableText>(input).controller.text, '12');
    },
  );

  testWidgets('dashboard numeric CSV columns sort, total and page', (t) async {
    final doc = document(r'''
root = Dashboard([Section("统计",[Row([Card("训练",[Table([Column("配置",["大","小","中"],"primary"), Column("样本",["10","2","4"],"number",null,null,null,"sum")],2,true)])])])])
''');
    await t.pumpWidget(host(doc));
    await t.pumpAndSettle();
    expect(find.text('16'), findsOneWidget);
    expect(find.text('大'), findsOneWidget);
    await t.tap(find.text('样本'));
    await t.pumpAndSettle();
    expect(find.text('大'), findsNothing);
    expect(find.text('小'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('下一页'));
    await t.pumpAndSettle();
    expect(find.text('大'), findsOneWidget);
    expect(find.text('小'), findsNothing);
  });

  testWidgets('inline blur stops the clock unless a monitor is still visible', (
    t,
  ) async {
    final doc = document(r'''
root = Col([Timer($left,"倒数")])
$left = 9
''');
    final chat = Object(), pane = Object();
    final c = doc.standard!;
    expect(c.hasTimer, isTrue);
    doc.show(chat, true, inline: true);
    c.toggleTimer('left');
    await t.pump(const Duration(seconds: 1));
    doc.unfocusChat(chat);
    await t.pump(const Duration(seconds: 1));
    expect(c.ticking('left'), isFalse);
    expect(doc.values['left'], 8);
    doc.show(pane, true);
    c.toggleTimer('left');
    doc.unfocusChat(chat);
    await t.pump(const Duration(seconds: 1));
    expect(c.ticking('left'), isTrue);
    expect(doc.values['left'], 7);
    doc.show(pane, false);
    await t.pump(const Duration(seconds: 2));
    expect(doc.values['left'], 7);
    expect(c.ticking('left'), isFalse);
  });
}
