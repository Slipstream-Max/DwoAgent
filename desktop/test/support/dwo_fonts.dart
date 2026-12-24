import 'package:flutter/services.dart';

import 'package:dwo_desktop/design/components/dwo_spinner.dart';

/// 测试环境要手动喂的字体。
///
/// 中文字体、图标字体都得自己加载，否则测出来是豆腐块（布局也跟着全歪）。
/// 图标字体是「包字体」：`IconData` 里的 `fontPackage` 会把族名解析成
/// `packages/forui_lucide/ForuiLucideIcons`，测试里也得按这个名字注册。
Future<void> loadDwoFonts() async {
  // 测试里把动画关掉：侧栏那颗「跑着」的圆环是一直转的，
  // 不关的话 `pumpAndSettle` 永远等不到没有新帧的那一刻。
  DwoMotion.enabled = false;

  Future<void> load(String family, String asset) async {
    final loader = FontLoader(family)..addFont(rootBundle.load(asset));
    await loader.load();
  }

  final harmony = FontLoader('HarmonyOS Sans SC');
  for (final weight in const ['Regular', 'Semibold']) {
    harmony.addFont(
      rootBundle.load(
        'assets/fonts/harmonyos_sans_sc/HarmonyOS_SansSC_$weight.ttf',
      ),
    );
  }
  await harmony.load();
  final fira = FontLoader('Fira Code');
  for (final weight in const ['Regular', 'Medium']) {
    fira.addFont(
      rootBundle.load('assets/fonts/fira_code/FiraCode-$weight.ttf'),
    );
  }
  await fira.load();
  await load(
    'packages/forui_lucide/ForuiLucideIcons',
    'packages/forui_lucide/assets/lucide.ttf',
  );
  await load('MaterialIcons', 'fonts/MaterialIcons-Regular.otf');
}
