import 'package:dwo_desktop/features/shell/data/session_seen.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ShellSession build({
    ShellTurnResult? result,
    int? finishedAt,
    bool running = false,
    bool unread = false,
  }) => ShellSession(
    id: 'session-dot-test',
    title: 'dot',
    turnResult: result,
    finishedAtMs: finishedAt,
    running: running,
    unread: unread,
  );

  test('完成的回合点亮', () {
    expect(
      showsTurnDot(build(result: ShellTurnResult.completed, finishedAt: 200)),
      isTrue,
    );
  });

  test('失败的回合也点亮（颜色由 widget 决定）', () {
    expect(
      showsTurnDot(build(result: ShellTurnResult.failed, finishedAt: 201)),
      isTrue,
    );
  });

  test('取消的回合不点', () {
    expect(
      showsTurnDot(build(result: ShellTurnResult.cancelled, finishedAt: 202)),
      isFalse,
    );
  });

  test('运行中不点：下一轮开始让位给转圈', () {
    expect(
      showsTurnDot(
        build(
          result: ShellTurnResult.completed,
          finishedAt: 203,
          running: true,
        ),
      ),
      isFalse,
    );
  });

  test('没跑过回合不点', () {
    expect(showsTurnDot(build()), isFalse);
  });

  test('打开过（已读）就不再点', () {
    SessionSeen.mark('session-dot-test', 204);
    expect(
      showsTurnDot(build(result: ShellTurnResult.completed, finishedAt: 204)),
      isFalse,
    );
    expect(
      showsTurnDot(build(result: ShellTurnResult.completed, finishedAt: 205)),
      isTrue,
    );
  });
}
