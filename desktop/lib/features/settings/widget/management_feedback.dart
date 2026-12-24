import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/management_state.dart';

/// Preserves existing layout while disabling pointer and keyboard interaction.
class ManagementGate extends ConsumerWidget {
  const ManagementGate({
    super.key,
    required this.method,
    required this.child,
    this.scope,
    this.available = true,
  });
  final String method;
  final String? scope;
  final bool available;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = available && ref.watch(managementSupportsProvider(method));
    return Semantics(
      enabled: enabled,
      child: ExcludeFocus(
        excluding: !enabled,
        child: AbsorbPointer(
          absorbing: !enabled,
          // A command being in flight must not dim or relayout the page. The
          // operation reports progress through notifications instead.
          child: child,
        ),
      ),
    );
  }
}
