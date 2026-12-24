import 'package:dwo_desktop/design/components/dwo_spinner.dart';
import 'package:dwo_desktop/design/components/dwo_step_spinner.dart';
import 'package:dwo_desktop/design/components/dwo_text_shimmer.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _ShimmerBinding extends AutomatedTestWidgetsFlutterBinding {}

void main() {
  _ShimmerBinding();

  setUp(() {
    DwoMotion.enabled = true;
  });

  tearDown(() {
    DwoMotion.enabled = false;
  });

  Widget wrap(Widget child, {bool disableAnimations = false}) => ProviderScope(
    child: MaterialApp(
      theme: dwoMaterialTheme(Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );

  test('waveFor sweeps left to right and rests at baseColor', () {
    const bounds = Rect.fromLTWH(0, 0, 200, 20);
    const base = Color(0xFF748192);
    const highlight = Color(0xFF203047);

    final start = DwoTextShimmer.waveFor(
      cycleProgress: 0.0,
      sweepFraction: 0.72,
      bounds: bounds,
      baseColor: base,
      highlightColor: highlight,
    );
    final mid = DwoTextShimmer.waveFor(
      cycleProgress: 0.36,
      sweepFraction: 0.72,
      bounds: bounds,
      baseColor: base,
      highlightColor: highlight,
    );
    final end = DwoTextShimmer.waveFor(
      cycleProgress: 0.719,
      sweepFraction: 0.72,
      bounds: bounds,
      baseColor: base,
      highlightColor: highlight,
    );
    final rest = DwoTextShimmer.waveFor(
      cycleProgress: 0.85,
      sweepFraction: 0.72,
      bounds: bounds,
      baseColor: base,
      highlightColor: highlight,
    );

    expect(start.rect.right, closeTo(0, 0.01));
    expect(mid.rect.center.dx, closeTo(100, 0.5));
    expect(end.rect.left, greaterThan(190));
    expect(mid.gradient.colors, contains(highlight));
    expect(rest.gradient.colors, everyElement(base));
  });

  testWidgets('DwoTextShimmer mounts ShaderMask only while active & animated', (
    tester,
  ) async {
    const base = Color(0xFF748192);
    const highlight = Color(0xFF203047);

    await tester.pumpWidget(
      wrap(
        const DwoTextShimmer(
          active: true,
          baseColor: base,
          highlightColor: highlight,
          child: Text('Working'),
        ),
      ),
    );
    final activePos = tester.getTopLeft(find.text('Working'));
    expect(find.byType(ShaderMask), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ShaderMask), findsOneWidget);

    await tester.pumpWidget(
      wrap(
        const DwoTextShimmer(
          active: false,
          baseColor: base,
          highlightColor: highlight,
          child: Text('Working'),
        ),
      ),
    );
    expect(find.byType(ShaderMask), findsNothing);
    expect(tester.getTopLeft(find.text('Working')), activePos);

    await tester.pumpWidget(
      wrap(
        const DwoTextShimmer(
          active: true,
          baseColor: base,
          highlightColor: highlight,
          child: Text('Working'),
        ),
        disableAnimations: true,
      ),
    );
    expect(find.byType(ShaderMask), findsNothing);
  });

  testWidgets('ToolGroup header keeps steady alignment and shimmers while running', (
    tester,
  ) async {
    DwoMotion.enabled = false;
    final runningConversation = [
      const ShellChatTurn(
        question: '检查进展',
        completed: false,
        blocks: [
          ShellChatToolGroup([
            ShellChatThink(body: '先检查环境', running: true),
            ShellChatRead('lib/main.dart'),
          ]),
        ],
      ),
    ];
    final idleConversation = [
      const ShellChatTurn(
        question: '检查进展',
        completed: false,
        blocks: [
          ShellChatToolGroup([
            ShellChatThink(body: '先检查环境', running: false),
            ShellChatRead('lib/main.dart'),
          ]),
        ],
      ),
    ];

    await tester.pumpWidget(
      wrap(
        SizedBox(
          width: 720,
          height: 500,
          child: ChatSurface(conversation: runningConversation),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final summaryFinder = find.text('思考 1 次，读取 1 个文件');
    expect(summaryFinder, findsOneWidget);
    expect(find.byType(DwoStepSpinner), findsNothing);
    final runningLeft = tester.getTopLeft(summaryFinder).dx;
    expect(
      tester
          .widget<DwoTextShimmer>(
            find
                .ancestor(
                  of: summaryFinder,
                  matching: find.byType(DwoTextShimmer),
                )
                .first,
          )
          .active,
      isTrue,
    );
    expect(
      tester
          .widget<DwoTextShimmer>(
            find
                .ancestor(
                  of: find.text('思考'),
                  matching: find.byType(DwoTextShimmer),
                )
                .first,
          )
          .active,
      isTrue,
    );

    await tester.pumpWidget(
      wrap(
        SizedBox(
          width: 720,
          height: 500,
          child: ChatSurface(conversation: idleConversation),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(DwoStepSpinner), findsNothing);
    expect(tester.getTopLeft(summaryFinder).dx, runningLeft);
    expect(
      tester
          .widget<DwoTextShimmer>(
            find
                .ancestor(
                  of: summaryFinder,
                  matching: find.byType(DwoTextShimmer),
                )
                .first,
          )
          .active,
      isFalse,
    );
  });

  testWidgets('Running terminal title shimmers while running and stops when done', (
    tester,
  ) async {
    DwoMotion.enabled = false;
    await tester.pumpWidget(
      wrap(
        SizedBox(
          width: 720,
          height: 500,
          child: ChatSurface(
            conversation: const [
              ShellChatTurn(
                question: '跑测试',
                completed: false,
                blocks: [
                  ShellChatToolGroup([
                    ShellChatRead('lib/main.dart'),
                    ShellChatRun(
                      command: 'cargo test',
                      summary: '运行单元测试',
                      running: true,
                    ),
                  ]),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final runTitle = find.text('运行单元测试');
    expect(runTitle, findsOneWidget);
    expect(
      tester
          .widget<DwoTextShimmer>(
            find
                .ancestor(of: runTitle, matching: find.byType(DwoTextShimmer))
                .first,
          )
          .active,
      isTrue,
    );

    await tester.pumpWidget(
      wrap(
        SizedBox(
          width: 720,
          height: 500,
          child: ChatSurface(
            conversation: const [
              ShellChatTurn(
                question: '跑测试',
                completed: false,
                blocks: [
                  ShellChatToolGroup([
                    ShellChatRun(
                      command: 'cargo test',
                      summary: '运行单元测试',
                      running: false,
                      exitCode: 0,
                    ),
                  ]),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<DwoTextShimmer>(
            find
                .ancestor(of: runTitle, matching: find.byType(DwoTextShimmer))
                .first,
          )
          .active,
      isFalse,
    );
  });

  testWidgets('Expanded ToolGroup caps height to viewport and scrolls internally', (
    tester,
  ) async {
    DwoMotion.enabled = false;
    final manyTools = [
      for (var i = 0; i < 40; i++)
        ShellChatRun(
          command: 'echo step-$i',
          summary: '步骤 $i',
          exitCode: 0,
        ),
    ];
    await tester.pumpWidget(
      wrap(
        SizedBox(
          width: 720,
          height: 500,
          child: ChatSurface(
            conversation: [
              ShellChatTurn(
                question: '执行很多步骤',
                completed: false,
                blocks: [ShellChatToolGroup(manyTools)],
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final header = find.text('运行 40 条命令');
    expect(header, findsOneWidget);
    expect(find.byKey(const ValueKey('tool-group-scroll-box')), findsNothing);

    await tester.tap(header);
    await tester.pumpAndSettle();

    final scrollBox = find.byKey(const ValueKey('tool-group-scroll-box'));
    expect(scrollBox, findsOneWidget);
    final boxHeight = tester.getSize(scrollBox).height;
    expect(boxHeight, lessThanOrEqualTo(300));
    expect(boxHeight, greaterThanOrEqualTo(240));

    final innerScrollbar = find.descendant(
      of: scrollBox,
      matching: find.byType(Scrollbar),
    );
    expect(innerScrollbar, findsOneWidget);

    final innerScrollable = find.descendant(
      of: scrollBox,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(innerScrollable.first).position;
    expect(position.maxScrollExtent, greaterThan(200));
    expect(position.pixels, 0);

    await tester.drag(scrollBox, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
  });
}
