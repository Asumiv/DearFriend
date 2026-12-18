import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/history_search.dart';
import '../../data/models/persona.dart';
import '../../services/app_update_service.dart';
import '../widgets/about_section.dart';
import '../widgets/clade_command_palette.dart';
import '../widgets/clade_ui.dart';
import 'home/chat_context_actions.dart';
import 'home/chat_message_list.dart';
import 'home/conversation_pane.dart';
import 'home/friends_gallery.dart';
import 'home/persona_sidebar.dart';
import 'home/workspace_navigation.dart';
import 'home/workspace_tab_deck.dart';
import 'memory_screen.dart';
import 'persona_editor_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.nowProvider,
    this.onExitApp,
    this.urlLauncher,
  });

  /// Optional clock override for deterministic testing of double-back exit.
  final DateTime Function()? nowProvider;

  /// Optional exit callback override for testing (defaults to [SystemNavigator.pop]).
  final VoidCallback? onExitApp;

  /// Optional external URL launcher override for testing update downloads.
  final Future<bool> Function(String url)? urlLauncher;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _doubleBackExitWindow = Duration(seconds: 2);

  final _scaffoldKey = GlobalKey<ScaffoldState>();

  WorkspaceTab _activeTab = WorkspaceTab.chat;
  bool _sidebarOpen = true;
  int _chatScrollSignal = 0;
  int _historyNavigation = 0;
  int? _navigatingChat;
  final _readingPositions = <String, ChatReadingPosition>{};
  ({String owner, ChatReadingPosition? position})? _searchOrigin;
  ChatReadingPosition? _restorePosition;
  DateTime? _lastBackPressedAt;
  bool _updateModalOpen = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_handleSearchShortcut);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_handleSearchShortcut);
    super.dispose();
  }

  // A route can hold focus itself after a text field loses focus. Handle
  // workspace shortcuts before focused editors and only on the home route.
  KeyEventResult _handleSearchShortcut(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (event is! KeyDownEvent || keys.isAltPressed || keys.isShiftPressed ||
        keys.isControlPressed == keys.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    // IMEs may report a process key instead of the letter on Windows.
    final processKey = key == LogicalKeyboardKey.process ||
        key == LogicalKeyboardKey.unidentified;
    final currentChat = key == LogicalKeyboardKey.keyF ||
        (processKey && event.physicalKey == PhysicalKeyboardKey.keyF);
    final global = key == LogicalKeyboardKey.keyK ||
        (processKey && event.physicalKey == PhysicalKeyboardKey.keyK);
    if ((!currentChat && !global) ||
        ModalRoute.isCurrentOf(context) != true ||
        _scaffoldKey.currentState?.isDrawerOpen == true) {
      return KeyEventResult.ignored;
    }
    final state = context.read<AppState>();
    if (!state.initialized || (currentChat &&
        (_activeTab != WorkspaceTab.chat || state.activePersona == null))) {
      return KeyEventResult.ignored;
    }
    _openCommandPalette(state, currentChat: currentChat);
    return KeyEventResult.handled;
  }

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

  void _selectTab(WorkspaceTab tab) {
    final state = context.read<AppState>();
    final owner = state.activePersonaId;
    if (_navigatingChat != null && owner != null) {
      unawaited(state.selectPersona(owner));
    }
    _historyNavigation++;
    _navigatingChat = null;
    _searchOrigin = null;
    _restorePosition = null;
    state.backToLatestChat();
    setState(() {
      _activeTab = tab;
      if (tab == WorkspaceTab.chat) _chatScrollSignal++;
    });
  }

  void _openChatTab() => _selectTab(WorkspaceTab.chat);

  bool _currentNavigation(int id) => mounted && _historyNavigation == id;

  void _showChatAfterNavigation(int id) {
    if (!_currentNavigation(id)) return;
    setState(() {
      _activeTab = WorkspaceTab.chat;
      _navigatingChat = null;
      _chatScrollSignal++;
    });
  }

  Future<void> _showSavedReadingPosition(
    AppState state,
    String owner,
    ChatReadingPosition? position,
    int navigation,
  ) async {
    bool current() => _currentNavigation(navigation) && state.activePersonaId == owner;
    if (!current()) return;
    _restorePosition = position;
    final atSameTail = position?.atLatest == true &&
        state.messages.lastOrNull?.id == position?.messageId;
    if (position == null || atSameTail ||
        !await state.restoreChatReading(owner, position.messageId, mayPublish: current)) {
      if (!current()) return;
      _restorePosition = null;
      state.backToLatestChat();
    }
  }

  Future<void> _selectChatFriend(AppState state, String id) async {
    final navigation = ++_historyNavigation;
    _navigatingChat = navigation;
    _searchOrigin = null;
    _restorePosition = null;
    try {
      await state.selectPersona(id);
      if (!_currentNavigation(navigation) || state.activePersonaId != id) return;
      await _showSavedReadingPosition(state, id, _readingPositions[id], navigation);
      _showChatAfterNavigation(navigation);
    } catch (_) {
      if (mounted && _currentNavigation(navigation)) {
        showCladeToast(context, context.l10n.searchUnavailable, isError: true);
      }
    } finally {
      if (_currentNavigation(navigation) && _navigatingChat == navigation) {
        setState(() => _navigatingChat = null);
      }
    }
  }

  Future<void> _returnToReading(AppState state) async {
    final origin = _searchOrigin;
    if (origin == null) {
      _openChatTab();
      return;
    }
    final navigation = ++_historyNavigation;
    _navigatingChat = navigation;
    try {
      await state.selectPersona(origin.owner);
      if (!_currentNavigation(navigation)) return;
      if (state.activePersonaId != origin.owner) {
        // An archived/deleted origin cannot be restored. Leave the target's
        // latest conversation reachable without ever loading another history.
        _openChatTab();
        return;
      }
      await _showSavedReadingPosition(state, origin.owner, origin.position, navigation);
      if (!_currentNavigation(navigation)) return;
      _searchOrigin = null;
      _showChatAfterNavigation(navigation);
    } catch (_) {
      if (mounted && _currentNavigation(navigation)) {
        showCladeToast(context, context.l10n.searchUnavailable, isError: true);
      }
    } finally {
      if (_currentNavigation(navigation) && _navigatingChat == navigation) {
        setState(() => _navigatingChat = null);
      }
    }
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

  Future<void> _openHistoryHit(AppState state, HistoryHit hit) async {
    await _openHistoryItem(
      state, hit.personaId, hit.id, memory: hit.kind == HistoryKind.memories,
    );
  }

  Future<bool> _openHistoryItem(
    AppState state, String owner, String id, {
    bool memory = false,
    bool reportMissing = true,
  }) async {
    final l10n = context.l10n;
    final navigation = ++_historyNavigation;
    final original = state.activePersonaId;
    // Establish the origin before switching friends. A second search or a
    // quote jump inside the results never replaces the reader's first origin.
    final previousOrigin = _searchOrigin;
    if (!memory && previousOrigin == null && original != null) {
      _searchOrigin = (owner: original, position: _readingPositions[original]);
    }
    _navigatingChat = navigation;
    var opened = false;
    bool current() => _currentNavigation(navigation) && state.activePersonaId == owner;
    try {
      if (state.personas.any((p) => p.id == owner)) {
        await state.selectPersona(owner);
        if (!current()) return false;
        if (memory) {
          final item = state.memories.where((m) => m.id == id).firstOrNull;
          if (item != null) {
            _selectTab(WorkspaceTab.memory);
            if (mounted) await MemoryView.openEditor(context, existing: item);
            return true;
          }
        } else if (await state.openChatMessage(owner, id, mayPublish: current)) {
          if (!current()) return false;
          opened = true;
          _restorePosition = null;
          _showChatAfterNavigation(navigation);
          return true;
        }
      }
      if (reportMissing && mounted && _currentNavigation(navigation)) {
        showCladeToast(context, l10n.searchUnavailable, isError: true);
      }
      return false;
    } catch (_) {
      // A sync or deletion can invalidate a result while the panel is open.
      if (reportMissing && mounted && _currentNavigation(navigation)) {
        showCladeToast(context, l10n.searchUnavailable, isError: true);
      }
      return false;
    } finally {
      if (_currentNavigation(navigation) && _navigatingChat == navigation) {
        setState(() {
          if (!opened) _searchOrigin = previousOrigin;
          _navigatingChat = null;
        });
      }
    }
  }

  void _openCommandPalette(AppState state, {bool currentChat = false}) {
    final l10n = context.l10n;
    final actions = <CladePaletteAction>[
      ...state.personas.map(
        (p) => CladePaletteAction(
          group: l10n.paletteGroupFriends,
          title: p.name,
          subtitle: p.tagline.isNotEmpty ? p.tagline : l10n.paletteSwitchChatSub,
          persona: p,
          shortcut: p.id == state.activePersonaId ? l10n.current : '↵',
          onSelect: () => unawaited(_selectChatFriend(state, p.id)),
        ),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupWorkspaces,
        title: l10n.navChat,
        subtitle: l10n.paletteChatSub,
        icon: Icons.chat_bubble_outline_rounded,
        onSelect: _openChatTab,
      ),
      CladePaletteAction(
        group: l10n.paletteGroupWorkspaces,
        title: l10n.paletteFriendsTitle,
        subtitle: l10n.paletteFriendsSub,
        icon: Icons.style_outlined,
        onSelect: () => _selectTab(WorkspaceTab.friends),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupWorkspaces,
        title: l10n.paletteMemoryTitle,
        subtitle: l10n.paletteMemorySub,
        icon: Icons.bookmark_border_rounded,
        onSelect: () => _selectTab(WorkspaceTab.memory),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupWorkspaces,
        title: l10n.paletteSettingsTitle,
        subtitle: l10n.paletteSettingsSub,
        icon: Icons.tune_rounded,
        onSelect: () => _selectTab(WorkspaceTab.settings),
      ),
      CladePaletteAction(
        group: l10n.paletteGroupActions,
        title: l10n.paletteCompressTitle,
        subtitle: l10n.paletteCompressSub,
        icon: Icons.compress_rounded,
        onSelect: () => compressChatContext(context),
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

    showCladeCommandPalette(
      context: context,
      actions: actions,
      state: state,
      initialPersonaId: currentChat ? state.activePersonaId : null,
      onHit: (hit) => _openHistoryHit(state, hit),
    );
  }

  Future<void> _presentAutoUpdateModal(
    AppState state,
    UpdateCheckResult update,
  ) async {
    state.markUpdatePrompted(update);
    try {
      await showUpdateAvailableModal(
        context,
        currentVersionDisplay: state.appVersion.displayVersion,
        result: update,
        urlLauncher: widget.urlLauncher,
      );
    } finally {
      _updateModalOpen = false;
    }
  }

  Future<void> _openAvailableUpdateModal(AppState state) async {
    final update = state.latestUpdate;
    if (update == null || !update.hasUpdate || _updateModalOpen) return;
    _updateModalOpen = true;
    await _presentAutoUpdateModal(state, update);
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

    final pendingUpdate = state.pendingAutoUpdatePrompt;
    if (pendingUpdate != null && !_updateModalOpen) {
      _updateModalOpen = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          _updateModalOpen = false;
          return;
        }
        unawaited(_presentAutoUpdateModal(state, pendingUpdate));
      });
    }

    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 820;
    final isCompactMast = !isWide;

    return PopScope(
      canPop: !_isAndroidMobile,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !_isAndroidMobile) return;
        _handleMobileBackPress();
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: _scaffoldKey,
          onDrawerChanged: (_) => setState(() {}),
          backgroundColor: warm.canvas,
          drawer: (!isWide && _activeTab == WorkspaceTab.chat)
              ? Drawer(
                  width: 280,
                  backgroundColor: warm.canvas,
                  shape: Border(right: BorderSide(color: warm.hairline)),
                  child: SafeArea(
                    child: _sidebar(state, closeDrawerOnSelect: true),
                  ),
                )
              : null,
          body: SafeArea(
            child: Column(
              children: [
                WorkspaceMasthead(
                  isCompactMast: isCompactMast,
                  activeTab: _activeTab,
                  onSelectTab: _selectTab,
                  onOpenChat: _openChatTab,
                  onOpenDrawer: () => _scaffoldKey.currentState?.openDrawer(),
                  onSearch: () => _openCommandPalette(state),
                  updateVersion: state.hasAvailableUpdate
                      ? state.latestUpdate?.displayLatestVersion : null,
                  onOpenUpdate: () => _openAvailableUpdateModal(state),
                  needsProvider: state.providers.isEmpty,
                  onToggleTheme: () => _toggleQuickTheme(state),
                ),
                Expanded(
                  child: WorkspaceTabDeck(
                    activeTab: _activeTab,
                    tabBuilder: (context, tab) => switch (tab) {
                      WorkspaceTab.chat =>
                        _buildChatWorkspace(context, state, isWide: isWide),
                      WorkspaceTab.friends =>
                        FriendsGallery(
                          state: state,
                          onNewFriend: () => _openPersonaEditor(),
                          onEdit: (p) => _openPersonaEditor(existing: p),
                          onOpenChat: _openChatTab,
                          onSelectChatFriend: (id) => unawaited(_selectChatFriend(state, id)),
                          onOpenMemory: () => _selectTab(WorkspaceTab.memory),
                        ),
                      WorkspaceTab.memory => const MemoryView(),
                      WorkspaceTab.settings => const SettingsView(),
                    },
                  ),
                ),
                if (isCompactMast)
                  WorkspaceBottomNav(activeTab: _activeTab, onSelectTab: _selectTab),
              ],
            ),
          ),
        ),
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
                      ? _sidebar(state, closeDrawerOnSelect: false)
                      : const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        Expanded(
          child: ConversationPane(
            state: state,
            isWide: isWide,
            sidebarOpen: _sidebarOpen,
            scrollSignal: _chatScrollSignal,
            // Read live tab state: a pending send must not dispatch offstage.
            isChatActive: () => _activeTab == WorkspaceTab.chat,
            canReadChat: () => _activeTab == WorkspaceTab.chat &&
                _navigatingChat == null &&
                _scaffoldKey.currentState?.isDrawerOpen != true,
            onReadingPosition: (position) {
              final id = state.activePersonaId;
              if (id != null) _readingPositions[id] = position;
            },
            restorePosition: _restorePosition,
            onBackToReading: _searchOrigin == null
                ? null
                : () => unawaited(_returnToReading(state)),
            onJumpToLatest: _openChatTab,
            onToggleSidebar: () => setState(() => _sidebarOpen = !_sidebarOpen),
            onNewFriend: () => _openPersonaEditor(),
            onEdit: (p) => _openPersonaEditor(existing: p),
            onOpenMemory: () => _selectTab(WorkspaceTab.memory),
            onOpenSettings: () => _selectTab(WorkspaceTab.settings),
            onOpenAlbumMessage: (owner, id) =>
                _openHistoryItem(state, owner, id, reportMissing: false),
            onOpenChat: (id) {
              final owner = state.activePersonaId;
              if (id == null || owner == null) {
                _openChatTab();
              } else {
                unawaited(_openHistoryItem(state, owner, id));
              }
            },
          ),
        ),
      ],
    );
  }

  PersonaSidebar _sidebar(AppState state, {required bool closeDrawerOnSelect}) =>
      PersonaSidebar(
        state: state,
        closeDrawerOnSelect: closeDrawerOnSelect,
        onNewFriend: () => _openPersonaEditor(),
        onOpenChat: _openChatTab,
        onSelectPersona: (id) => unawaited(_selectChatFriend(state, id)),
        onOpenSettings: () => _selectTab(WorkspaceTab.settings),
      );
}
