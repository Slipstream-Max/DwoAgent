import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/dwo_l10n.dart';
import '../notifications/notification_presenter.dart';

/// Only an explicit tap on an enable or tracking action may prompt the user.
Future<bool> requestMobileNotificationAccess(
  BuildContext context,
  WidgetRef ref,
) async {
  final access = ref.read(androidNotificationAccessProvider);
  if (access == null) return true;
  var allowed = false;
  try {
    allowed = await access.check() == true;
    if (context.mounted && !allowed) allowed = await access.request() == true;
  } catch (error) {
    debugPrint('Unable to request notification access: $error');
  }
  if (!context.mounted) return false;
  ref.invalidate(notificationAccessGrantedProvider);
  if (!allowed) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.tr('通知权限未开启，请在系统设置中允许 DwoAgent 发送通知。'))),
    );
  }
  return allowed;
}
