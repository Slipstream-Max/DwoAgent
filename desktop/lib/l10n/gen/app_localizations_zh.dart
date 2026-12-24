// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String days(int count) {
    return '$count 天';
  }

  @override
  String splitConfirm(int count) {
    return '把这 $count 个会话从分屏里拆开，恢复成普通标签页。当前的分割比例不会保留。';
  }

  @override
  String noMatches(String query) {
    return '没有找到“$query”相关的内容';
  }

  @override
  String questionnaireProgress(int current, int total) {
    return '问卷 $current/$total';
  }

  @override
  String get sessionPromptTag => '提问';

  @override
  String get sessionAnswerTag => '回答';

  @override
  String get pinLabel => '置顶';

  @override
  String get unpinLabel => '取消置顶';

  @override
  String multipleChoice(String question) {
    return '$question（可多选）';
  }

  @override
  String pasteImageFailed(String error) {
    return '无法处理粘贴的图片：$error';
  }

  @override
  String sessionCount(int count) {
    return '$count 个会话';
  }

  @override
  String enabledAccounts(int count) {
    return '$count 个账号开启';
  }

  @override
  String contextTokens(String used, String size) {
    return '已用 $used 标记, 共 $size';
  }

  @override
  String get contextNoSession => '没有进行中的会话';

  @override
  String contextHover(String percent) {
    return '上下文 $percent';
  }

  @override
  String contextHoverRemaining(String percent, String remaining) {
    return '上下文 $percent · 距压缩 $remaining';
  }

  @override
  String contextHoverReached(String percent) {
    return '上下文 $percent · 已到压缩线';
  }

  @override
  String contextReserved(String tokens) {
    return '输出预留 $tokens';
  }

  @override
  String contextUsedTooltip(String used, String percent) {
    return '已用 $used（$percent）';
  }

  @override
  String contextSoftTooltip(String from, String to) {
    return '自动压缩区间 $from – $to';
  }

  @override
  String contextHardTooltip(String at, String percent) {
    return '硬压缩线 $at（$percent）';
  }

  @override
  String contextOutputTooltip(String reserved, String percent) {
    return '输出预留 $reserved（$percent）';
  }

  @override
  String contextCacheHit(String percent) {
    return '缓存命中 $percent';
  }

  @override
  String replayDescription(int max) {
    return '每次把会话最近几轮带进渠道上下文，最多 $max 轮。';
  }

  @override
  String turns(int count) {
    return '$count 轮';
  }

  @override
  String deleteSkillConfirm(String name) {
    return '删除后无法恢复，确定删除「$name」？';
  }

  @override
  String deleteAllArchivedConfirm(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '删除后无法恢复，确定删除全部 $count 个已归档会话吗？',
      one: '删除后无法恢复，确定删除这个已归档会话吗？',
    );
    return '$_temp0';
  }

  @override
  String remoteSkillDir(String path) {
    return '远程技能目录：$path';
  }

  @override
  String connected(String name) {
    return '$name 已连接';
  }

  @override
  String health(String name, int ms) {
    return '$name 连接正常（${ms}ms）';
  }

  @override
  String healthError(String name, String error) {
    return '$name：$error';
  }

  @override
  String testConnected(String latency) {
    return '已连接    $latency';
  }

  @override
  String testFailed(String error) {
    return '连接失败：$error';
  }

  @override
  String get boardJustNow => '刚刚';

  @override
  String boardMinutesAgo(int count) {
    return '$count 分钟前';
  }

  @override
  String boardHoursAgo(int count) {
    return '$count 小时前';
  }

  @override
  String boardDaysAgo(int count) {
    return '$count 天前';
  }

  @override
  String boardMonthsAgo(int count) {
    return '$count 个月前';
  }

  @override
  String loadMore(int count) {
    return '加载更多（$count）';
  }

  @override
  String followModel(String inherited) {
    return '跟随模型：$inherited';
  }

  @override
  String actionFailed(String action) {
    return '$action失败，请重试';
  }

  @override
  String actionFailedDetail(String action, String error) {
    return '$action失败：$error';
  }

  @override
  String familyNeedsModel(String kind) {
    return '$kind至少要配置一个模型';
  }

  @override
  String modelNameDuplicate(String name) {
    return '模型名称「$name」重复';
  }

  @override
  String modelContextInvalid(String name) {
    return '模型「$name」的总上下文必须大于最大输出，且均为正整数';
  }

  @override
  String modelRequestIdRequired(String name) {
    return '模型「$name」的请求 ID 不能为空';
  }

  @override
  String requestIdDuplicate(String id) {
    return '请求 ID「$id」重复';
  }

  @override
  String modelMissingBase(String name) {
    return '请为模型「$name」选择基础模型';
  }

  @override
  String modelInvalidNumber(String name, String key) {
    return '模型「$name」的 $key 必须为有效数字';
  }

  @override
  String modelDefaultEffortInvalid(String name) {
    return '模型「$name」的默认思考模式不在暴露档位中';
  }

  @override
  String providerToolExists(String name) {
    return '供应商工具「$name」已存在';
  }

  @override
  String daemonUnsupported(String method) {
    return '当前 daemon 不支持 $method';
  }

  @override
  String itemCount(int count) {
    return '$count 条';
  }

  @override
  String itemsLeft(int count) {
    return '还剩 $count';
  }

  @override
  String modelCount(int count) {
    return '$count 个模型';
  }

  @override
  String attachmentUnreadable(String name) {
    return '无法读取附件 $name';
  }

  @override
  String attachmentTooLarge(String name) {
    return '附件 $name 超过当前传输大小限制（2 MiB）';
  }

  @override
  String remoteAttachmentNotUtf8(String name) {
    return '远程附件 $name 不是 UTF-8 文本；请将文件放到 daemon 可访问的位置后引用';
  }

  @override
  String remoteFolderUnsupported(String name) {
    return '远程会话无法引用文件夹 $name；请改为添加里面的文件';
  }

  @override
  String attachmentTooLargeRemote(String name) {
    return '附件 $name 超过 50 MB 上传限制';
  }

  @override
  String attachmentNotUploaded(String name) {
    return '附件 $name 还没有上传到 daemon';
  }

  @override
  String get remoteUploadUnsupported => '当前 daemon 不支持远程附件上传';

  @override
  String get uploadInProgress => '附件还在上传中';

  @override
  String get uploadFailedRetry => '有附件上传失败，请重试或删除';

  @override
  String get uploadCancelled => '上传已取消';

  @override
  String get uploadFailed => '上传失败';

  @override
  String get uploadQueued => '等待上传';

  @override
  String uploadingProgress(int percent) {
    return '上传中 $percent%';
  }

  @override
  String uploadedToRemote(String path) {
    return '已上传到 $path';
  }

  @override
  String get messageTooLarge => '消息与附件总量过大，请分批发送';

  @override
  String get unknownImageFormat => '无法识别图片格式';

  @override
  String get imageEncodeFailed => '图片编码失败';

  @override
  String get imageTooLarge => '图片无法压缩到传输大小内';

  @override
  String runSkillFallback(String skill) {
    return '运行「$skill」技能';
  }
}
