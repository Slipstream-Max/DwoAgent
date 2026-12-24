import 'package:openui_lang/openui_lang.dart' as ui;

import 'kit_functions.dart';
import 'signatures.dart';

/// A message may contain several independently named libraries. Persist the
/// original program; only the parser sees the three internal aliases below.
enum OpenUiKit {
  general('Stack'),
  dashboard('Dashboard'),
  intelligent('Col');

  const OpenUiKit(this.root);
  final String root;

  Map<String, String> get signatures => switch (this) {
    general => const {},
    dashboard => dashboardSignatures,
    intelligent => intelligentSignatures,
  };

  static final _roots = RegExp(
    r'"(?:[^"\\]|\\.)*(?:"|$)|(?:^|\n)[ \t]*root\s*=\s*(Stack|Col|Dashboard)\s*\(',
  );
  static OpenUiKit detect(String program) {
    for (final m in _roots.allMatches(program)) {
      if (m[1] != null) {
        return switch (m[1]) {
          'Dashboard' => dashboard,
          'Col' => intelligent,
          _ => general,
        };
      }
    }
    return general;
  }

  // The Dart port enforces the general library's child unions by component
  // name, even for a different library. Bypass only those fixed unions.
  static const _reserved = {'Card', 'Carousel', 'Form'};
  // Route media through a stock content node even when Card, TabItem,
  // AccordionItem and Carousel restrict children to a fixed whitelist.
  static final _mediaCalls = RegExp(
    r'"(?:[^"\\]|\\.)*(?:"|$)|\b(Mermaid|RawSvg)\s*\(',
  );
  static final _calls = RegExp(
    r'"(?:[^"\\]|\\.)*(?:"|$)|\b(Card|Carousel|Form)(?=\s*\()',
  );
  String parserName(String name) =>
      _reserved.contains(name) ? 'Kit$name' : name;
  String prepare(String source) {
    if (this == general) {
      if (!source.contains('Mermaid') && !source.contains('RawSvg')) {
        return source;
      }
      return source.replaceAllMapped(
        _mediaCalls,
        (m) => switch (m[1]) {
          'Mermaid' => 'CodeBlock("mermaid",',
          'RawSvg' => 'CodeBlock("svg",',
          _ => m[0]!,
        },
      );
    }
    return source.replaceAllMapped(
      _calls,
      (m) => m[1] == null ? m[0]! : parserName(m[1]!),
    );
  }

  ui.OpenUILibrary get library => _libraries.putIfAbsent(this, _create);
  static final _libraries = <OpenUiKit, ui.OpenUILibrary>{};
  ui.OpenUILibrary _create() {
    const media = [
      ui.ComponentDef('Mermaid', 'Diagram source', [
        ui.PropDef('code', ui.PropType.string, required: true),
      ]),
      ui.ComponentDef('RawSvg', 'SVG markup', [
        ui.PropDef('code', ui.PropType.string, required: true),
      ]),
    ];
    if (this == general) {
      return ui.openUIStandardLibrary().extend(components: media);
    }
    return ui.OpenUILibrary(
      root: root,
      components: [
        ...media,
        for (final e in signatures.entries)
          ui.ComponentDef(parserName(e.key), e.key, kitProps(e.value)),
      ],
      functions: kitFunctions,
    );
  }
}

List<ui.PropDef> kitProps(String signature) => [
  for (final arg in signature.split(' '))
    if (arg.isNotEmpty)
      ui.PropDef(
        arg.replaceAll('?', ''),
        arg.startsWith('action') || arg.startsWith('onChange')
            ? ui.PropType.action
            : ui.PropType.any,
        required: !arg.endsWith('?'),
      ),
];

/// The host uses names for its edit/sync protocol. Newer kits take a bound
/// variable instead, and not necessarily in position zero.
const boundProps = {
  'ChipFilter': 'value',
  'CompareToggle': 'value',
  'PeriodPicker': 'value',
  'DateRangeFilter': 'value',
  'MultiSelectFilter': 'value',
  'SearchFilter': 'value',
  'SelectFilter': 'value',
  'Checkbox': 'checked',
  'DatePicker': 'value',
  'Input': 'value',
  'Select': 'value',
  'Slider': 'value',
  'RadioGroup': 'value',
  'SegmentedControl': 'value',
  'TextArea': 'value',
  'Timer': 'seconds',
};
