import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/persona.dart';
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
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.friendsWriteError)));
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
        final result = await showDialog<({String group, String note, List<String> tags})>(
          context: context, builder: (_) => _FileDialog(friend: p));
        if (result != null && mounted) {
          await _save(() => state.editFriend(p.id, group: result.group, note: result.note, tags: result.tags));
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n, state = widget.state;
    return Scaffold(
      appBar: AppBar(title: Text(l.friendsManage)),
      body: SafeArea(child: ListenableBuilder(listenable: state, builder: (_, _) {
        final all = archived ? state.archivedFriends : state.personas;
        final groups = all.map((p) => p.roster.group).toSet().toList()..sort();
        final useGroup = groups.contains(group) ? group : null;
        final rows = all.where((p) => (useGroup == null || p.roster.group == useGroup) &&
          [p.name, p.roster.group, p.roster.note, ...p.roster.tags]
              .any((s) => s.toLowerCase().contains(query))).toList();
        final drag = !archived && !busy && !state.sortFriendsByRecent && query.isEmpty;
        return Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 840),
          child: CustomScrollView(slivers: [
            SliverPadding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              sliver: SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(spacing: 8, children: [
                    ChoiceChip(label: Text(l.friendsActive), selected: !archived,
                      onSelected: (_) => setState(() { archived = false; group = null; })),
                    ChoiceChip(key: const ValueKey('roster-archived'),
                      label: Text('${l.friendsArchived} (${state.archivedFriends.length})'), selected: archived,
                      onSelected: (_) => setState(() { archived = true; group = null; })),
                  ]),
                  const SizedBox(height: 8),
                  TextField(decoration: InputDecoration(prefixIcon: const Icon(Icons.search),
                    hintText: l.friendsSearch),
                    onChanged: (s) => setState(() => query = s.trim().toLowerCase())),
                  Wrap(spacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    PopupMenuButton<int>(tooltip: l.friendsGroup,
                      onSelected: (i) => setState(() => group = i == -1 ? null : groups[i]),
                      itemBuilder: (_) => [
                        PopupMenuItem(value: -1, child: Text(l.friendsAllGroups)),
                        for (var i=0; i<groups.length; i++) PopupMenuItem(value: i,
                          child: Text(groups[i].isEmpty ? l.friendsNoGroup : groups[i])),
                      ], child: Padding(padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text('${useGroup == null ? l.friendsAllGroups : useGroup.isEmpty ? l.friendsNoGroup : useGroup} ▾'))),
                    if (!archived) FilterChip(label: Text(l.friendsRecent),
                      selected: state.sortFriendsByRecent,
                      onSelected: busy ? null : (v) => _save(() => state.setSortFriendsByRecent(v))),
                  ]),
                  Text(archived ? l.friendsArchiveHint : l.friendsSortHint,
                    style: TextStyle(color: context.warm.muted)),
                  if (!archived) Text(l.friendsMuteHint, style: TextStyle(color: context.warm.muted)),
                  if (rows.isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 24), child: Text(l.friendsEmpty)),
                ]))),
            SliverReorderableList(itemCount: rows.length,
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
            }, itemBuilder: (_, i) {
              final p = rows[i], r = p.roster;
              final details = [if (r.pinned) l.friendsPin, if (r.muted) l.friendsMute,
                if (r.group.isNotEmpty) r.group, for (final t in r.tags) '#$t',
                if (r.note.isNotEmpty) r.note].join(' · ');
              return ListTile(key: ValueKey('friend-${p.id}'), leading: PersonaAvatar(persona: p, size: 36),
                title: Text(p.name), subtitle: details.isEmpty ? null :
                    Text(details, maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: busy ? null : () => _choose(p, _Action.file),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  PopupMenuButton<_Action>(key: ValueKey('friend-menu-${p.id}'), enabled: !busy,
                    onSelected: (a) => _choose(p, a), itemBuilder: (_) => [
                      if (!archived) PopupMenuItem(value: _Action.pin, child: Text(r.pinned ? l.friendsUnpin : l.friendsPin)),
                      if (!archived) PopupMenuItem(value: _Action.mute, child: Text(r.muted ? l.friendsUnmute : l.friendsMute)),
                      PopupMenuItem(value: _Action.file, child: Text(l.friendsDetails)),
                      PopupMenuItem(value: _Action.archive, child: Text(archived ? l.friendsRestore : l.friendsArchive)),
                    ]),
                  if (drag) ReorderableDragStartListener(key: ValueKey('friend-drag-${p.id}'), index: i,
                    child: Tooltip(message: l.friendsMove, child: const SizedBox(width: 36, height: 44,
                      child: Icon(Icons.drag_handle)))),
                ]));
            }),
          ])));
      })),
    );
  }
}

class _FileDialog extends StatefulWidget {
  const _FileDialog({required this.friend});
  final Persona friend;
  @override
  State<_FileDialog> createState() => _FileDialogState();
}

class _FileDialogState extends State<_FileDialog> {
  late final group = TextEditingController(text: widget.friend.roster.group);
  late final note = TextEditingController(text: widget.friend.roster.note);
  late final tags = TextEditingController(text: widget.friend.roster.tags.join(', '));
  @override
  void dispose() { group.dispose(); note.dispose(); tags.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return AlertDialog(title: Text(widget.friend.name), content: SingleChildScrollView(child: Column(
      mainAxisSize: MainAxisSize.min, children: [
        Text(l.friendsFileHint, style: TextStyle(color: context.warm.muted)),
        TextField(controller: group, key: const ValueKey('friend-group'), decoration: InputDecoration(labelText: l.friendsGroup)),
        TextField(controller: note, key: const ValueKey('friend-note'), maxLines: 3, minLines: 1,
          decoration: InputDecoration(labelText: l.friendsNote)),
        TextField(controller: tags, key: const ValueKey('friend-tags'), decoration: InputDecoration(labelText: l.friendsTags)),
      ])), actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(onPressed: () => Navigator.pop(context, (group: group.text, note: note.text,
          tags: tags.text.split(RegExp('[,，、]')))), child: Text(l.save)),
      ]);
  }
}
