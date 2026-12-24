import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/features/openui/kits.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

void main() {
  test(
    'the daemon validates the same component names and arities as Flutter',
    () {
      final schema = <String, Map<String, List<int>>>{};
      for (final kit in OpenUiKit.values) {
        final names = kit == OpenUiKit.general
            ? kit.library.byName.keys
            : [...kit.signatures.keys, 'Mermaid', 'RawSvg'];
        final entries = schema[kit.root] = {};
        for (final name in names) {
          final props = kit
              .library
              .byName[kit == OpenUiKit.general ? name : kit.parserName(name)]!
              .props;
          entries[name] = [
            props.lastIndexWhere((p) => p.required) + 1,
            props.length,
          ];
        }
      }
      // Readable historical Stack variants can also be edited by the agent.
      final file = File(
        '../backend/crates/dwo-agent-service/src/storage/genui_components.json',
      );
      if (const bool.fromEnvironment('UPDATE_GENUI_SCHEMA')) {
        file.writeAsStringSync('${jsonEncode(schema)}\n');
      }
      expect(jsonDecode(file.readAsStringSync()), schema);
    },
  );

  test('the Agent component reference matches the installed renderer', () {
    final library = ui.openUIStandardLibrary();
    expect(library.byName.length, 82);
    final file = File(
      '../resources/skills/dwo-openui/references/components.md',
    );
    final catalog = '# Genui\n\n${library.prompt()}';
    if (const bool.fromEnvironment('UPDATE_OPENUI_CATALOG')) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(catalog);
    }
    expect(file.readAsStringSync().replaceAll('\r\n', '\n'), catalog);
  });
}
