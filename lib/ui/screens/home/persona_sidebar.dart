import 'package:material_ui/material_ui.dart';

import '../../../app/app_l10n.dart';
import '../../../app/app_state.dart';
import '../../../app/chat_reading_l10n.dart';
import '../../../app/theme.dart';
import '../../../data/models/im_channel_binding.dart';
import '../../../data/models/persona.dart';
import '../../widgets/clade_ui.dart';
import '../../widgets/im_channel_widgets.dart';
import '../../widgets/persona_avatar.dart';

/// Left `.toc` persona sidebar.
class PersonaSidebar extends StatelessWidget {
  const PersonaSidebar({
    super.key,
    required this.state,
    required this.closeDrawerOnSelect,
    required this.onNewFriend,
    required this.onOpenChat,
    required this.onOpenSettings,
    this.onSelectPersona,
  });

  final AppState state;
  final bool closeDrawerOnSelect;
  final VoidCallback onNewFriend;
  final VoidCallback onOpenChat;
  final VoidCallback onOpenSettings;
  final ValueChanged<String>? onSelectPersona;

  @override
  Widget build(BuildContext context) {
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
                  onNewFriend();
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
                hasDraft: state.hasDraft(p.id),
                onlineImTypes: state.onlineImChannelTypesForPersona(p.id),
                hasUnreadProactive: state.hasUnreadProactive(p.id),
                unreadCount: state.unreadChatCount(p.id),
                onTap: () {
                  if (p.id == state.activePersonaId) {
                    onOpenChat();
                  } else {
                    if (onSelectPersona case final select?) {
                      select(p.id);
                    } else {
                      state.selectPersona(p.id);
                    }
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
                onOpenSettings();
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
}

class _SidebarPersonaItem extends StatefulWidget {
  const _SidebarPersonaItem({
    required this.persona,
    required this.selected,
    required this.hasDraft,
    required this.onTap,
    this.onlineImTypes = const {},
    this.hasUnreadProactive = false,
    this.unreadCount = 0,
  });

  final Persona persona;
  final bool selected;
  final bool hasDraft;
  final VoidCallback onTap;
  final Set<ImChannelType> onlineImTypes;
  final bool hasUnreadProactive;
  final int unreadCount;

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
                if (p.roster.pinned) Icon(Icons.push_pin_outlined, size: 13, color: warm.muted),
                if (p.roster.muted) Icon(Icons.notifications_off_outlined, size: 13, color: warm.muted),
                if (widget.hasDraft)
                  CladePillBadge(label: context.l10n.draftBadge),
                if (widget.onlineImTypes.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  ImOnlinePill(
                    compact: true,
                    onlineTypes: widget.onlineImTypes,
                  ),
                ],
                if (widget.unreadCount > 0) ...[
                  const SizedBox(width: 6),
                  Tooltip(
                    message: context.l10n.chatUnreadJump(widget.unreadCount),
                    child: CladePillBadge(
                      label: widget.unreadCount > 99 ? '99+' : widget.unreadCount.toString(),
                      accent: true,
                    ),
                  ),
                ] else if (widget.hasUnreadProactive && !widget.selected)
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
