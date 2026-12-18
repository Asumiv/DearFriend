part of 'memory_screen.dart';

String _bindingName(AppState state, AppL10n l10n, QqGroupMember member) {
  final bindings = state.imChannels.where((c) =>
      c.personaId == state.activePersonaId && !c.type.isWechat);
  final binding = bindings.where((c) => c.id == member.channelId &&
      c.type.storageKey == member.channelType).firstOrNull;
  String label(String name, String type) => name.trim().isNotEmpty ? name.trim()
      : type == 'onebot_v11' ? l10n.imChannelOneBotShort : l10n.imChannelQqOfficialShort;
  final name = label(binding?.displayName ?? '', member.channelType);
  final sameName = bindings.where((c) => label(c.displayName, c.type.storageKey) == name)
      .map((c) => c.id).toList()..sort();
  if (binding == null || sameName.length < 2) return name;
  return '$name #${sameName.indexOf(binding.id) + 1}';
}

String _memberTitle(AppState state, AppL10n l10n, QqGroupMember member, {bool full = false}) {
  final title = l10n.qqMemberShortLabel(member.groupId, member.senderId);
  if (!full && state.imChannels.where((c) =>
      c.personaId == state.activePersonaId && !c.type.isWechat).length < 2) {
    return title;
  }
  final name = _bindingName(state, l10n, member);
  return full ? '$name\n${l10n.qqMemberLabel(member.groupId, member.senderId)}'
      : '$name · $title';
}

// Same compact picker treatment as the group menu in FriendManagerScreen.
class _MemoryFilterLabel extends StatelessWidget {
  const _MemoryFilterLabel(this.icon, this.label, {required this.active});
  final IconData icon;
  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: warm.inputBg,
        border: Border.all(color: warm.hairline),
        borderRadius: BorderRadius.circular(CladeRadius.control),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 16, color: active ? warm.primary : warm.muted),
        const SizedBox(width: 7),
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: warm.ink))),
        const SizedBox(width: 6),
        Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: warm.muted),
      ]),
    );
  }
}

typedef _Group = (String, String, String);
_Group _groupOf(QqGroupMember m) => (m.channelType, m.channelId, m.groupId);

class _MemberPicker extends StatefulWidget {
  const _MemberPicker({required this.rows, required this.selected, required this.state,
      required this.initialGroup});
  final _Group? initialGroup;
  final List<QqMemberStats> rows;
  final QqGroupMember? selected;
  final AppState state;

  @override
  State<_MemberPicker> createState() => _MemberPickerState();
}

class _MemberPickerState extends State<_MemberPicker> {
  String _query = '';
  late _Group? _group = widget.initialGroup;
  final _date = DateFormat('yyyy-MM-dd HH:mm');

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l10n = context.l10n;
    final groups = <_Group, String>{};
    final names = <(String, String), String>{};
    for (final row in widget.rows) {
      final m = row.member;
      final name = names.putIfAbsent((m.channelType, m.channelId),
          () => _bindingName(widget.state, l10n, m));
      groups.putIfAbsent(_groupOf(m), () => '${m.groupId} · $name');
    }
    final matches = widget.rows.where((row) {
      final m = row.member;
      final group = _groupOf(m);
      return (_group == null || group == _group) &&
          '${m.senderId} ${groups[group]}'.toLowerCase().contains(_query);
    }).toList();
    void choose(QqGroupMember? member) =>
        Navigator.pop(context, (member: member, group: member == null ? null : _group));

    final entries = groups.entries.toList();
    const inset = EdgeInsets.symmetric(horizontal: 14, vertical: 12);
    Widget? check(bool active) => active
        ? Icon(Icons.check_rounded, size: 16, color: warm.primary) : null;

    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        key: const ValueKey('qq-member-search'),
        decoration: InputDecoration(
          hintText: l10n.qqSearch,
          prefixIcon: Icon(Icons.search_rounded, size: 19, color: warm.muted),
        ),
        onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
      ),
      const SizedBox(height: 12),
      Row(children: [
        Flexible(child: PopupMenuButton<int>(
          key: const ValueKey('qq-group-filter'),
          tooltip: l10n.qqAllGroups,
          position: PopupMenuPosition.under,
          borderRadius: BorderRadius.circular(CladeRadius.control),
          onSelected: (i) => setState(() => _group = i < 0 ? null : entries[i].key),
          itemBuilder: (_) => [
            PopupMenuItem(value: -1, child: Text(l10n.qqAllGroups)),
            for (var i = 0; i < entries.length; i++)
              PopupMenuItem(value: i, child: Text(entries[i].value,
                  style: TextStyle(fontSize: 13, color: warm.ink))),
          ],
          child: _MemoryFilterLabel(Icons.forum_outlined,
              groups[_group] ?? l10n.qqAllGroups, active: _group != null),
        )),
        const SizedBox(width: 12),
        Text(l10n.qqRecentFirst, style: TextStyle(fontSize: 12.5, color: warm.muted)),
      ]),
      const SizedBox(height: 14),
      CladeSetCard(children: [
        CladeSetRow(
          title: l10n.memoryAllChats, padding: inset,
          leading: Icon(Icons.forum_outlined, size: 17, color: warm.muted),
          trailing: check(widget.selected == null),
          onTap: () => choose(null),
        ),
        // Keep the search field and IME candidate window stationary while typing.
        SizedBox(
          height: (MediaQuery.sizeOf(context).height * .38).clamp(150.0, 360.0),
          child: matches.isEmpty
              ? Center(child: Text(l10n.qqNoMatches, style: TextStyle(color: warm.muted)))
              : ListView.separated(
            key: ValueKey((_group, _query)), primary: false,
            padding: EdgeInsets.zero,
            itemCount: matches.length,
            separatorBuilder: (_, _) => Divider(height: 1, color: warm.hairlineSoft),
            itemBuilder: (_, i) {
              final row = matches[i];
              final m = row.member;
              final selected = m == widget.selected;
              final binding = names[(m.channelType, m.channelId)]!;
              final last = l10n.qqLastInteraction(row.lastInteraction == null ? null
                  : _date.format(row.lastInteraction!));
              return Tooltip(
                message: l10n.qqMemberLabel(m.groupId, m.senderId),
                child: ColoredBox(
                  color: selected ? warm.primaryWash : warm.canvas,
                  child: CladeSetRow(
                    padding: inset,
                    leading: Icon(Icons.person_outline_rounded, size: 18,
                        color: selected ? warm.primary : warm.muted),
                    title: l10n.qqMemberShortLabel(m.groupId, m.senderId),
                    titleMaxLines: 1,
                    subtitle: '$binding · ${l10n.qqStats(row.messages, row.memories)}\n$last',
                    trailing: SizedBox(width: 16, child: check(selected)),
                    onTap: () => choose(m),
                  ),
                ),
              );
            },
          ),
        ),
      ]),
    ]);
  }
}
