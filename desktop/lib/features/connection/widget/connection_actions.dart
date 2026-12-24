import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../dialog/connection_form_dialog.dart';
import '../model/connection_profile.dart';
import '../state/connection_controller.dart';
import 'connection_actions_menu.dart';

/// 卡片 / 列表行「⋯」菜单的统一装配。
///
/// 登录页和连接设置页用同一套动作，避免两边各写一遍。
Widget buildConnectionActionsMenu({
  required BuildContext context,
  required WidgetRef ref,
  required ConnectionProfile profile,
  required VoidCallback close,
  ValueChanged<ConnectionProfile>? onTestConnection,
}) {
  final controller = ref.read(connectionControllerProvider.notifier);

  return ConnectionActionsMenu(
    profile: profile,
    onTest: () {
      close();
      onTestConnection?.call(profile);
    },
    onEdit: () async {
      close();
      final tokens = await ref
          .read(connectionRepositoryProvider)
          .tokensFor(profile);
      if (!context.mounted) return;
      await ConnectionFormDialog.showEdit(
        context,
        profile: profile,
        tokens: tokens,
      );
    },
    onDelete:
        ref.watch(connectionControllerProvider).asData?.value.activeId ==
                profile.id ||
            ref.watch(connectionControllerProvider).asData?.value.pendingId ==
                profile.id
        ? null
        : () {
            close();
            controller.removeConnection(profile.id);
          },
  );
}
