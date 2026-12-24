import 'dart:io';
import 'dart:math' as math;

import 'package:dwo_desktop/design/components/dwo_control.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_colors.dart';
import 'package:dwo_desktop/features/board/state/board_rules_state.dart';
import 'package:dwo_desktop/features/board/widget/board_rules.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final bright = math.max(la, lb);
  final dark = math.min(la, lb);
  return (bright + 0.05) / (dark + 0.05);
}

class _DelayedRules extends BoardRulesText {
  _DelayedRules(super.projectId);

  @override
  String build() => '';

  void emitLoaded(String text) => state = text;

  @override
  Future<bool> save(String text) async {
    state = text;
    return true;
  }
}

void main() {
  test('DwoColors meets WCAG AA contrast and interpolates shadows with t', () {
    expect(
      _contrastRatio(DwoColors.dark.accent, DwoColors.dark.onAccent),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      _contrastRatio(DwoColors.light.statusOk, DwoColors.light.surface),
      greaterThanOrEqualTo(4.5),
    );

    final lerped = DwoColors.light.lerp(DwoColors.dark, 0.25);
    final expectedBlur =
        DwoColors.light.floatingShadow.blurRadius * 0.75 +
        DwoColors.dark.floatingShadow.blurRadius * 0.25;
    expect(lerped.floatingShadow.blurRadius, closeTo(expectedBlur, 1e-6));
  });

  test('JsonFileStorage writes atomically and backs up corrupt JSON', () async {
    final dir = await Directory.systemTemp.createTemp('dwo_storage_wave1_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}dwo-desktop.json');
    await file.writeAsString('{corrupt json');

    final storage = await JsonFileStorage(file).load();
    expect(await storage.read('connections'), isNull);
    final backups = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.corrupt.'))
        .toList();
    expect(backups, hasLength(1));

    await storage.write('theme', 'dark');
    expect(await JsonFileStorage(file).read('theme'), 'dark');
    expect(
      File('${file.path}.tmp').existsSync(),
      isFalse,
      reason: 'temporary file must not remain after atomic write',
    );
  });

  testWidgets('DwoStepper commits edited value on focus loss', (tester) async {
    String? committed;
    final otherFocus = FocusNode();
    addTearDown(otherFocus.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: dwoMaterialTheme(Brightness.dark),
        home: Scaffold(
            body: Column(
              children: [
                DwoStepper(
                  value: '15',
                  onSubmitted: (value) => committed = value,
                ),
                TextField(focusNode: otherFocus),
              ],
            ),
          ),
      ),
    );

    await tester.enterText(find.byType(TextField).first, '18');
    otherFocus.requestFocus();
    await tester.pump();
    expect(committed, '18');
  });

  testWidgets('BoardRules populates when async rules load after mount', (
    tester,
  ) async {
    late _DelayedRules notifier;
    const project = ShellProject(id: 'proj-1', name: 'Demo', sections: []);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          boardRulesProvider(
            'proj-1',
          ).overrideWith(() => notifier = _DelayedRules('proj-1')),
        ],
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(body: BoardRules(project: project)),
        ),
      ),
    );

    expect(find.textContaining('Loaded AGENTS rule'), findsNothing);
    notifier.emitLoaded('# Loaded AGENTS rule');
    await tester.pump();
    expect(find.textContaining('Loaded AGENTS rule'), findsOneWidget);
  });
}
