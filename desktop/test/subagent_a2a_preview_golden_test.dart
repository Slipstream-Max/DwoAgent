@Tags(['golden'])
library;

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart' show harness;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('high resolution subagent and A2A tool group preview', (
    tester,
  ) async {
    final previous = DwoL10n.active;
    DwoL10n.active = DwoLanguage.zh;
    addTearDown(() => DwoL10n.active = previous);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final conversation = [
      ShellChatTurn(
        question: '检查缓存配置，并和 peer 同步验收结果。',
        completed: true,
        blocks: [
          ShellChatToolGroup([
            ShellChatSessionMessageTool(
              const ShellChatSessionMessage(
                direction: ShellSessionMessageDirection.sent,
                kind: ShellSessionMessageKind.spawn,
                isSubagent: true,
                sessionId: 'sess-cache',
                title: '准备 Frontier 数据缓存 profile',
                text: '准备 artifact manifest、校验脚本与只读缓存。',
                settings: {'model': 'GPT 5.6 Sol', 'reasoning': 'high'},
              ),
            ),
            ShellChatSessionMessageTool(
              const ShellChatSessionMessage(
                direction: ShellSessionMessageDirection.sent,
                isSubagent: true,
                sessionId: 'sess-cache',
                title: '准备 Frontier 数据缓存 profile',
                text: '继续核对 SHA256，不要修改正在运行的任务。',
              ),
            ),
            ShellChatSessionMessageTool(
              const ShellChatSessionMessage(
                direction: ShellSessionMessageDirection.received,
                isSubagent: true,
                sessionId: 'sess-cache',
                title: '准备 Frontier 数据缓存 profile',
                text: '缓存清单与校验脚本已完成。',
              ),
            ),
            ShellChatSessionMessageTool(
              const ShellChatSessionMessage(
                direction: ShellSessionMessageDirection.sent,
                sessionId: 'sess-peer',
                title: '基础设施验收协作',
                text: 'oracle 当前 54 PASS，继续检查重型任务。',
              ),
            ),
            ShellChatSessionMessageTool(
              const ShellChatSessionMessage(
                direction: ShellSessionMessageDirection.received,
                sessionId: 'sess-peer',
                title: '基础设施验收协作',
                text: '收到，保持任务运行并汇总 verifier 异常。',
              ),
            ),
            const ShellChatActivity(
              title: '列出活跃会话',
              category: '会话消息',
              expandable: false,
            ),
          ]),
          const ShellChatParagraph('主子会话与 A2A 均保留在工具组，不会混进用户 prompt。'),
        ],
      ),
    ];

    await tester.pumpWidget(
      harness(
        RepaintBoundary(
          key: const ValueKey('subagent-a2a-preview'),
          child: Builder(
            builder: (context) => ColoredBox(
              color: context.dwo.surface,
              child: ChatBody(conversation: conversation),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('工作过程'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('分配子会话 1 次'));
    await tester.pumpAndSettle();

    expect(find.byIcon(FLucideIcons.bot), findsNWidgets(3));
    expect(find.byIcon(FLucideIcons.send), findsOneWidget);
    expect(find.byIcon(FLucideIcons.messageCircle), findsOneWidget);
    expect(find.byIcon(FLucideIcons.messageSquare), findsOneWidget);
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byKey(const ValueKey('subagent-a2a-preview')),
      matchesGoldenFile('goldens/subagent_a2a_preview.png'),
    );
  });
}
