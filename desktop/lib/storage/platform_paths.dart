import 'dart:io';

/// Matches backend/crates/dwo-paths. Existing profiles stay in place; new
/// installations use the platform's per-user default.
String defaultProfilePath({
  String? operatingSystem,
  Map<String, String>? environment,
  bool Function(String)? profileExists,
}) {
  final os = operatingSystem ?? Platform.operatingSystem;
  final env = environment ?? Platform.environment;
  final separator = os == 'windows' ? '\\' : '/';
  String join(String base, String suffix) =>
      '${base.replaceFirst(RegExp(r'[/\\]+$'), '')}$separator'
      '${suffix.replaceAll('/', separator)}';
  String? absolute(String key) {
    final value = env[key];
    if (value == null || value.isEmpty) return null;
    final valid = os == 'windows'
        ? RegExp(r'^(?:[a-zA-Z]:[/\\]|\\\\)').hasMatch(value)
        : value.startsWith('/');
    return valid ? value : null;
  }

  final home = absolute(os == 'windows' ? 'USERPROFILE' : 'HOME');
  final exists =
      profileExists ?? (path) => File(join(path, 'profile.yaml')).existsSync();
  if (home != null) {
    final legacy = join(home, '.dwoagent/profile');
    if (exists(legacy)) return legacy;
  }
  String require(String? value) =>
      value ?? (throw StateError('Cannot determine the user data directory'));
  final base = switch (os) {
    'windows' => join(
      require(
        absolute('LOCALAPPDATA') ??
            (home == null ? null : join(home, 'AppData/Local')),
      ),
      'DwoAgent',
    ),
    'macos' => join(require(home), '.dwoagent'),
    _ => join(
      require(
        absolute('XDG_DATA_HOME') ??
            (home == null ? null : join(home, '.local/share')),
      ),
      'dwoagent',
    ),
  };
  return join(base, 'profile');
}
