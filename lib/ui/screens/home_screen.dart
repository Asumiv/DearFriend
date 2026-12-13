import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/persona.dart';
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
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _scrollController = ScrollController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  _WorkspaceTab _activeTab = _WorkspaceTab.chat;
  bool _sidebarOpen = true;
  int _lastMessageCount = 0;
  String _lastStreamingSnapshot = '';
  int _heroPromptIndex = 0;

  static const _heroPrompts = [
    '今天想和谁聊聊？',
    '找一位老朋友，慢慢说会儿话。',
    '把今天的小事，留给懂你的人听。',
    '不必着急，这里随时有人在。',
    '挑一位合拍的伙伴，从一句问候开始。',
  ];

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
    final actions = <CladePaletteAction>[
      ...state.personas.map(
        (p) => CladePaletteAction(
          group: '朋友对话',
          title: p.name,
          subtitle: p.tagline.isNotEmpty ? p.tagline : '点击切换对话',
          persona: p,
          shortcut: p.id == state.activePersonaId ? '当前' : '↵',
          onSelect: () {
            state.selectPersona(p.id);
            setState(() => _activeTab = _WorkspaceTab.chat);
          },
        ),
      ),
      CladePaletteAction(
        group: '工作区',
        title: '对话',
        subtitle: '回到当前聊天画布',
        icon: Icons.chat_bubble_outline_rounded,
        onSelect: () => setState(() => _activeTab = _WorkspaceTab.chat),
      ),
      CladePaletteAction(
        group: '工作区',
        title: '朋友画廊',
        subtitle: '浏览、编辑或新建朋友角色',
        icon: Icons.style_outlined,
        onSelect: () => setState(() => _activeTab = _WorkspaceTab.friends),
      ),
      CladePaletteAction(
        group: '工作区',
        title: '长期记忆',
        subtitle: '查看前情摘要与透明记忆库',
        icon: Icons.bookmark_border_rounded,
        onSelect: () => setState(() => _activeTab = _WorkspaceTab.memory),
      ),
      CladePaletteAction(
        group: '工作区',
        title: '全局设置',
        subtitle: '管理 API 接口、主题与 JSON 备份',
        icon: Icons.tune_rounded,
        onSelect: () => setState(() => _activeTab = _WorkspaceTab.settings),
      ),
      CladePaletteAction(
        group: '快捷操作',
        title: '创建新朋友',
        subtitle: '自定义人设、头像与节奏',
        icon: Icons.person_add_outlined,
        onSelect: () => _openPersonaEditor(),
      ),
      CladePaletteAction(
        group: '快捷操作',
        title: context.isDarkMode ? '切换到暖纸浅色主题' : '切换到炭黑暗色主题',
        subtitle: '即时切换全局视觉风格',
        icon: context.isDarkMode
            ? Icons.wb_sunny_outlined
            : Icons.dark_mode_outlined,
        onSelect: () => _toggleQuickTheme(state),
      ),
    ];

    showCladeCommandPalette(context: context, actions: actions);
  }

  Future<void> _confirmClearChat(Persona persona) async {
    final confirmed = await showCladeModal<bool>(
      context: context,
      title: '清空与「${persona.name}」的聊天记录？',
      subtitle: '长期记忆库将被完整保留',
      maxWidth: 440,
      bodyBuilder: (ctx) => Text(
        '这会清除当前的聊天记录和前情摘要，但不会影响你为 TA 保存的长期记忆。',
        style: TextStyle(color: ctx.warm.body, fontSize: 14, height: 1.55),
      ),
      actionsBuilder: (ctx) => [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: ctx.warm.danger),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('确认清空'),
        ),
      ],
    );
    if (confirmed == true && mounted) {
      await context.read<AppState>().clearCurrentConversation();
      if (mounted) showCladeToast(context, '聊天记录已清空');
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

    // Auto-scroll when new messages or streaming chunks arrive while in Chat.
    if (_activeTab == _WorkspaceTab.chat &&
        (state.messages.length != _lastMessageCount ||
            state.streamingContent != _lastStreamingSnapshot)) {
      final isBulkSwitch = (state.messages.length - _lastMessageCount).abs() > 2;
      _lastMessageCount = state.messages.length;
      _lastStreamingSnapshot = state.streamingContent;
      _scrollToBottom(animate: !isBulkSwitch);
    }

    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 820;
    final isCompactMast = width < 700;

    return CallbackShortcuts(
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
                    duration: CladeMotion.base,
                    switchInCurve: CladeMotion.editorial,
                    switchOutCurve: CladeMotion.editorial,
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
    final isDark = context.isDarkMode;
    final showSearchLabel = MediaQuery.sizeOf(context).width >= 980;

    return Container(
      height: 52,
      padding: EdgeInsets.symmetric(horizontal: isCompactMast ? 12 : 22),
      decoration: BoxDecoration(
        color: warm.canvas,
        border: Border(bottom: BorderSide(color: warm.hairlineSoft)),
      ),
      child: Row(
        children: [
          if (isCompactMast && _activeTab == _WorkspaceTab.chat) ...[
            CladeCircleButton(
              icon: Icons.menu_rounded,
              tooltip: '朋友列表',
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
                      width: 7.5,
                      height: 7.5,
                      decoration: BoxDecoration(
                        color: warm.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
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
              label: '对话',
              active: _activeTab == _WorkspaceTab.chat,
              onTap: () => setState(() => _activeTab = _WorkspaceTab.chat),
            ),
            _MastNavItem(
              label: '朋友',
              active: _activeTab == _WorkspaceTab.friends,
              onTap: () => setState(() => _activeTab = _WorkspaceTab.friends),
            ),
            _MastNavItem(
              label: '记忆',
              active: _activeTab == _WorkspaceTab.memory,
              onTap: () => setState(() => _activeTab = _WorkspaceTab.memory),
            ),
            _MastNavItem(
              label: '设置',
              active: _activeTab == _WorkspaceTab.settings,
              onTap: () => setState(() => _activeTab = _WorkspaceTab.settings),
            ),
            const Spacer(),
          ] else
            const SizedBox(width: 8),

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
              tooltip: '快速搜索',
              size: 30,
              onTap: () => _openCommandPalette(state),
            ),
            const SizedBox(width: 6),
          ],
          if (state.providers.isEmpty) ...[
            CladeCircleButton(
              icon: Icons.key_outlined,
              tooltip: '尚未配置 API 接口，点击前往设置',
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
            tooltip: isDark ? '切换为暖纸浅色' : '切换为炭黑暗色',
            size: isCompactMast ? 30 : 32,
            onTap: () => _toggleQuickTheme(state),
          ),
        ],
      ),
    );
  }

  /// Mobile / narrow bottom workspace bar harmonized with Clade's hairline aesthetic.
  Widget _buildMobileBottomNav(BuildContext context) {
    final warm = context.warm;
    final items = const [
      (_WorkspaceTab.chat, '对话', Icons.chat_bubble_outline_rounded),
      (_WorkspaceTab.friends, '朋友', Icons.style_outlined),
      (_WorkspaceTab.memory, '记忆', Icons.bookmark_border_rounded),
      (_WorkspaceTab.settings, '设置', Icons.tune_rounded),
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
          AnimatedContainer(
            duration: CladeMotion.base,
            curve: CladeMotion.editorial,
            width: _sidebarOpen ? 248 : 0,
            clipBehavior: Clip.hardEdge,
            decoration: BoxDecoration(
              color: warm.canvas,
              border: Border(right: BorderSide(color: warm.hairlineSoft)),
            ),
            child: _sidebarOpen
                ? _buildSidebarContent(
                    context,
                    state,
                    closeDrawerOnSelect: false,
                  )
                : const SizedBox.shrink(),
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
    final activeId = state.activePersonaId;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 14, 10),
          child: Row(
            children: [
              Text(
                '朋友',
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
                tooltip: '新建朋友',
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
                            state.activeProvider?.name ?? '未配置 API',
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
                            state.activeProvider?.model ?? '点击前往设置配置接口',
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

  /// Right chat canvas pane.
  Widget _buildChatPane(
    BuildContext context,
    AppState state, {
    required bool isWide,
  }) {
    final warm = context.warm;
    final persona = state.activePersona;

    if (persona == null) {
      return Stack(
        children: [
          const Positioned.fill(
            child: CladeBackdrop(kind: CladeBackdropKind.starburst),
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: CladeEmptyState(
                icon: Icons.chat_bubble_outline_rounded,
                title: '还没有朋友角色',
                subtitle: '创建你的第一位聊天伙伴，开启一段自然有温度的对话。',
                action: FilledButton.icon(
                  onPressed: () => _openPersonaEditor(),
                  icon: const Icon(Icons.add_rounded, size: 17),
                  label: const Text('创建第一位朋友'),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final messages = state.messages;
    final activeMemCount = state.memories.where((m) => m.enabled).length;

    return Stack(
      children: [
        const Positioned.fill(
          child: CladeBackdrop(kind: CladeBackdropKind.starburst),
        ),
        Column(
          children: [
            // Minimal editorial chat canvas sub-header
            Container(
              height: 54,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: warm.canvas.withValues(alpha: 0.92),
                border: Border(bottom: BorderSide(color: warm.hairlineSoft)),
              ),
              child: Row(
                children: [
                  if (isWide) ...[
                    CladeCircleButton(
                      icon: _sidebarOpen
                          ? Icons.menu_open_rounded
                          : Icons.view_sidebar_outlined,
                      tooltip: _sidebarOpen ? '收起侧栏' : '展开侧栏',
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
                              ? '正在输入中…'
                              : (state.activeProvider?.model ?? '未配置 API 接口'),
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
                  CladePillBadge(
                    icon: Icons.bookmark_border_rounded,
                    label: '$activeMemCount 条记忆',
                    accent: activeMemCount > 0,
                    onTap: () =>
                        setState(() => _activeTab = _WorkspaceTab.memory),
                  ),
                  const SizedBox(width: 8),
                  CladeCircleButton(
                    icon: Icons.person_outline_rounded,
                    tooltip: '编辑人设',
                    onTap: () => _openPersonaEditor(existing: persona),
                  ),
                  const SizedBox(width: 6),
                  PopupMenuButton<String>(
                    tooltip: '更多操作',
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
                      const PopupMenuItem(
                        value: 'edit',
                        child: Row(
                          children: [
                            Icon(Icons.person_outline_rounded, size: 17),
                            SizedBox(width: 10),
                            Text('编辑人设'),
                          ],
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'memory',
                        child: Row(
                          children: [
                            Icon(Icons.bookmark_border_rounded, size: 17),
                            SizedBox(width: 10),
                            Text('管理长期记忆'),
                          ],
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'settings',
                        child: Row(
                          children: [
                            Icon(Icons.tune_rounded, size: 17),
                            SizedBox(width: 10),
                            Text('API 与全局设置'),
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
                              '清空聊天记录',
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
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
                            '接入你自己的 OpenAI 兼容 API 后，就可以和 ${persona.name} 开始聊天了。',
                            style: TextStyle(color: warm.ink, fontSize: 13),
                          ),
                        ),
                        const SizedBox(width: 10),
                        FilledButton(
                          onPressed: () => setState(
                            () => _activeTab = _WorkspaceTab.settings,
                          ),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            minimumSize: const Size(0, 30),
                          ),
                          child: const Text('去配置'),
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
                          msg.createdAt.difference(prev.createdAt).inMinutes >=
                              5;

                      final showAssistantHeader =
                          msg.role == MessageRole.assistant &&
                              (prev == null ||
                                  prev.role != MessageRole.assistant ||
                                  showTimeDivider);

                      final isLastAssistant =
                          msg.role == MessageRole.assistant &&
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
                            onRegenerate: isLastAssistant
                                ? state.regenerateLastReply
                                : null,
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
        ),
      ],
    );
  }

  /// Workspace 2: Clade Launchpad / `.book-grid` editorial Friends Gallery.
  Widget _buildFriendsGallery(BuildContext context, AppState state) {
    final warm = context.warm;
    final personas = state.personas;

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
                                  (_heroPromptIndex + 1) % _heroPrompts.length;
                            }),
                            child: AnimatedSwitcher(
                              duration: CladeMotion.base,
                              child: Text(
                                _heroPrompts[_heroPromptIndex],
                                key: ValueKey(_heroPromptIndex),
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
                          '每位朋友都有独立的人设、聊天节奏、绑定模型与隔离的长期记忆库。',
                          style: TextStyle(color: warm.muted, fontSize: 13.5),
                        ),
                      ],
                    ),
                    FilledButton.icon(
                      onPressed: () => _openPersonaEditor(),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('创建新朋友'),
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
                            label: '新建一位朋友',
                            subtitle: '自由设定性格、称呼与开场白',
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
                  '快速跳转…',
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
                  'Ctrl K',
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
                color: widget.selected
                    ? warm.hairline
                    : Colors.transparent,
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
                                  const CladePillBadge(
                                    label: '当前',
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
                        label: widget.providerModel ?? '未绑定接口',
                        highlight: widget.providerModel != null,
                      ),
                      CladeMonoTag(
                        label: p.humanizedPacing ? '拟人分段' : '流式单段',
                      ),
                      if (p.userNickname.isNotEmpty)
                        CladeMonoTag(label: '称呼: ${p.userNickname}'),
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
                    child: const Text('开始对话'),
                  ),
                  const Spacer(),
                  CladeCircleButton(
                    icon: Icons.bookmark_border_rounded,
                    tooltip: '长期记忆',
                    size: 30,
                    iconSize: 15,
                    onTap: widget.onMemory,
                  ),
                  const SizedBox(width: 6),
                  CladeCircleButton(
                    icon: Icons.edit_outlined,
                    tooltip: '编辑人设',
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
