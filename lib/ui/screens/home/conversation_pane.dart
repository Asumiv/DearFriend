import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/app_l10n.dart';
import '../../../app/app_state.dart';
import '../../../app/theme.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/persona.dart';
import '../../../services/chat_export_service.dart';
import '../../../services/chat_album_files.dart';
import '../../widgets/chat_album_view.dart';
import '../../widgets/chat_album_storage_dialog.dart';
import '../../widgets/chat_composer.dart';
import '../../widgets/clade_ui.dart';
import '../../widgets/message_bubble.dart';
import '../care_screen.dart';
import '../memory_screen.dart';
import 'chat_context_actions.dart';
import 'chat_message_list.dart';
import 'chat_pane_header.dart';

/// Owns ephemeral conversation UI (reply target, selection and chat actions).
/// Domain data and mutations still go through the existing AppState facade.
class ConversationPane extends StatefulWidget {
  const ConversationPane({
    super.key,
    required this.state,
    required this.isWide,
    required this.sidebarOpen,
    required this.scrollSignal,
    required this.isChatActive,
    required this.canReadChat,
    required this.onReadingPosition,
    required this.restorePosition,
    required this.onBackToReading,
    required this.onJumpToLatest,
    required this.onToggleSidebar,
    required this.onNewFriend,
    required this.onEdit,
    required this.onOpenMemory,
    required this.onOpenSettings,
    required this.onOpenChat,
    required this.onOpenAlbumMessage,
  });

  final AppState state;
  final bool isWide;
  final bool sidebarOpen;
  final int scrollSignal;
  final bool Function() isChatActive;
  final bool Function() canReadChat;
  final ValueChanged<ChatReadingPosition> onReadingPosition;
  final ChatReadingPosition? restorePosition;
  final VoidCallback? onBackToReading;
  final VoidCallback onJumpToLatest;
  final VoidCallback onToggleSidebar;
  final VoidCallback onNewFriend;
  final ValueChanged<Persona> onEdit;
  final VoidCallback onOpenMemory;
  final VoidCallback onOpenSettings;
  final ValueChanged<String?> onOpenChat;
  final Future<bool> Function(String personaId, String messageId) onOpenAlbumMessage;

  @override
  State<ConversationPane> createState() => _ConversationPaneState();
}

