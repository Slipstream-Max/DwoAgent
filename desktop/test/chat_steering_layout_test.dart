import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/todo_models.dart';
import 'package:dwo_desktop/features/shell/state/todo_state.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:dwo_desktop/protocol/acp/acp_reducer.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets(
    'steering keeps thought and answer tails close to the actual floating plan',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final reducer = AcpReducer();
      final turns = ValueNotifier(<ShellChatTurn>[]);
      addTearDown(turns.dispose);
      void message(String role, String id, String text) {
        reducer.apply('s', {
          'sessionUpdate': role,
          'messageId': id,
          '_meta': const {
            'dwo': {'turnId': 'turn-0'},
          },
          'content': role.endsWith('_chunk')
              ? {'type': 'text', 'text': text}
              : [
                  {'type': 'text', 'text': text},
                ],
        });
        turns.value = presentConversation(reducer.session('s'));
      }

      message('user_message', 'u0', 'initial request');
      message(
        'agent_message',
        'a0',
        List.filled(24, 'Earlier conversation').join('\n\n'),
      );
      message('agent_thought_chunk', 't0', 'thinking before steer');
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: turns,
            builder: (_, conversation, _) =>
                ChatSurface(conversation: conversation),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatSurface)),
      );
      final todo = container.read(shellTodoProvider.notifier);
      todo.state = const ShellTodoView(todo: ShellTodo());
      await tester.pumpAndSettle();

      // Several user messages arrive while the same daemon turn is running.
      message('user_message', 'steer1', 'embed the card in chat');
      await tester.pumpAndSettle();
      message('user_message', 'steer2', 'also support saving');
      message('agent_thought', 't0', 'thinking before steer');
      message('agent_message', 'a1', 'Checking the requested details.');
      message(
        'agent_thought_chunk',
        't1',
        '**Current thought**\n\n${List.filled(12, 'Continue working.').join('\n\n')}',
      );
      final plan = ShellTodo(
        steps: List.generate(
          4,
          (i) => ShellTodoStep(
            'plan step $i',
            i == 0 ? ShellTodoStepState.running : ShellTodoStepState.pending,
          ),
        ),
      );
      todo.state = ShellTodoView(todo: plan);
      await tester.pumpAndSettle();

      final body = find.byType(ChatBody);
      final controller = tester.widget<ChatBody>(body).controller!;
      final lastMarkdown = find
          .descendant(of: body, matching: find.byType(ChatMarkdown))
          .last;
      final thoughtViewport = find.byKey(const ValueKey('chat-think-box')).last;
      final thoughtBottom = tester.getRect(thoughtViewport).bottom;
      final planTop = tester
          .getRect(find.byKey(const ValueKey('todo-block')))
          .top;
      expect(controller.position.extentAfter, closeTo(0, 2));
      // The absorbing tail slot keeps thought above the floating plan without
      // adding a giant blank void below an already-expanded thought box.
      expect(
        planTop - thoughtBottom,
        greaterThanOrEqualTo(DwoMetrics.shellChatVerticalPadding.bottom - 2),
      );
      expect(
        tester.getSize(thoughtViewport).height,
        DwoMetrics.shellChatThinkHeight,
      );

      final preCollapseTop = tester
          .getRect(find.text('Checking the requested details.'))
          .top;
      message('agent_thought', 't1', 'finished');
      await tester.pumpAndSettle();
      // Collapsing the live thought card is 100% absorbed into the think +
      // group tail slot with 0px jump on the prose above it.
      expect(
        tester.getRect(find.text('Checking the requested details.')).top,
        closeTo(preCollapseTop, 1),
      );
      message('agent_message_chunk', 'a2', 'The new answer starts here.');
      await tester.pumpAndSettle();
      // Once prose output starts, the execution showcase slot smoothly closes
      // so the streaming answer sits at normal bottom padding with no void.
      double gap() =>
          tester.getRect(find.byKey(const ValueKey('todo-block'))).top -
          tester.getRect(lastMarkdown).bottom;
      expect(gap(), closeTo(DwoMetrics.shellChatVerticalPadding.bottom, 16));

      todo.togglePlan();
      await tester.pumpAndSettle();
      expect(
        gap(),
        closeTo(DwoMetrics.shellChatVerticalPadding.bottom, 16),
        reason: 'Expanded plans still keep the answer tail cleanly above them',
      );
      todo.state = ShellTodoView(
        todo: ShellTodo(
          steps: plan.steps,
          agents: const [
            ShellTodoAgent(prompt: 'child task', dot: ShellTodoDot.accent),
          ],
        ),
      );
      await tester.pumpAndSettle();
      todo.closePlan();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('todo-block')), findsNothing);
      final composerTop = tester.getRect(find.byType(ShellComposer)).top;
      expect(
        composerTop - tester.getRect(lastMarkdown).bottom,
        closeTo(DwoMetrics.shellChatVerticalPadding.bottom, 16),
      );
      expect(controller.position.extentAfter, closeTo(0, 2));

      // A plan changing height must not pull someone who is reading history.
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(body),
          scrollDelta: const Offset(0, -180),
        ),
      );
      await tester.pumpAndSettle();
      final reading = controller.offset;
      todo.state = ShellTodoView(todo: plan, planCollapsed: false);
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(reading, 1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'absorbing tail runway keeps breathing space and 0px jump during long multi-step turns',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final longPrefix = List.filled(
        18,
        '前面已经输出了大量多步排查内容，确保当前轮次高度远超一屏。',
      ).join('\n\n');
      final turns = ValueNotifier<List<ShellChatTurn>>([
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
          ],
        ),
      ]);
      addTearDown(turns.dispose);

      await tester.pumpWidget(
        harness(
          ValueListenableBuilder<List<ShellChatTurn>>(
            valueListenable: turns,
            builder: (_, conversation, _) =>
                ChatSurface(conversation: conversation),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatSurface)),
      );
      container.read(shellTodoProvider.notifier).state = const ShellTodoView(
        todo: ShellTodo(),
      );
      await tester.pumpAndSettle();

      final chatBody = tester.widget<ChatBody>(find.byType(ChatBody));
      final usableHeight = chatBody.tailViewportHeight;
      expect(usableHeight, greaterThan(500));

      const expectedSlot =
          DwoMetrics.shellChatGap +
          22.0 +
          DwoMetrics.shellChatGroupGap +
          22.0 +
          DwoMetrics.shellChatItemGap +
          DwoMetrics.shellChatThinkHeight;

      final anchorFinder = find.text('锚点行：准备开始下一轮思考与终端检查。');
      final composerTop = tester.getRect(find.byType(ShellComposer)).top;
      final anchorTopProse = tester.getRect(anchorFinder).top;
      // While the tail is a prose answer (even while turn is still running),
      // there is NO extra execution gap below it.
      expect(
        composerTop - tester.getRect(anchorFinder).bottom,
        closeTo(DwoMetrics.shellChatVerticalPadding.bottom, 12),
      );

      // 1. Transition prose -> execution block smoothly opens the showcase slot.
      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            const ShellChatToolGroup([
              ShellChatThink(body: '正在检查后台终端状态…', running: true),
            ]),
          ],
        ),
      ];
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final anchorMidOpen = tester.getRect(anchorFinder).top;
      await tester.pumpAndSettle();
      final anchorAfterOpen = tester.getRect(anchorFinder).top;
      // Smoothly interpolates upward (no single-frame snap).
      expect(anchorMidOpen, lessThan(anchorTopProse));
      expect(anchorMidOpen, greaterThan(anchorAfterOpen));
      expect(
        composerTop - tester.getRect(anchorFinder).bottom,
        closeTo(expectedSlot + DwoMetrics.shellChatVerticalPadding.bottom, 10),
      );

      // 2. Live thought streams to full viewport height (156px) -> 0px jump!
      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            ShellChatToolGroup([
              ShellChatThink(
                body: List.filled(14, '正在逐条检查后台终端输出与退出码…').join('\n\n'),
                running: true,
              ),
            ]),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      expect(tester.getRect(anchorFinder).top, closeTo(anchorAfterOpen, 1));

      // 3. Thinking collapses -> 0px jump!
      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            const ShellChatToolGroup([
              ShellChatThink(body: '检查完毕。', running: false),
            ]),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      expect(tester.getRect(anchorFinder).top, closeTo(anchorAfterOpen, 1));

      // 4. Swaps into a running terminal -> 0px jump!
      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            const ShellChatToolGroup([
              ShellChatThink(body: '检查完毕。', running: false),
              ShellChatRun(
                command: 'cargo test --workspace',
                summary: '运行全量回归测试',
                running: true,
                output: [
                  ShellChatOutputLine('running 10 tests'),
                  ShellChatOutputLine('test ok'),
                ],
              ),
            ]),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      expect(tester.getRect(anchorFinder).top, closeTo(anchorAfterOpen, 1));

      // 5. Terminal completes and folds back into summary row -> 0px jump!
      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            const ShellChatToolGroup([
              ShellChatThink(body: '检查完毕。', running: false),
              ShellChatRun(
                command: 'cargo test --workspace',
                summary: '运行全量回归测试',
                running: false,
                exitCode: 0,
              ),
            ]),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      expect(tester.getRect(anchorFinder).top, closeTo(anchorAfterOpen, 1));

      // 6. Second thinking card opens inside the same work group -> 0px jump!
      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            ShellChatToolGroup([
              const ShellChatThink(body: '检查完毕。', running: false),
              const ShellChatRun(
                command: 'cargo test --workspace',
                summary: '运行全量回归测试',
                running: false,
                exitCode: 0,
              ),
              ShellChatThink(
                body: List.filled(12, '第二轮思考整理最终结论…').join('\n\n'),
                running: true,
              ),
            ]),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      expect(tester.getRect(anchorFinder).top, closeTo(anchorAfterOpen, 1));

      // 7. Transition execution block -> streaming prose answer smoothly closes
      //    the slot (zero upward spike, gliding smoothly to normal padding).
      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            const ShellChatToolGroup([
              ShellChatThink(body: '检查完毕。', running: false),
              ShellChatRun(
                command: 'cargo test --workspace',
                summary: '运行全量回归测试',
                running: false,
                exitCode: 0,
              ),
            ]),
            const ShellChatParagraph('正在流式输出最终回答，底部不应悬空。'),
          ],
        ),
      ];
      await tester.pump();
      // Frame 0: no upward spike above anchorAfterOpen!
      expect(
        tester.getRect(anchorFinder).top,
        greaterThanOrEqualTo(anchorAfterOpen - 1),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final anchorMidClose = tester.getRect(anchorFinder).top;
      await tester.pumpAndSettle();
      final anchorAfterClose = tester.getRect(anchorFinder).top;
      expect(anchorMidClose, greaterThan(anchorAfterOpen));
      expect(anchorMidClose, lessThan(anchorAfterClose));
      expect(
        composerTop - tester.getRect(find.text('正在流式输出最终回答，底部不应悬空。')).bottom,
        closeTo(DwoMetrics.shellChatVerticalPadding.bottom, 12),
      );

      // 8. Mid-turn steer smoothly reopens the showcase slot below steer, and
      //    subsequent thinking right after steer causes 0px jump!
      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            const ShellChatToolGroup([
              ShellChatThink(body: '检查完毕。', running: false),
            ]),
            const ShellChatUserMessage(id: 'steer-1', text: '顺便把日志路径也打印一下'),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      final steerTop = tester.getRect(find.text('顺便把日志路径也打印一下')).top;
      expect(
        composerTop - tester.getRect(find.text('顺便把日志路径也打印一下')).bottom,
        greaterThanOrEqualTo(
          expectedSlot + DwoMetrics.shellChatVerticalPadding.bottom - 16,
        ),
      );

      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: false,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            const ShellChatToolGroup([
              ShellChatThink(body: '检查完毕。', running: false),
            ]),
            const ShellChatUserMessage(id: 'steer-1', text: '顺便把日志路径也打印一下'),
            ShellChatToolGroup([
              ShellChatThink(
                body: List.filled(12, '处理 steer 请求中…').join('\n\n'),
                running: true,
              ),
            ]),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.text('顺便把日志路径也打印一下')).top,
        closeTo(steerTop, 1),
      );

      // 9. Cancelling while the execution slot is active smoothly closes the
      //    gap back to normal bottom padding!
      turns.value = [
        ShellChatTurn(
          id: 't-long',
          question: '帮我排查所有后台任务并验证状态',
          completed: true,
          blocks: [
            ShellChatParagraph(longPrefix),
            const ShellChatParagraph('锚点行：准备开始下一轮思考与终端检查。'),
            const ShellChatToolGroup([
              ShellChatThink(body: '检查完毕。', running: false),
            ]),
            const ShellChatUserMessage(id: 'steer-1', text: '顺便把日志路径也打印一下'),
            const ShellChatToolGroup([
              ShellChatThink(body: '处理 steer 请求中…', running: false),
            ]),
            const ShellChatNotice(
              id: 'cancel-1',
              level: 'info',
              category: 'turn_cancelled',
            ),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      expect(
        composerTop - tester.getRect(find.text('已停止')).bottom,
        closeTo(DwoMetrics.shellChatVerticalPadding.bottom, 16),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
