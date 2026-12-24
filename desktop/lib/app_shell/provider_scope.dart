import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../storage/dwo_storage.dart';
import '../storage/storage_providers.dart';
import '../features/settings/state/language_controller.dart';
import '../features/settings/state/settings_controller.dart';
import '../features/theme/state/theme_controller.dart';

/// Riverpod 3.4.3's default Debug observer retains every old provider value.
/// Disable that unbounded history before any chat provider is first read.
ProviderContainer createDwoContainer({
  required DwoStorage storage,
  List<Override> overrides = const [],
}) {
  final container = ProviderContainer(
    overrides: [storageProvider.overrideWithValue(storage), ...overrides],
  );
  container.observers.clear();
  return container;
}

/// Resolve local appearance preferences before creating the first visible frame.
Future<ProviderContainer> prepareDwoContainer({
  required DwoStorage storage,
  List<Override> overrides = const [],
}) async {
  final container = createDwoContainer(storage: storage, overrides: overrides);
  try {
    await Future.wait<Object?>([
      container.read(themeControllerProvider.future),
      container.read(languageControllerProvider.future),
      container.read(settingsControllerProvider.future),
    ]);
    return container;
  } catch (_) {
    container.dispose();
    rethrow;
  }
}

class DwoProviderScope extends StatefulWidget {
  const DwoProviderScope({
    super.key,
    required this.storage,
    required this.child,
    this.container,
  });
  final DwoStorage storage;
  final Widget child;

  /// The scope takes ownership of this pre-initialized container.
  final ProviderContainer? container;
  @override
  State<DwoProviderScope> createState() => _DwoProviderScopeState();
}

class _DwoProviderScopeState extends State<DwoProviderScope> {
  late final container =
      widget.container ?? createDwoContainer(storage: widget.storage);
  @override
  void dispose() {
    container.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      UncontrolledProviderScope(container: container, child: widget.child);
}
