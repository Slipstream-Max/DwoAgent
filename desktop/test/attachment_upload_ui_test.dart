import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/widget/composer_attachments.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

Widget _app(Widget child) => ProviderScope(
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: dwoMaterialTheme(Brightness.dark),
    home: Material(
        type: MaterialType.transparency,
        child: Center(child: child),
      ),
  ),
);

void main() {
  testWidgets('uploading attachment paints a left-to-right gray veil', (
    tester,
  ) async {
    final item = ShellAttachment(
      id: 'a',
      kind: ShellAttachmentKind.file,
      name: 'report.pdf',
      size: 2048,
      uploadState: ShellAttachmentUpload.uploading,
      uploadProgress: 0.4,
    );

    await tester.pumpWidget(_app(ComposerInlineAttachment(item: item)));
    final veil = find.byWidgetPredicate(
      (widget) =>
          widget is FractionallySizedBox &&
          widget.widthFactor != null &&
          (widget.widthFactor! - 0.6).abs() < 0.001,
    );
    expect(veil, findsOneWidget);
    expect(
      tester.widget<FractionallySizedBox>(veil).alignment,
      Alignment.centerRight,
    );
  });

  testWidgets('ready attachment has no veil', (tester) async {
    final item = ShellAttachment(
      id: 'a',
      kind: ShellAttachmentKind.file,
      name: 'report.pdf',
      size: 2048,
      uploadState: ShellAttachmentUpload.ready,
      uploadProgress: 1,
      remotePath: '/remote/report.pdf',
      remoteUri: 'file:///remote/report.pdf',
    );

    await tester.pumpWidget(_app(ComposerInlineAttachment(item: item)));
    expect(find.byType(FractionallySizedBox), findsNothing);
  });

  testWidgets('failed attachment shows a retry affordance', (tester) async {
    final item = ShellAttachment(
      id: 'a',
      kind: ShellAttachmentKind.file,
      name: 'report.pdf',
      size: 2048,
      uploadState: ShellAttachmentUpload.failed,
      uploadProgress: 0,
      uploadError: 'upload failed',
    );

    await tester.pumpWidget(_app(ComposerInlineAttachment(item: item)));
    expect(find.byIcon(FLucideIcons.refreshCw), findsOneWidget);
  });
}
