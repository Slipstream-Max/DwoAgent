import 'package:dwo_desktop/design/tokens/dwo_typography.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('字体资源：声明的字体文件都打进 bundle 了', (tester) async {
    for (final path in const [
      'assets/fonts/harmonyos_sans_sc/HarmonyOS_SansSC_Regular.ttf',
      'assets/fonts/harmonyos_sans_sc/HarmonyOS_SansSC_Semibold.ttf',
      'assets/fonts/fira_code/FiraCode-Regular.ttf',
      'assets/fonts/fira_code/FiraCode-Medium.ttf',
    ]) {
      final data = await rootBundle.load(path);
      expect(
        data.lengthInBytes,
        greaterThan(0),
        reason: '$path 声明了却没打进 bundle',
      );
    }
  });

  testWidgets('会话界面使用 HarmonyOS Sans SC，终端使用 Fira Code', (tester) async {
    // 字体族名字符串是"代码写一个、pubspec 写一个"，对不上就会静默回落到系统字体，
    // 所以直接拿 FontManifest 对一遍。
    final manifest = await rootBundle.loadString('FontManifest.json');
    expect(manifest, contains(DwoFonts.cjk));
    expect(manifest, contains(DwoFonts.mono));
    expect(manifest, contains(DwoFonts.brand));

    expect(DwoText.body.fontFamily, DwoFonts.cjk);
    expect(DwoText.mono.fontFamily, DwoFonts.cjk);
    expect(DwoText.monoToken.fontFamily, DwoFonts.cjk);
    expect(DwoText.shellChatBody.fontFamily, DwoFonts.ui);
    expect(DwoText.shellChatCode.fontFamily, DwoFonts.ui);
    expect(DwoText.shellChatFoot.fontFamily, DwoFonts.ui);
    expect(DwoText.shellWorkCaption.fontFamily, DwoFonts.ui);
    expect(DwoText.shellChatTerminal.fontFamily, DwoFonts.mono);
    expect(DwoText.shellChatTerminalFoot.fontFamily, DwoFonts.mono);
    expect(DwoText.brand.fontFamily, DwoFonts.brand);
  });
}
