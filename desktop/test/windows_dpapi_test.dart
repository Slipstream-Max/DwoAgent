import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/secret_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class TemporaryAppDirectory extends PathProviderPlatform {
  TemporaryAppDirectory(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('real Windows DPAPI encrypts and reads credentials without the native plugin', () async {
    final root = await Directory.systemTemp.createTemp('dwo-dpapi-test-');
    final previousPathProvider = PathProviderPlatform.instance;
    final previousPlatform = debugDefaultTargetPlatformOverride;
    PathProviderPlatform.instance = TemporaryAppDirectory(root.path);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() async {
      PathProviderPlatform.instance = previousPathProvider;
      debugDefaultTargetPlatformOverride = previousPlatform;
      await root.delete(recursive: true);
    });
    FlutterSecureStorageWindows.registerWith();
    final secrets = SecureSecretStore(InMemoryStorage());
    const dummyToken = 'dwo-dpapi-regression-test-only-token';
    await secrets.write('test/isolated/token', dummyToken);
    final encrypted = File('${root.path}/flutter_secure_storage.dat');
    final bytes = await encrypted.readAsBytes();
    expect(
      utf8.decode(bytes, allowMalformed: true),
      isNot(contains(dummyToken)),
    );
    expect(await secrets.read('test/isolated/token'), dummyToken);
    await secrets.write('test/isolated/token', null);
    expect(await secrets.read('test/isolated/token'), isNull);
  }, skip: !Platform.isWindows);
}
