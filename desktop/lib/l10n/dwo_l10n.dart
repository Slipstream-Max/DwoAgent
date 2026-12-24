import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'gen/app_localizations.dart';
import 'gen/app_localizations_en.dart';
import 'gen/app_localizations_zh.dart';
import 'zh_to_en.dart';

export 'gen/app_localizations.dart' show AppLocalizations;

const dwoLocalizationDelegates = <LocalizationsDelegate<dynamic>>[
  AppLocalizations.delegate,
  DwoL10n.delegate,
  // Flutter 3.50 把这两个 delegate 标成 deprecated（建议从新的
  // material_ui / cupertino_ui 包导入）；项目暂时没直接依赖那两个包，
  // 先用旧入口，等 SDK 迁移完再换。
  // ignore: deprecated_member_use
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  // ignore: deprecated_member_use
  GlobalCupertinoLocalizations.delegate,
];

/// Supported UI languages (user-selected in Settings, not OS-driven).
enum DwoLanguage {
  zh,
  en;

  Locale get locale => Locale(name);

  static DwoLanguage fromCode(String? code) =>
      code == 'en' ? DwoLanguage.en : DwoLanguage.zh;
}

/// Typed localization facade combining official Flutter ARB templates
/// (`app_zh.arb` / `app_en.arb`, compiled by `flutter gen-l10n` into
/// [AppLocalizations]) for parameterized/pluralized copy with the static
/// [dwoL10nZhToEn] map (`zh_to_en.dart`) for plain `tr(...)` strings.
class DwoL10n {
  const DwoL10n(this.language);

  final DwoLanguage language;

  static const delegate = _DwoL10nDelegate();

  static final AppLocalizations _zhArb = AppLocalizationsZh();
  static final AppLocalizations _enArb = AppLocalizationsEn();

  /// Active language for non-widget layers (models, presenters, controllers).
  /// Updated by [LanguageController] rather than mutated during widget build.
  static DwoLanguage active = DwoLanguage.zh;

  static DwoL10n get current => DwoL10n(active);

  static String translate(String zh) => DwoL10n(active).t(zh);

  static DwoL10n of(BuildContext context) {
    final direct = Localizations.of<DwoL10n>(context, DwoL10n);
    if (direct != null) return direct;
    final arb = Localizations.of<AppLocalizations>(context, AppLocalizations);
    if (arb != null) return DwoL10n(DwoLanguage.fromCode(arb.localeName));
    return const DwoL10n(DwoLanguage.zh);
  }

  bool get isEnglish => language == DwoLanguage.en;

  AppLocalizations get _arb => isEnglish ? _enArb : _zhArb;

  String t(String zh) => isEnglish ? (dwoL10nZhToEn[zh] ?? zh) : zh;

  String days(int value) => _arb.days(value);

  String splitConfirm(int count) => _arb.splitConfirm(count);

  String noMatches(String query) => _arb.noMatches(query);

  String questionnaireProgress(int current, int total) =>
      _arb.questionnaireProgress(current, total);

  String sessionPromptTag() => _arb.sessionPromptTag;

  String sessionAnswerTag() => _arb.sessionAnswerTag;

  String pinAction(bool pinned) => pinned ? _arb.unpinLabel : _arb.pinLabel;

  String multipleChoice(String question) => _arb.multipleChoice(question);

  String pasteImageFailed(Object error) => _arb.pasteImageFailed('$error');

  String sessionCount(int count) => _arb.sessionCount(count);

  String enabledAccounts(int count) => _arb.enabledAccounts(count);

  String contextTokens(String used, String size) =>
      _arb.contextTokens(used, size);

  String contextNoSession() => _arb.contextNoSession;

  String contextHover(String percent) => _arb.contextHover(percent);

  String contextHoverRemaining(String percent, String remaining) =>
      _arb.contextHoverRemaining(percent, remaining);

  String contextHoverReached(String percent) =>
      _arb.contextHoverReached(percent);

  String contextReserved(String tokens) => _arb.contextReserved(tokens);

  String contextUsedTooltip(String used, String percent) =>
      _arb.contextUsedTooltip(used, percent);

  String contextSoftTooltip(String from, String to) =>
      _arb.contextSoftTooltip(from, to);

  String contextHardTooltip(String at, String percent) =>
      _arb.contextHardTooltip(at, percent);

  String contextOutputTooltip(String reserved, String percent) =>
      _arb.contextOutputTooltip(reserved, percent);

  String contextCacheHit(String percent) => _arb.contextCacheHit(percent);

  String replayDescription(int max) => _arb.replayDescription(max);

  String turns(int count) => _arb.turns(count);

  static final RegExp _han = RegExp(r'[\u4e00-\u9fff]');

  /// Display name for slash commands in the picker (inserted text stays ASCII).
  String slashCommandName(String name) {
    if (isEnglish) return name;
    return switch (name) {
      'compact' => '压缩',
      'resume' => '继续',
      'btw' => '临时提问',
      'fork' => '分叉',
      'status' => '状态',
      'cancel' => '取消',
      'file' => '文件',
      'session' => '会话',
      'skill' => '技能',
      _ when name.startsWith('skill ') => '技能 ${name.substring(6)}',
      _ => name,
    };
  }

