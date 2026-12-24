import 'package:dwo_desktop/features/tasks/model/task_models.dart';
import 'package:dwo_desktop/features/tasks/model/task_schedule.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final previous = DwoL10n.active;

  tearDown(() => DwoL10n.active = previous);

  test('英文文案表：常用界面与动态句子', () {
    const l10n = DwoL10n(DwoLanguage.en);

    expect(l10n.t('思考'), 'Thought');
    expect(l10n.t('外观'), 'Appearance');
    expect(l10n.t('技能'), 'Skills');
    expect(l10n.t('编辑失败'), 'Edit failed');
    expect(l10n.followModel('GPT-5'), 'Follow model: GPT-5');
    expect(l10n.questionnaireProgress(2, 3), 'Question 2/3');
    expect(l10n.sessionPromptTag(), 'Ask');
    expect(l10n.sessionAnswerTag(), 'Answer');
    expect(
      l10n.multipleChoice('Which one?'),
      'Which one? (select all that apply)',
    );
    expect(l10n.splitConfirm(2), contains('2 sessions'));
    expect(l10n.boardTimeLabel(const Duration(days: 2)), '2 days ago');
    expect(l10n.pasteImageFailed('bad data'), contains('bad data'));
  });

  test('中英文导航、设置页与动态数量成对', () {
    const zh = DwoL10n(DwoLanguage.zh);
    const en = DwoL10n(DwoLanguage.en);

    for (final (key, english) in [
      ('工具', 'Tools'),
      ('规划任务', 'Scheduled'),
      ('频道', 'Channels'),
      ('会话', 'Sessions'),
      ('收件箱', 'Inbox'),
      ('设置', 'Settings'),
      ('返回应用', 'Back to app'),
      ('完全访问', 'Full Access'),
      ('确认', 'Confirm'),
      ('会话 ID', 'Session ID'),
      ('复制会话 ID', 'Copy session ID'),
      ('工作区', 'Workspace'),
      ('当前状态', 'Current status'),
      ('运行中', 'Running'),
      ('已停止', 'Stopped'),
      ('未知', 'Unknown'),
      ('打开工作区', 'Open workspace'),
      (
        '远程连接无法打开本机文件浏览器',
        'Remote sessions cannot open this computer’s file browser',
      ),
      ('工作区路径不可用', 'Workspace path is unavailable'),
      ('工作区不存在', 'Workspace does not exist'),
      ('无法打开工作区', 'Could not open workspace'),
      ('复制图片', 'Copy image'),
      ('打开路径', 'Open path'),
      ('还原视图', 'Reset view'),
      ('文件不存在', 'File does not exist'),
      ('关闭', 'Close'),
      ('展开', 'Expand'),
      ('收起', 'Collapse'),
      ('打开会话', 'Open session'),
    ]) {
      expect(zh.t(key), key);
      expect(en.t(key), english, reason: key);
    }

    expect(zh.modelCount(2), '2 个模型');
    expect(en.modelCount(2), '2 models');
    expect(zh.sessionPromptTag(), '提问');
    expect(zh.sessionAnswerTag(), '回答');
    // 强度档位用 daemon 的协议值，不随界面语言翻译，只把首字母调好看。
    expect(zh.reasoningLabel('high'), 'High');
    expect(en.reasoningLabel('high'), 'High');
    expect(zh.reasoningLabel('low'), 'Low');
    expect(en.reasoningLabel('medium'), 'Medium');
    expect(zh.reasoningLabel('xhigh'), 'xHigh');
    expect(en.reasoningLabel('xhigh'), 'xHigh');
    expect(en.reasoningLabel('max'), 'Max');
    expect(zh.reasoningLabel('auto'), '自动');
    expect(en.reasoningLabel('auto'), 'Auto');
    // 认不出来的自定义档位原样透传（只动首字母）。
    expect(zh.reasoningLabel('minimal'), 'Minimal');
    expect(zh.reasoningLabel('off'), '关闭');
    expect(en.reasoningLabel('off'), 'Off');
    expect(zh.slashCommandName('compact'), '压缩');
    expect(zh.slashCommandName('skill review'), '技能 review');
    expect(en.slashCommandName('compact'), 'compact');
    expect(
      zh.slashCommandDescription('cancel', 'Cancel the active turn'),
      '取消当前正在执行的一轮',
    );
    expect(
      zh.slashCommandDescription('skill review', 'Review source'),
      '运行「review」技能',
    );
    expect(
      zh.slashCommandDescription(
        'skill image-gen',
        'Use when the user wants to generate images',
      ),
      '运行「image-gen」技能',
    );
  });

  test('任务计划与相对时间跟随当前语言', () {
    DwoL10n.active = DwoLanguage.en;

    expect(taskCronLabel('0 9 * * *'), 'Daily 09:00');
    expect(taskCronLabel('*/30 * * * *'), 'Every 30 min');
    expect(
      taskCronLabel('0 18 * * 1,3,5'),
      'Weekly on Monday, Wednesday, Friday at 18:00',
    );
    expect(taskTimezoneLabel('local'), 'Local timezone');
    expect(taskRepeatLabel('0 9 * * *'), 'Daily');

    final now = DateTime(2026, 10, 24, 12);
    expect(taskRelativeLabel(now, DateTime(2026, 10, 24, 9)), 'Today 09:00');
    expect(taskRelativeLabel(now, DateTime(2026, 10, 25, 9)), 'Tomorrow 09:00');
  });

  test('任务状态与来源在英文下走翻译', () {
    DwoL10n.active = DwoLanguage.en;

    const job = TaskJob(
      name: 'Daily',
      wire: {},
      effectiveModel: 'openai/gpt-5',
      projectId: 'p',
      project: 'Project',
      prompt: 'Run',
      schedule: TaskSchedule(cron: '0 9 * * *'),
      sessionMode: TaskSessionMode.newOnce,
      enabled: true,
    );

    expect(job.sessionLabel, 'New once');
    expect(job.modelLabel, 'openai/gpt-5');
    expect(job.policyLabel, 'Follow default');

    final run = TaskRun(
      job: 'Daily',
      index: 1,
      status: TaskRunStatus.completed,
      scheduled: true,
      startedAt: DateTime(2026, 10, 24, 9),
    );
    expect(run.sourceLabel, 'Scheduled');
    expect(DwoL10n.translate(run.status.label), 'Done');
  });
}
