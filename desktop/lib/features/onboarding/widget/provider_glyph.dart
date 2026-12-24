import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';

/// Monochrome vector glyph for built-in model providers, following the same
/// `currentColor` aesthetic as [ChannelGlyph].
class ProviderGlyph extends StatelessWidget {
  const ProviderGlyph({
    super.key,
    required this.providerId,
    this.label = '',
    this.size = 18,
    this.color,
  });

  final String providerId;
  final String label;
  final double size;
  final Color? color;

  static String _canonicalBrand(String id) {
    final lower = id.trim().toLowerCase();
    for (final suffix in const [
      '-coding-intl',
      '-plan-intl',
      '-plan-eu',
      '-intl',
      '-coding',
      '-cloud',
      '-plan',
      '-tokenhub',
      '-us',
    ]) {
      if (lower.endsWith(suffix) && lower.length > suffix.length) {
        return lower.substring(0, lower.length - suffix.length);
      }
    }
    return lower;
  }

  static String? _svgFor(String id) => switch (_canonicalBrand(id)) {
    'deepseek' => _deepseekSvg,
    'claude' || 'anthropic' => _anthropicSvg,
    'openai' => _openaiSvg,
    'grok' || 'xai' => _grokSvg,
    'meta' || 'llama' => _metaSvg,
    'mistral' => _mistralSvg,
    'xiaomi' || 'mimo' => _xiaomiSvg,
    'qwen' || 'dashscope' || 'alibaba' => _qwenSvg,
    'zhipu' || 'zhipuai' || 'glm' => _zhipuSvg,
    'tencent' || 'hunyuan' => _tencentSvg,
    'minimax' => _minimaxSvg,
    'stepfun' || 'step' => _stepfunSvg,
    'cijing' || 'runjian' => _runjianSvg,
    'siliconflow' => _siliconflowSvg,
    'jdcloud' => _jdcloudSvg,
    'volcengine' || 'ark' || 'bytedance' => _volcengineSvg,
    'openrouter' => _openrouterSvg,
    'vercel' => _vercelSvg,
    'poe' => _poeSvg,
    'opencode' => _opencodeSvg,
    'opendesign' => _opendesignSvg,
    'commandcode' || 'command-code' => _commandcodeSvg,
    'groq' => _groqSvg,
    'fireworks' => _fireworksSvg,
    'ollama' => _ollamaSvg,
    'lmstudio' || 'lm-studio' => _lmstudioSvg,
    'llamacpp' || 'llama.cpp' || 'llama-cpp' => _llamacppSvg,
    'kimi' || 'moonshot' || 'moonshotai' => _kimiSvg,
    'gemini' || 'google' => _geminiSvg,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final tint = color ?? context.dwo.textPrimary;
    final svg = _svgFor(providerId);
    if (svg != null) {
      return SvgPicture.string(
        svg,
        width: size,
        height: size,
        theme: SvgTheme(currentColor: tint),
      );
    }
    final fallback = (label.trim().isNotEmpty ? label.trim() : providerId)
        .characters
        .firstOrNull
        ?.toUpperCase();
    return Text(
      fallback ?? '?',
      style: DwoText.bodySmall.copyWith(
        fontSize: size * 0.72,
        fontWeight: FontWeight.w600,
        height: 1,
        color: tint,
      ),
    );
  }
}

/// Compact rounded icon container used in the onboarding provider grid.
class ProviderIconTile extends StatelessWidget {
  const ProviderIconTile({
    super.key,
    required this.providerId,
    this.label = '',
    this.selected = false,
    this.size = 28,
  });

  final String providerId;
  final String label;
  final bool selected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: selected ? dwo.accent.withValues(alpha: 0.14) : dwo.glassInset,
        borderRadius: BorderRadius.circular(8),
      ),
      alignment: Alignment.center,
      child: ProviderGlyph(
        providerId: providerId,
        label: label,
        size: size * 0.6,
        color: selected ? dwo.accent : dwo.textPrimary,
      ),
    );
  }
}

// Minimalist 24×24 currentColor line marks matching Lucide stroke weight (1.8).
const _deepseekSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <path d="M4.5 14.5c1.5 3.2 4.8 4.8 8.3 4.5 4.2-.3 7.2-3.5 7.2-7.5 0-2.5-1.3-4.3-3.2-5.2-.3 1.4-1.2 2.4-2.5 2.7-.6-2-2.4-3.3-4.6-3.3-2.9 0-5.2 2.3-5.2 5.2v3.6Z"/>
  <path d="M4.5 14.5C3.4 13.7 2.8 12.6 2.8 11.2c1.1.2 2 .8 2.6 1.7"/>
  <circle cx="13.5" cy="12" r="1" fill="currentColor" stroke="none"/>
