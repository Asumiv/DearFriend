import 'package:material_ui/material_ui.dart';

import '../../../app/app_l10n.dart';
import '../../../app/app_state.dart';
import '../../../app/theme.dart';
import '../../../data/models/im_channel_binding.dart';
import '../../../data/models/persona.dart';
import '../friend_manager_screen.dart';
import '../../widgets/clade_backdrop.dart';
import '../../widgets/clade_ui.dart';
import '../../widgets/im_channel_widgets.dart';
import '../../widgets/persona_avatar.dart';

/// Workspace 2: Clade Launchpad / `.book-grid` editorial Friends Gallery.
class FriendsGallery extends StatefulWidget {
  const FriendsGallery({
    super.key,
    required this.state,
    required this.onNewFriend,
    required this.onEdit,
    required this.onOpenChat,
    this.onSelectChatFriend,
    required this.onOpenMemory,
  });

  final AppState state;
  final VoidCallback onNewFriend;
  final ValueChanged<Persona> onEdit;
  final VoidCallback onOpenChat;
  final ValueChanged<String>? onSelectChatFriend;
  final VoidCallback onOpenMemory;

  @override
  State<FriendsGallery> createState() => _FriendsGalleryState();
}

class _FriendsGalleryState extends State<FriendsGallery> {
  final _friendsScrollController = ScrollController();
  int _heroPromptIndex = 0;

  @override
  void dispose() {
    _friendsScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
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
                LayoutBuilder(
                  builder: (context, constraints) {
                    final greeting = Column(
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
                    );
                    final actions = Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('manage-friends'),
                          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => FriendManagerScreen(state: state))),
                          icon: const Icon(Icons.tune_rounded, size: 18),
                          label: Text(l10n.friendsManage),
                        ),
                        FilledButton.icon(
                          key: const ValueKey('create-friend-hero'),
                          onPressed: widget.onNewFriend,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: Text(l10n.createNewFriend),
                        ),
                      ],
                    );
                    if (constraints.maxWidth < 600) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          greeting,
                          const SizedBox(height: 14),
                          Align(alignment: Alignment.centerRight, child: actions),
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(child: greeting),
                        const SizedBox(width: 16),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.58),
                          child: actions,
                        ),
                      ],
                    );
                  },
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
                              hasDraft: state.hasDraft(persona.id),
                              onlineImTypes: state
                                  .onlineImChannelTypesForPersona(persona.id),
                              onChat: () {
                                if (widget.onSelectChatFriend case final select?) {
                                  select(persona.id);
                                } else {
                                  state.selectPersona(persona.id);
                                  widget.onOpenChat();
                                }
                              },
                              onMemory: () {
                                state.selectPersona(persona.id);
                                widget.onOpenMemory();
                              },
                              onEdit: () =>
                                  widget.onEdit(persona),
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
                            onTap: widget.onNewFriend,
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

/// Clade `.book-card` editorial card for each Persona in the Friends Gallery.
class _PersonaBookCard extends StatefulWidget {
  const _PersonaBookCard({
    required this.persona,
    required this.providerModel,
    required this.isSelected,
    required this.hasDraft,
    this.onlineImTypes = const {},
    required this.onChat,
    required this.onMemory,
    required this.onEdit,
  });

  final Persona persona;
  final String? providerModel;
  final bool isSelected;
  final bool hasDraft;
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
                                if (widget.hasDraft) ...[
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
                      if (p.roster.pinned) CladeMonoTag(label: l10n.friendsPin),
                      if (p.roster.muted) CladeMonoTag(label: l10n.friendsMute),
                      if (p.roster.group.isNotEmpty) CladeMonoTag(label: p.roster.group),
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
