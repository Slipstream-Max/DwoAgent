import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../l10n/dwo_l10n.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../model/shell_models.dart';
import '../state/shell_controller.dart';
import '../widget/policy_style.dart';

/// `Popup · Policy`：状态栏左边 `Full Access` 点出来的两项。
class PolicyPopup extends ConsumerWidget {
  const PolicyPopup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(shellControllerProvider.select((s) => s.policy));
    final controller = ref.read(shellControllerProvider.notifier);

    return DwoPopupPanel(
      width: DwoMetrics.shellPopupPolicyWidth,
      child: DwoPopupGroup(
        children: [
          for (final policy in ShellPolicy.values)
            DwoPopupItem(
              title: context.tr(policy.label),
              description: context.tr(policy.description),
              leading: shellPolicyIcon(policy),
              leadingSize: DwoMetrics.shellPopupPolicyIcon,
              trailingSize: 18,
              height: DwoMetrics.shellPopupPolicyItemHeight,
              selected: policy == current,
              trailing: policy == current ? FLucideIcons.check : null,
              // 颜色跟着模式走：Full Access 恒橙，Confirm 恒正常色。
              foreground: shellPolicyColor(context, policy),
              leadingColor: shellPolicyColor(context, policy),
              onPressed: () => controller.setPolicy(policy),
            ),
        ],
      ),
    );
  }
}
