part of 'mobile_sidebar.dart';

class _HomeGlass extends StatelessWidget {
  const _HomeGlass({super.key, required this.child, this.onTap, this.label});
  final Widget child;
  final VoidCallback? onTap;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final dark = context.isDark;
    final outline = Colors.white.withValues(alpha: dark ? .16 : .8);
    const radius = BorderRadius.all(Radius.circular(48));
    final content = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? .19 : .09),
            blurRadius: 18,
            spreadRadius: -4,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Material(
            color: dark ? const Color(0xcb2a374a) : const Color(0xc8ffffff),
            shape: StadiumBorder(side: BorderSide(color: outline, width: .8)),
            clipBehavior: Clip.antiAlias,
            child: onTap == null ? child : InkWell(onTap: onTap, child: child),
          ),
        ),
      ),
    );
    if (label == null) return content;
    return Semantics(label: label, button: true, child: content);
  }
}

class _HomeHeader extends ConsumerWidget {
  const _HomeHeader({
    required this.tab,
    required this.compact,
    required this.grouped,
    required this.onSearch,
    required this.onProject,
    required this.onDevices,
  });

  final _HomeTab tab;
  final bool compact;
  final bool grouped;
  final VoidCallback onSearch, onProject, onDevices;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final daemon = ref.watch(daemonControllerProvider);
    final devices = ref.watch(connectionControllerProvider).asData?.value;
    final host =
        daemon.connection?.profile ??
        devices?.connections.where((d) => d.id == devices.activeId).firstOrNull;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, compact ? 4 : 6, compact ? 14 : 18, 2),
      child: Column(
        children: [
          Row(
            children: [
              Semantics(
                label: 'DwoAgent',
                image: true,
                child: DwoBrandMark(size: compact ? 26 : 28),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: _HomeGlass(
                    key: const ValueKey('mobile-sidebar-host'),
                    label: context.tr('切换电脑'),
                    onTap: onDevices,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 11 : 13,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 6,
                          children: [
                            Icon(
                              FLucideIcons.monitor,
                              size: 16,
                              color: dwo.textPrimary,
                            ),
                            Flexible(
                              child: Text(
                                host?.name ?? context.tr('当前电脑'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: DwoText.body.copyWith(
                                  fontSize: compact ? 13 : 13.5,
                                  color: dwo.textPrimary,
                                ),
                              ),
                            ),
                            Icon(
                              FLucideIcons.chevronDown,
                              size: 14,
                              color: dwo.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(width: compact ? 8 : 10),
              _HomeGlass(
                key: const ValueKey('mobile-sidebar-search'),
                label: context.tr('搜索项目'),
                onTap: onSearch,
                child: SizedBox.square(
                  dimension: 44,
                  child: Icon(
                    FLucideIcons.search,
                    color: dwo.textPrimary,
                    size: 18,
                  ),
                ),
              ),
            ],
          ),
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: compact ? 46 : 50),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    context.tr(tab.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.pageTitle.copyWith(
                      fontSize: compact ? 21 : 22,
                      fontWeight: FontWeight.w600,
                      color: dwo.textPrimary,
                    ),
                  ),
                ),
                if (tab == _HomeTab.projects) ...[
                  _HomeIcon(
                    icon: grouped ? FLucideIcons.list : FLucideIcons.listTree,
                    tooltip: context.tr('切换分组方式'),
                    onPressed: ref
                        .read(shellControllerProvider.notifier)
                        .toggleListMode,
                  ),
                  _HomeIcon(
                    icon: FLucideIcons.folderPlus,
                    tooltip: context.tr('新建项目'),
                    onPressed: onProject,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeIcon extends StatelessWidget {
  const _HomeIcon({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    style: IconButton.styleFrom(
      minimumSize: const Size.square(44),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: Icon(icon, size: 18, color: context.dwo.textPrimary),
  );
}

class _HomeDock extends StatefulWidget {
  const _HomeDock({
    required this.tab,
    required this.onTab,
    required this.onCreate,
    required this.compact,
  });
  final _HomeTab tab;
  final ValueChanged<_HomeTab> onTab;
  final VoidCallback onCreate;
  final bool compact;

  @override
  State<_HomeDock> createState() => _HomeDockState();
}

class _HomeDockState extends State<_HomeDock> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final size = widget.compact ? 56.0 : 60.0;
    final position = _drag ?? widget.tab.index.toDouble();
    final duration = _drag != null || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 230);
    return Row(
      spacing: widget.compact ? 10 : 12,
      children: [
        Expanded(
          child: _HomeGlass(
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: SizedBox(
                height: size - 10,
                child: LayoutBuilder(
                  builder: (context, box) {
                    final slot = box.maxWidth / _HomeTab.values.length;
                    void drag(Offset local) => setState(() {
                      _drag = (local.dx / slot - .5).clamp(0.0, 2.0);
                    });
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: (d) => drag(d.localPosition),
                      onHorizontalDragUpdate: (d) => drag(d.localPosition),
                      onHorizontalDragEnd: (_) {
                        final next =
                            _HomeTab.values[(_drag ?? position).round()];
                        setState(() => _drag = null);
                        widget.onTab(next);
                      },
                      onHorizontalDragCancel: () =>
                          setState(() => _drag = null),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          AnimatedPositioned(
                            left: slot * position,
                            width: slot,
                            top: 0,
                            bottom: 0,
                            curve: Curves.easeOutCubic,
                            duration: duration,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: dwo.accent.withValues(
                                  alpha: context.isDark ? .19 : .12,
                                ),
                                borderRadius: BorderRadius.circular(36),
                              ),
                            ),
                          ),
                          Row(
                            children: [
                              for (final tab in _HomeTab.values)
                                Expanded(
                                  child: _tab(
                                    context,
                                    tab,
                                    tab.index == position.round(),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
        _HomeGlass(
          key: const ValueKey('mobile-home-create'),
          label: context.tr('新建'),
          onTap: widget.onCreate,
          child: SizedBox.square(
            dimension: size,
            child: Icon(FLucideIcons.plus, size: 24, color: dwo.textPrimary),
          ),
        ),
      ],
    );
  }

  Widget _tab(BuildContext context, _HomeTab tab, bool selected) {
    final color = selected ? context.dwo.accent : context.dwo.textPrimary;
    return Semantics(
      selected: selected,
      button: true,
      label: context.tr(tab.title),
      child: InkWell(
        key: ValueKey('mobile-home-${tab.name}'),
        borderRadius: BorderRadius.circular(30),
        onTap: () => widget.onTab(tab),
        child: Center(
          child: ExcludeSemantics(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 2,
                children: [
                  Icon(tab.icon, size: widget.compact ? 18 : 19, color: color),
                  Text(
                    context.tr(tab.title),
                    style: DwoText.hint.copyWith(
                      fontSize: 12,
                      color: color,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
