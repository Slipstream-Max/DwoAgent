import 'package:flutter_test/flutter_test.dart';
import 'package:dwo_desktop/storage/app_paths.dart';
import 'package:dwo_desktop/storage/platform_paths.dart';

void main() {
  test('new profiles use each platform user data convention', () {
    String resolve(String os, Map<String, String> env) => defaultProfilePath(
      operatingSystem: os,
      environment: env,
      profileExists: (_) => false,
    );
    expect(
      resolve('windows', {
        'USERPROFILE': r'C:\Users\a',
        'LOCALAPPDATA': r'C:\Users\a\AppData\Local',
      }),
      r'C:\Users\a\AppData\Local\DwoAgent\profile',
    );
    expect(
      resolve('linux', {'HOME': '/home/a', 'XDG_DATA_HOME': '/data/a'}),
      '/data/a/dwoagent/profile',
    );
    expect(
      resolve('linux', {'HOME': '/home/a', 'XDG_DATA_HOME': 'relative'}),
      '/home/a/.local/share/dwoagent/profile',
    );
    expect(
      resolve('macos', {'HOME': '/Users/a'}),
      '/Users/a/.dwoagent/profile',
    );
  });
  test('macOS ignores the retired Application Support profile location', () {
    const retired = '/Users/a/Library/Application Support/DwoAgent/profile';
    expect(
      defaultProfilePath(
        operatingSystem: 'macos',
        environment: {'HOME': '/Users/a'},
        profileExists: (path) => path == retired,
      ),
      '/Users/a/.dwoagent/profile',
    );
  });
  test('existing legacy profile wins over a fresh default', () {
    expect(
      defaultProfilePath(
        operatingSystem: 'linux',
        environment: {'HOME': '/home/a', 'XDG_DATA_HOME': '/data/a'},
        profileExists: (path) => path == '/home/a/.dwoagent/profile',
      ),
      '/home/a/.dwoagent/profile',
    );
  });

  test('AppPaths.fromManifest ignores legacy manifest paths and honors DWO_PROFILE', () {
    final paths = AppPaths.fromManifest(
      {
        'version': '1.2.3',
        'launcher': 'backend/dwo-launcher.exe',
        'dataPath': r'C:\ignored\data',
        'profilePath': r'C:\ignored\data\profile',
      },
      installPath: r'C:\Apps\DwoAgent',
      environment: {
        'DWO_PROFILE': r'D:\custom-dwo\profile',
        'USERPROFILE': r'C:\Users\a',
        'LOCALAPPDATA': r'C:\Users\a\AppData\Local',
      },
    );
    expect(paths.installed, isTrue);
    expect(paths.productVersion, '1.2.3');
    expect(paths.profilePath, r'D:\custom-dwo\profile');
    expect(paths.dataPath, r'D:\custom-dwo');
  });
}
