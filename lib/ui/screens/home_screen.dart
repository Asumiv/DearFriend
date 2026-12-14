import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/persona.dart';
import '../../services/desktop_window_service.dart';
import '../../services/token_estimator.dart';
import '../widgets/chat_composer.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_command_palette.dart';
import '../widgets/clade_ui.dart';
import '../widgets/message_bubble.dart';
import '../widgets/persona_avatar.dart';
import '../widgets/typing_indicator.dart';
import 'memory_screen.dart';
import 'persona_editor_screen.dart';
import 'settings_screen.dart';

enum _WorkspaceTab { chat, friends, memory, settings }

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.nowProvider,
    this.onExitApp,
  });

  /// Optional clock override for deterministic testing of double-back exit.
  final DateTime Function()? nowProvider;

  /// Optional exit callback override for testing (defaults to [SystemNavigator.pop]).
  final VoidCallback? onExitApp;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _doubleBackExitWindow = Duration(seconds: 2);

  final _scrollController = ScrollController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  _WorkspaceTab _activeTab = _WorkspaceTab.chat;
  bool _sidebarOpen = true;
  String? _lastPersonaId;
  int _lastMessageCount = 0;
  String _lastStreamingSnapshot = '';
  int _heroPromptIndex = 0;
  DateTime? _lastBackPressedAt;

  bool get _isAndroidMobile =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  void _handleMobileBackPress() {
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
      _scaffoldKey.currentState?.closeDrawer();
      return;
    }

    final now = (widget.nowProvider ?? DateTime.now)();
    final last = _lastBackPressedAt;
    if (last == null || now.difference(last) > _doubleBackExitWindow) {
      _lastBackPressedAt = now;
      showCladeToast(
        context,
        context.l10n.pressBackAgainToExit,
        icon: Icons.info_outline_rounded,
        duration: _doubleBackExitWindow,
      );
      return;
    }

    _lastBackPressedAt = null;
    (widget.onExitApp ?? SystemNavigator.pop)();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (animate) {
        _scrollController.animateTo(
          target,
          duration: CladeMotion.page,
          curve: CladeMotion.editorial,
        );
      } else {
        _scrollController.jumpTo(target);
      }
    });
  }

  void _openPersonaEditor({Persona? existing}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PersonaEditorScreen(existing: existing),
      ),
    );
  }

  void _toggleQuickTheme(AppState state) {
    final isDark = context.isDarkMode;
    state.setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark);
  }

  void _openCommandPalette(AppState state) {
    final l10n = context.l10n;
    final actions = <CladePaletteAction>[
      ...state.personas.map(
        (p) => CladePaletteAction(
          group: l10n.paletteGroupFriends,
          title: p.name,
          subtitle: p.tagline.isNotEmpty ? p.tagline : l10n.paletteSwitchChatSub,
          persona: p,
          shortcut: p.id == state.activePersonaId ? l10n.current : '↵',
          onSelect: () {
            state.selectPersona(p.id);
            setState(() => _activeTab = _WorkspaceTab.chat);
          },
        ),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupWorkspaces,
        title: l10n.navChat,
        subtitle: l10n.paletteChatSub,
        icon: Icons.chat_bubble_outline_rounded,
        onSelect: () => setState(() => _activeTab = _WorkspaceTab.chat),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupWorkspaces,
        title: l10n.paletteFriendsTitle,
        subtitle: l10n.paletteFriendsSub,
        icon: Icons.style_outlined,
        onSelect: () => setState(() => _activeTab = _WorkspaceTab.friends),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupWorkspaces,
        title: l10n.paletteMemoryTitle,
        subtitle: l10n.paletteMemorySub,
        icon: Icons.bookmark_border_rounded,
        onSelect: () => setState(() => _activeTab = _WorkspaceTab.memory),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupWorkspaces,
        title: l10n.paletteSettingsTitle,
        subtitle: l10n.paletteSettingsSub,
        icon: Icons.tune_rounded,
        onSelect: () => setState(() => _activeTab = _WorkspaceTab.settings),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupActions,
        title: l10n.paletteCompressTitle,
        subtitle: l10n.paletteCompressSub,
        icon: Icons.compress_rounded,
        onSelect: () => _triggerCompressContext(),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupActions,
        title: l10n.createNewFriend,
        subtitle: l10n.paletteNewFriendSub,
        icon: Icons.person_add_outlined,
        onSelect: () => _openPersonaEditor(),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupActions,
        title: context.isDarkMode
            ? l10n.paletteSwitchLightTitle
            : l10n.paletteSwitchDarkTitle,
        subtitle: l10n.paletteThemeToggleSub,
        icon: context.isDarkMode
            ? Icons.wb_sunny_outlined
            : Icons.dark_mode_outlined,
        onSelect: () => _toggleQuickTheme(state),
      ),
    ];

    showCladeCommandPalette(context: context, actions: actions);
  }

  Future<void> _triggerCompressContext() async {
    final state = context.read<AppState>();
    final l10n = context.l10n;
    if (state.isCompressingContext) return;
    try {
      final outcome = await state.compressContextNow(silent: false);
      if (!mounted) return;
      if (outcome.didCompress) {
        showCladeToast(
          context,
          l10n.compressSuccessToast(
            outcome.compressedTurns,
            outcome.newMemoriesCount,
            outcome.archivedOldChunks,
          ),
        );
      } else {
        showCladeToast(context, l10n.compressNothingToast);
      }
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.compressFailToast(e), isError: true);
    }
  }

  Future<void> _openContextStatusModal(AppState state) async {
    final l10n = context.l10n;
    final usage = state.activeContextUsage;
    if (usage == null) return;
    final activeMemCount = state.memories.where((m) => m.enabled).length;

    final action = await showCladeModal<String>(
      context: context,
      title: l10n.contextStatusModalTitle,
      subtitle: l10n.contextStatusModalSub,
      maxWidth: 480,
      bodyBuilder: (ctx) {
        final warm = ctx.warm;
        final t = ctx.l10n;
        final ratio = usage.tokenLimit > 0
            ? (usage.estimatedTokens / usage.tokenLimit).clamp(0.0, 1.0)
            : 0.0;
        final isWarn = usage.isHighUsage;
        final tokenText = usage.tokenLimit > 0
            ? '${TokenEstimator.formatCompact(usage.estimatedTokens)} / ${TokenEstimator.formatCompact(usage.tokenLimit)} tokens'
            : '${TokenEstimator.formatCompact(usage.estimatedTokens)} tokens (${t.contextUnlimited})';

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  t.contextEstimateLabel,
                  style: TextStyle(color: warm.muted, fontSize: 13),
                ),
                const Spacer(),
                CladeMonoTag(label: tokenText, highlight: isWarn),
              ],
            ),
            if (usage.tokenLimit > 0) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 7,
                  backgroundColor: warm.surfaceSoft,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    ratio >= 0.85 ? warm.danger : warm.primary,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                CladeMonoTag(
                  label:
                      '${t.contextRawTurnsLabel}: ${t.turnsCountTag(usage.rawTurnCount)}',
                ),
                CladeMonoTag(
                  label:
                      '${t.contextCompressedChunksLabel}: ${t.chunksCountTag(usage.summaryChunkCount)}',
                  highlight: usage.summaryChunkCount > 0,
                ),
                CladeMonoTag(
                  label:
                      '${t.contextLongTermMemoriesLabel}: $activeMemCount',
                ),
              ],
            ),
            if (usage.droppedTurnCount > 0) ...[
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: warm.primaryWash,
                  borderRadius: BorderRadius.circular(CladeRadius.tooltip),
                  border: Border.all(
                    color: warm.primary.withValues(alpha: 0.35),
                  ),
                ),
                child: Text(
                  t.contextDroppedWarning(usage.droppedTurnCount),
                  style: TextStyle(
                    color: warm.primary,
                    fontSize: 12.5,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ],
        );
      },
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, 'manage'),
          child: Text(ctx.l10n.manageCompressedHistory),
        ),
        FilledButton.icon(
          onPressed: state.isCompressingContext
              ? null
              : () => Navigator.pop(ctx, 'compress'),
          icon: const Icon(Icons.compress_rounded, size: 16),
          label: Text(
            state.isCompressingContext
                ? ctx.l10n.compressingContext
                : ctx.l10n.compressNowButton,
          ),
        ),
      ],
    );

    if (!mounted) return;
    if (action == 'compress') {
      await _triggerCompressContext();
    } else if (action == 'manage') {
      setState(() => _activeTab = _WorkspaceTab.memory);
    }
  }

  Future<void> _confirmClearChat(Persona persona) async {
    final l10n = context.l10n;
    final confirmed = await showCladeModal<bool>(
      context: context,
      title: l10n.clearChatTitle(persona.name),
      subtitle: l10n.clearChatSubtitle,
      maxWidth: 440,
      bodyBuilder: (ctx) => Text(
        ctx.l10n.clearChatBody,
        style: TextStyle(color: ctx.warm.body, fontSize: 14, height: 1.55),
      ),
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(ctx.l10n.cancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: ctx.warm.danger),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ctx.l10n.confirmClear),
        ),
      ],
    );
    if (confirmed == true && mounted) {
      await context.read<AppState>().clearCurrentConversation();
      if (mounted) showCladeToast(context, l10n.chatClearedToast);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final warm = context.warm;

    if (!state.initialized) {
      return Scaffold(
        backgroundColor: warm.canvas,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'DearFriend',
                style: CladeFonts.serif(
                  context,
                  size: 28,
                  letterSpacing: -0.025,
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  color: warm.primary,
                  strokeWidth: 2,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Auto-scroll when switching personas or when new messages/chunks arrive.
    if (_activeTab == _WorkspaceTab.chat &&
        (state.activePersonaId != _lastPersonaId ||
            state.messages.length != _lastMessageCount ||
            state.streamingContent != _lastStreamingSnapshot)) {
      final isBulkSwitch = state.activePersonaId != _lastPersonaId ||
          (state.messages.length - _lastMessageCount).abs() > 2;
      _lastPersonaId = state.activePersonaId;
      _lastMessageCount = state.messages.length;
      _lastStreamingSnapshot = state.streamingContent;
      _scrollToBottom(animate: !isBulkSwitch);
    }

    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 820;
    final isCompactMast = width < 700;

    return PopScope(
      canPop: !_isAndroidMobile,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !_isAndroidMobile) return;
        _handleMobileBackPress();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
              _openCommandPalette(state),
          const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
              _openCommandPalette(state),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            key: _scaffoldKey,
            backgroundColor: warm.canvas,
            drawer: (!isWide && _activeTab == _WorkspaceTab.chat)
                ? Drawer(
                    width: 280,
                    backgroundColor: warm.canvas,
                    shape: Border(right: BorderSide(color: warm.hairline)),
                    child: SafeArea(
                      child: _buildSidebarContent(
                        context,
                        state,
                        closeDrawerOnSelect: true,
                      ),
                    ),
                  )
                : null,
            body: SafeArea(
              child: Column(
                children: [
                  _buildMasthead(
                    context,
                    state,
                    isWide: isWide,
                    isCompactMast: isCompactMast,
                  ),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: CladeMotion.page,
                      switchInCurve: CladeMotion.editorial,
                      switchOutCurve: CladeMotion.editorial,
                      // Keep an identical widget tree shape for incoming and
                      // outgoing tabs so outgoing state (scroll position,
                      // backdrops) stays intact while the incoming tab fades in
                      // with an opaque canvas backing over the stationary old tab.
                      transitionBuilder: (child, animation) {
                        final isIncoming =
                            child.key == ValueKey(_activeTab);
                        return IgnorePointer(
                          ignoring: !isIncoming,
                          child: FadeTransition(
                            opacity: isIncoming
                                ? animation
                                : kAlwaysCompleteAnimation,
                            child: ColoredBox(
                              color: warm.canvas,
                              child: child,
                            ),
                          ),
                        );
                      },
                      child: KeyedSubtree(
                        key: ValueKey(_activeTab),
                        child: switch (_activeTab) {
                          _WorkspaceTab.chat =>
                            _buildChatWorkspace(context, state, isWide: isWide),
                          _WorkspaceTab.friends =>
                            _buildFriendsGallery(context, state),
                          _WorkspaceTab.memory => const MemoryView(),
                          _WorkspaceTab.settings => const SettingsView(),
                        },
                      ),
                    ),
                  ),
                  if (isCompactMast) _buildMobileBottomNav(context),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Clade `.mast` 52px top masthead: serif wordmark + horizontal sliding pill nav + tools.
  Widget _buildMasthead(
    BuildContext context,
    AppState state, {
    required bool isWide,
    required bool isCompactMast,
  }) {
    final warm = context.warm;
    final l10n = context.l10n;
    final isDark = context.isDarkMode;
    final showSearchLabel = MediaQuery.sizeOf(context).width >= 980;

    final showWindowsControls = DesktopWindowService.isWindowsDesktop;
    final reserveMacTrafficLights = DesktopWindowService.isMacOSDesktop;

    return DesktopWindowDragBar(
      child: Container(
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
            if (isCompactMast && _activeTab == _WorkspaceTab.chat) ...[
              CladeCircleButton(
                icon: Icons.menu_rounded,
                tooltip: l10n.friendsListTooltip,
                size: 30,
                onTap: () => _scaffoldKey.currentState?.openDrawer(),
              ),
              const SizedBox(width: 8),
            ],
            // Serif wordmark
            Flexible(
              flex: isCompactMast ? 1 : 0,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => setState(() => _activeTab = _WorkspaceTab.chat),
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
                      Flexible(
                        child: Text(
                          'DearFriend',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: CladeFonts.serif(
                            context,
                            size: isCompactMast ? 18.5 : 21,
                            letterSpacing: -0.45,
                            color: warm.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (!isCompactMast) ...[
              const SizedBox(width: 24),
              _MastNavItem(
                label: l10n.navChat,
                active: _activeTab == _WorkspaceTab.chat,
                onTap: () => setState(() => _activeTab = _WorkspaceTab.chat),
              ),
              _MastNavItem(
                label: l10n.navFriends,
                active: _activeTab == _WorkspaceTab.friends,
                onTap: () => setState(() => _activeTab = _WorkspaceTab.friends),
              ),
              _MastNavItem(
                label: l10n.navMemory,
                active: _activeTab == _WorkspaceTab.memory,
                onTap: () => setState(() => _activeTab = _WorkspaceTab.memory),
              ),
              _MastNavItem(
                label: l10n.navSettings,
                active: _activeTab == _WorkspaceTab.settings,
                onTap: () => setState(() => _activeTab = _WorkspaceTab.settings),
              ),
              const Spacer(),
            ] else
              const Spacer(),

            // Right .mast-tools
            if (!isCompactMast) ...[
              _MastSearchButton(
                showLabel: showSearchLabel,
                onTap: () => _openCommandPalette(state),
              ),
              const SizedBox(width: 8),
            ] else ...[
              CladeCircleButton(
                icon: Icons.search_rounded,
                tooltip: l10n.quickSearchTooltip,
                size: 30,
                onTap: () => _openCommandPalette(state),
              ),
              const SizedBox(width: 6),
            ],
            if (state.providers.isEmpty) ...[
              CladeCircleButton(
                icon: Icons.key_outlined,
                tooltip: l10n.noApiWarningTooltip,
                size: isCompactMast ? 30 : 32,
                warning: true,
                onTap: () => setState(() => _activeTab = _WorkspaceTab.settings),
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
              onTap: () => _toggleQuickTheme(state),
            ),
            if (showWindowsControls) const DesktopWindowControls(),
          ],
        ),
      ),
    );
  }

  /// Mobile / narrow bottom workspace bar harmonized with Clade's hairline aesthetic.
  Widget _buildMobileBottomNav(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final items = [
      (_WorkspaceTab.chat, l10n.navChat, Icons.chat_bubble_outline_rounded),
      (_WorkspaceTab.friends, l10n.navFriends, Icons.style_outlined),
      (_WorkspaceTab.memory, l10n.navMemory, Icons.bookmark_border_rounded),
      (_WorkspaceTab.settings, l10n.navSettings, Icons.tune_rounded),
    ];

    return Container(
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: warm.canvas,
        border: Border(top: BorderSide(color: warm.hairlineSoft)),
      ),
      child: Row(
        children: items.map((item) {
          final active = _activeTab == item.$1;
          return Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _activeTab = item.$1),
              behavior: HitTestBehavior.opaque,
              child: AnimatedContainer(
                duration: CladeMotion.fast,
                curve: CladeMotion.editorial,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: active ? warm.surfaceCard : Colors.transparent,
                  borderRadius: BorderRadius.circular(CladeRadius.control + 2),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      item.$3,
                      size: 18,
                      color: active ? warm.primary : warm.muted,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.$2,
                      style: TextStyle(
                        color: active ? warm.ink : warm.muted,
                        fontSize: 11,
                        fontWeight: active ? FontWeight.w500 : FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  /// Workspace 1: Clade `.studio` split chat layout (left `.toc` + right canvas).
  Widget _buildChatWorkspace(
    BuildContext context,
    AppState state, {
    required bool isWide,
  }) {
    final warm = context.warm;
    return Row(
      children: [
        if (isWide)
          // Animate width only; keep colors static so MaterialApp's Theme
          // transition drives theme switches in lockstep with the rest of UI.
          AnimatedSize(
            duration: CladeMotion.base,
            curve: CladeMotion.editorial,
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: _sidebarOpen ? 248 : 0,
              child: ClipRect(
                child: Container(
                  decoration: BoxDecoration(
                    color: warm.canvas,
                    border: Border(
                      right: BorderSide(color: warm.hairlineSoft),
                    ),
                  ),
                  child: _sidebarOpen
                      ? _buildSidebarContent(
                          context,
                          state,
                          closeDrawerOnSelect: false,
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        Expanded(
          child: _buildChatPane(context, state, isWide: isWide),
        ),
      ],
    );
  }

  /// Left `.toc` persona sidebar.
  Widget _buildSidebarContent(
    BuildContext context,
    AppState state, {
    required bool closeDrawerOnSelect,
  }) {
    final warm = context.warm;
    final l10n = context.l10n;
    final activeId = state.activePersonaId;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 14, 10),
          child: Row(
            children: [
              Text(
                l10n.navFriends,
                style: CladeFonts.mono(
                  context,
                  size: 11.5,
                  color: warm.mutedSoft,
                  letterSpacing: 0.6,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '${state.personas.length}',
                style: CladeFonts.mono(
                  context,
                  size: 11,
                  color: warm.primary,
                ),
              ),
              const Spacer(),
              CladeCircleButton(
                icon: Icons.add_rounded,
                tooltip: l10n.newFriendTooltip,
                size: 28,
                iconSize: 15,
                onTap: () {
                  if (closeDrawerOnSelect) Navigator.pop(context);
                  _openPersonaEditor();
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            itemCount: state.personas.length,
            itemBuilder: (ctx, i) {
              final p = state.personas[i];
              final selected = p.id == activeId;
              return _SidebarPersonaItem(
                persona: p,
                selected: selected,
                onTap: () {
                  state.selectPersona(p.id);
                  if (closeDrawerOnSelect) Navigator.pop(context);
                },
              );
            },
          ),
        ),
        Divider(height: 1, color: warm.hairlineSoft),
        Padding(
          padding: const EdgeInsets.all(12),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () {
                if (closeDrawerOnSelect) Navigator.pop(context);
                setState(() => _activeTab = _WorkspaceTab.settings);
              },
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: warm.surfaceSoft,
                  borderRadius: BorderRadius.circular(CladeRadius.tile),
                  border: Border.all(color: warm.hairline),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: state.activeProvider != null
                            ? warm.success
                            : warm.warning,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            state.activeProvider?.name ?? l10n.unconfiguredApi,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: warm.ink,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            state.activeProvider?.model ??
                                l10n.tapToConfigureApi,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: CladeFonts.mono(
                              context,
                              size: 10.5,
                              color: state.activeProvider != null
                                  ? warm.mutedSoft
                                  : warm.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: warm.mutedSoft,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Right chat canvas pane (clean warm-paper background without decorative flower).
  Widget _buildChatPane(
    BuildContext context,
    AppState state, {
    required bool isWide,
  }) {
    final warm = context.warm;
    final l10n = context.l10n;
    final persona = state.activePersona;

    if (persona == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: CladeEmptyState(
            icon: Icons.chat_bubble_outline_rounded,
            title: l10n.noPersonaTitle,
            subtitle: l10n.noPersonaSubtitle,
            action: FilledButton.icon(
              onPressed: () => _openPersonaEditor(),
              icon: const Icon(Icons.add_rounded, size: 17),
              label: Text(l10n.createFirstFriend),
            ),
          ),
        ),
      );
    }

    final messages = state.messages;
    final activeMemCount = state.memories.where((m) => m.enabled).length;
    final contextUsage = state.activeContextUsage;
    final showContextPill =
        contextUsage != null && MediaQuery.sizeOf(context).width >= 480;

    return Column(
      children: [
        // Minimal editorial chat canvas sub-header
        Container(
          height: 54,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: warm.canvas,
            border: Border(bottom: BorderSide(color: warm.hairlineSoft)),
          ),
          child: Row(
            children: [
              if (isWide) ...[
                CladeCircleButton(
                  icon: _sidebarOpen
                      ? Icons.menu_open_rounded
                      : Icons.view_sidebar_outlined,
                  tooltip: _sidebarOpen
                      ? l10n.collapseSidebarTooltip
                      : l10n.expandSidebarTooltip,
                  onTap: () => setState(() => _sidebarOpen = !_sidebarOpen),
                ),
                const SizedBox(width: 12),
              ],
              PersonaAvatar(persona: persona, size: 30),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      persona.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: CladeFonts.serif(
                        context,
                        size: 18,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      state.isGenerating
                          ? l10n.typingNow
                          : (state.activeProvider?.model ??
                              l10n.unconfiguredApiLong),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: CladeFonts.mono(
                        context,
                        size: 11,
                        color: state.isGenerating
                            ? warm.primary
                            : warm.mutedSoft,
                      ),
                    ),
                  ],
                ),
              ),
              if (showContextPill) ...[
                CladePillBadge(
                  icon: Icons.compress_rounded,
                  label: state.isCompressingContext
                      ? l10n.compressingContext
                      : (contextUsage.tokenLimit > 0
                          ? '${TokenEstimator.formatCompact(contextUsage.estimatedTokens)}/${TokenEstimator.formatCompact(contextUsage.tokenLimit)}'
                          : TokenEstimator.formatCompact(
                              contextUsage.estimatedTokens,
                            )),
                  accent: contextUsage.isHighUsage ||
                      state.isCompressingContext ||
                      contextUsage.summaryChunkCount > 0,
                  onTap: () => _openContextStatusModal(state),
                ),
                const SizedBox(width: 8),
              ],
              CladePillBadge(
                icon: Icons.bookmark_border_rounded,
                label: l10n.memoryBadgeCount(activeMemCount),
                accent: activeMemCount > 0,
                onTap: () => setState(() => _activeTab = _WorkspaceTab.memory),
              ),
              const SizedBox(width: 8),
              CladeCircleButton(
                icon: Icons.person_outline_rounded,
                tooltip: l10n.editPersona,
                onTap: () => _openPersonaEditor(existing: persona),
              ),
              const SizedBox(width: 6),
              PopupMenuButton<String>(
                tooltip: l10n.moreActions,
                offset: const Offset(0, 38),
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: warm.surfaceElevated,
                    shape: BoxShape.circle,
                    border: Border.all(color: warm.hairline),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.more_horiz_rounded,
                    size: 16,
                    color: warm.muted,
                  ),
                ),
                onSelected: (val) {
                  switch (val) {
                    case 'compress':
                      _openContextStatusModal(state);
                    case 'edit':
                      _openPersonaEditor(existing: persona);
                    case 'memory':
                      setState(() => _activeTab = _WorkspaceTab.memory);
                    case 'settings':
                      setState(() => _activeTab = _WorkspaceTab.settings);
                    case 'clear':
                      _confirmClearChat(persona);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'compress',
                    child: Row(
                      children: [
                        const Icon(Icons.compress_rounded, size: 17),
                        const SizedBox(width: 10),
                        Text(l10n.compressContextAction),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'edit',
                    child: Row(
                      children: [
                        const Icon(Icons.person_outline_rounded, size: 17),
                        const SizedBox(width: 10),
                        Text(l10n.editPersona),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'memory',
                    child: Row(
                      children: [
                        const Icon(Icons.bookmark_border_rounded, size: 17),
                        const SizedBox(width: 10),
                        Text(l10n.manageLongTermMemory),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'settings',
                    child: Row(
                      children: [
                        const Icon(Icons.tune_rounded, size: 17),
                        const SizedBox(width: 10),
                        Text(l10n.apiAndGlobalSettings),
                      ],
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'clear',
                    child: Row(
                      children: [
                        Icon(
                          Icons.cleaning_services_outlined,
                          size: 17,
                          color: warm.danger,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          l10n.clearChatHistory,
                          style: TextStyle(color: warm.danger),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Clade `.env-banner` style prompt when no provider configured
        if (state.providers.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            decoration: BoxDecoration(
              color: warm.primaryWash,
              border: Border(bottom: BorderSide(color: warm.hairlineSoft)),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Row(
                  children: [
                    Icon(Icons.key_outlined, size: 16, color: warm.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l10n.apiBannerMessage(persona.name),
                        style: TextStyle(color: warm.ink, fontSize: 13),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: () =>
                          setState(() => _activeTab = _WorkspaceTab.settings),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        minimumSize: const Size(0, 30),
                      ),
                      child: Text(l10n.goConfigure),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Single-column editorial conversation stream
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                itemCount: messages.length + (state.isGenerating ? 1 : 0),
                itemBuilder: (ctx, index) {
                  if (index == messages.length) {
                    if (state.streamingContent.isNotEmpty) {
                      return MessageBubble(
                        message: ChatMessage(
                          id: 'streaming',
                          personaId: persona.id,
                          role: MessageRole.assistant,
                          content: state.streamingContent,
                          createdAt: DateTime.now(),
                        ),
                        persona: persona,
                        showAssistantHeader: messages.isEmpty ||
                            messages.last.role != MessageRole.assistant,
                      );
                    }
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: TypingIndicator(
                        name: persona.name,
                        showSkip: state.isPacingBubbles,
                        onSkip: state.skipPacing,
                      ),
                    );
                  }

                  final msg = messages[index];
                  final prev = index > 0 ? messages[index - 1] : null;
                  final showTimeDivider = prev == null ||
                      msg.createdAt.difference(prev.createdAt).inMinutes >= 5;

                  final showAssistantHeader =
                      msg.role == MessageRole.assistant &&
                          (prev == null ||
                              prev.role != MessageRole.assistant ||
                              showTimeDivider);

                  final isLastAssistant = msg.role == MessageRole.assistant &&
                      index == messages.length - 1 &&
                      !state.isGenerating;

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (showTimeDivider)
                        TimeDivider(timestamp: msg.createdAt),
                      MessageBubble(
                        message: msg,
                        persona: persona,
                        showAssistantHeader: showAssistantHeader,
                        isLastAssistant: isLastAssistant,
                        onRegenerate:
                            isLastAssistant ? state.regenerateLastReply : null,
                        onDelete: () => state.deleteMessage(msg),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),

        // Bottom floating Clade paper composer
        ChatComposer(
          personaName: persona.name,
          isGenerating: state.isGenerating,
          humanizedPacing: persona.humanizedPacing,
          onTogglePacing: state.toggleHumanizedPacingForActive,
          onSend: state.sendMessage,
          onStop: state.stopGeneration,
        ),
      ],
    );
  }

  /// Workspace 2: Clade Launchpad / `.book-grid` editorial Friends Gallery.
  Widget _buildFriendsGallery(BuildContext context, AppState state) {
    final warm = context.warm;
    final l10n = context.l10n;
    final personas = state.personas;
    final prompts = l10n.heroPrompts;
    final promptText = prompts[_heroPromptIndex % prompts.length];

    return Stack(
      children: [
        const Positioned.fill(
          child: CladeBackdrop(kind: CladeBackdropKind.cardDeck),
        ),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(28, 32, 28, 64),
              children: [
                // Interactive Clade hero greeting bar
                Wrap(
                  spacing: 16,
                  runSpacing: 14,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => setState(() {
                              _heroPromptIndex =
                                  (_heroPromptIndex + 1) % prompts.length;
                            }),
                            child: AnimatedSwitcher(
                              duration: CladeMotion.base,
                              child: Text(
                                promptText,
                                key: ValueKey('${l10n.language.code}_$_heroPromptIndex'),
                                style: CladeFonts.serif(
                                  context,
                                  size: 32,
                                  height: 1.18,
                                  letterSpacing: -0.45,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          l10n.friendsGallerySubtitle,
                          style: TextStyle(color: warm.muted, fontSize: 13.5),
                        ),
                      ],
                    ),
                    FilledButton.icon(
                      onPressed: () => _openPersonaEditor(),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: Text(l10n.createNewFriend),
                    ),
                  ],
                ),
                const SizedBox(height: 28),

                // Responsive `.book-grid` of persona cards
                LayoutBuilder(
                  builder: (ctx, constraints) {
                    final w = constraints.maxWidth;
                    final cols = w >= 920 ? 3 : (w >= 580 ? 2 : 1);
                    final gap = 18.0;
                    final cardW = (w - gap * (cols - 1)) / cols;

                    return Wrap(
                      spacing: gap,
                      runSpacing: gap,
                      children: [
                        ...personas.map((persona) {
                          final isSelected =
                              persona.id == state.activePersonaId;
                          final provider = state.resolveProviderFor(persona);
                          return SizedBox(
                            width: cardW,
                            child: _PersonaBookCard(
                              persona: persona,
                              providerModel: provider?.model,
                              isSelected: isSelected,
                              onChat: () {
                                state.selectPersona(persona.id);
                                setState(() => _activeTab = _WorkspaceTab.chat);
                              },
                              onMemory: () {
                                state.selectPersona(persona.id);
                                setState(
                                    () => _activeTab = _WorkspaceTab.memory);
                              },
                              onEdit: () =>
                                  _openPersonaEditor(existing: persona),
                            ),
                          );
                        }),
                        SizedBox(
                          width: cardW,
                          child: CladeDashedCardButton(
                            icon: Icons.add_rounded,
                            label: l10n.newFriendCardTitle,
                            subtitle: l10n.newFriendCardSubtitle,
                            minHeight: 204,
                            onTap: () => _openPersonaEditor(),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MastNavItem extends StatefulWidget {
  const _MastNavItem({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_MastNavItem> createState() => _MastNavItemState();
}

class _MastNavItemState extends State<_MastNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: CladeMotion.base,
            curve: CladeMotion.editorial,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
            decoration: BoxDecoration(
              color: widget.active
                  ? warm.surfaceCard
                  : _hovered
                      ? warm.surfaceSoft
                      : Colors.transparent,
              borderRadius: BorderRadius.circular(CladeRadius.control),
            ),
            child: Text(
              widget.label,
              style: TextStyle(
                color: widget.active
                    ? warm.ink
                    : _hovered
                        ? warm.bodyStrong
                        : warm.muted,
                fontSize: 13.5,
                fontWeight: widget.active ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
          ),
        ),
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
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: CladeMotion.fast,
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: _hovered ? warm.surfaceSoft : warm.inputBg,
            borderRadius: BorderRadius.circular(CladeRadius.control),
            border: Border.all(color: warm.hairline),
          ),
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

class _SidebarPersonaItem extends StatefulWidget {
  const _SidebarPersonaItem({
    required this.persona,
    required this.selected,
    required this.onTap,
  });

  final Persona persona;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SidebarPersonaItem> createState() => _SidebarPersonaItemState();
}

class _SidebarPersonaItemState extends State<_SidebarPersonaItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final p = widget.persona;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              color: widget.selected
                  ? warm.surfaceCard
                  : _hovered
                      ? warm.surfaceSoft
                      : Colors.transparent,
              borderRadius: BorderRadius.circular(CladeRadius.tile - 2),
              border: Border.all(
                color: widget.selected ? warm.hairline : Colors.transparent,
              ),
            ),
            child: Row(
              children: [
                PersonaAvatar(persona: p, size: 32),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: widget.selected
                            ? CladeFonts.serif(
                                context,
                                size: 15.5,
                                color: warm.ink,
                              )
                            : TextStyle(
                                color: warm.bodyStrong,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w400,
                              ),
                      ),
                      if (p.tagline.isNotEmpty) ...[
                        const SizedBox(height: 1.5),
                        Text(
                          p.tagline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: warm.mutedSoft,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.selected)
                  Container(
                    width: 6,
                    height: 6,
                    margin: const EdgeInsets.only(left: 6),
                    decoration: BoxDecoration(
                      color: warm.primary,
                      shape: BoxShape.circle,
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

/// Clade `.book-card` editorial card for each Persona in the Friends Gallery.
class _PersonaBookCard extends StatefulWidget {
  const _PersonaBookCard({
    required this.persona,
    required this.providerModel,
    required this.isSelected,
    required this.onChat,
    required this.onMemory,
    required this.onEdit,
  });

  final Persona persona;
  final String? providerModel;
  final bool isSelected;
  final VoidCallback onChat;
  final VoidCallback onMemory;
  final VoidCallback onEdit;

  @override
  State<_PersonaBookCard> createState() => _PersonaBookCardState();
}

class _PersonaBookCardState extends State<_PersonaBookCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final p = widget.persona;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onChat,
        child: AnimatedContainer(
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          constraints: const BoxConstraints(minHeight: 204),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: warm.surfaceCard,
            borderRadius: BorderRadius.circular(CladeRadius.card),
            border: Border.all(
              color: widget.isSelected
                  ? warm.primary
                  : _hovered
                      ? warm.mutedSoft
                      : warm.hairline,
            ),
            boxShadow: _hovered
                ? [
                    BoxShadow(
                      color: warm.hoverShadow,
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      PersonaAvatar(persona: p, size: 42),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    p.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: CladeFonts.serif(
                                      context,
                                      size: 21,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                ),
                                if (widget.isSelected) ...[
                                  const SizedBox(width: 8),
                                  CladePillBadge(
                                    label: l10n.current,
                                    accent: true,
                                  ),
                                ],
                              ],
                            ),
                            if (p.tagline.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                p.tagline,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: warm.muted,
                                  fontSize: 12.5,
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      CladeMonoTag(
                        label: widget.providerModel ?? l10n.unboundApiTag,
                        highlight: widget.providerModel != null,
                      ),
                      CladeMonoTag(
                        label: p.humanizedPacing
                            ? l10n.pacingHumanized
                            : l10n.pacingStream,
                      ),
                      if (p.userNickname.isNotEmpty)
                        CladeMonoTag(label: l10n.nicknameTag(p.userNickname)),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  FilledButton(
                    onPressed: widget.onChat,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      minimumSize: const Size(0, 32),
                    ),
                    child: Text(l10n.startChat),
                  ),
                  const Spacer(),
                  CladeCircleButton(
                    icon: Icons.bookmark_border_rounded,
                    tooltip: l10n.paletteMemoryTitle,
                    size: 30,
                    iconSize: 15,
                    onTap: widget.onMemory,
                  ),
                  const SizedBox(width: 6),
                  CladeCircleButton(
                    icon: Icons.edit_outlined,
                    tooltip: l10n.editPersona,
                    size: 30,
                    iconSize: 15,
                    onTap: widget.onEdit,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
