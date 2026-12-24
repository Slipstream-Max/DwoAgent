import 'dart:async';
import 'dart:convert';

import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../app_shell/toast.dart';
import '../../daemon/daemon_connection.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../../protocol/acp/terminal_text.dart';
import '../shell/model/chat_models.dart';
import '../shell/state/chat_runtime.dart';
import '../shell/state/shell_controller.dart';
import 'mobile_tokens.dart';

/// Use a dedicated route for task output. A task ID can never become an
/// interactive terminal ID, even when the user opens the same command twice.
Future<void> showMobileCommandOutput(
  BuildContext context,
  ShellChatRun run, {
  String? sessionId,
}) {
  final scope = ProviderScope.containerOf(context, listen: false);
  final hostId = scope.read(daemonConnectionProvider)?.profile.id;
  final id =
      sessionId ?? scope.read(shellControllerProvider).activeTab?.sessionId;
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => UncontrolledProviderScope(
        container: scope,
        child: _MobileOutput(run: run, sessionId: id, hostId: hostId),
      ),
    ),
  );
}

Future<void> showMobileTerminal(BuildContext context, String sessionId) {
  final scope = ProviderScope.containerOf(context, listen: false);
  final connection = scope.read(daemonConnectionProvider);
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => UncontrolledProviderScope(
        container: scope,
        child: _MobileTerminal(sessionId: sessionId, connection: connection),
      ),
    ),
  );
}

