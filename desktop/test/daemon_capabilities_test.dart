import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:flutter_test/flutter_test.dart';

/// DWO RPC v4：所有频道方法都是统一命名空间下的静态方法（`channel.list` /
/// `channel.get` / `channel.set` / `channel.bind.{begin,poll,cancel}` /
/// `channel.account.{set,del}` / `channel.send`），不再需要模板折回。
const _advertised = [
  'channel.list',
  'channel.get',
  'channel.set',
  'channel.bind.begin',
  'channel.bind.poll',
  'channel.bind.cancel',
  'channel.account.set',
  'channel.account.del',
  'channel.send',
  'session.list',
];

void main() {
  test('v4 频道方法直接逐字匹配能力表', () {
    for (final method in [
      'channel.list',
      'channel.get',
      'channel.set',
      'channel.bind.begin',
      'channel.bind.poll',
      'channel.bind.cancel',
      'channel.account.set',
      'channel.account.del',
      'channel.send',
    ]) {
      expect(capabilitySupports(_advertised, method), isTrue, reason: method);
    }
  });

  test('没登记的方法和旧模板写法一律不认', () {
    expect(capabilitySupports(_advertised, 'channel.weixin.begin'), isFalse);
    expect(capabilitySupports(_advertised, 'channel.<kind>.status'), isFalse);
    expect(capabilitySupports(_advertised, 'session.prompt'), isFalse);
  });

  test('非渠道方法逐字对着比', () {
    expect(capabilitySupports(_advertised, 'session.list'), isTrue);
  });
}
