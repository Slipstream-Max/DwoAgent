import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/storage_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('置顶列表：启动读回，切换后落盘', () async {
    final storage = InMemoryStorage({
      StorageKeys.pinnedSessions: ['s-a', 's-b'],
    });
    final container = ProviderContainer(
      overrides: [
        storageProvider.overrideWithValue(storage),
        daemonConnectionProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);

    // 建出控制器（读盘是异步的，等它一拍）。
    container.listen(shellControllerProvider, (_, _) {});
    expect(container.read(shellControllerProvider).pinnedSessionIds, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(container.read(shellControllerProvider).pinnedSessionIds, [
      's-a',
      's-b',
    ]);

    // 取消置顶：内存立即变，落盘跟着排队写。
    container.read(shellControllerProvider.notifier).togglePinnedSession('s-a');
    expect(container.read(shellControllerProvider).pinnedSessionIds, ['s-b']);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(await storage.read(StorageKeys.pinnedSessions), ['s-b']);

    // 再置顶一条：追加在末尾。
    container.read(shellControllerProvider.notifier).togglePinnedSession('s-c');
    expect(container.read(shellControllerProvider).pinnedSessionIds, [
      's-b',
      's-c',
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(await storage.read(StorageKeys.pinnedSessions), ['s-b', 's-c']);
  });
}
