import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import '../design/components/dwo_icon_button.dart';
import '../design/components/dwo_scroll_behavior.dart';
import '../design/components/dwo_window_controls.dart';
import '../design/dwo_theme.dart';
import '../design/tokens/dwo_metrics.dart';
import '../design/tokens/dwo_typography.dart';
import '../features/settings/widget/dwo_font_scale.dart';
import '../l10n/dwo_l10n.dart';
import 'linux_window_frame.dart';
import 'startup_window.dart';
import 'toast.dart';
import 'window_drag_regions.dart';
import 'window_glass.dart';
import 'window_link.dart';

/// An independent native surface, with no shell, notifications or daemon
/// lifecycle of its own. The host decides what the window is allowed to show.
abstract interface class DwoWindowContent {
  Widget get actions;
  Widget get body;
  void receive(WindowMessage message);
  void dispose();
}

const _minimum = Size(328, 200);

/// Discard an unreachable position when an external monitor is unplugged.
/// The window manager and screen retriever both expose logical coordinates.
Rect? restoreWindowBounds(Object? stored, Iterable<Rect> displays) {
  if (stored is! List ||
      stored.length != 4 ||
      !stored.every((e) => e is num && e.isFinite)) {
    return null;
  }
  final v = stored.cast<num>().map((n) => n.toDouble()).toList();
  if (v[2] <= 0 || v[3] <= 0) return null;
  final saved = Rect.fromLTWH(v[0], v[1], v[2], v[3]);
  final title = Rect.fromLTWH(
    saved.left,
    saved.top,
    math.max(_minimum.width, saved.width),
    40,
  );
  for (final area in displays) {
    final hit = area.intersect(title);
    if (hit.width < 80 || hit.height < 12) continue;
    final width = math.min(area.width, math.max(_minimum.width, saved.width));
    final height = math.min(
      area.height,
      math.max(_minimum.height, saved.height),
    );
    return Rect.fromLTWH(
      saved.left.clamp(area.left, math.max(area.left, area.right - width)),
      saved.top.clamp(area.top, math.max(area.top, area.bottom - height)),
      width,
      height,
    );
  }
  return null;
}

Future<Rect?> _restore(Object? bounds) async {
  if (bounds == null) return null;
  try {
    final displays = await screenRetriever.getAllDisplays();
    return restoreWindowBounds(
      bounds,
      displays.map(
        (d) => (d.visiblePosition ?? Offset.zero) & (d.visibleSize ?? d.size),
      ),
    );
  } catch (_) {
    return null;
  }
}

Brightness _brightness(WindowMessage style, Brightness system) =>
    switch (style['theme']) {
      'light' => Brightness.light,
      'dark' => Brightness.dark,
      _ => system,
    };

Future<void> runAuxiliaryWindow(
  DwoWindowContent Function(
    WindowMessage initial,
    DwoWindowLink link,
    ValueChanged<String> notify,
  )
  create,
) async {
  final link = await DwoWindowLink.connect();
  final messages = StreamIterator(link.messages);
  if (!await messages.moveNext().timeout(const Duration(seconds: 15))) return;
  final initial = messages.current;
  final title = initial['title'] as String;
  final style = initial['style'] as WindowMessage;
  final dark =
      _brightness(
        style,
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
      ) ==
      Brightness.dark;
  final container = ProviderContainer();
  DwoWindowContent makeContent(WindowMessage message) => create(
    message,
    link,
    (s) => container.read(toastProvider.notifier).show(DwoL10n.translate(s)),
  );
  final current = ValueNotifier((
    title: title,
    style: style,
    content: makeContent(initial),
  ));
  await windowManager.ensureInitialized();
  if (Platform.isWindows) await DwoStartupWindow.prepare();
  final bounds = await _restore(initial['bounds']);
  await windowManager.waitUntilReadyToShow(
    WindowOptions(
      size: bounds?.size ?? const Size(680, 620),
      minimumSize: _minimum,
      center: bounds == null,
      title: title,
      titleBarStyle: TitleBarStyle.hidden,
      backgroundColor: Colors.transparent,
    ),
  );
  if (bounds != null) await windowManager.setBounds(bounds);
  if (Platform.isWindows || Platform.isMacOS) {
    await DwoWindowGlass.enable(dark: dark);
  }
  final app = UncontrolledProviderScope(
    container: container,
    child: ValueListenableBuilder(
      valueListenable: current,
      builder: (context, value, _) => DwoWindowApp(
        title: value.title,
        style: value.style,
        content: value.content,
        send: link.send,
      ),
    ),
  );
  runApp(Platform.isLinux ? DwoLinuxWindowFrame(child: app) : app);
  await windowManager.show();
  await WidgetsBinding.instance.endOfFrame;
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  await DwoWindowGlass.reapply(dark: dark);
  if (Platform.isWindows) await DwoStartupWindow.reveal();
  await windowManager.focus();
  link.send({'type': 'ready'});
  link.send({'type': 'visible', 'value': true});
  try {
    while (await messages.moveNext()) {
      final event = messages.current;
      final previous = current.value;
      switch (event['type']) {
        case 'focus':
          if (await windowManager.isMinimized()) await windowManager.restore();
          await windowManager.show();
          await windowManager.focus();
        case 'style':
          current.value = (
            title: previous.title,
            style: event['style'] as WindowMessage,
            content: previous.content,
          );
        case 'title':
        case 'replace':
          final definition = event['content'] as WindowMessage?;
          final name = (definition ?? event)['title'] as String;
          final content = definition == null
              ? previous.content
              : makeContent(definition);
          current.value = (
            title: name,
            style: previous.style,
            content: content,
          );
          if (definition != null) {
            // The outgoing view still has listeners until this frame ends.
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => previous.content.dispose(),
            );
          }
          if (name != previous.title) await windowManager.setTitle(name);
        default:
          previous.content.receive(event);
      }
    }
  } finally {
    link.close();
    current.value.content.dispose();
    current.dispose();
  }
}

