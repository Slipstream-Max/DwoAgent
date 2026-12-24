import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../data/project_repository.dart';
import '../data/session_seen.dart';
import '../model/shell_models.dart';
import '../state/shell_controller.dart';

Key sessionUnreadDotKey(String sessionId) =>
    ValueKey('session-unread-dot:$sessionId');

enum SessionActivity { approval, running, completed, failed, idle }

bool showsTurnDot(ShellSession session) {
  if (session.running || session.waitingPermission) return false;
  if (session.unread) return true;
  final finishedAt = session.finishedAtMs;
  final result = session.turnResult;
  if (finishedAt == null || result == null) return false;
  if (result == ShellTurnResult.cancelled) return false;
  return finishedAt > SessionSeen.seenAt(session.id);
}

void markSessionSeen(ShellSession session) {
  final finishedAt = session.finishedAtMs;
  if (finishedAt != null) SessionSeen.mark(session.id, finishedAt);
}

// Rows and tabs use the same inventory whether or not their chat is visible.
SessionActivity watchSessionActivity(
  WidgetRef ref,
  ShellSession session, {
  bool overview = false,
  bool onScreen = false,
}) {
  final controller = ref.watch(shellControllerProvider.notifier);
  return ref.watch(
    shellControllerProvider.select(
      (_) => sessionSummaryActivity(
        session,
        summary: controller.sessionSummary(session.id),
        overview: overview,
        onScreen: onScreen,
      ),
    ),
  );
}

SessionActivity sessionSummaryActivity(
  ShellSession session, {
  ProjectSession? summary,
  bool overview = false,
  bool onScreen = false,
}) {
  if ((summary?.waitingPermission ?? session.waitingPermission) ||
      summary?.pendingApproval != null ||
      summary?.pendingQuestionnaireId?.isNotEmpty == true) {
    return SessionActivity.approval;
  }
  if (summary?.running ?? session.running) return SessionActivity.running;
  return _restingActivity(session, overview: overview, onScreen: onScreen);
}

SessionActivity _restingActivity(
  ShellSession session, {
  bool overview = false,
  bool onScreen = false,
}) {
  if (overview) {
    if (session.turnResult == ShellTurnResult.cancelled) {
      return SessionActivity.idle;
    }
    if (session.turnResult == null &&
        session.finishedAtMs == null &&
        !session.unread) {
      return SessionActivity.idle;
    }
  } else if (!showsTurnDot(session) || onScreen) {
    return SessionActivity.idle;
  }
  return session.turnResult == ShellTurnResult.failed
      ? SessionActivity.failed
      : SessionActivity.completed;
}

class ActivityIndicator extends StatelessWidget {
  const ActivityIndicator(
    this.activity, {
    super.key,
    this.size = DwoMetrics.shellSpinner,
    this.dotKey,
  });
  final SessionActivity activity;
  final double size;
  final Key? dotKey;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    if (activity == SessionActivity.idle) return const SizedBox.shrink();
    if (activity == SessionActivity.running) {
      return DwoStepSpinner(size: size, color: dwo.accent);
    }
    final (label, color) = switch (activity) {
      SessionActivity.approval => ('等待批准', approvalDotColor(context)),
      SessionActivity.failed => ('失败', dwo.danger),
      _ => ('已完成', dwo.accent),
    };
    return Semantics(
      label: context.tr(label),
      child: SizedBox.square(
        dimension: size,
        child: Center(
          child: Container(
            key: dotKey,
            width: DwoMetrics.shellUnreadDot,
            height: DwoMetrics.shellUnreadDot,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
      ),
    );
  }
}

// 小面积审批点用亮黄，区别于偏棕的 warning 正文字色。
Color approvalDotColor(BuildContext context) =>
    context.isDark ? const Color(0xFFFFD454) : const Color(0xFFE5AF00);
