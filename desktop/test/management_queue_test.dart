import 'dart:async';

import 'package:dwo_desktop/features/settings/state/management_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('同一 scope 的写命令排队，不再静默丢掉第二个', () async {
    final gate = Completer<void>();
    final calls = <String>[];
    var running = 0;
    var maxRunning = 0;
    final fixture = ManagementFixture(
      methods: {'a', 'b'},
      execute: (method, params) async {
        running++;
        if (running > maxRunning) maxRunning = running;
        calls.add(method);
        await gate.future;
        running--;
        return true;
      },
    );
    final clientProvider = Provider(
      (ref) => ManagementClient(ref, 'queue-test'),
    );
    final container = ProviderContainer(
      overrides: [managementFixtureProvider.overrideWithValue(fixture)],
    );
    addTearDown(container.dispose);
    final client = container.read(clientProvider);

    final first = client.command('a', {});
    final second = client.command('b', {});
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['a'], reason: '第二个命令应等在第一个后面，而不是直接失败');

    gate.complete();
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(calls, ['a', 'b']);
    expect(maxRunning, 1, reason: '同一 scope 不应并发执行两条命令');
  });
}