/// Host theme, language and interface scale follow the main window live.
class DwoWindowApp extends StatelessWidget {
  const DwoWindowApp({
    super.key,
    required this.title,
    required this.style,
    required this.content,
    required this.send,
  });
  final String title;
  final WindowMessage style;
  final DwoWindowContent content;
  final ValueChanged<WindowMessage> send;

  @override
  Widget build(BuildContext context) {
    final brightness = _brightness(
      style,
      MediaQuery.platformBrightnessOf(context),
    );
    final language = DwoLanguage.fromCode(style['language'] as String?);
    DwoL10n.active = language;
    final scale = dwoUiFontScale(style['fontSize'] as int);
    unawaited(DwoWindowGlass.apply(dark: brightness == Brightness.dark));
    return MaterialApp(
      title: title,
      debugShowCheckedModeBanner: false,
      theme: dwoMaterialTheme(brightness),
      scrollBehavior: const DwoScrollBehavior(),
      locale: language.locale,
      supportedLocales: [for (final l in DwoLanguage.values) l.locale],
      localizationsDelegates: dwoLocalizationDelegates,
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: DwoScaledTextScaler(media.textScaler, scale),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Stack(
              fit: StackFit.expand,
              children: [?child, const DwoToastLayer()],
            ),
          ),
        );
      },
      home: _WindowFrame(title: title, content: content, send: send),
    );
  }
}

class _WindowFrame extends StatefulWidget {
  const _WindowFrame({
    required this.title,
    required this.content,
    required this.send,
  });
  final String title;
  final DwoWindowContent content;
  final ValueChanged<WindowMessage> send;
  @override
  State<_WindowFrame> createState() => _WindowFrameState();
}

class _WindowFrameState extends State<_WindowFrame> with WindowListener {
  bool pinned = false, minimized = false;
  Timer? _save;
  final _title = GlobalKey(debugLabel: 'window-title-drag');
  final _dragRegions = DwoWindowDragRegions();
  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    _save?.cancel();
    _dragRegions.dispose();
    windowManager.removeListener(this);
    super.dispose();
  }

  void _visible(bool visible) {
    if (!mounted || minimized == !visible) return;
    setState(() => minimized = !visible);
    widget.send({'type': 'visible', 'value': visible});
  }

  @override
  void onWindowMinimize() => _visible(false);
  @override
  void onWindowRestore() => _visible(true);
  @override
  void onWindowFocus() => _visible(true);

  @override
  void onWindowMove() => _saveSoon();
  @override
  void onWindowResize() => _saveSoon();
  @override
  void onWindowMoved() => _saveSoon(Duration.zero);
  @override
  void onWindowResized() => _saveSoon(Duration.zero);

  void _saveSoon([Duration delay = const Duration(milliseconds: 220)]) {
    _save?.cancel();
    _save = Timer(delay, () async {
      try {
        if (minimized ||
            await windowManager.isMaximized() ||
            await windowManager.isFullScreen()) {
          return;
        }
        final b = await windowManager.getBounds();
        if (mounted && !minimized && b.width > 0 && b.height > 0) {
          widget.send({
            'type': 'bounds',
            'value': [b.left, b.top, b.width, b.height],
          });
        }
      } catch (_) {
        // The native window may already be closing.
      }
    });
  }

  Future<void> _pin() async {
    try {
      await windowManager.setAlwaysOnTop(!pinned);
      final value = await windowManager.isAlwaysOnTop();
      if (mounted) setState(() => pinned = value);
    } catch (_) {
      if (mounted) {
        showDwoToast(context, context.tr('无法更改窗口置顶状态'), isError: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final pinLabel = context.tr(pinned ? '取消窗口置顶' : '窗口置顶');
    final inset = DwoMetrics.shellFrameInset(
      MediaQuery.devicePixelRatioOf(context),
    );
    return ColoredBox(
      color: DwoWindowGlass.surface(context),
      child: Padding(
        padding: EdgeInsets.all(inset),
        child: ClipRSuperellipse(
          borderRadius: const BorderRadius.all(DwoMetrics.shellFrameCorner),
          child: ColoredBox(
            color: d.surface,
            child: Column(
              children: [
                SizedBox(
                  height: DwoMetrics.shellTitlebarHeight,
                  child: Row(
                    children: [
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            _dragRegions.report(context, [_title]);
                            return DragToMoveArea(
                              key: _title,
                              child: Padding(
                                padding: EdgeInsets.only(
                                  left: Platform.isMacOS ? 84 : 14,
                                  right: 6,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    widget.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: DwoText.rowTitle.copyWith(
                                      color: d.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      widget.content.actions,
                      Tooltip(
                        excludeFromSemantics: true,
                        message: pinLabel,
                        child: DwoIconButton(
                          icon: pinned ? FLucideIcons.pinOff : FLucideIcons.pin,
                          semanticLabel: pinLabel,
                          variant: DwoIconButtonVariant.plain,
                          size: 30,
                          iconSize: 16,
                          color: pinned ? d.accent : d.textSecondary,
                          onPressed: _pin,
                        ),
                      ),
                      const SizedBox(width: 6),
                      const DwoWindowControls(),
                    ],
                  ),
                ),
                Expanded(
                  child: TickerMode(
                    enabled: !minimized,
                    child: widget.content.body,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
