import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/components/dwo_brand_mark.dart';
import 'package:dwo_desktop/design/components/dwo_model_menu_list.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/features/onboarding/page/onboarding_page.dart';
import 'package:dwo_desktop/features/onboarding/state/onboarding_controller.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/language_controller.dart';
import 'package:dwo_desktop/features/settings/state/management_state.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';

class _DiscoverableSettingsController extends FixtureSettingsController {
  _DiscoverableSettingsController({
    required super.fixture,
    this.discoverResult,
  });

  final Map<String, Object?>? discoverResult;
  final List<Map<String, Object?>> discoverCalls = [];

  @override
  Future<Map<String, Object?>> discoverProviderModels({
    String? provider,
    String? baseUrl,
    String? apiKey,
    String? apiKeyEnv,
    Map<String, String>? headers,
  }) async {
    discoverCalls.add({
      'provider': provider,
      'baseUrl': baseUrl,
      'apiKey': apiKey,
      'apiKeyEnv': apiKeyEnv,
    });
    return discoverResult ??
        {
          'endpoint': '${baseUrl ?? ''}/models',
          'officialBuiltinProvider': false,
          'filteredOutCount': 0,
          'models': const <Object?>[],
        };
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  setUp(resetManagementCommandCalls);

  Future<void> pumpOnboarding(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = DwoMetrics.shellSize;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...managementGuiFixtureOverrides],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const OnboardingPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openProviderStep(WidgetTester tester) async {
    await tester.tap(find.text('开始配置'));
    await tester.pumpAndSettle();
  }

  testWidgets('第一步按原厂/聚合站/本地分组展示，内置有模型的预置弹窗仅展示 URL 与 API Key', (
    tester,
  ) async {
    await pumpOnboarding(tester);
    await openProviderStep(tester);

    expect(find.text('配置模型提供商'), findsOneWidget);
    expect(find.text('原厂'), findsOneWidget);
    // 顶部右侧常驻「新建提供商」，下方为 3 列原厂网格，无行间展开。
    final customCard = find.byKey(
      const ValueKey('onboarding-custom-provider-card'),
    );
    final deepseekCard = find.byKey(const ValueKey('onboarding-preset-deepseek'));
    expect(customCard, findsOneWidget);
    expect(deepseekCard, findsOneWidget);
    expect(find.text('Base URL'), findsNothing);
    expect(find.text('API Key'), findsNothing);

    // 点击 DeepSeek 弹出配置弹窗：已有内置模型，仅展示 Base URL / API Key 与「测试并保存」。
    await tester.tap(deepseekCard);
    await tester.pumpAndSettle();
    String inputText(Key key) => tester
        .widget<TextField>(
          find.descendant(of: find.byKey(key), matching: find.byType(TextField)),
        )
        .controller!
        .text;

    expect(
      inputText(const ValueKey('onboarding-base-url-deepseek')),
      'https://api.deepseek.com',
    );
    expect(find.text('API Key'), findsOneWidget);
    expect(find.text('模型'), findsNothing);
    expect(find.byKey(const ValueKey('onboarding-preset-discover')), findsNothing);
    expect(find.byKey(const ValueKey('onboarding-preset-save')), findsOneWidget);
    expect(find.text('测试并保存'), findsOneWidget);
  });

  testWidgets('预置弹窗里没填 Key 不给保存进入下一步', (tester) async {
    await pumpOnboarding(tester);
    await openProviderStep(tester);

    // deepseek 在 fixture 里已经配过，点选没配过的 openai 卡片弹出配置窗。
    await tester.tap(find.byKey(const ValueKey('onboarding-preset-openai')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('onboarding-preset-save')));
    await tester.pumpAndSettle();

    expect(find.text('请填写 API Key'), findsOneWidget);
    expect(find.text('连接消息频道'), findsNothing);
  });

  testWidgets('预置弹窗填好 Key 测试并保存后关闭弹窗留在第一步，外置默认模型可选，点下一步进频道步', (
    tester,
  ) async {
    await pumpOnboarding(tester);
    await openProviderStep(tester);

    await tester.tap(find.byKey(const ValueKey('onboarding-preset-deepseek')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('onboarding-api-key-deepseek')),
      'sk-onboarding',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('onboarding-preset-save')));
    await tester.pumpAndSettle();

    // 保存后关闭弹窗，留在第一步，外置默认模型选择器与「下一步」可见，且左右与卡片网格严格对齐。
    expect(find.text('配置模型提供商'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('onboarding-outer-default-model')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('onboarding-next-step')), findsOneWidget);
    final vendorTitleRect = tester.getRect(find.text('原厂'));
    final customBtnRect = tester.getRect(
      find.byKey(const ValueKey('onboarding-custom-provider-card')),
    );
    final defaultLabelRect = tester.getRect(find.text('默认模型'));
    final step1NextRect = tester.getRect(
      find.byKey(const ValueKey('onboarding-next-step')),
    );
    expect(defaultLabelRect.left, closeTo(vendorTitleRect.left, 1.5));
    expect(step1NextRect.right, closeTo(customBtnRect.right, 1.5));

    final upsert = managementCommandCalls
        .where((call) => call.method == 'provider.add' || call.method == 'provider.set')
        .single;
    expect(upsert.params['id'], 'deepseek');
    expect(upsert.params['default'], 'deepseek/deepseek-v4-pro');
    final spec = upsert.params;
    expect(spec['apiKey'], 'sk-onboarding');
    expect(spec.containsKey('apiKeyEnv'), isFalse);

    // 点击「下一步」进入频道步（3 列网格），底部操作栏位置与第一步完全对齐。
    await tester.tap(find.byKey(const ValueKey('onboarding-next-step')));
    await tester.pumpAndSettle();
    expect(find.text('连接消息频道'), findsOneWidget);
    final step2CompleteRect = tester.getRect(
      find.byKey(const ValueKey('onboarding-complete')),
    );
    expect(step2CompleteRect.top, closeTo(step1NextRect.top, 1.5));
    expect(step2CompleteRect.right, closeTo(step1NextRect.right, 1.5));

    for (final (id, label) in const [
      ('weixin', '微信'),
      ('qq', 'QQ'),
      ('feishu', '飞书'),
      ('telegram', 'Telegram'),
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
      expect(
        find.byKey(ValueKey('channel-row-$id')),
        findsOneWidget,
        reason: id,
      );
    }
    // 第二页为 3 列网格：前 3 个频道在同一行。
    final wxRect = tester.getRect(find.byKey(const ValueKey('channel-row-weixin')));
    final qqRect = tester.getRect(find.byKey(const ValueKey('channel-row-qq')));
    final fsRect = tester.getRect(find.byKey(const ValueKey('channel-row-feishu')));
    expect(wxRect.top, closeTo(qqRect.top, 1));
    expect(qqRect.top, closeTo(fsRect.top, 1));
    expect(wxRect.left, lessThan(qqRect.left));
    expect(qqRect.left, lessThan(fsRect.left));

    expect(find.text('跳过'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
  });

  testWidgets('API Key 输入框自动识别环境变量与明文密钥', (tester) async {
    expect(OnboardingController.isEnvVarInput('DEEPSEEK_API_KEY'), isTrue);
    expect(OnboardingController.isEnvVarInput('MY_CUSTOM_TOKEN'), isTrue);
    expect(OnboardingController.isEnvVarInput('sk-1234567890'), isFalse);
    expect(OnboardingController.isEnvVarInput('AIzaSyD12345'), isFalse);
    expect(OnboardingController.isEnvVarInput('xai-abcdef'), isFalse);
    expect(OnboardingController.isEnvVarInput('ABCDEF123456'), isFalse);

    await pumpOnboarding(tester);
    await openProviderStep(tester);

    await tester.tap(find.byKey(const ValueKey('onboarding-preset-openai')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('onboarding-api-key-openai')),
      'OPENAI_API_KEY',
    );
    await tester.pumpAndSettle();
    // 静默自动识别为环境变量（不显示「环境变量」徽章，输入框自动明文显示）。
    expect(find.text('环境变量'), findsNothing);
    expect(
      tester
          .widget<TextField>(
            find.descendant(
              of: find.byKey(const ValueKey('onboarding-api-key-openai')),
              matching: find.byType(TextField),
            ),
          )
          .obscureText,
      isFalse,
    );

    await tester.tap(find.byKey(const ValueKey('onboarding-preset-save')));
    await tester.pumpAndSettle();
    expect(find.text('配置模型提供商'), findsOneWidget);
    final upsert = managementCommandCalls
        .where((call) => call.method == 'provider.add' || call.method == 'provider.set')
        .single;
    final spec = upsert.params;
    expect(spec['apiKeyEnv'], 'OPENAI_API_KEY');
    expect(spec.containsKey('apiKey'), isFalse);
  });

  testWidgets('点击首位新建提供商卡片弹出自定义 popup，支持免 Key、模型库搜索与自定义模型', (
    tester,
  ) async {
    await pumpOnboarding(tester);
    await openProviderStep(tester);

    // 点击第 1 格「新建提供商」打开弹窗。
    await tester.tap(
      find.byKey(const ValueKey('onboarding-custom-provider-card')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('onboarding-custom-name')), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-custom-base-url')), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-custom-save')), findsOneWidget);

    // 没填名称先校验拦截。
    expect(find.byKey(const ValueKey('onboarding-discover-models')), findsOneWidget);
    expect(
      OnboardingController.normalizeBaseUrl('https://api.example.com'),
      'https://api.example.com/v1',
    );
    expect(
      OnboardingController.normalizeBaseUrl('https://openrouter.ai/api'),
      'https://openrouter.ai/api/v1',
    );
    expect(
      OnboardingController.normalizeBaseUrl(
        'https://api.example.com/v1/chat/completions',
      ),
      'https://api.example.com/v1',
    );
    expect(
      OnboardingController.normalizeBaseUrl('https://open.bigmodel.cn/api/v1/'),
      'https://open.bigmodel.cn/api/v1',
    );

    await tester.tap(find.byKey(const ValueKey('onboarding-custom-save')));
    await tester.pumpAndSettle();
    expect(find.text('请填写供应商名称'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('onboarding-custom-name')),
      'Ollama',
    );
    await tester.enterText(
      find.byKey(const ValueKey('onboarding-custom-base-url')),
      'http://127.0.0.1:11434',
    );
    await tester.pumpAndSettle();
    // 裸地址静默自动补全 /v1，不在界面显示「自动 /v1」徽章。
    expect(find.text('自动 /v1'), findsNothing);

    // 没加模型时拦截。
    await tester.tap(find.byKey(const ValueKey('onboarding-custom-save')));
    await tester.pumpAndSettle();
    expect(find.text('请至少添加一个模型'), findsOneWidget);

    // 添加一条完全自定义模型（支持带 / 的网关 modelId，且上下文已有默认值）。
    await tester.tap(find.byKey(const ValueKey('onboarding-add-model-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义模型').last);
    await tester.pumpAndSettle();

    // 默认模型已移至第一步外侧，弹窗内不再展示默认模型行。
    expect(find.byKey(const ValueKey('onboarding-default-model')), findsNothing);
    expect(
      find.byKey(const ValueKey('onboarding-auto-default-model')),
      findsNothing,
    );

    final nameField = find.widgetWithText(TextField, '例如 my-model');
    final idField = find.widgetWithText(TextField, '例如 my-model-v1');
    await tester.enterText(nameField, 'Local Qwen');
    await tester.enterText(idField, 'qwen/local-32b');
    await tester.pumpAndSettle();

    // 再从模型库追加一条。
    await tester.ensureVisible(
      find.byKey(const ValueKey('onboarding-add-model-button')),
    );
    await tester.tap(find.byKey(const ValueKey('onboarding-add-model-button')));
    await tester.pumpAndSettle();
    final catalogModel = find.descendant(
      of: find.byType(DwoModelMenuList).last,
      matching: find.text('DeepSeek V4 Pro'),
    );
    await tester.scrollUntilVisible(
      catalogModel,
      96,
      scrollable: find.descendant(
        of: find.byType(DwoModelMenuList).last,
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(catalogModel);
    await tester.pumpAndSettle();

    // API Key 留空（本地服务免鉴权）直接点「保存」关闭弹窗并留在第一步。
    await tester.tap(find.byKey(const ValueKey('onboarding-custom-save')));
    await tester.pumpAndSettle();

    expect(find.text('配置模型提供商'), findsOneWidget);
    final familyCall = managementCommandCalls
        .where((call) => call.method == 'model.family.add' || call.method == 'model.family.set')
        .single;
    expect(familyCall.params['family'], 'Ollama');
    final familySpec = familyCall.params['spec'] as Map<String, Object?>;
    expect(
      (familySpec['models'] as Map<String, Object?>).containsKey('qwen/local-32b'),
      isTrue,
    );

    final providerCall = managementCommandCalls
        .where((call) => call.method == 'provider.add' || call.method == 'provider.set')
        .single;
    expect(providerCall.params['id'], 'Ollama');
    expect(providerCall.params['default'], 'Ollama/qwen/local-32b');
    final providerSpec = providerCall.params;
    expect(providerSpec['baseUrl'], 'http://127.0.0.1:11434/v1');
    expect(providerSpec.containsKey('apiKey'), isFalse);
  });

  test('没有任何提供商时 OnboardingStatus 自动返回需要引导', () async {
    final connection = DaemonConnection(
      profile: const ConnectionProfile(
        id: 'remote-test',
        name: 'Remote',
        address: 'ws://127.0.0.1:9',
        kind: ConnectionKind.remote,
      ),
      rpc: DwoRpcClient(
        DwoConnection.fromMessages(
          const Stream.empty(),
          (_) async {},
          () async {},
        ),
      ),
      capabilities: const DwoCapabilities(
        protocolVersion: 4,
        requestIds: true,
        structuredErrors: true,
        eventCursor: true,
        methods: ['provider.add', 'provider.set'],
        methodSpecs: [],
        events: [],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        daemonConnectionProvider.overrideWithValue(connection),
        settingsControllerProvider.overrideWith(
          () => FixtureSettingsController(
            fixture: managementSettingsFixture.copyWith(providers: const []),
          ),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await connection.close();
    });

    final required = await container.read(onboardingStatusProvider.future);
    expect(required, isTrue);
    expect(container.read(onboardingVisibleProvider), isTrue);

    container.read(onboardingStatusProvider.notifier).markDone();
    expect(container.read(onboardingVisibleProvider), isFalse);
  });

  testWidgets('logo flies from the welcome center to the top center', (
    tester,
  ) async {
    await pumpOnboarding(tester);
    final mark = find.byType(DwoBrandMark);
    expect(tester.getRect(mark).width, moreOrLessEquals(80, epsilon: 0.5));

    await tester.tap(find.text('开始配置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    final mid = tester.getRect(mark).width;
    expect(mid, greaterThan(42));
    expect(mid, lessThan(80));

    await tester.pumpAndSettle();
    expect(tester.getRect(mark).width, moreOrLessEquals(42, epsilon: 0.5));
    expect(find.text('配置模型提供商'), findsOneWidget);
  });

  testWidgets('logo keeps its state for the whole flight', (tester) async {
    await pumpOnboarding(tester);
    final mark = find.byType(DwoBrandMark);
    final state = tester.state(mark);

    await tester.tap(find.text('开始配置'));
    for (var frame = 0; frame < 36; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        identical(tester.state(find.byType(DwoBrandMark)), state),
        isTrue,
        reason: 'logo state was recreated at frame $frame',
      );
    }
    await tester.pumpAndSettle();
    expect(
      identical(tester.state(find.byType(DwoBrandMark)), state),
      isTrue,
      reason: 'logo state was recreated when the welcome layer retired',
    );
  });

  testWidgets('多渠道品牌聚合在单卡片下，切换渠道保留已填 Key 并提交对应渠道预设', (
    tester,
  ) async {
    final presets = <String, ProviderPreset>{
      ...managementSettingsFixture.providerPresets,
      'zhipu': const ProviderPreset(
        id: 'zhipu',
        label: '智谱',
        baseUrl: 'https://open.bigmodel.cn/api/v1',
        apiKeyEnv: 'ZHIPU_API_KEY',
        models: ['deepseek/deepseek-v4-pro'],
      ),
      'zhipu-coding': const ProviderPreset(
        id: 'zhipu-coding',
        label: '智谱 Coding',
        baseUrl: 'https://open.bigmodel.cn/api/coding/v1',
        apiKeyEnv: 'ZHIPU_API_KEY',
        models: ['deepseek/deepseek-v4-pro'],
      ),
      'zhipu-intl': const ProviderPreset(
        id: 'zhipu-intl',
        label: '智谱国际',
        baseUrl: 'https://api.z.ai/api/v1',
        apiKeyEnv: 'ZAI_API_KEY',
        models: ['deepseek/deepseek-v4-pro'],
      ),
      'tencent': const ProviderPreset(
        id: 'tencent',
        label: '腾讯 TokenHub',
        baseUrl: 'https://tokenhub.tencentmaas.com/v1',
        apiKeyEnv: 'TENCENT_API_KEY',
        models: ['deepseek/deepseek-v4-pro'],
      ),
      'tencent-intl': const ProviderPreset(
        id: 'tencent-intl',
        label: '腾讯 TokenHub 国际',
        baseUrl: 'https://tokenhub-intl.tencentmaas.com/v1',
        apiKeyEnv: 'TENCENT_API_KEY',
        models: ['deepseek/deepseek-v4-pro'],
      ),
      'tencent-cloud': const ProviderPreset(
        id: 'tencent-cloud',
        label: '腾讯云',
        baseUrl: 'https://api.hunyuan.cloud.tencent.com/v1',
        apiKeyEnv: 'TENCENT_API_KEY',
        models: ['deepseek/deepseek-v4-pro'],
      ),
    };
    final fixture = managementSettingsFixture.copyWith(
      providerPresets: presets,
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 960);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: managementGuiFixtures(
          settings: () => FixtureSettingsController(fixture: fixture),
        ),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const OnboardingPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openProviderStep(tester);

    // 智谱 3 个渠道聚合成 1 张卡片；腾讯 3 个渠道聚合成 1 张卡片。
    expect(find.byKey(const ValueKey('onboarding-preset-zhipu')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('onboarding-preset-zhipu-coding')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('onboarding-preset-tencent')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('onboarding-preset-zhipu')));
    await tester.pumpAndSettle();
    expect(find.text('渠道'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('onboarding-channel-zhipu')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('onboarding-channel-zhipu-coding')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('onboarding-channel-zhipu-intl')),
      findsOneWidget,
    );

    // 先填 Key，再切到 Coding 渠道：Key 应保留，且 Base URL 立即切换展示。
    expect(
      tester
          .widget<TextField>(
            find.descendant(
              of: find.byKey(const ValueKey('onboarding-base-url-zhipu')),
              matching: find.byType(TextField),
            ),
          )
          .controller
          ?.text,
      'https://open.bigmodel.cn/api/v1',
    );
    await tester.enterText(
      find.byKey(const ValueKey('onboarding-api-key-zhipu')),
      'zp-test-key',
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('onboarding-channel-zhipu-coding')),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.descendant(
              of: find.byKey(const ValueKey('onboarding-base-url-zhipu-coding')),
              matching: find.byType(TextField),
            ),
          )
          .controller
          ?.text,
      'https://open.bigmodel.cn/api/coding/v1',
    );

    await tester.tap(find.byKey(const ValueKey('onboarding-preset-save')));
    await tester.pumpAndSettle();
    expect(find.text('配置模型提供商'), findsOneWidget);
    final upsert = managementCommandCalls
        .where((call) => call.method == 'provider.add' || call.method == 'provider.set')
        .single;
    expect(upsert.params['id'], 'zhipu-coding');
    final spec = upsert.params;
    expect(spec['baseUrl'], 'https://open.bigmodel.cn/api/coding/v1');
    expect(spec['apiKey'], 'zp-test-key');
  });

  testWidgets('聚合平台预置仅提供一键配置（无手动添加模型）；Ollama 支持免 Key 自动获取并保存', (
    tester,
  ) async {
    final presets = <String, ProviderPreset>{
      ...managementSettingsFixture.providerPresets,
      'runjian-tokenhub': const ProviderPreset(
        id: 'runjian-tokenhub',
        label: '润建 TokenHub',
        baseUrl: 'https://cijingtech.com/v1',
        apiKeyEnv: 'RUNJIAN_API_KEY',
        models: [],
      ),
      'minimax': const ProviderPreset(
        id: 'minimax',
        label: 'MiniMax',
        baseUrl: 'https://api.minimaxi.com/v1',
        apiKeyEnv: 'MINIMAX_API_KEY',
        models: [],
      ),
      'stepfun': const ProviderPreset(
        id: 'stepfun',
        label: '阶跃星辰',
        baseUrl: 'https://api.stepfun.com/v1',
        apiKeyEnv: 'STEPFUN_API_KEY',
        models: [],
      ),
      'ollama': const ProviderPreset(
        id: 'ollama',
        label: 'Ollama',
        baseUrl: 'http://127.0.0.1:11434/v1',
        apiKeyEnv: '',
        models: [],
      ),
    };
    final fixture = managementSettingsFixture.copyWith(
      providerPresets: presets,
    );
    final controller = _DiscoverableSettingsController(
      fixture: fixture,
      discoverResult: {
        'endpoint': 'https://cijingtech.com/v1/models',
        'officialBuiltinProvider': false,
        'filteredOutCount': 0,
        'models': [
          {
            'id': 'deepseek-v4-pro',
            'displayName': 'DeepSeek V4 Pro',
            'matchKind': 'exact',
            'matchedProfile': 'deepseek/deepseek-v4-pro',
            'upstream': <String, Object?>{},
            'suggestedEntry': {
              'modelId': 'deepseek-v4-pro',
              'profile': 'deepseek/deepseek-v4-pro',
              'hostedTools': <String>[],
            },
          },
        ],
      },
    );

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 960);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...managementGuiFixtures(settings: () => controller),
          managementSupportsProvider(
            'provider.add.autofill',
          ).overrideWithValue(true),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const OnboardingPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openProviderStep(tester);

    // 选润建 TokenHub（聚合站分组）：仅展示一键配置，不展示手动「添加模型」。
    expect(find.text('原厂'), findsOneWidget);
    expect(find.text('聚合站'), findsOneWidget);
    expect(find.text('本地'), findsOneWidget);
    final runjianCard = find.byKey(
      const ValueKey('onboarding-preset-runjian-tokenhub'),
    );
    await tester.ensureVisible(runjianCard);
    await tester.tap(runjianCard);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('onboarding-preset-discover')), findsOneWidget);
    expect(find.text('添加模型'), findsNothing);

    final keyField = find.byKey(
      const ValueKey('onboarding-api-key-runjian-tokenhub'),
    );
    await tester.enterText(keyField, 'sk-runjian-demo');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(controller.discoverCalls, hasLength(1));
    expect(controller.discoverCalls.single['provider'], 'runjian-tokenhub');
    expect(
      controller.discoverCalls.single['baseUrl'],
      'https://cijingtech.com/v1',
    );
    expect(controller.discoverCalls.single['apiKey'], 'sk-runjian-demo');

    // 回车后自动导入全部探测到的模型并展示筛选入口。
    expect(find.text('模型 (1)'), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-preset-filter')), findsOneWidget);

    // 取消润建弹窗，再点 Ollama 卡片：免 Key 直接点「获取并保存」自动探测并保存。
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    final ollamaCard = find.byKey(const ValueKey('onboarding-preset-ollama'));
    await tester.ensureVisible(ollamaCard);
    await tester.tap(ollamaCard);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.descendant(
              of: find.byKey(const ValueKey('onboarding-base-url-ollama')),
              matching: find.byType(TextField),
            ),
          )
          .controller
          ?.text,
      'http://127.0.0.1:11434/v1',
    );
    expect(find.text('添加模型'), findsNothing);
    expect(find.text('获取并保存'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('onboarding-preset-save')));
    await tester.pumpAndSettle();
    expect(find.text('配置模型提供商'), findsOneWidget);
    final upsert = managementCommandCalls
        .where((call) => call.method == 'provider.add' || call.method == 'provider.set')
        .single;
    expect(upsert.params['id'], 'ollama');
    final spec = upsert.params;
    expect(spec['baseUrl'], 'http://127.0.0.1:11434/v1');
    expect(spec.containsKey('apiKey'), isFalse);
  });

