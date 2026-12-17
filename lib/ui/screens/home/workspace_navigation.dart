import 'package:material_ui/material_ui.dart';

import '../../../app/app_l10n.dart';
import '../../../app/theme.dart';
import '../../../services/desktop_window_service.dart';
import '../../widgets/clade_ui.dart';
import 'sliding_pill_row.dart';
import 'workspace_tab_deck.dart';

/// Clade `.mast` 52px top masthead: serif wordmark + horizontal sliding pill nav + tools.
class WorkspaceMasthead extends StatelessWidget {
  const WorkspaceMasthead({
    super.key,
    required this.isCompactMast,
    required this.activeTab,
    required this.onSelectTab,
    required this.onOpenChat,
    required this.onOpenDrawer,
    required this.onSearch,
    required this.updateVersion,
    required this.onOpenUpdate,
    required this.needsProvider,
    required this.onToggleTheme,
  });

  final bool isCompactMast;
  final WorkspaceTab activeTab;
  final ValueChanged<WorkspaceTab> onSelectTab;
  final VoidCallback onOpenChat;
  final VoidCallback onOpenDrawer;
  final VoidCallback onSearch;
  final String? updateVersion;
  final VoidCallback onOpenUpdate;
  final bool needsProvider;
  final VoidCallback onToggleTheme;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final isDark = context.isDarkMode;
    final showSearchLabel = MediaQuery.sizeOf(context).width >= 980;

    final showWindowsControls = DesktopWindowService.isWindowsDesktop;
    final reserveMacTrafficLights = DesktopWindowService.isMacOSDesktop;

    final wordmarkText = Text(
      'DearFriend',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: CladeFonts.serif(
        context,
        size: isCompactMast ? 18.5 : 21,
        letterSpacing: -0.45,
        color: warm.ink,
      ),
    );
    final wordmark = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onOpenChat,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: isCompactMast ? 22 : 24,
              height: isCompactMast ? 22 : 24,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6.5),
                border: Border.all(
                  color: warm.hairline,
                  width: 0.6,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.asset(
                'assets/icon/app_icon.png',
                fit: BoxFit.cover,
                filterQuality: FilterQuality.high,
              ),
            ),
            const SizedBox(width: 9),
            if (isCompactMast) Flexible(child: wordmarkText) else wordmarkText,
          ],
        ),
      ),
    );

    return DesktopWindowDragBar(
      height: 52,
      padding: EdgeInsets.only(
        left: reserveMacTrafficLights
            ? 76
            : (isCompactMast ? 12 : 22),
        right: showWindowsControls ? 10 : (isCompactMast ? 12 : 22),
      ),
      decoration: BoxDecoration(
        color: warm.canvas,
        border: Border(bottom: BorderSide(color: warm.hairlineSoft)),
      ),
      child: Row(
        children: [
          if (isCompactMast && activeTab == WorkspaceTab.chat) ...[
            CladeCircleButton(
              icon: Icons.menu_rounded,
              tooltip: l10n.friendsListTooltip,
              size: 30,
              onTap: onOpenDrawer,
            ),
            const SizedBox(width: 8),
          ],
          // Serif wordmark: in compact mode, give it the full middle flex
          // slot instead of splitting width 50/50 with a trailing Spacer.
          if (isCompactMast)
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: wordmark,
              ),
            )
          else
            wordmark,
          if (!isCompactMast) ...[
            const SizedBox(width: 24),
            RepaintBoundary(
              child: _MastNavBar(
                labels: [
                  l10n.navChat,
                  l10n.navFriends,
                  l10n.navMemory,
                  l10n.navSettings,
                ],
                activeIndex: activeTab.index,
                onSelect: (index) => onSelectTab(WorkspaceTab.values[index]),
              ),
            ),
            const Spacer(),
          ] else
            const SizedBox(width: 8),

          // Right .mast-tools
          if (!isCompactMast) ...[
            _MastSearchButton(
              showLabel: showSearchLabel,
              onTap: onSearch,
            ),
            const SizedBox(width: 8),
          ] else ...[
            CladeCircleButton(
              icon: Icons.search_rounded,
              tooltip: l10n.quickSearchTooltip,
              size: 30,
              onTap: onSearch,
            ),
            const SizedBox(width: 6),
          ],
          if (updateVersion != null) ...[
            if (!isCompactMast)
              CladePillBadge(
                label: l10n.updateAvailableBadge(
                  updateVersion!,
                ),
                icon: Icons.system_update_alt_rounded,
                accent: true,
                mono: true,
                onTap: onOpenUpdate,
              )
            else
              CladeCircleButton(
                icon: Icons.system_update_alt_rounded,
                tooltip: l10n.updateAvailableBadge(
                  updateVersion!,
                ),
                size: 30,
                active: true,
                onTap: onOpenUpdate,
              ),
            SizedBox(width: isCompactMast ? 6 : 8),
          ],
          if (needsProvider) ...[
            CladeCircleButton(
              icon: Icons.key_outlined,
              tooltip: l10n.noApiWarningTooltip,
              size: isCompactMast ? 30 : 32,
              warning: true,
              onTap: () => onSelectTab(WorkspaceTab.settings),
            ),
            SizedBox(width: isCompactMast ? 6 : 8),
          ],
          CladeCircleButton(
            icon: isDark
                ? Icons.wb_sunny_outlined
                : Icons.dark_mode_outlined,
            tooltip: isDark
                ? l10n.switchToLightTooltip
                : l10n.switchToDarkTooltip,
            size: isCompactMast ? 30 : 32,
            onTap: onToggleTheme,
          ),
          if (showWindowsControls) const DesktopWindowControls(),
        ],
      ),
    );
  }
}

