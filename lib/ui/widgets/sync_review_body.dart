part of 'cloud_sync_section.dart';

class _ReviewBody extends StatefulWidget {
  const _ReviewBody(this.plan);
  final SyncReview plan;
  @override
  State<_ReviewBody> createState() => _ReviewBodyState();
}

class _ReviewBodyState extends State<_ReviewBody> {
  final choices = <(String, String), SyncSide>{};
  bool conflictsOnly = false;
  int page = 0;
  static const size = 12;
  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final plan = widget.plan, t = context.l10n, rows = plan.differences;
    final visible = conflictsOnly ? rows.where((v) => v.conflict).toList() : rows;
    void all(SyncSide side) => setState(() {
      for (final row in rows.where((r) => r.conflict)) {
        choices[row.key] = side;
      }
    });
    String sideName(SyncSide side) => side == SyncSide.local ? t.localCopy : t.cloudCopy;
    String describe(SyncReviewValue v) => switch (v.state) {
      SyncValueState.deleted => '${t.deletedCopy} · ${DateFormat('yyyy-MM-dd HH:mm').format(v.updated)}',
      SyncValueState.missing => t.missingCopy,
      SyncValueState.present => v.summary,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (plan.changesEncryption)
          Text(t.encryptionChange(plan.encrypting), style: TextStyle(color: context.warm.warning)),
        Text(t.reviewCount(rows.length, plan.conflicts, plan.revision),
          style: TextStyle(color: warm.body, fontSize: 13)),
        const SizedBox(height: 8),
        if (plan.conflicts > 0)
          Wrap(
            spacing: 8,
            children: [
              FilterChip(
                label: Text(t.onlyConflicts),
                selected: conflictsOnly,
                onSelected: (v) => setState(() {
                  conflictsOnly = v;
                  page = 0;
                }),
              ),
              for (final s in SyncSide.values)
                TextButton(onPressed: () => all(s), child: Text(t.chooseAll(sideName(s)))),
            ],
          ),
        if (rows.isEmpty) Text(t.syncUnchanged),
        for (final row in visible.skip(page * size).take(size))
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: CladeSetCard(
              padding: const EdgeInsets.all(14),
              children: [
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                    '${t.reviewType(row.key.$1)} · ${row.key.$2}',
                    style: CladeFonts.mono(context, size: 12, color: warm.muted),
                  ),
                  const SizedBox(height: 8),
                  for (final (label, v) in [(t.localCopy, row.local), (t.cloudCopy, row.cloud)])
                    Text('$label: ${describe(v)}', maxLines: 3, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: warm.body, fontSize: 13, height: 1.5)),
                  ExpansionTile(
                    key: ValueKey(row.key),
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 12),
                    shape: const Border(),
                    collapsedShape: const Border(),
                    iconColor: warm.primary,
                    collapsedIconColor: warm.muted,
                    title: Text(t.syncFields, style: TextStyle(color: warm.primary, fontSize: 13)),
                    children: [
                      for (final (label, v) in [(t.localCopy, row.local), (t.cloudCopy, row.cloud)])
                        Align(
                          alignment: Alignment.centerLeft,
                          child: SelectableText(
                            '$label:\n${v.state == SyncValueState.present ? v.detail : describe(v)}',
                          ),
                        ),
                    ],
                  ),
                  if (row.conflict)
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final s in SyncSide.values)
                          ChoiceChip(
                            label: Text(t.keepSide(sideName(s))),
                            selected: choices[row.key] == s,
                            onSelected: (_) => setState(() => choices[row.key] = s),
                          ),
                      ],
                    )
                  else
                    Text(t.keepSide(sideName(row.automatic!)), style: TextStyle(color: warm.teal, fontSize: 13)),
                ]),
              ],
            ),
          ),
        const SizedBox(height: 14),
        if (visible.length > size)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: MaterialLocalizations.of(context).previousPageTooltip,
                onPressed: page == 0 ? null : () => setState(() => page--),
                icon: const Icon(Icons.chevron_left),
              ),
              Text('${page + 1} / ${(visible.length / size).ceil()}'),
              IconButton(
                tooltip: MaterialLocalizations.of(context).nextPageTooltip,
                onPressed: (page + 1) * size >= visible.length ? null : () => setState(() => page++),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          children: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(t.cancel)),
            FilledButton(
              key: const ValueKey('apply-sync-review'),
              onPressed: choices.length != plan.conflicts
                  ? null
                  : () => Navigator.of(context).pop(choices),
              child: Text(t.syncApply),
            ),
          ],
        ),
      ],
    );
  }
}