</svg>
''';

const _anthropicSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
  <path d="M12 4v16"/>
  <path d="M5.1 8l13.8 8"/>
  <path d="M18.9 8L5.1 16"/>
</svg>
''';

const _openaiSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
  <polygon points="12,3.5 19.3,7.7 19.3,16.3 12,20.5 4.7,16.3 4.7,7.7"/>
  <polygon points="12,8.2 15.3,10.1 15.3,13.9 12,15.8 8.7,13.9 8.7,10.1"/>
  <path d="M12 3.5v4.7M19.3 7.7l-4 2.4M19.3 16.3l-4-2.4M12 20.5v-4.7M4.7 16.3l4-2.4M4.7 7.7l4 2.4"/>
</svg>
''';

const _grokSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
  <path d="M18.5 7.5A7.5 7.5 0 1 0 19 14.8"/>
  <path d="M6.5 17.5 19.5 4.5"/>
</svg>
''';

const _qwenSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <path d="M12 3.5 19.5 8v8L12 20.5 4.5 16V8L12 3.5Z"/>
  <circle cx="12" cy="12" r="3"/>
  <path d="M14.2 14.2 18.2 18.2"/>
</svg>
''';

const _zhipuSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
  <rect x="4" y="4" width="16" height="16" rx="4"/>
  <path d="M8.5 9h7l-7 6h7"/>
</svg>
''';

const _tencentSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <path d="M6.5 17.5h11a4 4 0 0 0 .8-7.9A5.5 5.5 0 0 0 7.6 8.3 4.2 4.2 0 0 0 6.5 17.5Z"/>
  <path d="M9.5 12h5M12 12v3.5"/>
</svg>
''';

const _minimaxSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <path d="M3.5 15.5V9.5c0-1.6 1.9-2.4 3.1-1.3L12 13.2l5.4-5c1.2-1.1 3.1-.3 3.1 1.3v6"/>
  <path d="M7.5 15.5v-2.2M12 16.5v-1.2M16.5 15.5v-2.2"/>
</svg>
''';

const _stepfunSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
  <path d="M4.5 18.5h5v-4.5h5v-4.5h5"/>
  <circle cx="8" cy="7.5" r="1.5" fill="currentColor" stroke="none"/>
</svg>
''';

const _runjianSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <circle cx="12" cy="12" r="2.6"/>
  <circle cx="12" cy="4.5" r="1.6"/>
  <circle cx="18.6" cy="15.8" r="1.6"/>
  <circle cx="5.4" cy="15.8" r="1.6"/>
  <path d="M12 6.1v3.3M14.3 13.3l2.9 1.7M9.7 13.3l-2.9 1.7"/>
</svg>
''';

const _siliconflowSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <path d="M4 9.2c2.2-2.2 5.4-2.2 7.6 0s5.4 2.2 8.4 0"/>
  <path d="M4 14.8c2.2-2.2 5.4-2.2 7.6 0s5.4 2.2 8.4 0"/>
</svg>
''';

const _jdcloudSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <path d="M6.8 18h10.4a3.8 3.8 0 0 0 .9-7.5 5.4 5.4 0 0 0-10.4-1.3A4 4 0 0 0 6.8 18Z"/>
  <path d="M9.5 13.5 12 11l2.5 2.5L12 16l-2.5-2.5Z"/>
</svg>
''';

const _volcengineSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <path d="M4.5 18.5 9.8 8.5h4.4l5.3 10H4.5Z"/>
  <path d="M9.8 13.5c1 .9 3.4.9 4.4 0"/>
  <path d="M12 4.2v1.6M8.8 5.2l.8 1.2M15.2 5.2l-.8 1.2"/>
</svg>
''';

const _openrouterSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <path d="M4 12h5.2c1.5 0 2.6-.9 3.4-2.2l1.6-2.6c.7-1.1 1.7-1.7 3-1.7H20"/>
  <path d="M9.2 12c1.5 0 2.6.9 3.4 2.2l1.6 2.6c.7 1.1 1.7 1.7 3 1.7H20"/>
  <path d="M17.5 3.2 20 5.5l-2.5 2.3"/>
  <path d="M17.5 16.2 20 18.5l-2.5 2.3"/>
</svg>
''';

const _opencodeSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <rect x="3.5" y="4.5" width="17" height="15" rx="3.5"/>
  <path d="M9.2 9.5 6.8 12l2.4 2.5"/>
  <path d="M14.8 9.5 17.2 12l-2.4 2.5"/>
  <path d="M12.7 9 11.3 15"/>
