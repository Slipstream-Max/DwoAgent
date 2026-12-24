final _envVarPattern = RegExp(r'^[A-Z][A-Z0-9]*_[A-Z0-9_]*$');
final _endpointSuffixPattern = RegExp(
  r'(?:/(?:chat/completions|responses|completions|models))+$',
  caseSensitive: false,
);
final _versionedPathPattern = RegExp(
  r'/v\d+(?:[a-z0-9._-]*)?$',
  caseSensitive: false,
);

/// Strips accidental whitespace and surrounding quotes copied alongside a key.
String cleanProviderKeyInput(String value) {
  var trimmed = value.trim();
  if (trimmed.length >= 2) {
    final first = trimmed[0];
    final last = trimmed[trimmed.length - 1];
    if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
      trimmed = trimmed.substring(1, trimmed.length - 1).trim();
    }
  }
  return trimmed;
}

/// Automatically distinguishes an environment variable name (e.g.
/// `DEEPSEEK_API_KEY`, `MY_GATEWAY_TOKEN`) from a raw secret token
/// (`sk-...`, `xai-...`, `AIza...`, hex/mixed-case keys).
bool isProviderEnvVarInput(String value, {String? presetEnvHint}) {
  final trimmed = cleanProviderKeyInput(value);
  if (trimmed.isEmpty) return false;
  if (presetEnvHint != null &&
      presetEnvHint.isNotEmpty &&
      trimmed == presetEnvHint) {
    return true;
  }
  return _envVarPattern.hasMatch(trimmed);
}

/// Normalizes a user-entered Base URL: strips trailing slashes and accidental
/// endpoint suffixes (`/chat/completions`, `/responses`, `/models`), and
/// appends `/v1` when given a bare host or `/api` prefix.
String normalizeProviderBaseUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty) {
    return trimmed;
  }
  var path = uri.path.replaceAll(RegExp(r'/+$'), '');
  path = path.replaceFirst(_endpointSuffixPattern, '');
  path = path.replaceAll(RegExp(r'/+$'), '');
  final lowerPath = path.toLowerCase();
  if (path.isEmpty) {
    path = '/v1';
  } else if (lowerPath == '/api' || lowerPath.endsWith('/api')) {
    path = '$path/v1';
  } else if (!_versionedPathPattern.hasMatch(path) &&
      !RegExp(r'/v\d+(?:/|$)', caseSensitive: false).hasMatch(path)) {
    // Keep explicit custom prefixes untouched; discover candidates still test both.
  }
  return uri.replace(path: path, query: null, fragment: null).toString();
}

/// Ordered unique Base URL candidates for auto-probing (`/v1` normalized
/// first, falling back to the raw trimmed URL if it differs).
List<String> discoverProviderBaseUrlCandidates(String raw) {
  final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
  if (trimmed.isEmpty) return const [];
  final normalized = normalizeProviderBaseUrl(trimmed);
  return [
    if (normalized.isNotEmpty) normalized,
    if (trimmed != normalized) trimmed,
  ];
}

/// True for loopback endpoints (e.g. local Ollama / vLLM) where API keys are
/// optional by default.
bool isLocalProviderUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null) return false;
  final host = uri.host.toLowerCase();
  return host == 'localhost' ||
      host == '127.0.0.1' ||
      host == '::1' ||
      host == '0.0.0.0';
}

/// True for official direct endpoints that do NOT expose OpenAI's `/responses`
/// protocol (Anthropic Messages / Google Gemini OpenAI-compat layer), so users
/// must replace Base URL with a Responses-compatible relay/gateway.
bool isDirectResponsesUnsupportedUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null) return false;
  final host = uri.host.toLowerCase();
  return host == 'api.anthropic.com' ||
      host == 'generativelanguage.googleapis.com';
}

/// Derives a friendly default provider name/id from a Base URL when the user
/// leaves the name field empty (e.g. `https://openrouter.ai/api/v1` -> `openrouter`,
/// `https://api.example.com/v1` -> `example`, `http://127.0.0.1:11434/v1` -> `local-11434`).
String suggestProviderNameFromUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || uri.host.trim().isEmpty) return '';
  final host = uri.host.trim().toLowerCase();
  if (isLocalProviderUrl(raw)) {
    return uri.hasPort ? 'local-${uri.port}' : 'local';
  }
  final labels = host.split('.').where((s) => s.isNotEmpty).toList();
  const genericPrefixes = {
    'api',
    'apis',
    'llm',
    'ai',
    'gateway',
    'gw',
    'proxy',
    'model',
    'models',
    'modelservice',
    'openai',
    'dashscope',
    'ark',
    'open',
    'www',
  };
  while (labels.length > 2 && genericPrefixes.contains(labels.first)) {
    labels.removeAt(0);
  }
  var stem = labels.length >= 2 ? labels.first : host;
  if (genericPrefixes.contains(stem) && labels.length >= 2) {
    stem = labels[1];
  }
  final sanitized = stem.replaceAll(RegExp(r'[/\\:*?"<>|\s]+'), '-');
  return sanitized.isEmpty ? 'custom' : sanitized;
}
