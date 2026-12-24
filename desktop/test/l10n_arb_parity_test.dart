import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:dwo_desktop/l10n/gen/app_localizations_en.dart';
import 'package:dwo_desktop/l10n/gen/app_localizations_zh.dart';
import 'package:dwo_desktop/l10n/zh_to_en.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('app_zh.arb and app_en.arb have 100% key parity', () {
    final zhMap = jsonDecode(
      File('lib/l10n/app_zh.arb').readAsStringSync(),
    ) as Map<String, Object?>;
    final enMap = jsonDecode(
      File('lib/l10n/app_en.arb').readAsStringSync(),
    ) as Map<String, Object?>;

    final zhKeys = zhMap.keys.where((k) => !k.startsWith('@')).toSet();
    final enKeys = enMap.keys.where((k) => !k.startsWith('@')).toSet();

    expect(
      zhKeys.difference(enKeys),
      isEmpty,
      reason: 'Keys present in app_zh.arb but missing from app_en.arb',
    );
    expect(
      enKeys.difference(zhKeys),
      isEmpty,
      reason: 'Keys present in app_en.arb but missing from app_zh.arb',
    );
    expect(
      zhKeys.where((k) => RegExp(r'^s_[0-9a-f]{8}$').hasMatch(k)),
      isEmpty,
      reason: 'Static hash keys belong in zh_to_en.dart, not ARB templates',
    );
    expect(zhKeys.length, greaterThan(50));
    expect(dwoL10nZhToEn.length, greaterThan(1200));
  });

  test('every literal tr() call in lib/ has an English translation', () {
    final trPattern = RegExp(
      r"(?:\.tr|\.t|DwoL10n\.translate)\(\s*'((?:[^'\\]|\\.)*)'\s*\)",
    );
    final missing = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.contains(
        '${Platform.pathSeparator}l10n${Platform.pathSeparator}',
      )) {
        continue;
      }
      final source = entity.readAsStringSync().replaceAll('\r\n', '\n');
      for (final match in trPattern.allMatches(source)) {
        final raw = match.group(1)!;
        // Skip interpolated Dart templates (e.g. '$verb失败').
        if (raw.contains(r'$')) continue;
        final text = raw
            .replaceAll(r"\'", "'")
            .replaceAll(r'\n', '\n')
            .replaceAll(r'\\', r'\');
        if (!dwoL10nZhToEn.containsKey(text)) {
          missing.add('${entity.path}: $text');
        }
      }
    }
    expect(
      missing,
      isEmpty,
      reason:
          'Missing English translations in zh_to_en.dart:\n${missing.join('\n')}',
    );
  });

  test('generated AppLocalizations handles ICU plurals and placeholders', () {
    final zh = AppLocalizationsZh();
    final en = AppLocalizationsEn();

    expect(zh.days(1), '1 天');
    expect(en.days(1), '1 day');
    expect(en.days(3), '3 days');
    expect(en.sessionCount(1), '1 session');
    expect(en.sessionCount(5), '5 sessions');
    expect(en.deleteAllArchivedConfirm(1), contains('the archived session'));
    expect(en.deleteAllArchivedConfirm(4), contains('all 4 archived sessions'));
    expect(
      const DwoL10n(DwoLanguage.en).t('扫描主机配对二维码'),
      'Scan host pairing QR code',
    );
    expect(const DwoL10n(DwoLanguage.en).t('确认解绑账号'), 'Confirm unbind account');
  });
}
