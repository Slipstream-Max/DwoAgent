import 'dart:convert';

/// Select by full path, never by array order or basename.
String patchForFile(String patch, String path) {
  final parts = patch
      .split(RegExp(r'(?=^diff --git )', multiLine: true))
      .where((part) => part.trim().isNotEmpty)
      .toList();
  if (parts.length <= 1) return patch;
  final normalized = path.replaceAll('\\', '/');
  return parts.where((part) {
    // Only inspect file headers, never +/- code that happens to resemble one.
    final headers = const LineSplitter()
        .convert(part)
        .takeWhile((line) => !line.startsWith('@@ '));
    final git = part.split('\n').first;
    final marker = git.lastIndexOf(' b/');
    if (marker >= 0) {
      final candidate = git.substring(marker + 3).trim();
      if (candidate == normalized || normalized.endsWith('/$candidate')) {
        return true;
      }
    }
    return headers
        .where((line) => line.startsWith('+++ ') || line.startsWith('--- '))
        .any((line) {
          var file = line.substring(4).split('\t').first;
          if (file.startsWith('"') && file.endsWith('"')) {
            try {
              file = jsonDecode(file) as String;
            } on FormatException {
              /* Literal path. */
            }
          }
          file = file.replaceAll('\\', '/').replaceFirst(RegExp(r'^[ab]/'), '');
          return normalized == file || normalized.endsWith('/$file');
        });
  }).join();
}
