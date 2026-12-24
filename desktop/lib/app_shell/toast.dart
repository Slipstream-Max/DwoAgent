import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/components/dwo_toast.dart';
import '../design/tokens/dwo_metrics.dart';

/// Shows an error or info toast via [toastProvider] when inside a
/// [ProviderScope], falling back to [ScaffoldMessenger] in isolated tests.
void showDwoToast(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  if (!context.mounted) return;
  try {
    ProviderScope.containerOf(
      context,
      listen: false,
    ).read(toastProvider.notifier).show(message, isError: isError);
    return;
  } catch (_) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }
}

class ToastMessage {
  const ToastMessage(this.text, {this.isError = false});

  final String text;
  final bool isError;
}

/// 窗口级提示。放在 app_shell：登录页、连接设置页以及后面的主应用壳层共用同一条。
class ToastController extends Notifier<ToastMessage?> {
  Timer? _timer;

  static const _duration = Duration(milliseconds: 2600);

  @override
  ToastMessage? build() {
    ref.onDispose(() => _timer?.cancel());
    return null;
  }

  void show(String text, {bool isError = false}) {
    _timer?.cancel();
    state = ToastMessage(text, isError: isError);
    _timer = Timer(_duration, () {
      if (ref.mounted) state = null;
    });
  }

  void hide() {
    _timer?.cancel();
    state = null;
  }
}

final toastProvider = NotifierProvider<ToastController, ToastMessage?>(
  ToastController.new,
);

/// 提示的浮层宿主。
///
/// 必须放在 `Stack` 里：它返回 [Positioned]，用绝对坐标贴在窗口底部中间，
/// 因此不会参与任何页面布局、不会把卡片顶动；点击也会穿透（[IgnorePointer]）。
class DwoToastLayer extends ConsumerWidget {
  const DwoToastLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final toast = ref.watch(toastProvider);
    final media = MediaQuery.of(context);
    final bottomInset = media.viewInsets.bottom > 0
        ? media.viewInsets.bottom + 16
        : DwoMetrics.toastBottomOffset + media.viewPadding.bottom;

    return Positioned(
      left: 0,
      right: 0,
      bottom: bottomInset,
      child: IgnorePointer(
        child: Center(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 140),
            child: toast == null
                ? const SizedBox.shrink()
                : DwoToast(message: toast.text, isError: toast.isError),
          ),
        ),
      ),
    );
  }
}
