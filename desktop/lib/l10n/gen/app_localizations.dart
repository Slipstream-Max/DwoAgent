import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'gen/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
  ];

  /// No description provided for @days.
  ///
  /// In zh, this message translates to:
  /// **'{count} 天'**
  String days(int count);

  /// No description provided for @splitConfirm.
  ///
  /// In zh, this message translates to:
  /// **'把这 {count} 个会话从分屏里拆开，恢复成普通标签页。当前的分割比例不会保留。'**
  String splitConfirm(int count);

  /// No description provided for @noMatches.
  ///
  /// In zh, this message translates to:
  /// **'没有找到“{query}”相关的内容'**
  String noMatches(String query);

  /// No description provided for @questionnaireProgress.
  ///
  /// In zh, this message translates to:
  /// **'问卷 {current}/{total}'**
  String questionnaireProgress(int current, int total);

  /// No description provided for @sessionPromptTag.
  ///
  /// In zh, this message translates to:
  /// **'提问'**
  String get sessionPromptTag;

  /// No description provided for @sessionAnswerTag.
  ///
  /// In zh, this message translates to:
  /// **'回答'**
  String get sessionAnswerTag;

  /// No description provided for @pinLabel.
  ///
  /// In zh, this message translates to:
  /// **'置顶'**
  String get pinLabel;

  /// No description provided for @unpinLabel.
  ///
  /// In zh, this message translates to:
  /// **'取消置顶'**
  String get unpinLabel;

  /// No description provided for @multipleChoice.
  ///
  /// In zh, this message translates to:
  /// **'{question}（可多选）'**
  String multipleChoice(String question);

  /// No description provided for @pasteImageFailed.
  ///
  /// In zh, this message translates to:
  /// **'无法处理粘贴的图片：{error}'**
  String pasteImageFailed(String error);

  /// No description provided for @sessionCount.
  ///
  /// In zh, this message translates to:
  /// **'{count} 个会话'**
  String sessionCount(int count);

  /// No description provided for @enabledAccounts.
  ///
  /// In zh, this message translates to:
  /// **'{count} 个账号开启'**
  String enabledAccounts(int count);

  /// No description provided for @contextTokens.
  ///
  /// In zh, this message translates to:
  /// **'已用 {used} 标记, 共 {size}'**
  String contextTokens(String used, String size);

  /// No description provided for @contextNoSession.
  ///
  /// In zh, this message translates to:
  /// **'没有进行中的会话'**
  String get contextNoSession;

  /// No description provided for @contextHover.
  ///
  /// In zh, this message translates to:
  /// **'上下文 {percent}'**
  String contextHover(String percent);

  /// No description provided for @contextHoverRemaining.
  ///
  /// In zh, this message translates to:
  /// **'上下文 {percent} · 距压缩 {remaining}'**
  String contextHoverRemaining(String percent, String remaining);

  /// No description provided for @contextHoverReached.
  ///
  /// In zh, this message translates to:
  /// **'上下文 {percent} · 已到压缩线'**
  String contextHoverReached(String percent);

  /// No description provided for @contextReserved.
  ///
  /// In zh, this message translates to:
  /// **'输出预留 {tokens}'**
  String contextReserved(String tokens);

  /// No description provided for @contextUsedTooltip.
  ///
  /// In zh, this message translates to:
  /// **'已用 {used}（{percent}）'**
  String contextUsedTooltip(String used, String percent);

  /// No description provided for @contextSoftTooltip.
  ///
  /// In zh, this message translates to:
  /// **'自动压缩区间 {from} – {to}'**
  String contextSoftTooltip(String from, String to);

  /// No description provided for @contextHardTooltip.
  ///
  /// In zh, this message translates to:
  /// **'硬压缩线 {at}（{percent}）'**
  String contextHardTooltip(String at, String percent);

  /// No description provided for @contextOutputTooltip.
  ///
  /// In zh, this message translates to:
  /// **'输出预留 {reserved}（{percent}）'**
  String contextOutputTooltip(String reserved, String percent);

  /// No description provided for @contextCacheHit.
  ///
  /// In zh, this message translates to:
  /// **'缓存命中 {percent}'**
  String contextCacheHit(String percent);

  /// No description provided for @replayDescription.
  ///
  /// In zh, this message translates to:
  /// **'每次把会话最近几轮带进渠道上下文，最多 {max} 轮。'**
  String replayDescription(int max);

  /// No description provided for @turns.
  ///
  /// In zh, this message translates to:
  /// **'{count} 轮'**
  String turns(int count);

  /// No description provided for @deleteSkillConfirm.
  ///
  /// In zh, this message translates to:
  /// **'删除后无法恢复，确定删除「{name}」？'**
  String deleteSkillConfirm(String name);

  /// No description provided for @deleteAllArchivedConfirm.
  ///
  /// In zh, this message translates to:
  /// **'{count, plural, =1{删除后无法恢复，确定删除这个已归档会话吗？} other{删除后无法恢复，确定删除全部 {count} 个已归档会话吗？}}'**
  String deleteAllArchivedConfirm(int count);

  /// No description provided for @remoteSkillDir.
  ///
  /// In zh, this message translates to:
  /// **'远程技能目录：{path}'**
  String remoteSkillDir(String path);

  /// No description provided for @connected.
  ///
  /// In zh, this message translates to:
  /// **'{name} 已连接'**
  String connected(String name);

  /// No description provided for @health.
  ///
  /// In zh, this message translates to:
  /// **'{name} 连接正常（{ms}ms）'**
  String health(String name, int ms);

  /// No description provided for @healthError.
  ///
  /// In zh, this message translates to:
  /// **'{name}：{error}'**
  String healthError(String name, String error);

  /// No description provided for @testConnected.
  ///
  /// In zh, this message translates to:
  /// **'已连接    {latency}'**
  String testConnected(String latency);

  /// No description provided for @testFailed.
  ///
  /// In zh, this message translates to:
  /// **'连接失败：{error}'**
  String testFailed(String error);

  /// No description provided for @boardJustNow.
  ///
  /// In zh, this message translates to:
  /// **'刚刚'**
  String get boardJustNow;

  /// No description provided for @boardMinutesAgo.
  ///
  /// In zh, this message translates to:
  /// **'{count} 分钟前'**
  String boardMinutesAgo(int count);

  /// No description provided for @boardHoursAgo.
  ///
  /// In zh, this message translates to:
  /// **'{count} 小时前'**
  String boardHoursAgo(int count);

  /// No description provided for @boardDaysAgo.
  ///
  /// In zh, this message translates to:
  /// **'{count} 天前'**
  String boardDaysAgo(int count);

  /// No description provided for @boardMonthsAgo.
  ///
  /// In zh, this message translates to:
  /// **'{count} 个月前'**
  String boardMonthsAgo(int count);

  /// No description provided for @loadMore.
  ///
  /// In zh, this message translates to:
  /// **'加载更多（{count}）'**
  String loadMore(int count);

  /// No description provided for @followModel.
  ///
  /// In zh, this message translates to:
  /// **'跟随模型：{inherited}'**
  String followModel(String inherited);

  /// No description provided for @actionFailed.
  ///
  /// In zh, this message translates to:
  /// **'{action}失败，请重试'**
  String actionFailed(String action);

  /// No description provided for @actionFailedDetail.
  ///
  /// In zh, this message translates to:
  /// **'{action}失败：{error}'**
  String actionFailedDetail(String action, String error);

  /// No description provided for @familyNeedsModel.
  ///
  /// In zh, this message translates to:
  /// **'{kind}至少要配置一个模型'**
  String familyNeedsModel(String kind);

  /// No description provided for @modelNameDuplicate.
  ///
  /// In zh, this message translates to:
  /// **'模型名称「{name}」重复'**
  String modelNameDuplicate(String name);

  /// No description provided for @modelContextInvalid.
  ///
  /// In zh, this message translates to:
  /// **'模型「{name}」的总上下文必须大于最大输出，且均为正整数'**
  String modelContextInvalid(String name);

  /// No description provided for @modelRequestIdRequired.
  ///
  /// In zh, this message translates to:
  /// **'模型「{name}」的请求 ID 不能为空'**
  String modelRequestIdRequired(String name);

  /// No description provided for @requestIdDuplicate.
  ///
  /// In zh, this message translates to:
  /// **'请求 ID「{id}」重复'**
  String requestIdDuplicate(String id);

  /// No description provided for @modelMissingBase.
  ///
  /// In zh, this message translates to:
  /// **'请为模型「{name}」选择基础模型'**
  String modelMissingBase(String name);

  /// No description provided for @modelInvalidNumber.
  ///
  /// In zh, this message translates to:
  /// **'模型「{name}」的 {key} 必须为有效数字'**
  String modelInvalidNumber(String name, String key);

  /// No description provided for @modelDefaultEffortInvalid.
  ///
  /// In zh, this message translates to:
  /// **'模型「{name}」的默认思考模式不在暴露档位中'**
  String modelDefaultEffortInvalid(String name);

  /// No description provided for @providerToolExists.
  ///
  /// In zh, this message translates to:
  /// **'供应商工具「{name}」已存在'**
  String providerToolExists(String name);

  /// No description provided for @daemonUnsupported.
  ///
  /// In zh, this message translates to:
  /// **'当前 daemon 不支持 {method}'**
  String daemonUnsupported(String method);

  /// No description provided for @itemCount.
  ///
  /// In zh, this message translates to:
  /// **'{count} 条'**
  String itemCount(int count);

  /// No description provided for @itemsLeft.
  ///
  /// In zh, this message translates to:
  /// **'还剩 {count}'**
  String itemsLeft(int count);

  /// No description provided for @modelCount.
  ///
  /// In zh, this message translates to:
  /// **'{count} 个模型'**
  String modelCount(int count);

  /// No description provided for @attachmentUnreadable.
  ///
  /// In zh, this message translates to:
  /// **'无法读取附件 {name}'**
  String attachmentUnreadable(String name);

  /// No description provided for @attachmentTooLarge.
  ///
  /// In zh, this message translates to:
  /// **'附件 {name} 超过当前传输大小限制（2 MiB）'**
  String attachmentTooLarge(String name);

  /// No description provided for @remoteAttachmentNotUtf8.
  ///
  /// In zh, this message translates to:
  /// **'远程附件 {name} 不是 UTF-8 文本；请将文件放到 daemon 可访问的位置后引用'**
  String remoteAttachmentNotUtf8(String name);

  /// No description provided for @remoteFolderUnsupported.
  ///
  /// In zh, this message translates to:
  /// **'远程会话无法引用文件夹 {name}；请改为添加里面的文件'**
  String remoteFolderUnsupported(String name);

  /// No description provided for @attachmentTooLargeRemote.
  ///
  /// In zh, this message translates to:
  /// **'附件 {name} 超过 50 MB 上传限制'**
  String attachmentTooLargeRemote(String name);

  /// No description provided for @attachmentNotUploaded.
  ///
  /// In zh, this message translates to:
  /// **'附件 {name} 还没有上传到 daemon'**
  String attachmentNotUploaded(String name);

  /// No description provided for @remoteUploadUnsupported.
  ///
  /// In zh, this message translates to:
  /// **'当前 daemon 不支持远程附件上传'**
  String get remoteUploadUnsupported;

  /// No description provided for @uploadInProgress.
  ///
  /// In zh, this message translates to:
  /// **'附件还在上传中'**
  String get uploadInProgress;

  /// No description provided for @uploadFailedRetry.
  ///
  /// In zh, this message translates to:
  /// **'有附件上传失败，请重试或删除'**
  String get uploadFailedRetry;

  /// No description provided for @uploadCancelled.
  ///
  /// In zh, this message translates to:
  /// **'上传已取消'**
  String get uploadCancelled;

  /// No description provided for @uploadFailed.
  ///
  /// In zh, this message translates to:
  /// **'上传失败'**
  String get uploadFailed;

  /// No description provided for @uploadQueued.
  ///
  /// In zh, this message translates to:
  /// **'等待上传'**
  String get uploadQueued;

  /// No description provided for @uploadingProgress.
  ///
  /// In zh, this message translates to:
  /// **'上传中 {percent}%'**
  String uploadingProgress(int percent);

  /// No description provided for @uploadedToRemote.
  ///
  /// In zh, this message translates to:
  /// **'已上传到 {path}'**
  String uploadedToRemote(String path);

  /// No description provided for @messageTooLarge.
  ///
  /// In zh, this message translates to:
  /// **'消息与附件总量过大，请分批发送'**
  String get messageTooLarge;

  /// No description provided for @unknownImageFormat.
  ///
  /// In zh, this message translates to:
  /// **'无法识别图片格式'**
  String get unknownImageFormat;

  /// No description provided for @imageEncodeFailed.
  ///
  /// In zh, this message translates to:
  /// **'图片编码失败'**
  String get imageEncodeFailed;

  /// No description provided for @imageTooLarge.
  ///
  /// In zh, this message translates to:
  /// **'图片无法压缩到传输大小内'**
  String get imageTooLarge;

  /// No description provided for @runSkillFallback.
  ///
  /// In zh, this message translates to:
  /// **'运行「{skill}」技能'**
  String runSkillFallback(String skill);
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
