import 'package:material_ui/material_ui.dart';

import '../../../app/app_l10n.dart';
import '../../../app/app_state.dart';
import '../../../app/theme.dart';
import '../../../data/models/persona.dart';
import '../../../services/token_estimator.dart';
import '../../widgets/clade_ui.dart';
import '../../widgets/persona_avatar.dart';

class ChatPaneHeader extends StatelessWidget {
  const ChatPaneHeader({
    super.key,
    required this.state,
    required this.persona,
    required this.isWide,
    required this.sidebarOpen,
    required this.onToggleSidebar,
    required this.onContext,
    required this.onMemory,
    required this.onEdit,
    required this.onMenuAction,
  });

  final AppState state;
  final Persona persona;
  final bool isWide;
  final bool sidebarOpen;
  final VoidCallback onToggleSidebar;
  final VoidCallback onContext;
  final VoidCallback onMemory;
  final VoidCallback onEdit;
  final ValueChanged<String> onMenuAction;

  PopupMenuItem<String> _chatMenuItem(
    BuildContext context,
    String id,
    IconData icon,
    String label, {
    bool drillIn = false,
    bool danger = false,
  }) {
    final warm = context.warm;
    return PopupMenuItem<String>(
      key: ValueKey('chat-action-$id'),
      value: id,
      height: isWide ? 42 : 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          Icon(icon, size: 17, color: danger ? warm.danger : warm.muted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: danger ? TextStyle(color: warm.danger) : null,
            ),
          ),
          if (drillIn) ...[
            const SizedBox(width: 8),
            Icon(Icons.chevron_right_rounded, color: warm.muted, size: 16),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final now = DateTime.now();
    final activeMemCount = state.memories
        .where((m) => m.isUsableAt(now))
        .length;
    final pendingMemCount = state.memories
        .where((m) => m.isPendingConflict && !m.isArchivedAt(now))
        .length;
    final contextUsage = state.activeContextUsage;
    final tokenPrefix =
        contextUsage?.partialHistory == true ||
            contextUsage?.pendingVisionCaption == true
        ? '≈'
        : '';
    final showContextPill =
        contextUsage != null && MediaQuery.sizeOf(context).width >= 480;
    return Container(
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
              icon: sidebarOpen
                  ? Icons.menu_open_rounded
                  : Icons.view_sidebar_outlined,
              tooltip: sidebarOpen
                  ? l10n.collapseSidebarTooltip
                  : l10n.expandSidebarTooltip,
              onTap: onToggleSidebar,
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
                  style: CladeFonts.serif(context, size: 18, height: 1.15),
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
                    color:
                        (state.isGenerating ||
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
                        ? '$tokenPrefix${TokenEstimator.formatCompact(contextUsage.estimatedTokens)}/${TokenEstimator.formatCompact(contextUsage.inputBudget)}'
                        : '$tokenPrefix${TokenEstimator.formatCompact(contextUsage.estimatedTokens)}'),
              accent:
                  contextUsage.isHighUsage ||
                  state.isCompressingContext ||
                  contextUsage.summaryChunkCount > 0,
              onTap: onContext,
            ),
            const SizedBox(width: 8),
          ],
          CladePillBadge(
            icon: Icons.bookmark_border_rounded,
            label: pendingMemCount > 0
                ? l10n.memoryReviewBadge(pendingMemCount)
                : l10n.memoryBadgeCount(activeMemCount),
            accent: pendingMemCount > 0 || activeMemCount > 0,
            onTap: onMemory,
          ),
          const SizedBox(width: 8),
          CladeCircleButton(
            icon: Icons.person_outline_rounded,
            tooltip: l10n.editPersona,
            onTap: onEdit,
          ),
          const SizedBox(width: 6),
          PopupMenuButton<String>(
            key: const ValueKey('chat-action-menu'),
            tooltip: l10n.moreActions,
            offset: const Offset(0, 38),
            onSelected: onMenuAction,
            itemBuilder: (_) => [
              // Browse or take a copy of this conversation.
              _chatMenuItem(
                context,
                'album',
                Icons.photo_library_outlined,
                l10n.chatAlbumTitle,
              ),
              _chatMenuItem(
                context,
                'favorites',
                Icons.star_outline_rounded,
                l10n.chatFavorites,
              ),
              _chatMenuItem(
                context,
                'export',
                Icons.file_download_outlined,
                l10n.chatExport,
                drillIn: true,
              ),
              const PopupMenuDivider(height: 9),
              // Actions that use the conversation's AI and memory.
              _chatMenuItem(
                context,
                'proactive',
                Icons.auto_awesome_outlined,
                l10n.triggerProactiveMenuAction,
              ),
              _chatMenuItem(
                context,
                'compress',
                Icons.compress_rounded,
                l10n.compressContextAction,
              ),
              _chatMenuItem(
                context,
                'memory',
                Icons.bookmark_border_rounded,
                l10n.manageLongTermMemory,
              ),
              const PopupMenuDivider(height: 9),
              _chatMenuItem(
                context,
                'edit',
                Icons.person_outline_rounded,
                l10n.editPersona,
              ),
              _chatMenuItem(
                context,
                'settings',
                Icons.tune_rounded,
                l10n.apiAndGlobalSettings,
              ),
              const PopupMenuDivider(),
              _chatMenuItem(
                context,
                'clear',
                Icons.cleaning_services_outlined,
                l10n.clearChatHistory,
                danger: true,
              ),
            ],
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
          ),
        ],
      ),
    );
  }
}