class _ConversationPaneState extends State<ConversationPane> {
  final _quoteByPersona = <String, ChatMessage>{};
  final _selectionByPersona = <String, Set<String>>{};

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
          if (ids.contains(_quoteByPersona[persona.id]?.id)) _quoteByPersona.remove(persona.id);
        });
      }
    } catch (_) {
      if (mounted) showCladeToast(context, l10n.chatManageFailed, isError: true);
    }
  }

  Future<void> _showChatAlbum(AppState state, Persona persona) async {
    final files = ChatAlbumFiles(state.imageStore);
    var albumOpen = true;
    try {
      await showChatAlbum(
        context,
        ChatAlbumView(
          personaName: persona.name,
          loadPage: (after) => state.loadChatAlbumPage(persona.id, after),
          resolve: files.resolve,
          saveOriginal: files.saveOriginal,
          copyImage: files.canCopyImage ? files.copyImage : null,
          exportOriginals: files.canExportOriginals ? files.exportOriginals : null,
          loadStorageBytes: () => state.measureChatAlbumStorage(
            persona.id, files.resolve, stillOpen: () => mounted && albumOpen,
          ),
          inspectUnreferenced: () => showChatAlbumStorageInspection(context, state),
          jumpToMessage: (id) => widget.onOpenAlbumMessage(persona.id, id),
        ),
      );
    } finally {
      albumOpen = false;
    }
  }

  Future<void> _showChatFavorites(AppState state, Persona persona) async {
    final l10n = context.l10n;
    final List<ChatMessage> rows;
    try {
      rows = await state.markedChatMessages(persona.id);
    } catch (_) {
      if (mounted) showCladeToast(context, l10n.chatManageFailed, isError: true);
      return;
    }
    if (!mounted || state.activePersonaId != persona.id) return;
    final id = await showCladeModal<String>(
      context: context, title: l10n.chatFavorites, subtitle: persona.name, maxWidth: 580,
      bodyBuilder: (ctx) => ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 360),
        child: rows.isEmpty
            ? CladeEmptyState(icon: Icons.star_outline_rounded, title: ctx.l10n.chatNoFavorites)
            : ListView.separated(
                shrinkWrap: true,
                itemCount: rows.length,
                separatorBuilder: (_, _) => Divider(height: 1, color: ctx.warm.hairlineSoft),
                itemBuilder: (_, index) {
                  final message = rows[index];
                  return CladeSetRow(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                    leading: Icon(message.pinned ? Icons.push_pin_rounded : Icons.star_rounded,
                      size: 17, color: ctx.warm.primary),
                    title: _messagePreview(message, ctx.l10n),
                    titleMaxLines: 2,
                    subtitle: ctx.l10n.formatFriendlyTime(message.createdAt),
                    trailing: Icon(Icons.chevron_right_rounded, color: ctx.warm.muted, size: 17),
                    onTap: () => Navigator.pop(ctx, message.id),
                  );
                },
              ),
      ),
      actionsBuilder: (ctx) => [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.l10n.close)),
      ],
    );
    if (mounted && id != null && state.activePersonaId == persona.id) {
      widget.onOpenChat(id);
    }
  }

  Future<void> _showChatExportFormats(AppState state, Persona persona) async {
    final format = await showCladeModal<bool>(
      context: context,
      title: context.l10n.chatExport,
      maxWidth: 430,
      bodyBuilder: (ctx) {
        final l10n = ctx.l10n;
        final warm = ctx.warm;
        Widget choice({
          required String id,
          required String label,
          required IconData icon,
          required bool image,
        }) => Material(
          // CladeSetCard paints its own surface; give the tile an ink layer
          // above that background so keyboard focus remains visible.
          type: MaterialType.transparency,
          child: ListTile(
            key: ValueKey('chat-export-choice-$id'),
            dense: true,
            autofocus: !image,
            minLeadingWidth: 22,
            leading: Icon(icon, color: warm.primary, size: 18),
            title: Text(label),
            titleTextStyle: TextStyle(
              color: warm.ink, fontSize: 14, fontWeight: FontWeight.w500,
            ),
            onTap: () => Navigator.pop(ctx, image),
          ),
        );

        return CladeSetCard(
          children: [
            choice(id: 'text', label: l10n.chatExportText,
              icon: Icons.description_outlined, image: false),
            choice(id: 'image', label: l10n.chatExportImage,
              icon: Icons.image_outlined, image: true),
          ],
        );
      },
    );
    if (!mounted || format == null || state.activePersonaId != persona.id) return;
    await _exportChat(state, persona, image: format);
  }

  String _exportChatText(List<ChatMessage> messages, Persona persona, AppL10n l10n) =>
      ChatExportService.asText(
        messages: messages, personaName: persona.name,
        userName: persona.userNickname.trim().isEmpty ? l10n.chatExportUser : persona.userNickname,
        attachmentLabel: l10n.chatImageAttachment,
      );

  Future<void> _exportChat(
    AppState state, Persona persona, {Set<String>? selectedIds, required bool image}
  ) async {
    final l10n = context.l10n;
    try {
      // Export history is an explicit whole-chat action, never the viewport.
      final messages = selectedIds == null
          ? await state.allChatMessagesForExport(persona.id)
          : await state.selectedChatMessages(persona.id, Set.of(selectedIds));
      if (!mounted || state.activePersonaId != persona.id || messages.isEmpty) return;
      final bytes = image ? await ChatExportService.asPng(
        messages: messages, personaName: persona.name,
        userName: persona.userNickname.trim().isEmpty ? l10n.chatExportUser : persona.userNickname,
        attachmentLabel: l10n.chatImageAttachment, resolveImage: state.resolveChatImageFile,
      ) : Uint8List.fromList(utf8.encode(_exportChatText(messages, persona, l10n)));
      if (!mounted || state.activePersonaId != persona.id) return;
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
          setState(() => _quoteByPersona[persona.id] = message);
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
            if (mounted && newChat != null) widget.onOpenChat(null);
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
    BuildContext context, AppState state, Persona persona, Set<String> ids,
  ) {
    final t = context.l10n;
    return ColoredBox(
      color: context.warm.primaryWash,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, runSpacing: 2,
          children: [
            Text(t.chatSelected(ids.length)),
            TextButton(onPressed: () async {
              try {
                final all = await state.allChatMessageIds(persona.id);
                if (mounted && state.activePersonaId == persona.id) {
                  setState(() => _selectionByPersona[persona.id] = all.toSet());
                }
              } catch (_) {
                if (mounted) showCladeToast(this.context, t.chatManageFailed, isError: true);
              }
            }, child: Text(t.chatSelectAll)),
            IconButton(
              tooltip: t.copy,
              icon: const Icon(Icons.copy_rounded, size: 18),
              onPressed: () async {
                try {
                  final selected = await state.selectedChatMessages(persona.id, Set.of(ids));
                  if (!mounted || state.activePersonaId != persona.id) return;
                  await Clipboard.setData(ClipboardData(text: _exportChatText(selected, persona, t)));
                  if (mounted) showCladeToast(this.context, t.copiedToClipboard);
                } catch (_) {
                  if (mounted) showCladeToast(this.context, t.chatManageFailed, isError: true);
                }
              },
            ),
            IconButton(tooltip: t.chatExportText, icon: const Icon(Icons.file_download_outlined, size: 18),
                onPressed: () => _exportChat(state, persona, selectedIds: ids, image: false)),
            IconButton(tooltip: t.chatExportImage, icon: const Icon(Icons.image_outlined, size: 18),
                onPressed: () => _exportChat(state, persona, selectedIds: ids, image: true)),
            IconButton(tooltip: t.deleteMessage, icon: const Icon(Icons.delete_outline, size: 18),
                onPressed: () => _confirmMessageDeletion(state, persona, ids)),
            IconButton(tooltip: t.close, icon: const Icon(Icons.close, size: 18),
                onPressed: () => setState(() => _selectionByPersona.remove(persona.id))),
          ],
        ),
      ),
    );
  }

  void _onMenuAction(String action, AppState state, Persona persona) {
    switch (action) {
      case 'proactive':
        unawaited(triggerChatCheckin(context, state, persona));
      case 'compress':
        showChatContextStatus(context, state, onManage: widget.onOpenMemory);
      case 'edit':
        widget.onEdit(persona);
      case 'memory':
        widget.onOpenMemory();
      case 'settings':
        widget.onOpenSettings();
      case 'album':
        unawaited(_showChatAlbum(state, persona));
      case 'favorites':
        unawaited(_showChatFavorites(state, persona));
      case 'export':
        unawaited(_showChatExportFormats(state, persona));
      case 'clear':
        confirmClearChat(context, persona);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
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
              onPressed: widget.onNewFriend,
              icon: const Icon(Icons.add_rounded, size: 17),
              label: Text(l10n.createFirstFriend),
            ),
          ),
        ),
      );
    }

    final composerNavigationRevision = state.navigationRevision;
    final lastMessage = state.messages.lastOrNull;
    final selectedIds = _selectionByPersona[persona.id] ?? const <String>{};
    final chosenQuote = _quoteByPersona[persona.id];
    final quoteTarget = chosenQuote == null ? null : state.visibleChatMessages
        .where((m) => m.id == chosenQuote.id).firstOrNull ??
            state.quotedChatMessage(chosenQuote.id) ?? chosenQuote;
    final latestPinned = state.latestPinnedMessage;

    return Column(
      children: [
        ChatPaneHeader(
          state: state,
          persona: persona,
          isWide: widget.isWide,
          sidebarOpen: widget.sidebarOpen,
          onToggleSidebar: widget.onToggleSidebar,
          onContext: () => showChatContextStatus(context, state, onManage: widget.onOpenMemory),
          onMemory: widget.onOpenMemory,
          onEdit: () => widget.onEdit(persona),
          onMenuAction: (action) => _onMenuAction(action, state, persona),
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
                          widget.onOpenSettings(),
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

        if (selectedIds.isNotEmpty)
          _buildMessageSelection(context, state, persona, selectedIds),
        if (latestPinned != null && selectedIds.isEmpty)
          InkWell(
            onTap: () => widget.onOpenChat(latestPinned.id),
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
          child: ChatMessageList(
            state: state,
            persona: persona,
            scrollSignal: widget.scrollSignal,
            canReadChat: widget.canReadChat,
            onReadingPosition: widget.onReadingPosition,
            restorePosition: widget.restorePosition,
            onBackToReading: widget.onBackToReading,
            onJumpToLatest: widget.onJumpToLatest,
            selectedIds: selectedIds,
            onMessageAction: (message, action) =>
                unawaited(_handleMessageAction(state, persona, message, action)),
            onOpenQuote: (id) => widget.onOpenChat(id),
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
          readDraftRevision: () => state.draftRevision,
          canDispatch: () => widget.isChatActive() &&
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
            final quoteId = _quoteByPersona[persona.id]?.id;
            return state.sendMessage(
              text, images: images, replyToMessageId: quoteId,
              consumeDraftFor: persona.id, expectedDraftRevision: revision,
              onAccepted: () {
                accept();
                if (mounted && state.activePersonaId == persona.id && state.chatAnchorId != null) {
                  widget.onOpenChat(null);
                }
                if (mounted && quoteId != null && _quoteByPersona[persona.id]?.id == quoteId) {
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
}
