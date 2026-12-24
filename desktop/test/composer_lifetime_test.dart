import 'dart:typed_data';

import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Shell extends ShellController {
  _Shell() : super(fixtureMode: true);

  static ShellTab tab(int i) => ShellTab(
    id: 'tab$i',
    kind: ShellTabKind.session,
    sessionId: 's$i',
    title: 'Session $i',
  );

  @override
  ShellState build() =>
      super.build().copyWith(tabs: [tab(0), tab(1)], activeTabId: 'tab0');

  void reopen() => state = state.copyWith(
    tabs: [...state.tabs, tab(0)],
    activeTabId: 'tab0',
  );
}

void main() {
  late ProviderContainer container;
  late _Shell shell;
  late ComposerController composer;

  setUp(() {
    container = ProviderContainer(
      overrides: [shellControllerProvider.overrideWith(_Shell.new)],
    );
    shell = container.read(shellControllerProvider.notifier) as _Shell;
    composer = container.read(composerProvider.notifier);
  });
  tearDown(() => container.dispose());

  void editWithImage() => composer.beginEdit(
    sessionId: 's0',
    turnId: 'turn0',
    messageId: 'message0',
    text: 'Editing with image',
    attachments: [
      ShellAttachment(
        id: 'image',
        kind: ShellAttachmentKind.image,
        name: 'draft.png',
        bytes: Uint8List(1024 * 1024),
      ),
    ],
    confirmRewind: false,
    laterTurnCount: 0,
  );

  test('switching away keeps open-tab draft and image bytes', () async {
    composer.setText('Unsent draft');
    editWithImage();
    final bytes = container.read(composerProvider).attachments.single.bytes;
    shell.selectTab('tab1');
    await container.pump();
    shell.selectTab('tab0');
    await container.pump();
    final restored = container.read(composerProvider);
    expect(restored.attachments.single.bytes, same(bytes));
    expect(restored.edit?.messageId, 'message0');
    composer.cancelEdit();
    expect(container.read(composerProvider).text, 'Unsent draft');
  });

  test('tab scopes survive a hidden pane and release on close', () async {
    final tab = tabComposerScopeProvider('tab0');
    final visible = container.listen(tab, (_, _) {});
    final scope = visible.read();
    scope.read(composerProvider.notifier).setText('draft');
    visible.close();
    shell.selectTab('tab1');
    await container.pump();
    expect(container.read(tab).read(composerProvider).text, 'draft');
    expect(
      container
          .read(tabComposerScopeProvider('tab1'))
          .read(composerProvider)
          .text,
      isEmpty,
    );

    shell.closeTab('tab0');
    await container.pump();
    shell.reopen();
    await container.pump();
    final reopened = container.read(tab);
    expect(reopened, isNot(same(scope)));
    expect(reopened.read(composerProvider).isEmpty, isTrue);
  });

  for (final closeActive in [false, true]) {
    test(
      'closed ${closeActive ? 'active' : 'background'} tab drops its draft and edit backup',
      () async {
        composer.setText('Unsent draft');
        editWithImage();
        if (!closeActive) {
          shell.selectTab('tab1');
          await container.pump();
        }
        shell.closeTab('tab0');
        await container.pump();
        shell.reopen();
        await container.pump();
        final restored = container.read(composerProvider);
        expect(restored.isEmpty, isTrue);
        expect(restored.edit, isNull);
        composer.cancelEdit();
        expect(container.read(composerProvider).isEmpty, isTrue);
      },
    );
  }
}
