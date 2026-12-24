// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String days(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days',
      one: '1 day',
    );
    return '$_temp0';
  }

  @override
  String splitConfirm(int count) {
    return '$count sessions will be split back into normal tabs. The current split ratio will not be preserved.';
  }

  @override
  String noMatches(String query) {
    return 'No results for “$query”';
  }

  @override
  String questionnaireProgress(int current, int total) {
    return 'Question $current/$total';
  }

  @override
  String get sessionPromptTag => 'Ask';

  @override
  String get sessionAnswerTag => 'Answer';

  @override
  String get pinLabel => 'Pin';

  @override
  String get unpinLabel => 'Unpin';

  @override
  String multipleChoice(String question) {
    return '$question (select all that apply)';
  }

  @override
  String pasteImageFailed(String error) {
    return 'Could not process the pasted image: $error';
  }

  @override
  String sessionCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sessions',
      one: '1 session',
    );
    return '$_temp0';
  }

  @override
  String enabledAccounts(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count accounts on',
      one: '1 account on',
    );
    return '$_temp0';
  }

  @override
  String contextTokens(String used, String size) {
    return 'Used $used tokens of $size';
  }

  @override
  String get contextNoSession => 'No active session';

  @override
  String contextHover(String percent) {
    return 'Context $percent';
  }

  @override
  String contextHoverRemaining(String percent, String remaining) {
    return 'Context $percent · $remaining to compaction';
  }

  @override
  String contextHoverReached(String percent) {
    return 'Context $percent · at compaction line';
  }

  @override
  String contextReserved(String tokens) {
    return 'Output reserve $tokens';
  }

  @override
  String contextUsedTooltip(String used, String percent) {
    return 'Used $used ($percent)';
  }

  @override
  String contextSoftTooltip(String from, String to) {
    return 'Auto compaction $from – $to';
  }

  @override
  String contextHardTooltip(String at, String percent) {
    return 'Compaction line $at ($percent)';
  }

  @override
  String contextOutputTooltip(String reserved, String percent) {
    return 'Reserved for output $reserved ($percent)';
  }

  @override
  String contextCacheHit(String percent) {
    return 'Cache $percent';
  }

  @override
  String replayDescription(int max) {
    return 'Includes the last few turns in the channel context, up to $max turns.';
  }

  @override
  String turns(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count turns',
      one: '1 turn',
    );
    return '$_temp0';
  }

  @override
  String deleteSkillConfirm(String name) {
    return 'This cannot be undone. Delete “$name”?';
  }

  @override
  String deleteAllArchivedConfirm(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          'This cannot be undone. Permanently delete all $count archived sessions?',
      one: 'This cannot be undone. Permanently delete the archived session?',
    );
    return '$_temp0';
  }

  @override
  String remoteSkillDir(String path) {
    return 'Remote skill directory: $path';
  }

  @override
  String connected(String name) {
    return '$name connected';
  }

  @override
  String health(String name, int ms) {
    return '$name is reachable (${ms}ms)';
  }

  @override
  String healthError(String name, String error) {
    return '$name: $error';
  }

  @override
  String testConnected(String latency) {
    return 'Connected    $latency';
  }

  @override
  String testFailed(String error) {
    return 'Connection failed: $error';
  }

  @override
  String get boardJustNow => 'Just now';

  @override
  String boardMinutesAgo(int count) {
    return '$count min ago';
  }

  @override
  String boardHoursAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count hours ago',
      one: '1 hour ago',
    );
    return '$_temp0';
  }

  @override
  String boardDaysAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count days ago',
      one: '1 day ago',
    );
    return '$_temp0';
  }

  @override
  String boardMonthsAgo(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count months ago',
      one: '1 month ago',
    );
    return '$_temp0';
  }

  @override
  String loadMore(int count) {
    return 'Load more ($count)';
  }

  @override
  String followModel(String inherited) {
    return 'Follow model: $inherited';
  }

  @override
  String actionFailed(String action) {
    return '$action failed. Try again.';
  }

  @override
  String actionFailedDetail(String action, String error) {
    return '$action failed: $error';
  }

  @override
  String familyNeedsModel(String kind) {
    return '$kind must contain at least one model';
  }

  @override
  String modelNameDuplicate(String name) {
    return 'Model name “$name” is duplicated';
  }

  @override
  String modelContextInvalid(String name) {
    return 'Context window for “$name” must be greater than max output, and both must be positive integers';
  }

  @override
  String modelRequestIdRequired(String name) {
    return 'Request ID for “$name” is required';
  }

  @override
  String requestIdDuplicate(String id) {
    return 'Request ID “$id” is duplicated';
  }

  @override
  String modelMissingBase(String name) {
    return 'Choose a base model for “$name”';
  }

  @override
  String modelInvalidNumber(String name, String key) {
    return '$key for “$name” must be a valid number';
  }

  @override
  String modelDefaultEffortInvalid(String name) {
    return 'The default thinking mode for “$name” is not exposed';
  }

  @override
  String providerToolExists(String name) {
    return 'Provider tool “$name” already exists';
  }

  @override
  String daemonUnsupported(String method) {
    return 'This daemon does not support $method';
  }

  @override
  String itemCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count items',
      one: '1 item',
    );
    return '$_temp0';
  }

  @override
  String itemsLeft(int count) {
    return '$count left';
  }

  @override
  String modelCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count models',
      one: '1 model',
    );
    return '$_temp0';
  }

  @override
  String attachmentUnreadable(String name) {
    return 'Could not read attachment $name';
  }

  @override
  String attachmentTooLarge(String name) {
    return 'Attachment $name exceeds the 2 MiB transfer limit';
  }

  @override
  String remoteAttachmentNotUtf8(String name) {
    return 'Remote attachment $name is not UTF-8 text; place it somewhere the daemon can access and reference it instead';
  }

  @override
  String remoteFolderUnsupported(String name) {
    return 'Remote sessions cannot reference folder $name; add the files inside it instead';
  }

  @override
  String attachmentTooLargeRemote(String name) {
    return 'Attachment $name exceeds the 50 MB upload limit';
  }

  @override
  String attachmentNotUploaded(String name) {
    return 'Attachment $name has not finished uploading to the daemon';
  }

  @override
  String get remoteUploadUnsupported =>
      'This daemon does not support remote attachment uploads';

  @override
  String get uploadInProgress => 'Attachments are still uploading';

  @override
  String get uploadFailedRetry =>
      'Some attachments failed to upload; retry or remove them';

  @override
  String get uploadCancelled => 'Upload cancelled';

  @override
  String get uploadFailed => 'Upload failed';

  @override
  String get uploadQueued => 'Waiting to upload';

  @override
  String uploadingProgress(int percent) {
    return 'Uploading $percent%';
  }

  @override
  String uploadedToRemote(String path) {
    return 'Uploaded to $path';
  }

  @override
  String get messageTooLarge =>
      'Message and attachments are too large. Send them in batches.';

  @override
  String get unknownImageFormat => 'Unrecognized image format';

  @override
  String get imageEncodeFailed => 'Could not encode the image';

  @override
  String get imageTooLarge => 'Could not compress the image enough';

  @override
  String runSkillFallback(String skill) {
    return 'Run “$skill” skill';
  }
}