/// Mobile / narrow bottom workspace bar harmonized with Clade's hairline aesthetic.
class WorkspaceBottomNav extends StatelessWidget {
  const WorkspaceBottomNav({
    super.key,
    required this.activeTab,
    required this.onSelectTab,
  });

  final WorkspaceTab activeTab;
  final ValueChanged<WorkspaceTab> onSelectTab;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _MobileBottomNav(
      items: [
        (l10n.navChat, Icons.chat_bubble_outline_rounded),
        (l10n.navFriends, Icons.style_outlined),
        (l10n.navMemory, Icons.bookmark_border_rounded),
        (l10n.navSettings, Icons.tune_rounded),
      ],
      activeIndex: activeTab.index,
      onSelect: (index) => onSelectTab(WorkspaceTab.values[index]),
    );
  }
}

/// Desktop masthead horizontal navigation bar with a continuous sliding active
/// pill and scalar-driven hover/text transitions so theme switches stay locked
/// in step with [MaterialApp]'s theme animation.
class _MastNavBar extends StatefulWidget {
  const _MastNavBar({
    required this.labels,
    required this.activeIndex,
    required this.onSelect,
  });

  final List<String> labels;
  final int activeIndex;
  final ValueChanged<int> onSelect;

  @override
  State<_MastNavBar> createState() => _MastNavBarState();
}