</svg>
''';

const _opendesignSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <path d="M12 4.2 19 11.2l-3.8 8.3H8.8L5 11.2 12 4.2Z"/>
  <circle cx="12" cy="12" r="1.7"/>
  <path d="M12 4.2v6.1"/>
</svg>
''';

const _groqSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
  <path d="M13 3.5 5.8 13h5.7l-.5 7.5L18.2 11h-5.7l.5-7.5Z"/>
</svg>
''';

const _fireworksSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <path d="M12 3.5v4.2M12 16.3v4.2M3.5 12h4.2M16.3 12h4.2"/>
  <path d="M6 6l3 3M15 15l3 3M18 6l-3 3M9 15l-3 3"/>
  <circle cx="12" cy="12" r="1.5" fill="currentColor" stroke="none"/>
</svg>
''';

const _ollamaSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <path d="M8.5 9.2V5.2c0-.9 1.2-1.2 1.7-.4L11.5 7h1l1.3-2.2c.5-.8 1.7-.5 1.7.4v4"/>
  <rect x="6.5" y="9" width="11" height="10.2" rx="4.5"/>
  <circle cx="10.1" cy="13.2" r="0.9" fill="currentColor" stroke="none"/>
  <circle cx="13.9" cy="13.2" r="0.9" fill="currentColor" stroke="none"/>
  <path d="M10.7 16c.8.6 1.8.6 2.6 0"/>
</svg>
''';

const _kimiSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
  <path d="M17.5 15.2A6.8 6.8 0 0 1 8.8 6.5a7.2 7.2 0 1 0 8.7 8.7Z"/>
  <circle cx="16.5" cy="7.5" r="1.3" fill="currentColor" stroke="none"/>
</svg>
''';

const _geminiSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <path d="M12 3c.7 5.2 3.8 8.3 9 9-5.2.7-8.3 3.8-9 9-.7-5.2-3.8-8.3-9-9 5.2-.7 8.3-3.8 9-9Z"/>
</svg>
''';

const _metaSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <path d="M7.6 16.5c-2.5 0-4.1-2-4.1-4.5s1.6-4.5 4.1-4.5c2.2 0 3.4 2.1 4.4 4.5 1 2.4 2.2 4.5 4.4 4.5 2.5 0 4.1-2 4.1-4.5s-1.6-4.5-4.1-4.5c-2.2 0-3.4 2.1-4.4 4.5-1 2.4-2.2 4.5-4.4 4.5Z"/>
</svg>
''';

const _xiaomiSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <rect x="3.5" y="3.5" width="17" height="17" rx="5"/>
  <path d="M7.5 15.5V9.5h4.5c1 0 1.7.7 1.7 1.7v4.3"/>
  <path d="M10.6 15.5v-3.6"/>
  <path d="M16.5 9.5v6"/>
</svg>
''';

const _mistralSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <path d="M4.5 6h3v3h3v3h3V9h3V6h3v12h-3v-6h-3v3h-3v-3h-3v6h-3V6Z"/>
</svg>
''';

const _lmstudioSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <rect x="3.5" y="4.5" width="17" height="15" rx="3.2"/>
  <path d="M7.2 9.5v5h3"/>
  <path d="M12.5 14.5v-5l2.2 2.8 2.2-2.8v5"/>
</svg>
''';

const _llamacppSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
  <path d="M7.5 19.5v-6.2c0-2.4 1.6-4.1 3.8-4.1h1.4V5.2c0-.9 1.2-1.2 1.7-.4L15.6 7h1.6c1 0 1.8.8 1.8 1.8v1.4c0 1.4-1.1 2.5-2.5 2.5H15v6.8"/>
  <path d="M10.5 19.5v-4.2h4.5"/>
  <circle cx="15.8" cy="9.4" r="0.8" fill="currentColor" stroke="none"/>
</svg>
''';

const _commandcodeSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <rect x="3.5" y="4.5" width="17" height="15" rx="3.5"/>
  <path d="m8 10 2.5 2L8 14"/>
  <path d="M12.5 14H16"/>
</svg>
''';

const _vercelSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
  <path d="M12 4.5 20.5 19H3.5L12 4.5Z"/>
</svg>
''';

const _poeSvg = '''
<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">
  <path d="M12 3.8a7.8 7.8 0 0 0-7.8 7.8c0 2 .7 3.8 2 5.2L5 20.2l3.8-1a7.8 7.8 0 1 0 3.2-15.4Z"/>
  <circle cx="9.5" cy="11.6" r="1" fill="currentColor" stroke="none"/>
  <circle cx="14.5" cy="11.6" r="1" fill="currentColor" stroke="none"/>
</svg>
''';
