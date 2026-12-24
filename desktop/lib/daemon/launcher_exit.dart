import 'dart:io';

/// The daemon may inherit the launcher's pipe handles on Windows. Drain the
/// pipes while it runs, but use the *launcher's exit*, never EOF, as the signal
/// to proceed with the desktop's own IPC handshake.
Future<void> waitForLauncherExit(Process launcher) async {
  final stderrBytes = <int>[];
  final out = launcher.stdout.listen(null, onError: (Object _) {});
  final err = launcher.stderr.listen((chunk) {
    // Full startup diagnostics are already written to logs/launcher.log.
    stderrBytes.addAll(chunk.take(8192 - stderrBytes.length));
  }, onError: (Object _) {});
  try {
    await launcher.stdin.close();
    final code = await launcher.exitCode;
    if (code != 0) {
      final details = systemEncoding.decode(stderrBytes).trim();
      throw StateError(
        'launcher 退出码 $code${details.isEmpty ? '' : ': $details'}',
      );
    }
  } finally {
    await Future.wait([out.cancel(), err.cancel()]);
  }
}
