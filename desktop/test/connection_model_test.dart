import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ConnectionProfile', () {
    test('本机连接不需要地址，展示当前用户的 IPC 端点', () {
      const local = ConnectionProfile.local();

      expect(local.displayAddress, kLocalPipeAddress);
      expect(local.endpoint, isNull);
      expect(local.endpoint, isNull);
    });

    test('远程连接的地址只存 base，端点按通道拼接', () {
      const remote = ConnectionProfile(
        id: 'lab',
        name: '实验室工作站',
        address: 'ws://192.168.1.22:8787',
      );

      expect(remote.endpoint.toString(), 'ws://192.168.1.22:8787');
      expect(remote.endpoint.toString(), 'ws://192.168.1.22:8787');
    });

    test('JSON 往返', () {
      final remote = ConnectionProfile(
        id: 'home',
        name: '家里台式',
        address: 'ws://10.0.0.14:8787',
        lastConnectedAt: DateTime.parse('2026-09-15T10:00:00Z'),
      );

      final restored = ConnectionProfile.fromJson(remote.toJson());

      expect(restored.id, remote.id);
      expect(restored.name, remote.name);
      expect(restored.address, remote.address);
      expect(restored.kind, ConnectionKind.remote);
      expect(restored.isDefault, isFalse);
    });
  });
}
