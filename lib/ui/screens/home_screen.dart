import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/persona.dart';
import '../widgets/chat_composer.dart';
import '../widgets/message_bubble.dart';
import '../widgets/persona_avatar.dart';
import '../widgets/typing_indicator.dart';
import 'memory_screen.dart';
import 'persona_editor_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _scrollController = ScrollController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _sidebarOpen = true;
  int _lastMessageCount = 0;
  String _lastStreamingSnapshot = '';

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
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scrollController.jumpTo(target);
      }
    });
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
    );
  }

  void _openMemory() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const MemoryScreen()),
    );
  }

  void _openPersonaEditor({Persona? existing}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PersonaEditorScreen(existing: existing),
      ),
    );
  }

  Future<void> _confirmClearChat(Persona persona) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('清空与「${persona.name}」的聊天记录？'),
        content: const Text('这会清除当前的聊天记录和前情摘要，但会保留长期记忆库。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: context.warm.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await context.read<AppState>().clearCurrentConversation();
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
          child: CircularProgressIndicator(color: warm.accent, strokeWidth: 2.2),
        ),
      );
    }

    // Auto-scroll when new messages or streaming chunks arrive.
    if (state.messages.length != _lastMessageCount ||
        state.streamingContent != _lastStreamingSnapshot) {
      final isBulkSwitch = (state.messages.length - _lastMessageCount).abs() > 2;
      _lastMessageCount = state.messages.length;
      _lastStreamingSnapshot = state.streamingContent;
      _scrollToBottom(animate: !isBulkSwitch);
    }

    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 820;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: warm.canvas,
      drawer: isWide
          ? null
          : Drawer(
              width: 286,
              backgroundColor: warm.sidebar,
              shape: const RoundedRectangleBorder(),
              child: SafeArea(
                child: _buildSidebarContent(
                  context,
                  state,
                  closeDrawerOnSelect: true,
                ),
              ),
            ),
      body: SafeArea(
        child: Row(
          children: [
            if (isWide)
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                width: _sidebarOpen ? 268 : 0,
                clipBehavior: Clip.hardEdge,
                decoration: BoxDecoration(
                  color: warm.sidebar,
                  border: Border(right: BorderSide(color: warm.border)),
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
        ),
      ),
    );
  }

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
          padding: const EdgeInsets.fromLTRB(18, 18, 12, 12),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: warm.accentSoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.chat_bubble_outline_rounded,
                  size: 16,
                  color: warm.accent,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'DearFriend',
                style: TextStyle(
                  color: warm.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '新建朋友',
                onPressed: () {
                  if (closeDrawerOnSelect) Navigator.pop(context);
                  _openPersonaEditor();
                },
                icon: Icon(Icons.add_rounded, color: warm.textSecondary),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '朋友列表',
              style: TextStyle(
                color: warm.textMuted,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            itemCount: state.personas.length,
            itemBuilder: (ctx, i) {
              final p = state.personas[i];
              final selected = p.id == activeId;
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Material(
                  color: selected ? warm.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      state.selectPersona(p.id);
                      if (closeDrawerOnSelect) Navigator.pop(context);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: selected
                            ? Border.all(color: warm.border)
                            : Border.all(color: Colors.transparent),
                      ),
                      child: Row(
                        children: [
                          PersonaAvatar(persona: p, size: 36),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  p.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: warm.textPrimary,
                                    fontSize: 14,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                                if (p.tagline.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    p.tagline,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: warm.textMuted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Divider(height: 1, color: warm.border),
        Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            children: [
              ListTile(
                dense: true,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                leading: Icon(
                  Icons.tune_rounded,
                  size: 20,
                  color: warm.textSecondary,
                ),
                title: const Text('API 与设置'),
                subtitle: Text(
                  state.activeProvider != null
                      ? state.activeProvider!.model
                      : '点击配置 API',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: state.activeProvider != null
                        ? warm.textMuted
                        : warm.accent,
                    fontSize: 11.5,
                  ),
                ),
                onTap: () {
                  if (closeDrawerOnSelect) Navigator.pop(context);
                  _openSettings();
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildChatPane(
    BuildContext context,
    AppState state, {
    required bool isWide,
  }) {
    final warm = context.warm;
    final persona = state.activePersona;

    if (persona == null) {
      return Center(
        child: FilledButton.icon(
          onPressed: () => _openPersonaEditor(),
          icon: const Icon(Icons.add_rounded),
          label: const Text('创建第一位朋友'),
        ),
      );
    }

    final messages = state.messages;
    final activeMemCount = state.memories.where((m) => m.enabled).length;

    return Column(
      children: [
        // Top minimal header
        Container(
          height: 58,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: warm.canvas,
            border: Border(
              bottom: BorderSide(color: warm.border.withValues(alpha: 0.7)),
            ),
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: isWide ? '收起/展开侧栏' : '朋友列表',
                onPressed: () {
                  if (isWide) {
                    setState(() => _sidebarOpen = !_sidebarOpen);
                  } else {
                    _scaffoldKey.currentState?.openDrawer();
                  }
                },
                icon: Icon(
                  isWide ? Icons.view_sidebar_outlined : Icons.menu_rounded,
                  color: warm.textSecondary,
                  size: 21,
                ),
              ),
              const SizedBox(width: 4),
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
                      style: TextStyle(
                        color: warm.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      state.isGenerating
                          ? '正在输入中…'
                          : (state.activeProvider?.model ?? '未配置 API'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: state.isGenerating
                            ? warm.accent
                            : warm.textMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              Tooltip(
                message: persona.humanizedPacing
                    ? '当前：拟人化分段模式（点击切换为流式单段）'
                    : '当前：流式单段模式（点击切换为拟人化分段）',
                child: IconButton(
                  onPressed: state.toggleHumanizedPacingForActive,
                  icon: Icon(
                    persona.humanizedPacing
                        ? Icons.forum_outlined
                        : Icons.notes_rounded,
                    size: 20,
                    color: persona.humanizedPacing
                        ? warm.accent
                        : warm.textSecondary,
                  ),
                ),
              ),
              Tooltip(
                message: '长期记忆（$activeMemCount 条启用）',
                child: IconButton(
                  onPressed: _openMemory,
                  icon: Badge(
                    isLabelVisible: activeMemCount > 0,
                    label: Text('$activeMemCount'),
                    backgroundColor: warm.accent,
                    child: Icon(
                      Icons.bookmark_border_rounded,
                      size: 21,
                      color: warm.textSecondary,
                    ),
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '更多操作',
                icon: Icon(Icons.more_horiz_rounded, color: warm.textSecondary),
                onSelected: (val) {
                  switch (val) {
                    case 'edit':
                      _openPersonaEditor(existing: persona);
                    case 'memory':
                      _openMemory();
                    case 'clear':
                      _confirmClearChat(persona);
                    case 'settings':
                      _openSettings();
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'edit',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.person_outline_rounded, size: 19),
                      title: Text('编辑人设'),
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'memory',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.bookmark_border_rounded, size: 19),
                      title: Text('管理长期记忆'),
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'settings',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.tune_rounded, size: 19),
                      title: Text('API 与应用设置'),
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'clear',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.cleaning_services_outlined,
                        size: 19,
                        color: warm.danger,
                      ),
                      title: Text(
                        '清空聊天记录',
                        style: TextStyle(color: warm.danger),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Gentle banner when no API provider is configured yet
        if (state.providers.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            color: warm.accentSoft,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Row(
                  children: [
                    Icon(Icons.key_outlined, size: 17, color: warm.accent),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '接入你自己的 OpenAI 兼容 API 后，就可以和 ${persona.name} 开始聊天了。',
                        style: TextStyle(color: warm.textPrimary, fontSize: 13),
                      ),
                    ),
                    TextButton(
                      onPressed: _openSettings,
                      child: const Text('去配置'),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Main single-column chat list
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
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

                  final showAssistantHeader = msg.role == MessageRole.assistant &&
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

        // Bottom floating rounded composer
        ChatComposer(
          personaName: persona.name,
          isGenerating: state.isGenerating,
          onSend: state.sendMessage,
          onStop: state.stopGeneration,
        ),
      ],
    );
  }
}
