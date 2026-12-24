import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/settings/model/provider_draft_helpers.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  test('Settings and Onboarding share preset aliases and clean catalog model bindings', () {
    const family = ModelFamilyEntry(
      label: 'openai',
      name: 'OpenAI',
      modelCount: 1,
      models: [
        ModelEntry(
          label: 'GPT-5',
          requestId: 'gpt-5',
          context: '400000',
          maxOutput: '128000',
          image: true,
        ),
      ],
    );
    const officialPreset = ProviderPreset(
      id: 'openai',
      label: 'OpenAI',
      baseUrl: 'https://api.openai.com/v1',
      apiKeyEnv: 'OPENAI_API_KEY',
      hostedTools: ['web_search'],
      promptCacheKey: 'session',
      models: ['openai/gpt-5'],
      modelNames: {'GPT-5 Flagship': 'openai/gpt-5'},
    );
    const snapshot = SettingsSnapshot(
      modelFamilies: [family],
      providerPresets: {'openai': officialPreset},
    );

    // Preset modelNames alias is preserved in shared helper.
    final presetDrafts = draftsFromProviderPreset(snapshot, officialPreset);
    expect(presetDrafts, hasLength(1));
    expect(presetDrafts.single.name, 'GPT-5 Flagship');

    // Catalog model bindings keep minimal profile + modelId; server features live on the provider.
    final boundDraft = buildCatalogModelDraft(
      profile: 'openai/gpt-5',
      families: const [family],
      existing: const [],
    );
    expect(boundDraft, isNotNull);
    expect(boundDraft!.value['modelId'], 'gpt-5');
    expect(boundDraft.value['profile'], 'openai/gpt-5');
    expect(boundDraft.value.containsKey('hostedTools'), isFalse);
    expect(boundDraft.value.containsKey('capabilities'), isFalse);
  });

  testWidgets('Desktop global shortcuts open/close Spotlight and toggle sidebar', (
    tester,
  ) async {
    final container = ProviderContainer(overrides: managementGuiFixtures());
    addTearDown(container.dispose);

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            DwoL10n.delegate,
          ],
          supportedLocales: const [Locale('zh'), Locale('en')],
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Ctrl+K opens Spotlight palette
    expect(container.read(shellControllerProvider).searchOpen, isFalse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).searchOpen, isTrue);

    // ArrowDown moves selection, Escape dismisses Spotlight
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).searchOpen, isFalse);

    // Ctrl+B toggles sidebar collapse
    final before = container.read(shellControllerProvider).sidebarHidden;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).sidebarHidden, !before);
  });
}
