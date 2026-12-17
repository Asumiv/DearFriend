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

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final now = DateTime.now();
    final activeMemCount = state.memories.where((m) => m.isUsableAt(now)).length;
    final pendingMemCount = state.memories.where(
      (m) => m.isPendingConflict && !m.isArchivedAt(now),
    ).length;
    final contextUsage = state.activeContextUsage;
    final tokenPrefix = contextUsage?.partialHistory == true ||
        contextUsage?.pendingVisionCaption == true ? '≈' : '';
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
                      ? '$tokenPrefix${TokenEstimator.formatCompact(contextUsage.estimatedTokens)}/${TokenEstimator.formatCompact(contextUsage.inputBudget)}'
                      : '$tokenPrefix${TokenEstimator.formatCompact(contextUsage.estimatedTokens)}'),
              accent: contextUsage.isHighUsage ||
                  state.isCompressingContext ||
                  contextUsage.summaryChunkCount > 0,
              onTap: onContext,
            ),
            const SizedBox(width: 8),
          ],
          CladePillBadge(
            icon: Icons.bookmark_border_rounded,
            label: pendingMemCount > 0 ? l10n.memoryReviewBadge(pendingMemCount)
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
            tooltip: l10n.moreActions,
            offset: const Offset(0, 38),
            onSelected: onMenuAction,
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
