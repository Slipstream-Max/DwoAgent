import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/components/dwo_switch.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/openui/document.dart';
import 'package:dwo_desktop/features/openui/view.dart';
import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/openui_examples.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

import 'support/dwo_fonts.dart';

void main() {
  setUpAll(loadDwoFonts);
  for (final example in OpenUiExample.values) {
    test('${example.name} parses whole and in fragments', () {
      final source = example.source;
      final whole = OpenUiDocument()
        ..push(source)
        ..finish();
      addTearDown(whole.dispose);
      expect(whole.ready, isTrue);
      final stream = OpenUiDocument();
      addTearDown(stream.dispose);
      for (var i = 0; i < source.length; i += 11) {
        stream.push(source.substring(i, (i + 11).clamp(0, source.length)));
      }
      expect(stream.root, isNotNull);
      expect(stream.ready, isFalse);
      stream.finish();
      expect(stream.ready, isTrue);
      expect(stream.values, whole.values);
      expect(
        stream.root!.nodesOf('children').length,
        whole.root!.nodesOf('children').length,
      );
    });
  }

  test('form defaults, validation, isolation and local submission', () {
    final events = <ui.ActionEvent>[];
    final form = OpenUiDocument(onSubmit: events.add)
      ..push(OpenUiExample.survey.source)
      ..finish();
    addTearDown(form.dispose);
    final action =
        form.root!.nodesOf('children').last.props['action'] as ui.ActionValue;
    form.submit(action);
    expect(events, isEmpty);
    expect(form.missing('goal'), isTrue);
    form.change('goal', '提高并发吞吐量');
    form.change('note', '复测');
    form.change('other', true);
    form.submit(action);
    form.submit(action);
    expect(events.single.args, ['survey']);
    expect(events.single.formState, {
      'goal': '提高并发吞吐量',
      'target': 'Windows ARM64',
      'report': true,
      'note': '复测',
    });
    form.reset();
    expect(form.values['goal'], '');
    expect(form.submission, isNull);
    expect(events.single.formState['note'], '复测');
  });

  test('unsupported or incomplete programs have no side effects', () {
    for (final source in [
      'root = Stack([WebView("url")])',
      'root = Stack([Query("x", {})])',
      'root = Stack([missing])',
      'root = Stack([Table(["A"], [[1, 2]])])',
    ]) {
      final doc = OpenUiDocument(onSubmit: (_) => fail(source))
        ..push(source)
        ..finish();
      expect(doc.failed, isTrue, reason: source);
      expect(doc.root, isNull);
      doc.dispose();
    }
  });

  test('different documents never share edits or bindings', () {
    final a = OpenUiDocument()
      ..push(OpenUiExample.parameters.source)
      ..finish();
    final b = OpenUiDocument()
      ..push(OpenUiExample.parameters.source)
      ..finish();
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    a.change('concurrency', 20);
    a.change('precision', 'fp32');
    expect(a.values, b.values);
    a.change('precision', 'FP4');
    expect(b.values['precision'], 'FP8');
    expect(a.values['precision'], 'FP4');
    a.reset();
    expect(a.values, b.values);
  });

  Future<OpenUiDocument> mount(
    WidgetTester tester,
    OpenUiExample example, {
    double width = 420,
    double scale = 1,
    Brightness mode = Brightness.light,
  }) async {
    tester.view.devicePixelRatio = 1.5;
    tester.view.physicalSize = Size(width * 1.5, 1200);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final doc = OpenUiDocument()
      ..push(example.source)
      ..finish();
    addTearDown(doc.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: dwoMaterialTheme(mode),
        home: Scaffold(
          body: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: OpenUiView(document: doc),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return doc;
  }

  testWidgets(
    'typing a date survives rebuilds, IME composition and dependent updates',
    (tester) async {
      final doc = OpenUiDocument()
        ..push(r'''
root = Stack([Panel([Input("出行日期", "tripdate", $tripDate, "如 2027-01-20 至 01-23"), Switch("查看雨天备选","rain",$rain)]) , display, submit])
$tripDate = ""
$rain = false
display = Heading("已选日期", $tripDate)
submit = Button("按日期精修行程", @ToAssistant("shenzhen-refine"))
''')
        ..finish();
      addTearDown(doc.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: SingleChildScrollView(child: OpenUiView(document: doc)),
          ),
        ),
      );
      final input = find.byType(TextField);
      await tester.showKeyboard(input);
      const date = '2027-01-20 至 01-23';
      for (var i = 1; i <= date.length; i++) {
        final prefix = date.substring(0, i);
        final next = TextEditingValue(
          text: prefix,
          selection: TextSelection.collapsed(offset: i),
          composing: prefix.endsWith('至')
              ? TextRange(start: i - 1, end: i)
              : TextRange.empty,
        );
        tester.testTextInput.updateEditingValue(next);
        await tester.pump();
        expect(tester.widget<TextField>(input).controller!.value, next);
        expect(doc.values['tripdate'], prefix);
        expect(find.text(prefix), findsNWidgets(2));
      }
      await tester.tap(find.byType(DwoSwitch));
      await tester.pumpAndSettle();
      expect(doc.values['tripdate'], date);
      await tester.tap(find.text('按日期精修行程'));
      await tester.pumpAndSettle();
      expect(doc.submission!.formState, {'tripdate': date, 'rain': true});
      doc.reset();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    },
  );

  test(
    'a literal input default is editable without merging case-sensitive keys',
    () {
      final doc = OpenUiDocument()
        ..push(r'''
root = Stack([Input("A","first",$date), Input("B","second",$Date), Input("备注","note","") , label])
$date = ""
$Date = ""
label = Heading($date, $Date)
''')
        ..finish();
      addTearDown(doc.dispose);
      doc.change('first', '20');
      doc.change('second', '23');
      doc.change('note', '测试');
      expect(doc.values, {'first': '20', 'second': '23', 'note': '测试'});
      final label = doc.root!.nodesOf('children').last;
      expect(label.props['title'], '20');
      expect(label.props['detail'], '23');
    },
  );

  testWidgets('chart and metric respond to dropdown and table selection', (
    tester,
  ) async {
    final doc = await mount(tester, OpenUiExample.performance);
    Finder textContains(String part) =>
        find.textContaining(part, findRichText: true);
    expect(textContains('366 tok/s'), findsOneWidget);
    await tester.tap(find.text('FP8'));
    await tester.pumpAndSettle();
    expect(doc.values['precision'], 'FP8');
    expect(textContains('275 tok/s'), findsOneWidget);
    await tester.tap(find.text('FP8').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(DwoPopupItem, 'FP16'));
    await tester.pumpAndSettle();
    expect(textContains('162 tok/s'), findsOneWidget);
    expect(textContains('174  ms'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('stepper and switch update the computed value', (tester) async {
    final doc = await mount(
      tester,
      OpenUiExample.parameters,
      mode: Brightness.dark,
    );
    await tester.tap(find.byIcon(FLucideIcons.plus));
    await tester.pumpAndSettle();
    expect(doc.values['concurrency'], 5);
    expect(find.textContaining('52  次', findRichText: true), findsOneWidget);
    await tester.tap(find.byType(DwoSwitch));
    await tester.pumpAndSettle();
    expect(find.textContaining('50  次', findRichText: true), findsOneWidget);
  });

  testWidgets('compact survey validates before local submission', (
    tester,
  ) async {
    final doc = await mount(
      tester,
      OpenUiExample.survey,
      width: 330,
      scale: 1.2,
    );
    await tester.tap(find.text('提交答案'));
    await tester.pumpAndSettle();
    expect(find.text('请选择一项'), findsOneWidget);
    await tester.tap(find.text('减少显存占用'));
    await tester.enterText(find.byType(TextField), '保留精度');
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交答案'));
    await tester.pumpAndSettle();
    expect(find.text('本地提交预览'), findsOneWidget);
    expect(doc.submission!.formState['note'], '保留精度');
    expect(doc.submission!.formState['target'], 'Windows ARM64');
    await tester.tap(find.byType(DwoSwitch));
    await tester.pumpAndSettle();
    expect(doc.submission, isNull);
    expect(find.text('提交答案'), findsOneWidget);
  });

  for (final example in OpenUiExample.values) {
    testWidgets('${example.name} renders each partial chunk on a phone', (
      tester,
    ) async {
      final doc = OpenUiDocument();
      addTearDown(doc.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark)
              .copyWith(platform: TargetPlatform.android),
          home: Scaffold(
            body: SizedBox(
              width: 288,
              child: SingleChildScrollView(child: OpenUiView(document: doc)),
            ),
          ),
        ),
      );
      var rest = example.source.characters;
      while (rest.isNotEmpty) {
        doc.push(rest.take(30).toString());
        await tester.pump();
        rest = rest.skip(30);
      }
      doc.finish();
      await tester.pumpAndSettle();
      expect(doc.ready, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