  /// Display description for slash commands in the picker.
  String slashCommandDescription(String name, String description) {
    if (isEnglish) {
      return switch (name) {
        'status' => 'Show session ID, context usage and quota',
        _ => description,
      };
    }
    final builtin = switch (name) {
      'compact' => '压缩当前会话的上下文',
      'resume' => '空闲时继续当前会话',
      'btw' => '在旁边打开临时会话，可直接接上问题，关闭后不保留',
      'fork' => '把当前会话复制到新会话',
      'status' => '显示会话 ID、上下文余量和额度',
      'cancel' => '取消当前正在执行的一轮',
      _ => null,
    };
    if (builtin != null) return builtin;
    if (name.startsWith('skill ')) {
      if (_han.hasMatch(description)) return description;
      return _arb.runSkillFallback(name.substring(6));
    }
    return description;
  }

  String deleteSkillConfirm(String name) => _arb.deleteSkillConfirm(name);

  String deleteAllArchivedConfirm(int count) =>
      _arb.deleteAllArchivedConfirm(count);

  String remoteSkillDir(String path) => _arb.remoteSkillDir(path);

  String connected(String name) => _arb.connected(name);

  String health(String name, int ms) => _arb.health(name, ms);

  String healthError(String name, String error) =>
      _arb.healthError(name, error);

  String testConnected(String latency) => _arb.testConnected(latency);

  String testFailed(String error) => _arb.testFailed(error);

  String boardTimeLabel(Duration age) {
    if (age < const Duration(minutes: 1)) return _arb.boardJustNow;
    if (age < const Duration(hours: 1)) {
      return _arb.boardMinutesAgo(age.inMinutes);
    }
    if (age < const Duration(days: 1)) {
      return _arb.boardHoursAgo(age.inHours);
    }
    if (age < const Duration(days: 30)) {
      return _arb.boardDaysAgo(age.inDays);
    }
    return _arb.boardMonthsAgo(age.inDays ~/ 30);
  }

  String loadMore(int count) => _arb.loadMore(count);

  String followModel(String inherited) => _arb.followModel(inherited);

  String actionFailed(String action) => _arb.actionFailed(action);

  String actionFailedDetail(String action, Object error) =>
      _arb.actionFailedDetail(action, '$error');

  String familyNeedsModel(String kind) => _arb.familyNeedsModel(kind);

  String modelNameDuplicate(String name) => _arb.modelNameDuplicate(name);

  String modelContextInvalid(String name) => _arb.modelContextInvalid(name);

  String modelRequestIdRequired(String name) =>
      _arb.modelRequestIdRequired(name);

  String requestIdDuplicate(String id) => _arb.requestIdDuplicate(id);

  String modelMissingBase(String name) => _arb.modelMissingBase(name);

  String modelInvalidNumber(String name, String key) =>
      _arb.modelInvalidNumber(name, key);

  String modelDefaultEffortInvalid(String name) =>
      _arb.modelDefaultEffortInvalid(name);

  String providerToolExists(String name) => _arb.providerToolExists(name);

  String daemonUnsupported(String method) => _arb.daemonUnsupported(method);

  String itemCount(int count) => _arb.itemCount(count);

  String itemsLeft(int count) => _arb.itemsLeft(count);

  String modelCount(int count) => _arb.modelCount(count);

  String reasoningLabel(String id, {String? fallback}) => switch (id) {
    'auto' => isEnglish ? 'Auto' : '自动',
    'off' || 'nonthink' => isEnglish ? 'Off' : '关闭',
    '' => fallback ?? id,
    _ => effortName(id),
  };

  /// Protocol reasoning effort -> display title (`xhigh` -> `xHigh`, `low` -> `Low`).
  static String effortName(String id) {
    final value = id.trim();
    if (value.isEmpty) return id;
    if (value.toLowerCase() == 'xhigh') return 'xHigh';
    return value[0].toUpperCase() + value.substring(1);
  }

  String attachmentUnreadable(String name) => _arb.attachmentUnreadable(name);

  String attachmentTooLarge(String name) => _arb.attachmentTooLarge(name);

  String remoteAttachmentNotUtf8(String name) =>
      _arb.remoteAttachmentNotUtf8(name);

  String remoteFolderUnsupported(String name) =>
      _arb.remoteFolderUnsupported(name);

  String attachmentTooLargeRemote(String name) =>
      _arb.attachmentTooLargeRemote(name);

  String attachmentNotUploaded(String name) => _arb.attachmentNotUploaded(name);

  String get remoteUploadUnsupported => _arb.remoteUploadUnsupported;

  String get uploadInProgress => _arb.uploadInProgress;

  String get uploadFailedRetry => _arb.uploadFailedRetry;

  String get uploadCancelled => _arb.uploadCancelled;

  String get uploadFailed => _arb.uploadFailed;

  String get uploadQueued => _arb.uploadQueued;

  String uploadingProgress(double progress) =>
      _arb.uploadingProgress((progress.clamp(0, 1) * 100).round());

  String uploadedToRemote(String path) => _arb.uploadedToRemote(path);

  String get messageTooLarge => _arb.messageTooLarge;

  String get unknownImageFormat => _arb.unknownImageFormat;

  String get imageEncodeFailed => _arb.imageEncodeFailed;

  String get imageTooLarge => _arb.imageTooLarge;
}

extension DwoL10nContext on BuildContext {
  String tr(String zh) => DwoL10n.of(this).t(zh);
}

/// Translation entrypoint for non-widget layers.
String tr(String zh) => DwoL10n.translate(zh);

class _DwoL10nDelegate extends LocalizationsDelegate<DwoL10n> {
  const _DwoL10nDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'zh' || locale.languageCode == 'en';

  @override
  Future<DwoL10n> load(Locale locale) =>
      SynchronousFuture(DwoL10n(DwoLanguage.fromCode(locale.languageCode)));

  @override
  bool shouldReload(covariant LocalizationsDelegate<DwoL10n> old) => false;
}
