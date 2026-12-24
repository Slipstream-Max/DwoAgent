import 'package:flutter/widgets.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../app_shell/auxiliary_window.dart';
import '../../app_shell/window_link.dart';
import 'toolbar.dart';
import 'view.dart';
import 'window_binding.dart';

class OpenUiWindowContent implements DwoWindowContent {
  OpenUiWindowContent(
    WindowMessage initial,
    this.link,
    ValueChanged<String> notify,
  ) : _save = ValueNotifier(initial['save'] as String?),
      _generation = initial['generation'] as int? {
    mirror = OpenUiWindowMirror(
      initial['source'] as String,
      initial['state'] as WindowMessage,
      _send,
      notice: notify,
    );
  }

  final DwoWindowLink link;
  late final OpenUiWindowMirror mirror;
  final ValueNotifier<String?> _save;
  final int? _generation;

  void _send(WindowMessage event) =>
      link.send({...event, 'generation': ?_generation});

  @override
  Widget get actions => ValueListenableBuilder(
    valueListenable: _save,
    builder: (context, save, _) => OpenUiActions(
      document: mirror.document,
      onPause: (pause) => _send({'type': 'pause', 'value': pause}),
      onReset: () => _send({'type': 'reset'}),
      save: save == null
          ? null
          : OpenUiActionButton(
              icon: save == 'saved' ? FLucideIcons.check : FLucideIcons.save,
              label: switch (save) {
                'saved' => '查看已保存页面',
                'saving' => '保存中…',
                _ => '保存到生成 UI',
              },
              onPressed: save == 'saving'
                  ? null
                  : () => _send({'type': 'save'}),
            ),
    ),
  );

  @override
  Widget get body => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
    child: OpenUiView(key: ObjectKey(mirror), document: mirror.document),
  );

  @override
  void receive(WindowMessage message) {
    if (message['type'] == 'saveState') {
      _save.value = message['value'] as String?;
    } else {
      mirror.receive(message);
    }
  }

  @override
  void dispose() {
    _save.dispose();
    mirror.dispose();
  }
}
