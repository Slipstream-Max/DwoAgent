import 'package:dwo_desktop/features/shell/data/workspace_opener.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('workspace paths drop the Windows canonical prefix', () {
    expect(WorkspaceOpener.localPath(r'\\?\C:\work\repo'), r'C:\work\repo');
    expect(
      WorkspaceOpener.localPath(r'\\?\UNC\server\share\repo'),
      r'\\server\share\repo',
    );
    expect(WorkspaceOpener.localPath(r'C:/work/repo'), r'C:\work\repo');
    expect(WorkspaceOpener.localPath('/home/user/repo'), '/home/user/repo');
  });
}