class _MastNavBarState extends State<_MastNavBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slideController;
  late final CurvedAnimation _curvedSlide;
  late int _fromIndex;
  late int _toIndex;
  int _transitionId = 0;

  @override
  void initState() {
    super.initState();
    _fromIndex = widget.activeIndex;
    _toIndex = widget.activeIndex;
    _slideController = AnimationController(
      vsync: this,
      duration: CladeMotion.base,
      value: 1.0,
    );
    _curvedSlide = CurvedAnimation(
      parent: _slideController,
      curve: CladeMotion.editorial,
    );
  }

  @override
  void didUpdateWidget(covariant _MastNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activeIndex != oldWidget.activeIndex) {
      _fromIndex = oldWidget.activeIndex;
      _toIndex = widget.activeIndex;
      _transitionId++;
      _slideController.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _curvedSlide.dispose();
    _slideController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    // Consume hits across the narrow 4px gaps between tabs so quick clicks
    // never fall through to DesktopWindowDragBar underneath.
    return Listener(
      behavior: HitTestBehavior.opaque,
      child: AnimatedBuilder(
        animation: _curvedSlide,
        builder: (context, _) {
          return SlidingPillRow(
            fromIndex: _fromIndex,
            toIndex: _toIndex,
            progress: _curvedSlide.value,
            transitionId: _transitionId,
            spacing: 4,
            children: [
              IgnorePointer(
                child: DecoratedBox(
                  key: const ValueKey<String>('mast-nav-active-pill'),
                  decoration: BoxDecoration(
                    color: warm.surfaceCard,
                    borderRadius: BorderRadius.circular(CladeRadius.control),
                  ),
                ),
              ),
              for (var i = 0; i < widget.labels.length; i++)
                _MastNavTabItem(
                  label: widget.labels[i],
                  active: i == widget.activeIndex,
                  onTap: () => widget.onSelect(i),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _MastNavTabItem extends StatefulWidget {
  const _MastNavTabItem({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_MastNavTabItem> createState() => _MastNavTabItemState();
}

class _MastNavTabItemState extends State<_MastNavTabItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          builder: (context, hoverT, _) {
            return TweenAnimationBuilder<double>(
              tween: Tween<double>(end: widget.active ? 1.0 : 0.0),
              duration: CladeMotion.base,
              curve: CladeMotion.editorial,
              builder: (context, activeT, _) {
                final hoverAlpha = hoverT * (1.0 - activeT);
                final hoverBg = warm.surfaceSoft.withValues(
                  alpha: warm.surfaceSoft.a * hoverAlpha,
                );
                final inactiveColor =
                    Color.lerp(warm.muted, warm.bodyStrong, hoverT)!;
                final textColor =
                    Color.lerp(inactiveColor, warm.ink, activeT)!;
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6.5,
                  ),
                  decoration: BoxDecoration(
                    color: hoverBg,
                    borderRadius: BorderRadius.circular(CladeRadius.control),
                  ),
                  child: Text(
                    widget.label,
                    style: TextStyle(
                      color: textColor,
                      fontSize: 13.5,
                      fontWeight: FontWeight.lerp(
                        FontWeight.w400,
                        FontWeight.w500,
                        activeT,
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// Mobile / narrow bottom navigation bar sharing the same smooth sliding pill
/// and theme-synchronized transitions as [_MastNavBar].
class _MobileBottomNav extends StatefulWidget {
  const _MobileBottomNav({
    required this.items,
    required this.activeIndex,
    required this.onSelect,
  });

  final List<(String, IconData)> items;
  final int activeIndex;
  final ValueChanged<int> onSelect;

  @override
  State<_MobileBottomNav> createState() => _MobileBottomNavState();
}

class _MobileBottomNavState extends State<_MobileBottomNav>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slideController;
  late final CurvedAnimation _curvedSlide;
  late int _fromIndex;
  late int _toIndex;
  int _transitionId = 0;

  @override
  void initState() {
    super.initState();
    _fromIndex = widget.activeIndex;
    _toIndex = widget.activeIndex;
    _slideController = AnimationController(
      vsync: this,
      duration: CladeMotion.base,
      value: 1.0,
    );
    _curvedSlide = CurvedAnimation(
      parent: _slideController,
      curve: CladeMotion.editorial,
    );
  }

  @override
  void didUpdateWidget(covariant _MobileBottomNav oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activeIndex != oldWidget.activeIndex) {
      _fromIndex = oldWidget.activeIndex;
      _toIndex = widget.activeIndex;
      _transitionId++;
      _slideController.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _curvedSlide.dispose();
    _slideController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Container(
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
      decoration: BoxDecoration(
        color: warm.canvas,
        border: Border(top: BorderSide(color: warm.hairlineSoft)),
      ),
      child: AnimatedBuilder(
        animation: _curvedSlide,
        builder: (context, _) {
          return SlidingPillRow(
            fromIndex: _fromIndex,
            toIndex: _toIndex,
            progress: _curvedSlide.value,
            transitionId: _transitionId,
            spacing: 6,
            expandItems: true,
            children: [
              IgnorePointer(
                child: DecoratedBox(
                  key: const ValueKey<String>('mobile-nav-active-pill'),
                  decoration: BoxDecoration(
                    color: warm.surfaceCard,
                    borderRadius:
                        BorderRadius.circular(CladeRadius.control + 2),
                  ),
                ),
              ),
              for (var i = 0; i < widget.items.length; i++)
                _MobileBottomNavItem(
                  label: widget.items[i].$1,
                  icon: widget.items[i].$2,
                  active: i == widget.activeIndex,
                  onTap: () => widget.onSelect(i),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _MobileBottomNavItem extends StatelessWidget {
  const _MobileBottomNavItem({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: active ? 1.0 : 0.0),
        duration: CladeMotion.base,
        curve: CladeMotion.editorial,
        builder: (context, activeT, _) {
          final iconColor = Color.lerp(warm.muted, warm.primary, activeT)!;
          final labelColor = Color.lerp(warm.muted, warm.ink, activeT)!;
          return Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: iconColor),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  color: labelColor,
                  fontSize: 11,
                  fontWeight: FontWeight.lerp(
                    FontWeight.w400,
                    FontWeight.w500,
                    activeT,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _MastSearchButton extends StatefulWidget {
  const _MastSearchButton({
    required this.showLabel,
    required this.onTap,
  });

  final bool showLabel;
  final VoidCallback onTap;

  @override
  State<_MastSearchButton> createState() => _MastSearchButtonState();
}

class _MastSearchButtonState extends State<_MastSearchButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          builder: (context, hoverT, child) {
            return Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: Color.lerp(warm.inputBg, warm.surfaceSoft, hoverT)!,
                borderRadius: BorderRadius.circular(CladeRadius.control),
                border: Border.all(color: warm.hairline),
              ),
              child: child,
            );
          },
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_rounded, size: 14.5, color: warm.mutedSoft),
              if (widget.showLabel) ...[
                const SizedBox(width: 7),
                Text(
                  l10n.quickJumpHint,
                  style: TextStyle(color: warm.mutedSoft, fontSize: 12.5),
                ),
                const SizedBox(width: 14),
              ] else
                const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: warm.surfaceSoft,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: warm.hairline),
                ),
                child: Text(
                  CladeFonts.isMacOSDesktop ? '⌘ K' : 'Ctrl K',
                  style: CladeFonts.mono(
                    context,
                    size: 10,
                    color: warm.mutedSoft,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
