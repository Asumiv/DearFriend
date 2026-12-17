import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/history_search.dart';
import '../../data/models/im_channel_binding.dart';
import '../../data/models/persona.dart';
import '../../services/app_update_service.dart';
import '../../services/chat_export_service.dart';

import '../../services/desktop_window_service.dart';
import '../../services/token_estimator.dart';
import '../widgets/about_section.dart';
import '../widgets/chat_composer.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_command_palette.dart';
import '../widgets/clade_ui.dart';
import '../widgets/im_channel_widgets.dart';
import '../widgets/message_bubble.dart';
import '../widgets/persona_avatar.dart';
import '../widgets/typing_indicator.dart';
import 'memory_screen.dart';
import 'persona_editor_screen.dart';
import 'care_screen.dart';
import 'settings_screen.dart';

enum _WorkspaceTab { chat, friends, memory, settings }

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
  final _friendsScrollController = ScrollController();

  _WorkspaceTab _activeTab = _WorkspaceTab.chat;
  bool _sidebarOpen = true;
  int _chatScrollSignal = 0;
  String? _chatTargetId;
  int _heroPromptIndex = 0;
  DateTime? _lastBackPressedAt;
  bool _updateModalOpen = false;
  final _quoteByPersona = <String, String>{};
  final _selectionByPersona = <String, Set<String>>{};

  @override
  void dispose() {
    _friendsScrollController.dispose();
    super.dispose();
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

  void _selectTab(_WorkspaceTab tab, {String? messageId}) {
    setState(() {
      _activeTab = tab;
      if (tab == _WorkspaceTab.chat) {
        _chatTargetId = messageId;
        _chatScrollSignal++;
      }
    });
  }

  void _openChatTab() => _selectTab(_WorkspaceTab.chat);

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
    final l10n = context.l10n;
    try {
      if (state.personas.any((p) => p.id == hit.personaId)) {
        await state.selectPersona(hit.personaId);
        if (!mounted || state.activePersonaId != hit.personaId) return;
        if (hit.kind == HistoryKind.memories) {
          final item = state.memories.where((m) => m.id == hit.id).firstOrNull;
          if (item != null) {
            _selectTab(_WorkspaceTab.memory);
            await MemoryView.openEditor(context, existing: item);
            return;
          }
        } else if (state.messages.any((m) => m.id == hit.id)) {
          _selectTab(_WorkspaceTab.chat, messageId: hit.id);
          return;
        }
      }
    } catch (_) {
      // A sync or deletion can invalidate a result while the panel is open.
    }
    if (mounted) showCladeToast(context, l10n.searchUnavailable, isError: true);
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
          onSelect: () {
            state.selectPersona(p.id);
            _openChatTab();
          },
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

    showCladeCommandPalette(
      context: context,
      actions: actions,
      state: state,
      initialPersonaId: currentChat ? state.activePersonaId : null,
      onHit: (hit) => _openHistoryHit(state, hit),
    );
  }

  String _messagePreview(ChatMessage message, AppL10n l10n) {
    final plain = message.content.trim().replaceAll(RegExp(r'\s+'), ' ');
    return plain.isEmpty ? l10n.chatImageAttachment
        : String.fromCharCodes(plain.runes.take(100));
  }

  Future<String?> _askMessageText({
    required String title, required String initial, String? hint, bool singleLine = false,
  }) async {
    var text = initial;
    final saved = await showCladeModal<bool>(
      context: context, title: title, subtitle: hint, maxWidth: 520,
      bodyBuilder: (ctx) => TextFormField(
        initialValue: initial, autofocus: true,
        minLines: singleLine ? 1 : 3, maxLines: singleLine ? 1 : 8,
        onChanged: (value) => text = value,
      ),
      actionsBuilder: (ctx) => [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l10n.cancel)),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.l10n.save)),
      ],
    );
    return saved == true ? text.trim() : null;
  }

  void _toggleSelected(ChatMessage message) {
    setState(() {
      final selected = _selectionByPersona.putIfAbsent(message.personaId, () => {});
      if (!selected.add(message.id)) selected.remove(message.id);
      if (selected.isEmpty) _selectionByPersona.remove(message.personaId);
    });
  }

  Future<void> _confirmMessageDeletion(
    AppState state, Persona persona, Set<String> ids,
  ) async {
    if (ids.isEmpty) return;
    final l10n = context.l10n;
    final confirmed = await showCladeModal<bool>(
      context: context, title: l10n.chatDeleteSelected(ids.length), subtitle: persona.name,
      bodyBuilder: (ctx) => Text(ctx.l10n.chatDeleteSelectedHint),
      actionsBuilder: (ctx) => [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l10n.cancel)),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.l10n.confirmDelete)),
      ],
    );
    if (confirmed != true || !mounted) return;
    try {
      await state.deleteSelectedMessages(persona.id, ids);
      if (mounted) {
        setState(() {
          _selectionByPersona[persona.id]?.removeAll(ids);
          if (ids.contains(_quoteByPersona[persona.id])) _quoteByPersona.remove(persona.id);
        });
      }
    } catch (_) {
      if (mounted) showCladeToast(context, l10n.chatManageFailed, isError: true);
    }
  }

  Future<void> _showChatFavorites(AppState state, Persona persona) async {
    final rows = state.messages.where((m) => m.pinned || m.favorite).toList().reversed.toList();
    final l10n = context.l10n;
    final id = await showCladeModal<String>(
      context: context, title: l10n.chatFavorites, subtitle: persona.name, maxWidth: 580,
      bodyBuilder: (ctx) => ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 360),
        child: rows.isEmpty ? Text(ctx.l10n.chatNoFavorites)
            : ListView(shrinkWrap: true, children: [
                for (final message in rows)
                  ListTile(
                    leading: Icon(message.pinned ? Icons.push_pin : Icons.star),
                    title: Text(_messagePreview(message, ctx.l10n), overflow: TextOverflow.ellipsis),
                    subtitle: Text(ctx.l10n.formatFriendlyTime(message.createdAt)),
                    onTap: () => Navigator.pop(ctx, message.id),
                  ),
              ]),
      ),
      actionsBuilder: (ctx) => [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l10n.close)),
      ],
    );
    if (mounted && id != null && state.activePersonaId == persona.id) {
      _selectTab(_WorkspaceTab.chat, messageId: id);
    }
  }

  String _exportChatText(List<ChatMessage> messages, Persona persona, AppL10n l10n) =>
      ChatExportService.asText(
        messages: messages, personaName: persona.name,
        userName: persona.userNickname.trim().isEmpty ? l10n.chatExportUser : persona.userNickname,
        attachmentLabel: l10n.chatImageAttachment,
      );

  Future<void> _exportChat(
    AppState state, Persona persona, List<ChatMessage> messages, {required bool image}
  ) async {
    if (messages.isEmpty) return;
    final l10n = context.l10n;
    try {
      final bytes = image ? await ChatExportService.asPng(
        messages: messages, personaName: persona.name,
        userName: persona.userNickname.trim().isEmpty ? l10n.chatExportUser : persona.userNickname,
        attachmentLabel: l10n.chatImageAttachment, resolveImage: state.resolveChatImageFile,
      ) : Uint8List.fromList(utf8.encode(_exportChatText(messages, persona, l10n)));
      if (!mounted) return;
      final ext = image ? 'png' : 'txt';
      final saved = await FilePicker.saveFile(
        dialogTitle: image ? l10n.chatExportImage : l10n.chatExportText,
        fileName: 'dear_friend_chat_${DateTime.now().millisecondsSinceEpoch}.$ext',
        mimeType: image ? 'image/png' : 'text/plain',
        bytes: bytes,
        darwinOptions: DarwinOptions(saveExtensions: [ext]),
        windowsOptions: WindowsOptions(saveExtensions: [ext]),
      );
      if (mounted && saved != null) showCladeToast(context, l10n.chatExportDone);
    } on ChatExportTooLong {
      if (mounted) showCladeToast(context, l10n.chatExportTooLong, isError: true);
    } catch (_) {
      if (mounted) showCladeToast(context, l10n.chatManageFailed, isError: true);
    }
  }

  Future<void> _handleMessageAction(
    AppState state, Persona persona, ChatMessage message, ChatMessageAction action,
  ) async {
    final l10n = context.l10n;
    try {
      switch (action) {
        case ChatMessageAction.copy:
          await Clipboard.setData(ClipboardData(text: message.content));
        case ChatMessageAction.quote:
          setState(() => _quoteByPersona[persona.id] = message.id);
        case ChatMessageAction.favorite:
          await state.updateChatMessage(message, favorite: !message.favorite);
        case ChatMessageAction.pin:
          await state.updateChatMessage(message, pinned: !message.pinned);
        case ChatMessageAction.exclude:
          final excluded = !message.excludedFromContext;
          final ok = await state.updateChatMessage(message, excludedFromContext: excluded);
          if (mounted && excluded && ok) showCladeToast(context, l10n.chatExcludedHint);
        case ChatMessageAction.saveMemory:
          final draft = await state.memoryDraftFromMessage(message);
          if (!mounted) return;
          if (draft == null) {
            showCladeToast(context, l10n.chatManageFailed, isError: true);
          } else {
            await MemoryView.openEditor(context, seed: draft);
          }
        case ChatMessageAction.edit:
          final content = await _askMessageText(
              title: l10n.chatEditMessage, initial: message.content);
          if (content != null && (content.isNotEmpty || message.hasImages)) {
            await state.updateChatMessage(message, content: content);
          }
        case ChatMessageAction.regenerate:
          final confirmed = await showCladeModal<bool>(
            context: context, title: l10n.regenerateReply,
            bodyBuilder: (ctx) => Text(ctx.l10n.chatRegenerateNote),
            actionsBuilder: (ctx) => [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l10n.cancel)),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.l10n.regenerate)),
            ],
          );
          if (confirmed != true || !mounted) return;
          final ok = await state.regenerateMessageVersion(message);
          if (mounted) {
            showCladeToast(context,
              ok ? l10n.chatAlternativeReady : l10n.chatManageFailed, isError: !ok);
          }
        case ChatMessageAction.branch:
          final name = await _askMessageText(
            title: l10n.chatBranch, initial: l10n.chatBranchName(persona.name),
            hint: l10n.chatBranchHint, singleLine: true,
          );
          if (name != null && name.isNotEmpty && mounted) {
            final newChat = await state.branchChatFrom(message, name);
            if (mounted && newChat != null) _openChatTab();
          }
        case ChatMessageAction.select:
          _toggleSelected(message);
        case ChatMessageAction.delete:
          await _confirmMessageDeletion(state, persona, {message.id});
      }
    } catch (_) {
      if (mounted) showCladeToast(context, l10n.chatManageFailed, isError: true);
    }
  }

  Widget _buildMessageSelection(
    BuildContext context, AppState state, Persona persona, List<ChatMessage> selected,
  ) {
    final t = context.l10n;
    final ids = selected.map((m) => m.id).toSet();
    return ColoredBox(
      color: context.warm.primaryWash,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, runSpacing: 2,
          children: [
            Text(t.chatSelected(selected.length)),
            TextButton(onPressed: () => setState(() {
              _selectionByPersona[persona.id] = state.messages.map((m) => m.id).toSet();
            }), child: Text(t.chatSelectAll)),
            IconButton(
              tooltip: t.copy,
              icon: const Icon(Icons.copy_rounded, size: 18),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: _exportChatText(selected, persona, t)));
                if (mounted) showCladeToast(this.context, t.copiedToClipboard);
              },
            ),
            IconButton(tooltip: t.chatExportText, icon: const Icon(Icons.file_download_outlined, size: 18),
                onPressed: () => _exportChat(state, persona, selected, image: false)),
            IconButton(tooltip: t.chatExportImage, icon: const Icon(Icons.image_outlined, size: 18),
                onPressed: () => _exportChat(state, persona, selected, image: true)),
            IconButton(tooltip: t.deleteMessage, icon: const Icon(Icons.delete_outline, size: 18),
                onPressed: () => _confirmMessageDeletion(state, persona, ids)),
            IconButton(tooltip: t.close, icon: const Icon(Icons.close, size: 18),
                onPressed: () => setState(() => _selectionByPersona.remove(persona.id))),
          ],
        ),
      ),
    );
  }


  Future<void> _triggerProactiveCheckin(AppState state, Persona persona) async {
    final l10n = context.l10n;
    if (state.isSendingProactiveFor(persona.id)) return;
    try {
      final outcome = await state.triggerProactiveCheckin(
        persona.id,
        manual: true,
      );
      if (!mounted) return;
      if (outcome.sent) {
        if (outcome.imDeliveredCount > 0) {
          showCladeToast(
            context,
            l10n.proactiveSentWithImToast(
              persona.name,
              outcome.imDeliveredCount,
            ),
          );
        } else if (outcome.imErrors.isNotEmpty) {
          showCladeToast(
            context,
            l10n.proactiveSentImWarnToast(
              persona.name,
              outcome.imErrors.first,
            ),
            isError: true,
            duration: const Duration(seconds: 5),
          );
        } else {
          showCladeToast(context, l10n.proactiveSentToast(persona.name));
        }
      }
    } catch (e) {
      if (!mounted) return;
      showCladeToast(context, l10n.proactiveFailedToast(e), isError: true);
    }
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
    final now = DateTime.now();
    final activeMemCount = state.memories.where((m) => m.isUsableAt(now)).length;

    final action = await showCladeModal<String>(
      context: context,
      title: l10n.contextStatusModalTitle,
      subtitle: l10n.contextStatusModalSub,
      maxWidth: 480,
      bodyBuilder: (ctx) {
        final warm = ctx.warm;
        final t = ctx.l10n;
        final ratio = usage.tokenLimit > 0
            ? usage.usageRatio.clamp(0.0, 1.0)
            : 0.0;
        final isWarn = usage.isHighUsage;
        final tokenText = usage.tokenLimit > 0
            ? '${TokenEstimator.formatCompact(usage.estimatedTokens)} / ${TokenEstimator.formatCompact(usage.inputBudget)} tokens'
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
          if (_activeTab == _WorkspaceTab.chat && state.activePersona != null)
            const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
                _openCommandPalette(state, currentChat: true),
          if (_activeTab == _WorkspaceTab.chat && state.activePersona != null)
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () =>
                _openCommandPalette(state, currentChat: true),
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
                    child: _WorkspaceTabDeck(
                      activeTab: _activeTab,
                      tabBuilder: (context, tab) => switch (tab) {
                        _WorkspaceTab.chat =>
                          _buildChatWorkspace(context, state, isWide: isWide),
                        _WorkspaceTab.friends =>
                          _buildFriendsGallery(context, state),
                        _WorkspaceTab.memory => const MemoryView(),
                        _WorkspaceTab.settings => const SettingsView(),
                      },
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
        onTap: _openChatTab,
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
          if (isCompactMast && _activeTab == _WorkspaceTab.chat) ...[
            CladeCircleButton(
              icon: Icons.menu_rounded,
              tooltip: l10n.friendsListTooltip,
              size: 30,
              onTap: () => _scaffoldKey.currentState?.openDrawer(),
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
                activeIndex: _activeTab.index,
                onSelect: (index) => _selectTab(_WorkspaceTab.values[index]),
              ),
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
              tooltip: l10n.quickSearchTooltip,
              size: 30,
              onTap: () => _openCommandPalette(state),
            ),
            const SizedBox(width: 6),
          ],
          if (state.hasAvailableUpdate && state.latestUpdate != null) ...[
            if (!isCompactMast)
              CladePillBadge(
                label: l10n.updateAvailableBadge(
                  state.latestUpdate!.displayLatestVersion,
                ),
                icon: Icons.system_update_alt_rounded,
                accent: true,
                mono: true,
                onTap: () => _openAvailableUpdateModal(state),
              )
            else
              CladeCircleButton(
                icon: Icons.system_update_alt_rounded,
                tooltip: l10n.updateAvailableBadge(
                  state.latestUpdate!.displayLatestVersion,
                ),
                size: 30,
                active: true,
                onTap: () => _openAvailableUpdateModal(state),
              ),
            SizedBox(width: isCompactMast ? 6 : 8),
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
    );
  }

  /// Mobile / narrow bottom workspace bar harmonized with Clade's hairline aesthetic.
  Widget _buildMobileBottomNav(BuildContext context) {
    final l10n = context.l10n;
    return _MobileBottomNav(
      items: [
        (l10n.navChat, Icons.chat_bubble_outline_rounded),
        (l10n.navFriends, Icons.style_outlined),
        (l10n.navMemory, Icons.bookmark_border_rounded),
        (l10n.navSettings, Icons.tune_rounded),
      ],
      activeIndex: _activeTab.index,
      onSelect: (index) => _selectTab(_WorkspaceTab.values[index]),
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
                onlineImTypes: state.onlineImChannelTypesForPersona(p.id),
                hasUnreadProactive: state.hasUnreadProactive(p.id),
                onTap: () {
                  if (p.id == state.activePersonaId) {
                    _openChatTab();
                  } else {
                    state.selectPersona(p.id);
                  }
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

    final now = DateTime.now();
    final activeMemCount = state.memories.where((m) => m.isUsableAt(now)).length;
    final composerNavigationRevision = state.navigationRevision;
    final lastMessage = state.messages.lastOrNull;
    final pendingMemCount = state.memories.where(
      (m) => m.isPendingConflict && !m.isArchivedAt(now),
    ).length;
    final contextUsage = state.activeContextUsage;
    final showContextPill =
        contextUsage != null && MediaQuery.sizeOf(context).width >= 480;
    final selectedIds = _selectionByPersona[persona.id] ?? const <String>{};
    final selected = state.messages.where((m) => selectedIds.contains(m.id)).toList();
    final quoteTarget = state.messages.where((m) => m.id == _quoteByPersona[persona.id]).firstOrNull;
    final latestPinned = state.messages.where((m) => m.pinned).lastOrNull;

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
                          : (state.isSendingProactiveFor(persona.id)
                              ? l10n.proactiveSendingStatus
                              : (state.isWaitingDebounce
                                  ? l10n.waitingUserContinueStatus
                                  : (state.activeProvider?.model ??
                                      l10n.unconfiguredApiLong))),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: CladeFonts.mono(
                        context,
                        size: 11,
                        color: (state.isGenerating ||
                                state.isWaitingDebounce ||
                                state.isSendingProactiveFor(persona.id))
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
                          ? '${TokenEstimator.formatCompact(contextUsage.estimatedTokens)}/${TokenEstimator.formatCompact(contextUsage.inputBudget)}'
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
                label: pendingMemCount > 0 ? l10n.memoryReviewBadge(pendingMemCount)
                    : l10n.memoryBadgeCount(activeMemCount),
                accent: pendingMemCount > 0 || activeMemCount > 0,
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
                    case 'proactive':
                      unawaited(_triggerProactiveCheckin(state, persona));
                    case 'compress':
                      _openContextStatusModal(state);
                    case 'edit':
                      _openPersonaEditor(existing: persona);
                    case 'memory':
                      setState(() => _activeTab = _WorkspaceTab.memory);
                    case 'settings':
                      setState(() => _activeTab = _WorkspaceTab.settings);
                    case 'favorites':
                      unawaited(_showChatFavorites(state, persona));
                    case 'exportImage':
                      unawaited(_exportChat(state, persona, state.messages, image: true));
                    case 'exportText':
                      unawaited(_exportChat(state, persona, state.messages, image: false));
                    case 'clear':
                      _confirmClearChat(persona);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'proactive',
                    child: Row(
                      children: [
                        const Icon(Icons.auto_awesome_outlined, size: 17),
                        const SizedBox(width: 10),
                        Text(l10n.triggerProactiveMenuAction),
                      ],
                    ),
                  ),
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
                  PopupMenuItem(value: 'favorites', child: Text(l10n.chatFavorites)),
                  PopupMenuItem(value: 'exportText', child: Text(l10n.chatExportText)),
                  PopupMenuItem(value: 'exportImage', child: Text(l10n.chatExportImage)),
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

        if (selected.isNotEmpty)
          _buildMessageSelection(context, state, persona, selected),
        if (latestPinned != null && selected.isEmpty)
          InkWell(
            onTap: () => _selectTab(_WorkspaceTab.chat, messageId: latestPinned.id),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 18),
              child: Row(children: [
                Icon(Icons.push_pin, size: 15, color: warm.primary),
                const SizedBox(width: 7),
                Expanded(child: Text(_messagePreview(latestPinned, l10n),
                    maxLines: 1, overflow: TextOverflow.ellipsis)),
              ]),
            ),
          ),
        // Single-column editorial conversation stream
        Expanded(
          child: _ChatMessageList(
            state: state,
            persona: persona,
            scrollSignal: _chatScrollSignal,
            targetId: _chatTargetId,
            selectedIds: selected.map((m) => m.id).toSet(),
            onMessageAction: (message, action) =>
                unawaited(_handleMessageAction(state, persona, message, action)),
            onOpenQuote: (id) => _selectTab(_WorkspaceTab.chat, messageId: id),
          ),
        ),

        // Subtle debounce coalescing notice above composer when waiting
        AnimatedSize(
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          child: state.isWaitingDebounce
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: warm.surfaceSoft,
                          borderRadius: BorderRadius.circular(CladeRadius.tile),
                          border: Border.all(color: warm.hairline),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.layers_outlined,
                              size: 14,
                              color: warm.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                l10n.debounceWaitingHint(
                                  state.pendingDebounceCount,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: warm.muted,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: state.flushPendingDebounce,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 3.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: warm.primaryWash,
                                    borderRadius:
                                        BorderRadius.circular(CladeRadius.tag),
                                    border: Border.all(
                                      color:
                                          warm.primary.withValues(alpha: 0.32),
                                    ),
                                  ),
                                  child: Text(
                                    l10n.replyNowButton,
                                    style: TextStyle(
                                      color: warm.primary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),

        if (state.careNoticeFor(persona.id))
          TextButton.icon(
            icon: const Icon(Icons.event_available_outlined),
            label: Text(context.l10n.careReview),
            onPressed: () {
              state.openedCare(persona.id);
              Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => CareScreen(personaId: persona.id),
              ));
            },
          ),

        if (quoteTarget != null)
          Padding(
            key: const ValueKey('chat-reply-preview'),
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 0),
            child: Row(
              children: [
                const Icon(Icons.reply, size: 18),
                const SizedBox(width: 8),
                Expanded(child: Text(
                  quoteTarget.excludedFromContext ? l10n.chatLocalOnly : _messagePreview(quoteTarget, l10n),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                )),
                IconButton(tooltip: l10n.cancel, icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() => _quoteByPersona.remove(persona.id))),
              ],
            ),
          ),
        // Bottom floating Clade paper composer
        ChatComposer(
          key: ValueKey('composer:${persona.id}'),
          draft: state.activeDraft,
          commitInProgress: !state.draftReady(persona.id) ||
              state.committingDraft(persona.id),
          navigationRevision: state.navigationRevision,
          readDraftRevision: () => state.draftRevision,
          canDispatch: () => _activeTab == _WorkspaceTab.chat &&
              state.draftReady(persona.id) &&
              state.navigationRevision == composerNavigationRevision,
          onDraftChanged: (draft, imagesChanged) =>
              state.saveDraft(persona.id, draft, imagesChanged: imagesChanged),
          ctrlEnterToSend: state.ctrlEnterToSend,
          onToggleShortcut: () => state.setCtrlEnterToSend(!state.ctrlEnterToSend),
          onRetry: !state.isGenerating && lastMessage != null &&
                  lastMessage.isError && lastMessage.source == null
              ? () => state.retryFailedReply(persona.id, lastMessage.id)
              : null,
          personaName: persona.name,
          isGenerating: state.isGenerating,
          humanizedPacing: persona.humanizedPacing,
          onTogglePacing: state.toggleHumanizedPacingForActive,
          onTypingActivity: state.notifyUserTypingActivity,
          onDispatch: (text, images, revision, accept) {
            final quoteId = _quoteByPersona[persona.id];
            return state.sendMessage(
              text, images: images, replyToMessageId: quoteId,
              consumeDraftFor: persona.id, expectedDraftRevision: revision,
              onAccepted: () {
                accept();
                if (mounted && quoteId != null && _quoteByPersona[persona.id] == quoteId) {
                  setState(() => _quoteByPersona.remove(persona.id));
                }
              },
            );
          },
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
        LayoutBuilder(
          builder: (context, constraints) {
            final extra = (constraints.maxWidth - 1120) / 2;
            final sidePad = 28.0 + (extra > 0 ? extra : 0.0);
            return ListView(
              controller: _friendsScrollController,
              padding: EdgeInsets.fromLTRB(sidePad, 32, sidePad, 64),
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
                              onlineImTypes: state
                                  .onlineImChannelTypesForPersona(persona.id),
                              onChat: () {
                                state.selectPersona(persona.id);
                                _openChatTab();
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
            );
          },
        ),
      ],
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
          return _SlidingPillRow(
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
          return _SlidingPillRow(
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

class _SlidingPillParentData extends ContainerBoxParentData<RenderBox> {}

/// Lays out a horizontal row of tab widgets with child 0 acting as a sliding
/// background pill interpolated directly across the measured tab bounds in a
/// single layout pass (no post-frame jump, and smooth mid-flight retargeting).
class _SlidingPillRow extends MultiChildRenderObjectWidget {
  const _SlidingPillRow({
    required this.fromIndex,
    required this.toIndex,
    required this.progress,
    required this.transitionId,
    this.spacing = 4,
    this.expandItems = false,
    required super.children,
  });

  final int fromIndex;
  final int toIndex;
  final double progress;
  final int transitionId;
  final double spacing;
  final bool expandItems;

  @override
  _RenderSlidingPillRow createRenderObject(BuildContext context) {
    return _RenderSlidingPillRow(
      fromIndex: fromIndex,
      toIndex: toIndex,
      progress: progress,
      transitionId: transitionId,
      spacing: spacing,
      expandItems: expandItems,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSlidingPillRow renderObject,
  ) {
    renderObject.updateConfig(
      fromIndex: fromIndex,
      toIndex: toIndex,
      progress: progress,
      transitionId: transitionId,
      spacing: spacing,
      expandItems: expandItems,
    );
  }
}

class _RenderSlidingPillRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _SlidingPillParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _SlidingPillParentData> {
  _RenderSlidingPillRow({
    required this._fromIndex,
    required this._toIndex,
    required this._progress,
    required this._transitionId,
    required this._spacing,
    required this._expandItems,
  });

  int _fromIndex;
  int _toIndex;
  double _progress;
  int _transitionId;
  double _spacing;
  bool _expandItems;

  Rect? _currentPillRect;
  Rect? _interruptedStartRect;

  void updateConfig({
    required int fromIndex,
    required int toIndex,
    required double progress,
    required int transitionId,
    required double spacing,
    required bool expandItems,
  }) {
    var needsLayout = false;
    if (transitionId != _transitionId) {
      _interruptedStartRect =
          (_progress < 1.0 && _currentPillRect != null) ? _currentPillRect : null;
      _transitionId = transitionId;
      needsLayout = true;
    }
    if (fromIndex != _fromIndex) {
      _fromIndex = fromIndex;
      needsLayout = true;
    }
    if (toIndex != _toIndex) {
      _toIndex = toIndex;
      needsLayout = true;
    }
    if (progress != _progress) {
      _progress = progress;
      if (_progress >= 1.0) {
        _interruptedStartRect = null;
      }
      needsLayout = true;
    }
    if (spacing != _spacing) {
      _spacing = spacing;
      needsLayout = true;
    }
    if (expandItems != _expandItems) {
      _expandItems = expandItems;
      needsLayout = true;
    }
    if (needsLayout) {
      markNeedsLayout();
    }
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _SlidingPillParentData) {
      child.parentData = _SlidingPillParentData();
    }
  }

  List<RenderBox> _collectTabs() {
    final pill = firstChild;
    if (pill == null) return const [];
    final tabs = <RenderBox>[];
    var child = childAfter(pill);
    while (child != null) {
      tabs.add(child);
      child = childAfter(child);
    }
    return tabs;
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final tabs = _collectTabs();
    if (tabs.isEmpty) return 0;
    var total = _spacing * (tabs.length - 1);
    for (final tab in tabs) {
      total += tab.getMinIntrinsicWidth(height);
    }
    return total;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final tabs = _collectTabs();
    if (tabs.isEmpty) return 0;
    var total = _spacing * (tabs.length - 1);
    for (final tab in tabs) {
      total += tab.getMaxIntrinsicWidth(height);
    }
    return total;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final tabs = _collectTabs();
    double maxH = 0;
    for (final tab in tabs) {
      final h = tab.getMinIntrinsicHeight(width);
      if (h > maxH) maxH = h;
    }
    return maxH;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final tabs = _collectTabs();
    double maxH = 0;
    for (final tab in tabs) {
      final h = tab.getMaxIntrinsicHeight(width);
      if (h > maxH) maxH = h;
    }
    return maxH;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    for (final tab in _collectTabs()) {
      final result = tab.getDistanceToActualBaseline(baseline);
      if (result != null) {
        final pd = tab.parentData! as _SlidingPillParentData;
        return result + pd.offset.dy;
      }
    }
    return null;
  }

  @override
  void performLayout() {
    final pill = firstChild;
    if (pill == null) {
      size = constraints.smallest;
      return;
    }

    final tabs = _collectTabs();
    if (tabs.isEmpty) {
      pill.layout(BoxConstraints.tight(Size.zero));
      size = constraints.smallest;
      return;
    }

    final tabCount = tabs.length;
    final totalSpacing = _spacing * (tabCount - 1);
    final tabRects = <Rect>[];
    double x = 0;
    double maxHeight = 0;

    if (_expandItems && constraints.hasBoundedWidth) {
      final itemWidth = ((constraints.maxWidth - totalSpacing) / tabCount)
          .clamp(0.0, double.infinity);
      final itemConstraints = BoxConstraints(
        minWidth: itemWidth,
        maxWidth: itemWidth,
        minHeight: constraints.minHeight,
        maxHeight: constraints.maxHeight,
      );
      for (final tab in tabs) {
        tab.layout(itemConstraints, parentUsesSize: true);
        if (tab.size.height > maxHeight) maxHeight = tab.size.height;
      }
      final rowHeight = constraints.constrainHeight(maxHeight);
      for (var i = 0; i < tabCount; i++) {
        final tab = tabs[i];
        final y = (rowHeight - tab.size.height) / 2;
        (tab.parentData! as _SlidingPillParentData).offset = Offset(x, y);
        tabRects.add(Rect.fromLTWH(x, y, tab.size.width, tab.size.height));
        x += tab.size.width + (i < tabCount - 1 ? _spacing : 0);
      }
      size = constraints.constrain(Size(constraints.maxWidth, rowHeight));
    } else {
      final loose = constraints.loosen();
      for (final tab in tabs) {
        tab.layout(loose, parentUsesSize: true);
        if (tab.size.height > maxHeight) maxHeight = tab.size.height;
      }
      final rowHeight = constraints.constrainHeight(maxHeight);
      for (var i = 0; i < tabCount; i++) {
        final tab = tabs[i];
        final y = (rowHeight - tab.size.height) / 2;
        (tab.parentData! as _SlidingPillParentData).offset = Offset(x, y);
        tabRects.add(Rect.fromLTWH(x, y, tab.size.width, tab.size.height));
        x += tab.size.width + (i < tabCount - 1 ? _spacing : 0);
      }
      size = constraints.constrain(Size(x, rowHeight));
    }

    final safeFrom = _fromIndex.clamp(0, tabCount - 1);
    final safeTo = _toIndex.clamp(0, tabCount - 1);
    final targetRect = tabRects[safeTo];
    final sourceRect = _interruptedStartRect ?? tabRects[safeFrom];
    final pillRect = _progress >= 1.0
        ? targetRect
        : Rect.lerp(sourceRect, targetRect, _progress)!;

    _currentPillRect = pillRect;
    pill.layout(BoxConstraints.tight(pillRect.size));
    (pill.parentData! as _SlidingPillParentData).offset = pillRect.topLeft;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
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

class _SidebarPersonaItem extends StatefulWidget {
  const _SidebarPersonaItem({
    required this.persona,
    required this.selected,
    required this.onTap,
    this.onlineImTypes = const {},
    this.hasUnreadProactive = false,
  });

  final Persona persona;
  final bool selected;
  final VoidCallback onTap;
  final Set<ImChannelType> onlineImTypes;
  final bool hasUnreadProactive;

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
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(
              end: widget.selected ? 1.0 : (_hovered ? 0.5 : 0.0),
            ),
            duration: CladeMotion.fast,
            curve: CladeMotion.editorial,
            builder: (context, t, inner) {
              final bg = t >= 0.5
                  ? Color.lerp(
                      warm.surfaceSoft,
                      warm.surfaceCard,
                      (t - 0.5) * 2.0,
                    )
                  : Color.lerp(
                      Colors.transparent,
                      warm.surfaceSoft,
                      t * 2.0,
                    );
              final borderT = ((t - 0.5) * 2.0).clamp(0.0, 1.0);
              return Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(CladeRadius.tooltip),
                  border: Border.all(
                    color: Color.lerp(
                      Colors.transparent,
                      warm.hairline,
                      borderT,
                    )!,
                  ),
                ),
                child: inner,
              );
            },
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
                if (context.read<AppState>().hasDraft(p.id))
                  CladePillBadge(label: context.l10n.draftBadge),
                if (widget.onlineImTypes.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  ImOnlinePill(
                    compact: true,
                    onlineTypes: widget.onlineImTypes,
                  ),
                ],
                if (widget.hasUnreadProactive && !widget.selected)
                  Container(
                    width: 7,
                    height: 7,
                    margin: const EdgeInsets.only(left: 6),
                    decoration: BoxDecoration(
                      color: warm.primary,
                      shape: BoxShape.circle,
                    ),
                  )
                else if (widget.selected)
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
    this.onlineImTypes = const {},
    required this.onChat,
    required this.onMemory,
    required this.onEdit,
  });

  final Persona persona;
  final String? providerModel;
  final bool isSelected;
  final Set<ImChannelType> onlineImTypes;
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
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: _hovered ? 1.0 : 0.0),
          duration: CladeMotion.fast,
          curve: CladeMotion.editorial,
          builder: (context, t, inner) {
            final borderColor = widget.isSelected
                ? warm.primary
                : Color.lerp(warm.hairline, warm.mutedSoft, t)!;
            return Container(
              constraints: const BoxConstraints(minHeight: 204),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: warm.surfaceCard,
                borderRadius: BorderRadius.circular(CladeRadius.card),
                border: Border.all(color: borderColor),
                boxShadow: t > 0.01
                    ? [
                        BoxShadow(
                          color: warm.hoverShadow.withValues(
                            alpha: warm.hoverShadow.a * t,
                          ),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              child: inner,
            );
          },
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
                                if (context.read<AppState>().hasDraft(p.id)) ...[
                                  const SizedBox(width: 6),
                                  CladePillBadge(label: l10n.draftBadge),
                                ],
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
                      if (widget.onlineImTypes.isNotEmpty)
                        ImOnlinePill(onlineTypes: widget.onlineImTypes),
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

/// Conversation stream anchored to the latest message at the bottom.
///
/// Uses `reverse: true` so opening chat, switching workspace tabs, or switching
/// personas immediately renders the latest messages at scroll offset 0 without
/// lazy-layout extent estimation drift. For short conversations, `shrinkWrap`
/// with top alignment keeps messages flowing naturally from the top until they
/// fill the viewport.
class _ChatMessageList extends StatefulWidget {
  const _ChatMessageList({
    required this.state,
    required this.persona,
    required this.scrollSignal,
    required this.targetId,
    required this.selectedIds,
    required this.onMessageAction,
    required this.onOpenQuote,
  });

  final AppState state;
  final Persona persona;
  final int scrollSignal;
  final String? targetId;
  final Set<String> selectedIds;
  final void Function(ChatMessage, ChatMessageAction) onMessageAction;
  final ValueChanged<String> onOpenQuote;

  @override
  State<_ChatMessageList> createState() => _ChatMessageListState();
}

class _ChatMessageListState extends State<_ChatMessageList> {
  static const _shortThreadShrinkWrapLimit = 20;
  static const _autoFollowThresholdPx = 48.0;

  final _scrollController = ScrollController();
  late String _lastPersonaId;
  late int _lastMessageCount;
  String? _lastMessageId;
  late bool _lastIsGenerating;
  late int _lastScrollSignal;
  String? _anchorId;

  bool get _isNearBottom =>
      !_scrollController.hasClients ||
      _scrollController.offset <= _autoFollowThresholdPx;

  @override
  void initState() {
    super.initState();
    _anchorId = widget.targetId;
    _syncSnapshots();
    widget.state.streamingContentNotifier.addListener(_onStreamingContentChanged);
  }

  @override
  void dispose() {
    widget.state.streamingContentNotifier.removeListener(
      _onStreamingContentChanged,
    );
    _scrollController.dispose();
    super.dispose();
  }

  void _onStreamingContentChanged() {
    if (!mounted) return;
    if (widget.state.streamingContentNotifier.value.isNotEmpty &&
        _isNearBottom) {
      _scrollToLatest(animate: true);
    }
  }

  void _syncSnapshots() {
    final messages = widget.state.messages;
    _lastPersonaId = widget.persona.id;
    _lastMessageCount = messages.length;
    _lastMessageId = messages.isEmpty ? null : messages.last.id;
    _lastIsGenerating = widget.state.isGenerating;
    _lastScrollSignal = widget.scrollSignal;
  }

  void _scrollToLatest({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (_scrollController.offset <= 0.5) return;
      if (animate) {
        _scrollController.animateTo(
          0,
          duration: CladeMotion.page,
          curve: CladeMotion.editorial,
        );
      } else {
        _scrollController.jumpTo(0);
      }
    });
  }

  @override
  void didUpdateWidget(covariant _ChatMessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.state, widget.state)) {
      oldWidget.state.streamingContentNotifier.removeListener(
        _onStreamingContentChanged,
      );
      widget.state.streamingContentNotifier.addListener(
        _onStreamingContentChanged,
      );
    }
    final state = widget.state;
    final messages = state.messages;
    final lastMsgId = messages.isEmpty ? null : messages.last.id;

    final personaChanged = widget.persona.id != _lastPersonaId;
    final signalChanged = widget.scrollSignal != _lastScrollSignal;
    final newMessageArrived = messages.length > _lastMessageCount ||
        (lastMsgId != null && lastMsgId != _lastMessageId);
    final startedGenerating = state.isGenerating && !_lastIsGenerating;

    _syncSnapshots();

    if (signalChanged) {
      _anchorId = widget.targetId;
    } else if (personaChanged ||
        (newMessageArrived && messages.lastOrNull?.role == MessageRole.user) ||
        (_anchorId != null && !messages.any((m) => m.id == _anchorId))) {
      _anchorId = null;
    }
    if (_anchorId != null) return;
    if (personaChanged) {
      _scrollToLatest(animate: false);
    } else if (signalChanged || newMessageArrived ||
        (startedGenerating && _isNearBottom)) {
      _scrollToLatest(animate: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final persona = widget.persona;
    final messages = state.messages;
    final hasGeneratingTail = state.isGenerating;
    final totalCount = messages.length + (hasGeneratingTail ? 1 : 0);
    final useShrinkWrap = totalCount <= _shortThreadShrinkWrapLimit;

    final byId = {for (final message in messages) message.id: message};
    Widget buildRow(BuildContext context, int index) {
      if (index == messages.length) {
        return ValueListenableBuilder<String>(
          valueListenable: state.streamingContentNotifier,
          builder: (context, streamingText, _) {
            if (streamingText.isNotEmpty) {
              return MessageBubble(
                message: ChatMessage(
                  id: 'streaming',
                  personaId: persona.id,
                  role: MessageRole.assistant,
                  content: streamingText,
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
          },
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

      final row = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showTimeDivider) TimeDivider(timestamp: msg.createdAt),
          MessageBubble(
            message: msg,
            persona: persona,
            showAssistantHeader: showAssistantHeader,
            isLastAssistant: isLastAssistant,
            imageFileResolver: state.resolveChatImageFile,
            onRegenerate: isLastAssistant
                ? () => widget.onMessageAction(msg, ChatMessageAction.regenerate) : null,
            onAction: (action) => widget.onMessageAction(msg, action),
            quotedMessage: byId[msg.replyToMessageId],
            onOpenQuote: byId.containsKey(msg.replyToMessageId)
                ? () => widget.onOpenQuote(msg.replyToMessageId!) : null,
            selectionMode: widget.selectedIds.isNotEmpty,
            selected: widget.selectedIds.contains(msg.id),
          ),
        ],
      );
      if (msg.id != _anchorId) return row;
      final warm = context.warm;
      return DecoratedBox(
        key: ValueKey('chat-hit-${msg.id}'),
        decoration: BoxDecoration(
          color: warm.primaryWash,
          borderRadius: BorderRadius.circular(CladeRadius.tile),
          border: Border.all(color: warm.primary),
        ),
        child: row,
      );
    }

    final anchor = _anchorId == null
        ? -1
        : messages.indexWhere((m) => m.id == _anchorId);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: anchor < 0
            ? ListView.builder(
                key: ValueKey('chat-stream-${persona.id}'),
                controller: _scrollController,
                reverse: true,
                shrinkWrap: useShrinkWrap,
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                itemCount: totalCount,
                itemBuilder: (ctx, i) => buildRow(ctx, totalCount - 1 - i),
              )
            : Stack(
                children: [
                  // Both slivers grow away from the exact hit. No height
                  // estimates or eager layout of intervening bubbles needed.
                  CustomScrollView(
                    key: ValueKey(widget.scrollSignal),
                    primary: false,
                    center: const ValueKey('search-center'),
                    anchor: anchor == 0 ? 0 : 0.2,
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                        sliver: SliverList.builder(
                          itemCount: anchor,
                          itemBuilder: (ctx, i) => buildRow(ctx, anchor - 1 - i),
                        ),
                      ),
                      SliverPadding(
                        key: const ValueKey('search-center'),
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 64),
                        sliver: SliverList.builder(
                          itemCount: totalCount - anchor,
                          itemBuilder: (ctx, i) => buildRow(ctx, anchor + i),
                        ),
                      ),
                    ],
                  ),
                  Positioned(
                    bottom: 8,
                    right: 20,
                    child: FilledButton.tonalIcon(
                      onPressed: () => setState(() => _anchorId = null),
                      icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                      label: Text(context.l10n.backToLatest),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Lazily mounts each workspace tab on first visit and keeps visited tabs
/// alive in an offstage pool so switching between Chat, Friends, Memory, and
/// Settings never tears down or rebuilds heavy subtrees from scratch.
class _WorkspaceTabDeck extends StatefulWidget {
  const _WorkspaceTabDeck({
    required this.activeTab,
    required this.tabBuilder,
  });

  final _WorkspaceTab activeTab;
  final Widget Function(BuildContext context, _WorkspaceTab tab) tabBuilder;

  @override
  State<_WorkspaceTabDeck> createState() => _WorkspaceTabDeckState();
}

class _WorkspaceTabDeckState extends State<_WorkspaceTabDeck>
    with SingleTickerProviderStateMixin {
  final Set<_WorkspaceTab> _visitedTabs = <_WorkspaceTab>{};
  final Map<_WorkspaceTab, Widget> _cachedWidgets = <_WorkspaceTab, Widget>{};
  final Map<_WorkspaceTab, ThemeData> _frozenThemes =
      <_WorkspaceTab, ThemeData>{};

  late _WorkspaceTab _currentTab;
  _WorkspaceTab? _outgoingTab;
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
  void didUpdateWidget(covariant _WorkspaceTabDeck oldWidget) {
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
    final orderedTabs = <_WorkspaceTab>[
      for (final tab in _WorkspaceTab.values)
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
    required _WorkspaceTab tab,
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
      key: ValueKey<_WorkspaceTab>(tab),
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
