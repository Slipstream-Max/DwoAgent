import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/daemon/launcher_exit.dart';
import 'package:flutter_test/flutter_test.dart';

class _Launcher implements Process {
  final exit = Completer<int>();
  final output = StreamController<List<int>>();
  final errors = StreamController<List<int>>();
  @override
  final stdin = IOSink(StreamController<List<int>>()..stream.listen((_) {}));
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Stream<List<int>> get stderr => errors.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  int get pid => 1;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      throw UnsupportedError('must not kill the launcher');
}

void main() {
  test(
    'launcher exit releases the handshake even if daemon keeps both pipes open',
    () async {
      final launcher = _Launcher();
      final wait = waitForLauncherExit(launcher);
      launcher.exit.complete(0);
      await wait.timeout(const Duration(seconds: 1));
      expect(launcher.output.hasListener, isFalse);
      expect(launcher.errors.hasListener, isFalse);
      await launcher.output.close();
      await launcher.errors.close();
    },
  );

  test('nonzero exit preserves diagnostics without waiting for EOF', () async {
    final launcher = _Launcher();
    final wait = waitForLauncherExit(launcher);
    launcher.errors.add(utf8.encode('profile conflict'));
    launcher.exit.complete(1);
    await expectLater(
      wait.timeout(const Duration(seconds: 1)),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('1: profile conflict'),
        ),
      ),
    );
    await launcher.output.close();
    await launcher.errors.close();
  });
}