  testWidgets('全新空配置下内置预置通过 catalogRefs 正常测试并保存，自定义弹窗能搜索全量 catalogModels', (
    tester,
  ) async {
    final emptyProfileFixture = SettingsSnapshot(
      providers: const [],
      modelFamilies: const [],
      customFamilies: const [],
      defaultModel: '',
      defaultReasoning: '',
      catalogRefs: const {
        'deepseek/deepseek-v4-pro': ModelEntry(
          label: 'DeepSeek V4 Pro',
          requestId: 'deepseek-v4-pro',
          context: '1050000 tokens',
          maxOutput: '384000 tokens',
          contextShort: '1.05M',
          profile: 'deepseek/deepseek-v4-pro',
        ),
      },
      catalogModels: const [
        {
          'id': 'deepseek/deepseek-v4-pro',
          'name': 'DeepSeek V4 Pro',
          'provider': 'deepseek',
          'contextWindowTokens': 1050000,
          'maxOutputTokens': 384000,
        },
        {
          'id': 'anthropic/claude-sonnet-5-5',
          'name': 'Claude Sonnet 5.5',
          'provider': 'anthropic',
          'contextWindowTokens': 1000000,
          'maxOutputTokens': 64000,
        },
      ],
      providerPresets: const {
        'deepseek': ProviderPreset(
          id: 'deepseek',
          label: 'DeepSeek',
          baseUrl: 'https://api.deepseek.com',
          apiKeyEnv: 'DEEPSEEK_API_KEY',
          models: ['deepseek/deepseek-v4-pro'],
          modelNames: {'DeepSeek V4 Pro': 'deepseek/deepseek-v4-pro'},
        ),
      },
    );
    final controller = _DiscoverableSettingsController(
      fixture: emptyProfileFixture,
      discoverResult: {
        'endpoint': 'https://api.deepseek.com/models',
        'filteredOutCount': 0,
        'models': const <Object?>[],
      },
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 960);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...managementGuiFixtures(settings: () => controller),
          managementSupportsProvider(
            'provider.add.autofill',
          ).overrideWithValue(true),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const OnboardingPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openProviderStep(tester);

    // 0. 尚未配置任何提供商时，底栏「默认模型（未配置）」与禁用的「下一步」仍然常驻。
    expect(find.text('默认模型'), findsOneWidget);
    expect(find.text('未配置'), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-next-step')), findsOneWidget);

    // 1. 全新空配置下配置 DeepSeek，先探测连通性再保存，不再报「选择基础模型」。
    await tester.tap(find.byKey(const ValueKey('onboarding-preset-deepseek')));
    await tester.pumpAndSettle();
    final keyFieldWidget = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const ValueKey('onboarding-api-key-deepseek')),
        matching: find.byType(TextField),
      ),
    );
    expect(keyFieldWidget.decoration?.hintStyle?.letterSpacing, 0);
    await tester.enterText(
      find.byKey(const ValueKey('onboarding-api-key-deepseek')),
      'sk-fresh-key',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('onboarding-preset-save')));
    await tester.pumpAndSettle();

    expect(controller.discoverCalls, hasLength(1));
    expect(find.textContaining('选择基础模型'), findsNothing);
    expect(find.text('配置模型提供商'), findsOneWidget);
    final dsCall = managementCommandCalls
        .where((c) => c.method == 'provider.add' || c.method == 'provider.set')
        .single;
    expect(dsCall.params['id'], 'deepseek');

    // 2. 自定义提供商「添加模型」即使 modelFamilies 为空，也能搜到全量 catalogModels。
    await tester.tap(
      find.byKey(const ValueKey('onboarding-custom-provider-card')),
    );
    await tester.pumpAndSettle();
    expect(find.text('自动配置'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('onboarding-add-model-button')));
    await tester.pumpAndSettle();
    expect(find.text('Claude Sonnet 5.5'), findsOneWidget);
  });

  testWidgets('第一步支持在卡片区域和两侧空白区域鼠标滚轮滚动提供商列表', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = DwoMetrics.shellSize;
    addTearDown(tester.view.reset);

    // 构造 15 家原厂 + 3 家聚合站 + 2 家本地预设，使内容高度超出 bodyHeight（384px）。
    final manyPresets = <String, ProviderPreset>{
      for (var i = 0; i < 15; i++)
        'vendor-$i': ProviderPreset(
          id: 'vendor-$i',
          label: 'Vendor $i',
          baseUrl: 'https://v$i.example.com/v1',
          models: ['openai/gpt-5.4'],
          apiKeyEnv: 'VENDOR_${i}_KEY',
        ),
      'openrouter': const ProviderPreset(
        id: 'openrouter',
        label: 'OpenRouter',
        baseUrl: 'https://openrouter.ai/api/v1',
        models: [],
        apiKeyEnv: 'OPENROUTER_API_KEY',
      ),
      'ollama': const ProviderPreset(
        id: 'ollama',
        label: 'Ollama',
        baseUrl: 'http://127.0.0.1:11434/v1',
        models: [],
      ),
    };
    final scrollFixture = SettingsSnapshot(
      providers: const [],
      modelFamilies: const [],
      providerPresets: manyPresets,
      defaultModel: '',
      defaultReasoning: '',
      titleGenerationEnabled: true,
      titleModel: '',
      titleReasoning: '',
      inputPredictionEnabled: true,
      inputPredictionModel: '',
      inputPredictionReasoning: '',
      compressRatio: 0.72,
      backgroundCompaction: true,
      policyMode: SettingsPolicyMode.confirm,
      autostartEnabled: false,
      powerPolicySupported: false,
      powerPolicyEnabled: false,
      wsEnabled: false,
      wsMode: WebsocketMode.local,
      wsPort: 7878,
      systemPrompt: '',
      systemRules: '',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: managementGuiFixtures(
          settings: () => FixtureSettingsController(fixture: scrollFixture),
        ),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const OnboardingPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openProviderStep(tester);

    final scrollFinder = find.byKey(const ValueKey('onboarding-step-scroll'));
    expect(scrollFinder, findsOneWidget);
    final scrollView = tester.widget<SingleChildScrollView>(scrollFinder);
    final controller = scrollView.controller!;
    expect(controller.hasClients, isTrue);
    expect(controller.position.maxScrollExtent, greaterThan(0));
    expect(controller.offset, 0);

    // 1. 指针悬停在提供商卡片上方滚动滚轮
    final cardCenter = tester.getCenter(
      find.byKey(const ValueKey('onboarding-preset-vendor-0')),
    );
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(cardCenter));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 60)));
    await tester.pumpAndSettle();
    final afterCardScroll = controller.offset;
    expect(afterCardScroll, greaterThan(0));

    // 2. 指针悬停在居中列表之外的左侧留白区滚动滚轮也能滚动
    final marginPoint = Offset(48, cardCenter.dy);
    await tester.sendEventToBinding(pointer.hover(marginPoint));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 60)));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(afterCardScroll));
  });

  testWidgets('Anthropic 与 Google 预置在官方直连地址下提示需修改 Base URL，改用中转地址后提示消失', (
    tester,
  ) async {
    final directHintFixture = SettingsSnapshot(
      providers: const [],
      modelFamilies: const [],
      providerPresets: const {
        'anthropic': ProviderPreset(
          id: 'anthropic',
          label: 'Anthropic',
          baseUrl: 'https://api.anthropic.com/v1',
          apiKeyEnv: 'ANTHROPIC_API_KEY',
          models: ['anthropic/claude-opus-5'],
        ),
        'google': ProviderPreset(
          id: 'google',
          label: 'Google Gemini',
          baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
          apiKeyEnv: 'GEMINI_API_KEY',
          models: ['google/gemini-4-neon'],
        ),
      },
      defaultModel: '',
      defaultReasoning: '',
      titleGenerationEnabled: true,
      titleModel: '',
      titleReasoning: '',
      inputPredictionEnabled: true,
      inputPredictionModel: '',
      inputPredictionReasoning: '',
      compressRatio: 0.72,
      backgroundCompaction: true,
      policyMode: SettingsPolicyMode.confirm,
      autostartEnabled: false,
      powerPolicySupported: false,
      powerPolicyEnabled: false,
      wsEnabled: false,
      wsMode: WebsocketMode.local,
      wsPort: 7878,
      systemPrompt: '',
      systemRules: '',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: managementGuiFixtures(
          settings: () => FixtureSettingsController(fixture: directHintFixture),
        ),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const OnboardingPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openProviderStep(tester);

    await tester.tap(find.byKey(const ValueKey('onboarding-preset-anthropic')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('onboarding-direct-responses-warning')),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('onboarding-base-url-anthropic')),
      'https://openrouter.ai/api/v1',
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('onboarding-direct-responses-warning')),
      findsNothing,
    );
  });

  testWidgets('引导页左下角只提供语言快捷切换', (tester) async {
    final container = ProviderContainer(
      overrides: managementGuiFixtures(),
    );
    addTearDown(() {
      DwoL10n.active = DwoLanguage.zh;
      container.dispose();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const OnboardingPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final langFinder = find.byKey(const ValueKey('onboarding-language-toggle'));
    expect(langFinder, findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-theme-toggle')), findsNothing);

    // 位于窗口左下角（避开顶栏与 macOS 红绿灯）。
    final langRect = tester.getRect(langFinder);
    final size = tester.getSize(find.byType(OnboardingPage));
    expect(langRect.left, lessThan(60));
    expect(langRect.bottom, greaterThan(size.height - 60));

    await tester.tap(langFinder);
    await tester.pumpAndSettle();
    expect(
      container.read(languageControllerProvider).asData?.value,
      DwoLanguage.en,
    );
  });
}
