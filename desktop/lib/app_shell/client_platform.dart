import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

bool get isMobileClient => Platform.isAndroid || Platform.isIOS;

final mobileClientProvider = Provider<bool>((ref) => isMobileClient);

/// Callback injected by the mobile shell so shared widgets (e.g. ShellComposer)
/// can open mobile pickers without importing `features/mobile/`.
typedef MobilePolicySheetOpener = Future<void> Function(BuildContext context);

final mobilePolicySheetOpenerProvider = Provider<MobilePolicySheetOpener?>(
  (ref) => null,
);

final mobileModelSheetOpenerProvider = Provider<MobilePolicySheetOpener?>(
  (ref) => null,
);

final mobileSpeechSettingsOpenerProvider = Provider<MobilePolicySheetOpener?>(
  (ref) => null,
);
