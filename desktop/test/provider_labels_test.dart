import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/shell/state/model_directory.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('供应商分组标题用 displayName，而不是内部 id', () {
    const snapshot = SettingsSnapshot(
      providers: [
        ProviderEntry(
          id: 'cijing',
          label: 'Cijing',
          baseUrl: 'https://cijingtech.com/v1',
          modelCount: 1,
        ),
      ],
      providerPresets: {
        'Opendesign': ProviderPreset(
          id: 'Opendesign',
          label: 'OpenDesign',
          baseUrl: 'https://amr-link.open-design.ai/v1',
        ),
      },
    );

    expect(providerLabelFor(snapshot.providerLabels, 'cijing'), 'Cijing');
    expect(
      providerLabelFor(snapshot.providerLabels, 'Opendesign'),
      'OpenDesign',
    );
    expect(providerLabelFor(snapshot.providerLabels, 'missing'), 'missing');
  });

  test('模型目录保存供应商显示名，缺映射时退回 id', () {
    const directory = SessionModelDirectory(
      providerLabels: {'cijing': 'Cijing'},
    );

    expect(directory.providerLabel('cijing'), 'Cijing');
    expect(directory.providerLabel('unknown'), 'unknown');
  });
}
