import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';

enum WorkspaceTab { chat, friends, memory, settings }

/// Lazily mounts each workspace tab on first visit and keeps visited tabs
/// alive in an offstage pool so switching between Chat, Friends, Memory, and
/// Settings never tears down or rebuilds heavy subtrees from scratch.
class WorkspaceTabDeck extends StatefulWidget {
  const WorkspaceTabDeck({
    super.key,
    required this.activeTab,
    required this.tabBuilder,
  });

  final WorkspaceTab activeTab;
  final Widget Function(BuildContext context, WorkspaceTab tab) tabBuilder;

  @override
  State<WorkspaceTabDeck> createState() => _WorkspaceTabDeckState();
}

class _WorkspaceTabDeckState extends State<WorkspaceTabDeck>
    with SingleTickerProviderStateMixin {
  final Set<WorkspaceTab> _visitedTabs = <WorkspaceTab>{};
  final Map<WorkspaceTab, Widget> _cachedWidgets = <WorkspaceTab, Widget>{};
  final Map<WorkspaceTab, ThemeData> _frozenThemes =
      <WorkspaceTab, ThemeData>{};

  late WorkspaceTab _currentTab;
  WorkspaceTab? _outgoingTab;
  late final AnimationController _fadeController;
  late final CurvedAnimation _fadeCurve;

  @override
  void initState() {
    super.initState();
    _currentTab = widget.activeTab;
    _visitedTabs.add(_currentTab);
    _fadeController = AnimationController(
      vsync: this,
      duration: CladeMotion.page,
      value: 1.0,
    )..addStatusListener(_handleFadeStatus);
    _fadeCurve = CurvedAnimation(
      parent: _fadeController,
      curve: CladeMotion.editorial,
    );
  }

  void _handleFadeStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _outgoingTab != null) {
      setState(() => _outgoingTab = null);
    }
  }

  @override
  void didUpdateWidget(covariant WorkspaceTabDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activeTab != _currentTab) {
      _outgoingTab = _currentTab;
      _currentTab = widget.activeTab;
      _visitedTabs.add(_currentTab);
      _fadeController.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _fadeController.removeStatusListener(_handleFadeStatus);
    _fadeCurve.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final liveTheme = Theme.of(context);
    final isTransitioning = _outgoingTab != null && _fadeController.isAnimating;

    // Keep hidden offstage tabs at the bottom, the stationary outgoing tab
    // directly underneath, and the incoming active tab on top so it fades in
    // cleanly over an opaque backing without ghosting.
    final orderedTabs = <WorkspaceTab>[
      for (final tab in WorkspaceTab.values)
        if (_visitedTabs.contains(tab) &&
            tab != _currentTab &&
            (!isTransitioning || tab != _outgoingTab))
          tab,
      if (isTransitioning && _outgoingTab != null) _outgoingTab!,
      _currentTab,
    ];

    return Stack(
      fit: StackFit.expand,
      children: [
        for (final tab in orderedTabs)
          _buildTabSlot(
            context,
            tab: tab,
            liveTheme: liveTheme,
            isActive: tab == _currentTab,
            isOutgoing: isTransitioning && tab == _outgoingTab,
            isTransitioning: isTransitioning,
          ),
      ],
    );
  }

  Widget _buildTabSlot(
    BuildContext context, {
    required WorkspaceTab tab,
    required ThemeData liveTheme,
    required bool isActive,
    required bool isOutgoing,
    required bool isTransitioning,
  }) {
    final isVisible = isActive || isOutgoing;

    // Only refresh the active tab's widget and visible tabs' ThemeData so
    // offstage tabs never burn CPU rebuilding on active-tab or theme frames.
    if (isActive || !_cachedWidgets.containsKey(tab)) {
      _cachedWidgets[tab] = widget.tabBuilder(context, tab);
    }
    if (isVisible) {
      _frozenThemes[tab] = liveTheme;
    }
    final tabTheme = _frozenThemes[tab] ?? liveTheme;
    final tabWarm = tabTheme.extension<WarmPalette>() ?? context.warm;

    return KeyedSubtree(
      key: ValueKey<WorkspaceTab>(tab),
      child: Offstage(
        offstage: !isVisible,
        child: TickerMode(
          enabled: isActive,
          child: ExcludeFocus(
            excluding: !isActive,
            child: IgnorePointer(
              ignoring: !isActive,
              child: FadeTransition(
                opacity: (isActive && isTransitioning)
                    ? _fadeCurve
                    : kAlwaysCompleteAnimation,
                child: RepaintBoundary(
                  child: Theme(
                    data: tabTheme,
                    child: ColoredBox(
                      color: tabWarm.canvas,
                      child: _cachedWidgets[tab]!,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
