import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/persona.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_detail_page.dart';
import '../widgets/clade_ui.dart';
import '../widgets/persona_avatar.dart';

enum _Action { pin, mute, file, archive }

class FriendManagerScreen extends StatefulWidget {
  const FriendManagerScreen({super.key, required this.state});
  final AppState state;

  @override
  State<FriendManagerScreen> createState() => _FriendManagerState();
}

class _FriendManagerState extends State<FriendManagerScreen> {
  var archived = false, busy = false;
  String query = '';
  String? group;

  Future<void> _save(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        showCladeToast(context, context.l10n.friendsWriteError, isError: true);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _choose(Persona p, _Action action) async {
    final state = widget.state, r = p.roster;
    switch (action) {
      case _Action.pin:
        await _save(() => state.editFriend(p.id, pinned: !r.pinned));
      case _Action.mute:
        await _save(() => state.editFriend(p.id, muted: !r.muted));
      case _Action.archive:
        await _save(() => state.editFriend(p.id, archived: !r.archived));
      case _Action.file:
        final l = context.l10n;
        var fileGroup = r.group, note = r.note, tags = r.tags.join(', ');
        final result = await showCladeModal<bool>(
          context: context,
          title: l.friendsDetails,
          subtitle: l.friendsFileHint,
          bodyBuilder: (ctx) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                PersonaAvatar(persona: p, size: 34),
                const SizedBox(width: 10),
                Expanded(child: Text(p.name, style: CladeFonts.serif(ctx, size: 18))),
              ]),
              const SizedBox(height: 18),
              TextFormField(
                key: const ValueKey('friend-group'),
                initialValue: r.group,
                decoration: InputDecoration(labelText: l.friendsGroup),
                onChanged: (v) => fileGroup = v,
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('friend-note'),
                initialValue: r.note,
                minLines: 2,
                maxLines: 3,
                decoration: InputDecoration(labelText: l.friendsNote, alignLabelWithHint: true),
                onChanged: (v) => note = v,
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('friend-tags'),
                initialValue: r.tags.join(', '),
                decoration: InputDecoration(labelText: l.friendsTags),
                onChanged: (v) => tags = v,
              ),
            ],
          ),
          actionsBuilder: (ctx) => [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.cancel)),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l.save)),
          ],
        );
        if (result == true && mounted) {
          await _save(() => state.editFriend(p.id,
            group: fileGroup, note: note, tags: tags.split(RegExp('[,，、]')),
          ));
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n, state = widget.state;
    final warm = context.warm;
    final hint = TextStyle(color: warm.muted, fontSize: 12.5, height: 1.5);
    return CladeDetailPage(
      title: l.friendsManage,
      backdrop: CladeBackdropKind.cardDeck,
      maxWidth: 840,
      child: ListenableBuilder(listenable: state, builder: (_, _) {
        final all = archived ? state.archivedFriends : state.personas;
        final groups = all.map((p) => p.roster.group).toSet().toList()..sort();
        final useGroup = groups.contains(group) ? group : null;
        final rows = all.where((p) => (useGroup == null || p.roster.group == useGroup) &&
          [p.name, p.roster.group, p.roster.note, ...p.roster.tags]
              .any((s) => s.toLowerCase().contains(query))).toList();
        final drag = !archived && !busy && !state.sortFriendsByRecent && query.isEmpty;
        final label = useGroup == null ? l.friendsAllGroups :
            useGroup.isEmpty ? l.friendsNoGroup : useGroup;
        return CustomScrollView(slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(18, 24, 18, 16),
            sliver: SliverToBoxAdapter(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CladeSegmentedControl<bool>(
                  expand: true,
                  selected: archived,
                  items: [
                    (false, l.friendsActive, Icons.people_outline_rounded),
                    (true, '${l.friendsArchived} (${state.archivedFriends.length})', Icons.archive_outlined),
                  ],
                  itemKey: (v) => ValueKey(v ? 'roster-archived' : 'roster-active'),
                  onChanged: (v) => setState(() { archived = v; group = null; }),
                ),
                const SizedBox(height: 14),
                TextField(
                  decoration: InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded, size: 19, color: warm.muted),
                    hintText: l.friendsSearch,
                  ),
                  onChanged: (s) => setState(() => query = s.trim().toLowerCase()),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 18,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    PopupMenuButton<int>(
                      tooltip: l.friendsGroup,
                      onSelected: (i) => setState(() => group = i == -1 ? null : groups[i]),
                      itemBuilder: (_) => [
                        PopupMenuItem(value: -1, child: Text(l.friendsAllGroups)),
                        for (var i = 0; i < groups.length; i++)
                          PopupMenuItem(value: i, child: Text(
                            groups[i].isEmpty ? l.friendsNoGroup : groups[i],
                          )),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: warm.inputBg,
                          borderRadius: BorderRadius.circular(CladeRadius.control),
                          border: Border.all(color: warm.hairline),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
                          const SizedBox(width: 6),
                          Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: warm.muted),
                        ]),
                      ),
                    ),
                    if (!archived)
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Flexible(child: Text(l.friendsRecent, style: TextStyle(color: warm.body, fontSize: 13))),
                        const SizedBox(width: 8),
                        CladeSwitch(
                          value: state.sortFriendsByRecent,
                          onChanged: busy ? null : (v) => _save(() => state.setSortFriendsByRecent(v)),
                        ),
                      ]),
                  ],
                ),
                const SizedBox(height: 12),
                Text(archived ? l.friendsArchiveHint : l.friendsSortHint, style: hint),
                if (!archived) Text(l.friendsMuteHint, style: hint),
                if (rows.isEmpty) ...[
                  const SizedBox(height: 18),
                  CladeEmptyState(icon: Icons.people_outline_rounded, title: l.friendsEmpty),
                ],
              ],
            )),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 36),
            sliver: SliverReorderableList(itemCount: rows.length,
              proxyDecorator: (child, _, _) => Material(color: context.warm.surfaceCard,
                borderRadius: BorderRadius.circular(CladeRadius.tile), elevation: 3, child: child),
              onReorderItem: (oldIndex, newIndex) {
                if (!drag || oldIndex == newIndex) return;
                final p = rows[oldIndex], tier = rows.where((q) => q.roster.pinned == p.roster.pinned).toList();
                final start = rows.indexOf(tier.first);
                final before = tier.map((q) => q.id).toList();
                final after = [...before]..removeAt(oldIndex-start);
                after.insert((newIndex-start).clamp(0, after.length), p.id);
                _save(() => state.reorderFriends(before, after));
              },
              itemBuilder: (_, i) {
                final p = rows[i], r = p.roster;
                final details = [if (r.pinned) l.friendsPin, if (r.muted) l.friendsMute,
                  if (r.group.isNotEmpty) r.group, for (final t in r.tags) '#$t',
                  if (r.note.isNotEmpty) r.note].join(' · ');
                return Padding(
                  key: ValueKey('friend-${p.id}'),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: CladeSetCard(children: [
                    CladeSetRow(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      leading: PersonaAvatar(persona: p, size: 36),
                      title: p.name,
                      titleMaxLines: 1,
                      subtitle: details.isEmpty ? null : details,
                      subtitleMaxLines: 2,
                      onTap: busy ? null : () => _choose(p, _Action.file),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        PopupMenuButton<_Action>(key: ValueKey('friend-menu-${p.id}'), enabled: !busy,
                          icon: Icon(Icons.more_horiz_rounded, color: warm.muted, size: 19),
                          onSelected: (a) => _choose(p, a), itemBuilder: (_) => [
                            if (!archived) PopupMenuItem(value: _Action.pin, child: Text(r.pinned ? l.friendsUnpin : l.friendsPin)),
                            if (!archived) PopupMenuItem(value: _Action.mute, child: Text(r.muted ? l.friendsUnmute : l.friendsMute)),
                            PopupMenuItem(value: _Action.file, child: Text(l.friendsDetails)),
                            PopupMenuItem(value: _Action.archive, child: Text(archived ? l.friendsRestore : l.friendsArchive)),
                          ]),
                        if (drag) ReorderableDragStartListener(key: ValueKey('friend-drag-${p.id}'), index: i,
                          child: Tooltip(message: l.friendsMove, child: SizedBox(width: 36, height: 44,
                            child: Icon(Icons.drag_handle_rounded, size: 18, color: warm.muted)))),
                      ]),
                    ),
                  ]),
                );
              },
            ),
          ),
        ]);
      }),
    );
  }
}
