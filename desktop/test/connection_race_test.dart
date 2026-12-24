import 'package:dwo_desktop/features/connection/data/connection_repository.dart';
import 'package:dwo_desktop/features/connection/state/connection_controller.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/secret_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_gui_host.dart' show FakeGuiHost, guiTestTokens;

void main() {
  test('主动退出显示灰色，真实连接失败仍显示红色', () async {
    final host = FakeGuiHost();
    await host.start();
    final storage = InMemoryStorage();
    final repository = ConnectionRepository(
      storage,
      StorageSecretStore(storage),
    );
    final container = ProviderContainer(
      overrides: [connectionRepositoryProvider.overrideWithValue(repository)],
    );
    addTearDown(() async {
      await container.read(daemonControllerProvider.notifier).disconnect();
      container.dispose();
      await host.stop();
    });
    await container.read(connectionControllerProvider.future);
    final controller = container.read(connectionControllerProvider.notifier);
    final profile = await controller.addConnection(
      name: host.name,
      address: host.profile().address!,
      tokens: guiTestTokens,
    );
    expect((await controller.connect(profile)).ok, isTrue);
    expect(
      container
          .read(connectionControllerProvider)
          .requireValue
          .statusOf(profile.id),
      ConnectionStatus.online,
    );
    controller.disconnect();
    expect(
      container
          .read(connectionControllerProvider)
          .requireValue
          .statusOf(profile.id),
      ConnectionStatus.unknown,
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      container
          .read(connectionControllerProvider)
          .requireValue
          .statusOf(profile.id),
      ConnectionStatus.unknown,
    );
    host.healthy = false;
    expect((await controller.connect(profile)).ok, isFalse);
    expect(
      container
          .read(connectionControllerProvider)
          .requireValue
          .statusOf(profile.id),
      ConnectionStatus.offline,
    );
  });

  test('同时新增两条连接不会丢掉其中一条', () async {
    final storage = InMemoryStorage();
    final repository = ConnectionRepository(
      storage,
      StorageSecretStore(storage),
    );
    final container = ProviderContainer(
      overrides: [connectionRepositoryProvider.overrideWithValue(repository)],
    );
    addTearDown(container.dispose);
    await container.read(connectionControllerProvider.future);
    final controller = container.read(connectionControllerProvider.notifier);

    final first = controller.addConnection(
      name: 'A',
      address: 'ws://a:8787',
      tokens: const ConnectionCredentials(),
    );
    final second = controller.addConnection(
      name: 'B',
      address: 'ws://b:8787',
      tokens: const ConnectionCredentials(),
    );
    await Future.wait([first, second]);

    final state = container.read(connectionControllerProvider).requireValue;
    expect(
      state.connections.map((connection) => connection.name),
      containsAll(['A', 'B']),
    );
  });
}