class _MobileOutput extends ConsumerWidget {
  const _MobileOutput({
    required this.run,
    required this.sessionId,
    required this.hostId,
  });
  final ShellChatRun run;
  final String? sessionId;
  final String? hostId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final id = sessionId;
    final host = ref.watch(daemonConnectionProvider)?.profile.id;
    final view = id != null && host == hostId
        ? ref.watch(acpSessionProvider(id))
        : null;
    final live = view?.terminals[run.terminalId];
    final path =
        live?.fields['cwd']?.toString() ??
        view?.info['cwd']?.toString() ??
        ref.read(shellControllerProvider.notifier).cwdForSession(id) ??
        '';
    final output = live != null && live.output.isNotEmpty
        ? live.text
        : run.output.map((line) => line.text).join('\n');
    final running = live == null ? run.running : live.exitStatus == null;
    final exit = live?.exitStatus?['exitCode'] ?? run.exitCode;
    final status = running
        ? context.tr('运行中')
        : exit == null
        ? context.tr('已结束')
        : 'exit $exit';
    final command = run.command.isNotEmpty
        ? run.command
        : live?.command ?? run.displayTitle;
    return _ShellFrame(
      title: context.tr('命令输出'),
      subtitle: path,
      action: MobileCircleButton(
        icon: FLucideIcons.copy,
        tooltip: context.tr('复制命令和输出'),
        onPressed: () async {
          final messenger = ScaffoldMessenger.of(context);
          try {
            await Clipboard.setData(ClipboardData(text: '$command\n$output'));
            if (context.mounted) {
              messenger.showSnackBar(
                SnackBar(content: Text(context.tr('已复制到剪贴板'))),
              );
            }
          } on PlatformException {
            if (context.mounted) {
              messenger.showSnackBar(
                SnackBar(content: Text(context.tr('复制失败'))),
              );
            }
          }
        },
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            flex: 1,
            fit: FlexFit.loose,
            child: DecoratedBox(
              decoration: _outline(context),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(15),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Row(
                      spacing: 7,
                      children: [
                        Icon(
                          FLucideIcons.squareTerminal,
                          size: 16,
                          color: dwo.textSecondary,
                        ),
                        Expanded(
                          child: Text(
                            run.summary?.trim().isNotEmpty == true
                                ? run.summary!
                                : context.tr('命令'),
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.bodySmall.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                        if (running) const _Working(),
                        Text(
                          status,
                          style: DwoText.bodySmall.copyWith(
                            color: running ? dwo.accent : dwo.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    SelectableText(command, style: _mono(context)),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(5, 18, 5, 12),
            child: Row(
              spacing: 6,
              children: [
                Expanded(
                  child: Text(
                    context.tr('输出记录'),
                    style: DwoText.rowTitle.copyWith(color: dwo.textPrimary),
                  ),
                ),
                Icon(FLucideIcons.eye, size: 15, color: dwo.textSecondary),
                Text(
                  context.tr('只读'),
                  style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: _Transcript(
              text: output.isEmpty ? context.tr('暂无输出') : output,
            ),
          ),
        ],
      ),
    );
  }
}

class _ShellFrame extends StatelessWidget {
  const _ShellFrame({
    required this.title,
    required this.subtitle,
    required this.action,
    required this.child,
  });
  final String title, subtitle;
  final Widget action, child;
  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Scaffold(
      backgroundColor: dwo.surface,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 7, 16, 12),
          child: Column(
            children: [
              Row(
                spacing: 12,
                children: [
                  MobileCircleButton(
                    icon: FLucideIcons.chevronLeft,
                    tooltip: context.tr('返回会话'),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          title,
                          style: DwoText.dialogTitle.copyWith(
                            color: dwo.textPrimary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (subtitle.isNotEmpty)
                          Row(
                            spacing: 5,
                            children: [
                              Icon(
                                FLucideIcons.folder,
                                size: 13,
                                color: dwo.textSecondary,
                              ),
                              Expanded(
                                child: Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DwoText.hint.copyWith(
                                    color: dwo.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  action,
                ],
              ),
              const SizedBox(height: 16),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

BoxDecoration _outline(BuildContext context) => BoxDecoration(
  border: Border.all(color: context.dwo.borderSoft),
  borderRadius: BorderRadius.circular(21),
  color: context.isDark ? context.dwo.chrome : Colors.white,
);
TextStyle _mono(BuildContext context) => DwoText.mono.copyWith(
  fontFamily: DwoFonts.mono,
  fontFamilyFallback: DwoFonts.monoFallback,
  height: 1.62,
  fontSize: 13,
  color: context.dwo.textPrimary,
);

class _Working extends StatelessWidget {
  const _Working();
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 14,
    child: CircularProgressIndicator(
      strokeWidth: 1.6,
      color: context.dwo.accent,
    ),
  );
}

class _Transcript extends StatefulWidget {
  const _Transcript({super.key, required this.text});
  final String text;
  @override
  State<_Transcript> createState() => _TranscriptState();
}

class _TranscriptState extends State<_Transcript> {
  final _scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(_Transcript oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text &&
        (!_scroll.hasClients || _scroll.position.extentAfter < 36)) {
      _follow();
    }
  }

  void _follow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
    decoration: _outline(context),
    clipBehavior: Clip.antiAlias,
    width: double.infinity,
    child: Scrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.all(15),
        child: SelectableText(widget.text, style: _mono(context)),
      ),
    ),
  );
}

class _MobileTerminal extends ConsumerStatefulWidget {
  const _MobileTerminal({required this.sessionId, required this.connection});
  final String sessionId;
  final DaemonConnection? connection;
  @override
  ConsumerState<_MobileTerminal> createState() => _MobileTerminalState();
}

/// One PTY per tab on the original paired connection. No task RPC, agent
/// context or local process is used. Closing the route releases every PTY.
class _TerminalTab {
  _TerminalTab(this.number, this.id, this.cwd);
  final int number;
  final String id, cwd;
  String raw = '', text = '', draft = '';
  bool closed = false, exited = false, writing = false;
  String? error;
  bool get available => !closed && !exited && error == null;

  void append(Map<String, Object?> data) {
    exited = data['exited'] == true;
    final chunk = data['output'] as String? ?? '';
    if (chunk.isEmpty) return;
    // Keep an incomplete control sequence until the next read, but bound
    // scrollback so a verbose command cannot grow the preview indefinitely.
    raw += chunk;
    const limit = 64 * 1024;
    if (raw.length > limit) {
      final start = raw.length - limit;
      final next = raw.indexOf('\n', start);
      raw = raw.substring(next < 0 || next - start > 1024 ? start : next + 1);
    }
    text = renderTerminalText(raw);
  }
}

class _MobileTerminalState extends ConsumerState<_MobileTerminal> {
  // An open request can finish after the route has been popped. Retain the
  // original transport so even that late PTY can still be disposed.
  late final DaemonConnection? _transport = widget.connection;
  final _tabs = <_TerminalTab>[];
  final _input = TextEditingController();
  final _focus = FocusNode();
  _TerminalTab? _active;
  int _sequence = 0;
  bool _opening = false;
  String? _failure;
  bool get _permitted =>
      widget.sessionId.isNotEmpty &&
      _transport?.supports('terminal.open') == true;
  bool get _connected =>
      mounted &&
      _transport != null &&
      identical(ref.read(daemonConnectionProvider), _transport);

  @override
  void initState() {
    super.initState();
    if (_permitted) unawaited(_open());
  }

  @override
  void dispose() {
    for (final tab in _tabs) {
      unawaited(_close(tab));
    }
    _focus.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _close(_TerminalTab tab) async {
    if (tab.closed) return;
    tab.closed = true;
    try {
      await _transport!.rpc.call(
        'terminal.close',
        params: {'terminalId': tab.id},
      );
    } catch (_) {
      // A disconnected host also destroys all PTYs owned by this transport.
    }
  }

  void _select(_TerminalTab? next) {
    _active?.draft = _input.text;
    _active = next;
    _input.text = next?.draft ?? '';
  }

  Future<void> _open() async {
    if (!_connected || !_permitted || _opening || _tabs.length >= 4) return;
    setState(() {
      _opening = true;
      _failure = null;
    });
    try {
      final data = await _transport!.rpc.call(
        'terminal.open',
        params: {'sessionId': widget.sessionId},
      );
      final tab = _TerminalTab(
        ++_sequence,
        data['terminalId'] as String,
        data['cwd'] as String? ?? '',
      );
      if (!_connected) {
        unawaited(_close(tab));
        return;
      }
      tab.append(data);
      setState(() {
        _tabs.add(tab);
        _select(tab);
      });
      unawaited(_read(tab));
    } catch (error) {
      if (mounted) {
        setState(() {
          _failure =
              error is DwoRpcException && error.code == 'permission_denied'
              ? context.tr('请在电脑的「设备与连接 → 管理授权」中为这台手机选择「允许终端」，然后点右上角的加号重试。')
              : context.tr('无法启动终端，请确认电脑在线且工作区目录仍存在。');
        });
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _read(_TerminalTab tab) async {
    final rpc = _transport!.rpc;
    while (_connected && tab.available) {
      try {
        final data = await rpc.call(
          'terminal.read',
          params: {'terminalId': tab.id},
        );
        if (!_connected || !tab.available) return;
        final chunk = data['output'] as String? ?? '';
        if (chunk.isNotEmpty || data['exited'] == true) {
          tab.append(data);
          if (tab == _active) setState(() {});
        }
        if (!tab.exited) {
          await Future<void>.delayed(
            Duration(milliseconds: chunk.isEmpty ? 120 : 40),
          );
        }
      } catch (error) {
        if (_connected && tab.available) {
          setState(() => tab.error = error.toString());
        }
        return;
      }
    }
  }

  Future<void> _send(String suffix, {bool flush = true}) async {
    final tab = _active;
    if (tab == null || !tab.available || tab.writing || !_connected) return;
    final input = (flush ? _input.text : '') + suffix;
    if (utf8.encode(input).length > 16 * 1024) {
      showDwoToast(context, context.tr('命令过长，请缩短后重试。'), isError: true);
      return;
    }
    if (flush || suffix == '\x03' || suffix == '\x1b') _input.clear();
    setState(() => tab.writing = true);
    try {
      await _transport!.rpc.call(
        'terminal.write',
        params: {'terminalId': tab.id, 'input': input},
      );
    } catch (error) {
      if (_connected && tab.available) {
        setState(() => tab.error = error.toString());
      }
    } finally {
      if (mounted && !tab.closed) setState(() => tab.writing = false);
    }
  }

  void _insertSlash() {
    final range = _input.selection;
    final start = range.isValid ? range.start : _input.text.length;
    _input.value = TextEditingValue(
      text: _input.text.replaceRange(
        start,
        range.isValid ? range.end : start,
        '/',
      ),
      selection: TextSelection.collapsed(offset: start + 1),
    );
    _focus.requestFocus();
  }

  void _switch(int choice) {
    if (choice == -1) {
      final old = _active;
      if (old == null) return;
      unawaited(_close(old));
      setState(() {
        _tabs.remove(old);
        _select(_tabs.lastOrNull);
      });
    } else {
      setState(() => _select(_tabs[choice]));
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final connected =
        _transport != null &&
        identical(ref.watch(daemonConnectionProvider), _transport);
    final tab = _active;
    final enabled = connected && tab != null && tab.available && !tab.writing;
    final status = !connected
        ? '连接已断开'
        : tab?.exited == true
        ? '已退出'
        : tab?.error != null
        ? '连接失败'
        : '已连接';
    final issue = !connected
        ? '连接已断开，请返回会话后重新打开终端。'
        : !_permitted
        ? '请使用支持独立终端的电脑端，通过「生成邀请」配对后在「管理授权」中开启终端。'
        : _failure ?? tab?.error;
    final canOpen = connected && _permitted && !_opening && _tabs.length < 4;
    return _ShellFrame(
      title: context.tr('终端'),
      subtitle: [
        if (tab?.cwd.isNotEmpty == true) tab!.cwd,
        if (_transport != null) _transport.profile.name,
      ].join('   '),
      action: MobileCircleButton(
        icon: FLucideIcons.plus,
        tooltip: context.tr('新建终端'),
        onPressed: canOpen ? _open : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (tab != null)
            Row(
              children: [
                PopupMenuButton<int>(
                  tooltip: context.tr('切换终端'),
                  onSelected: _switch,
                  itemBuilder: (_) => [
                    for (final (i, t) in _tabs.indexed)
                      CheckedPopupMenuItem(
                        value: i,
                        checked: t == tab,
                        child: Text('${context.tr("终端")} ${t.number}'),
                      ),
                    const PopupMenuDivider(),
                    PopupMenuItem(
                      value: -1,
                      child: Text(
                        context.tr('关闭当前终端'),
                        style: TextStyle(color: dwo.chatDiffDelText),
                      ),
                    ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 10,
                    ),
                    decoration: _outline(context),
                    child: Row(
                      spacing: 7,
                      children: [
                        Icon(
                          FLucideIcons.squareTerminal,
                          size: 16,
                          color: dwo.textPrimary,
                        ),
                        Text(
                          '${context.tr("终端")} ${tab.number}',
                          style: DwoText.bodySmall.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                        Icon(
                          FLucideIcons.chevronDown,
                          size: 15,
                          color: dwo.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
                const Spacer(),
                if (_opening)
                  const _Working()
                else
                  Text(
                    context.tr(status),
                    style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                  ),
              ],
            ),
          if (issue != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                context.tr(issue),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: DwoText.bodySmall.copyWith(color: dwo.warning),
              ),
            ),
          if (tab == null)
            Expanded(
              child: Center(
                child: _opening
                    ? const _Working()
                    : canOpen
                    ? TextButton(
                        onPressed: _open,
                        child: Text(context.tr('新建终端')),
                      )
                    : const SizedBox.shrink(),
              ),
            )
          else ...[
            const SizedBox(height: 12),
            Expanded(
              child: _Transcript(key: ValueKey(tab.id), text: tab.text),
            ),
            if (!tab.exited) ...[
              Row(
                children: [
                  for (final (label, seq) in const [
                    ('Esc', '\x1b'),
                    ('Ctrl+C', '\x03'),
                    ('Tab', '\t'),
                    ('↑', '\x1b[A'),
                    ('↓', '\x1b[B'),
                    ('/', '/'),
                  ])
                    Expanded(
                      flex: label == 'Ctrl+C' ? 14 : 10,
                      child: TextButton(
                        onPressed: enabled
                            ? () => seq == '/'
                                  ? _insertSlash()
                                  : _send(seq, flush: seq == '\t')
                            : null,
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(0, 44),
                          foregroundColor: dwo.textPrimary,
                        ),
                        child: Text(label, style: DwoText.bodySmall),
                      ),
                    ),
                ],
              ),
              Container(
                padding: const EdgeInsets.only(left: 16, right: 5),
                decoration: _outline(context),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        focusNode: _focus,
                        enabled: tab.available && connected,
                        autocorrect: false,
                        enableSuggestions: false,
                        style: _mono(context),
                        smartQuotesType: SmartQuotesType.disabled,
                        smartDashesType: SmartDashesType.disabled,
                        textInputAction: TextInputAction.send,
                        onEditingComplete: () {},
                        onSubmitted: (_) => _send('\r'),
                        decoration: InputDecoration.collapsed(
                          hintText: context.tr('输入命令…'),
                          hintStyle: DwoText.bodySmall.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                    ),
                    MobileCircleButton(
                      icon: FLucideIcons.arrowUp,
                      tooltip: context.tr('发送命令'),
                      accent: true,
                      onPressed: enabled ? () => _send('\r') : null,
                    ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
