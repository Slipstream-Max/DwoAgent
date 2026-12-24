import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_field.dart' show copyToClipboard;
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';

/// Keep the two fields aligned on desktop and stack them in narrower panes.
class WebsocketSettingsPair extends StatelessWidget {
  const WebsocketSettingsPair({
    super.key,
    required this.left,
    required this.right,
  });

  final Widget left;
  final Widget right;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: DwoMetrics.settingsRowInset,
    ),
    child: LayoutBuilder(
      builder: (context, constraints) {
        const gap = 37.0;
        final width = constraints.maxWidth;
        final sideBySide =
            width >= 680 * MediaQuery.textScalerOf(context).scale(1);
        final leftWidth = sideBySide ? (width - gap) * 0.46 : width;
        return Wrap(
          spacing: gap,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _cell(leftWidth, left),
            _cell(sideBySide ? width - gap - leftWidth : width, right),
          ],
        );
      },
    ),
  );

  Widget _cell(double width, Widget child) => SizedBox(
    width: width,
    child: ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: DwoMetrics.settingsRowHeight,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: child,
      ),
    ),
  );
}

class WebsocketCredentialsRow extends StatefulWidget {
  const WebsocketCredentialsRow({
    super.key,
    required this.addresses,
    required this.addressesLoading,
    required this.token,
    required this.tokenLoading,
    required this.tokenFailed,
    this.onReset,
  });

  final List<String> addresses;
  final bool addressesLoading;
  final String? token;
  final bool tokenLoading;
  final bool tokenFailed;
  final VoidCallback? onReset;

  @override
  State<WebsocketCredentialsRow> createState() =>
      _WebsocketCredentialsRowState();
}

class _WebsocketCredentialsRowState extends State<WebsocketCredentialsRow> {
  String? _selected;
  bool _visible = false;
  bool _copiedToken = false;
  bool _copiedBoth = false;
  Timer? _copyFeedback;

  @override
  void didUpdateWidget(covariant WebsocketCredentialsRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.token != oldWidget.token) {
      _visible = false;
      _clearCopyFeedback();
    }
    if (!widget.addressesLoading && !widget.addresses.contains(_selected)) {
      _selected = null;
    }
  }

  @override
  void dispose() {
    _copyFeedback?.cancel();
    super.dispose();
  }

  void _clearCopyFeedback() {
    _copyFeedback?.cancel();
    _copiedToken = _copiedBoth = false;
  }

  Future<void> _copy(String text, String token, {bool both = false}) async {
    await copyToClipboard(text);
    if (!mounted || widget.token != token) return;
    setState(() {
      _clearCopyFeedback();
      _copiedBoth = both;
      _copiedToken = !both;
    });
    _copyFeedback = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(_clearCopyFeedback);
    });
  }

  void _selectAddress(String address) {
    if (!widget.addresses.contains(address)) return;
    setState(() {
      _selected = address;
      _clearCopyFeedback();
    });
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final address = widget.addresses.contains(_selected)
        ? _selected
        : widget.addresses.firstOrNull;
    final token = widget.token;
    final hasToken = token != null && token.isNotEmpty;
    final addressLabel = context.tr('WS 地址');
    final tokenText = hasToken
        ? (_visible ? token : '••••••••')
        : context.tr(
            widget.tokenLoading
                ? '读取中…'
                : widget.tokenFailed
                ? '读取失败'
                : '不可用',
          );
    final mono = DwoText.monoSmall.copyWith(color: dwo.textPrimary);
    Widget label(String value) =>
        Text(value, style: DwoText.rowTitle.copyWith(color: dwo.textPrimary));
    Widget value(String text, {String? tooltip}) {
      final child = Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.end,
        style: mono,
      );
      return tooltip == null ? child : Tooltip(message: tooltip, child: child);
    }

    Widget action({
      required Key key,
      required IconData icon,
      required String tooltip,
      VoidCallback? onPressed,
      Color? color,
    }) => Tooltip(
      message: tooltip,
      child: DwoIconButton(
        key: key,
        icon: icon,
        onPressed: onPressed,
        color:
            color ??
            (onPressed == null
                ? dwo.textSecondary.withValues(alpha: 0.35)
                : dwo.textSecondary),
        variant: DwoIconButtonVariant.plain,
        size: 28,
        iconSize: 15,
      ),
    );
    final both = DwoButton(
      key: const ValueKey('copy-websocket-connection'),
      label: context.tr('复制两项'),
      icon: _copiedBoth ? FLucideIcons.check : FLucideIcons.copy,
      variant: DwoButtonVariant.glass,
      size: DwoButtonSize.compact,
      onPressed: address == null || !hasToken
          ? null
          : () => _copy(
              '$addressLabel: $address\nToken: $token',
              token,
              both: true,
            ),
    );

    return WebsocketSettingsPair(
      left: Row(
        children: [
          label(addressLabel),
          const SizedBox(width: 12),
          Expanded(
            child: value(
              address ?? context.tr(widget.addressesLoading ? '读取中…' : '不可用'),
              tooltip: address,
            ),
          ),
          if (widget.addresses.length > 1)
            SizedBox(
              width: 28,
              height: 32,
              child: PopupMenuButton<String>(
                key: const ValueKey('select-websocket-address'),
                tooltip: context.tr('选择地址'),
                initialValue: address,
                padding: EdgeInsets.zero,
                iconSize: 15,
                constraints: const BoxConstraints(minWidth: 180, maxWidth: 420),
                icon: const Icon(FLucideIcons.chevronDown),
                onSelected: _selectAddress,
                itemBuilder: (context) => [
                  for (final address in widget.addresses)
                    PopupMenuItem(
                      value: address,
                      child: Text(address, style: mono),
                    ),
                ],
              ),
            ),
          const SizedBox(width: 4),
          action(
            key: ValueKey('copy-websocket-address-$address'),
            icon: FLucideIcons.copy,
            tooltip: context.tr('复制地址'),
            onPressed: address == null ? null : () => copyToClipboard(address),
          ),
        ],
      ),
      right: LayoutBuilder(
        builder: (context, constraints) {
          final sideBySide =
              constraints.maxWidth >=
              325 * MediaQuery.textScalerOf(context).scale(1);
          final tokenRow = Row(
            children: [
              label('Token'),
              const SizedBox(width: 10),
              Expanded(
                child: value(
                  tokenText,
                  tooltip: hasToken && _visible ? token : null,
                ),
              ),
              const SizedBox(width: 4),
              action(
                key: const ValueKey('toggle-websocket-token'),
                icon: _visible ? FLucideIcons.eyeOff : FLucideIcons.eye,
                tooltip: context.tr(_visible ? '隐藏 Token' : '显示 Token'),
                onPressed: hasToken
                    ? () => setState(() => _visible = !_visible)
                    : null,
              ),
              action(
                key: const ValueKey('copy-Token'),
                icon: _copiedToken ? FLucideIcons.check : FLucideIcons.copy,
                tooltip: context.tr(_copiedToken ? '已复制' : '复制 Token'),
                color: _copiedToken ? dwo.statusOk : null,
                onPressed: hasToken ? () => _copy(token, token) : null,
              ),
              action(
                key: const ValueKey('reset-websocket-token'),
                icon: FLucideIcons.refreshCw,
                tooltip: context.tr('重新生成 Token'),
                onPressed: widget.onReset,
              ),
            ],
          );
          return sideBySide
              ? Row(
                  spacing: 10,
                  children: [
                    Expanded(child: tokenRow),
                    both,
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  spacing: 8,
                  children: [tokenRow, both],
                );
        },
      ),
    );
  }
}
