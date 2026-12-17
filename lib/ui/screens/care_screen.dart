import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/care_event.dart';
import '../../data/models/persona.dart';
import '../widgets/clade_backdrop.dart';
import '../widgets/clade_detail_page.dart';
import '../widgets/clade_ui.dart';
import '../widgets/persona_avatar.dart';

class CareScreen extends StatefulWidget {
  const CareScreen({super.key, required this.personaId});
  final String personaId;
  @override
  State<CareScreen> createState() => _CareScreenState();
}

class _CareScreenState extends State<CareScreen> {
  bool _busy = false;
  (String, int)? _loadedRevision;
  Future<({CarePreferences prefs, List<CareEvent> events})>? _dashboard;

  Future<void> _save(Future<void> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await write();
    } catch (_) {
      if (mounted) {
        showCladeToast(context, context.l10n.careError, isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changeTime(AppState state, CareEvent e) async {
    final now = state.clock().toLocal();
    final first = e.eventAt.isAfter(now) ? e.eventAt : now;
    final limit = DateTime(first.year, first.month + 2, first.day);
    final day = await showDatePicker(
      context: context,
      firstDate: DateUtils.dateOnly(first),
      lastDate: e.dueAt.isAfter(limit) ? e.dueAt : limit,
      initialDate: e.dueAt.isBefore(first) ? first : e.dueAt,
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(e.dueAt),
    );
    if (time == null || !mounted) return;
    final when = DateTime(day.year, day.month, day.day, time.hour, time.minute);
    if (!when.isAfter(now) || when.isBefore(e.eventAt)) {
      showCladeToast(context, context.l10n.careInvalidTime, isError: true);
      return;
    }
    await _save(() => state.changeCareTime(widget.personaId, e.sourceId, when));
  }

  String _time(DateTime d) {
    final f = MaterialLocalizations.of(context);
    return '${f.formatShortDate(d.toLocal())} ${f.formatTimeOfDay(TimeOfDay.fromDateTime(d.toLocal()))}';
  }

  Widget _event(AppState state, CareEvent e, {required bool disabled}) {
    final l = context.l10n;
    final warm = context.warm;
    return CladeSetCard(children: [
      Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(l.kindLabel(e.kind), style: CladeFonts.serif(context, size: 18)),
                CladePillBadge(
                  label: e.approved ? l.careApproved : l.careProposed,
                  teal: e.approved,
                  accent: !e.approved,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(_time(e.eventAt), style: TextStyle(color: warm.body)),
            const SizedBox(height: 4),
            Text('${l.careWhen} · ${_time(e.dueAt)}',
              style: TextStyle(color: warm.muted, fontSize: 12.5)),
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (!e.approved)
                FilledButton(
                  onPressed: disabled ? null : () =>
                      _save(() => state.allowCare(widget.personaId, e.sourceId)),
                  child: Text(l.careAllow),
                ),
              OutlinedButton.icon(
                onPressed: disabled ? null : () => _changeTime(state, e),
                icon: const Icon(Icons.schedule_rounded, size: 16),
                label: Text(l.careChangeTime),
              ),
              TextButton(
                onPressed: disabled ? null : () =>
                    _save(() => state.dismissCare(widget.personaId, e.sourceId)),
                child: Text(l.cancel, style: TextStyle(color: warm.danger)),
              ),
            ]),
          ],
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    final id = widget.personaId;
    final friend = context.select<AppState, Persona?>((s) =>
        s.personas.where((p) => p.id == id).firstOrNull);
    final l = context.l10n;
    final warm = context.warm;
    final revision = (id, context.select<AppState, int>((s) => s.careRevision));
    if (_loadedRevision != revision) {
      _loadedRevision = revision;
      _dashboard = state.careDashboard(id);
    }
    return CladeDetailPage(
      title: l.careTitle,
      backdrop: CladeBackdropKind.shanshui,
      child: FutureBuilder(
        key: ValueKey(id),
        future: _dashboard,
        builder: (context, snap) {
          if (snap.hasError) {
            return Center(child: OutlinedButton.icon(
              onPressed: () => setState(() => _loadedRevision = null),
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: Text(l.careError),
            ));
          }
          final data = snap.data;
          if (data == null) {
            return Center(child: CircularProgressIndicator(color: warm.primary, strokeWidth: 2));
          }
          final p = data.prefs;
          final disabled = _busy || snap.connectionState == ConnectionState.waiting;
          void update({bool? detect, int? start, int? end}) {
            _save(() => state.updateCarePreferences(id, CarePreferences(
              detectEvents: detect ?? p.detectEvents,
              startHour: start ?? p.startHour,
              endHour: end ?? p.endHour,
            )));
          }

          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 26, 20, 48),
            children: [
              if (friend != null) ...[
                Row(children: [
                  PersonaAvatar(persona: friend, size: 42),
                  const SizedBox(width: 12),
                  Expanded(child: Text(friend.name, style: CladeFonts.serif(context, size: 25))),
                ]),
                const SizedBox(height: 20),
              ],
              CladeSetCard(children: [
                CladeSetRow(
                  leading: Icon(Icons.event_available_outlined, color: warm.primary, size: 19),
                  title: l.careDetect,
                  subtitle: l.careConsent,
                  onTap: disabled ? null : () => update(detect: !p.detectEvents),
                  trailing: CladeSwitch(
                    key: const ValueKey('care-opt-in'),
                    value: p.detectEvents,
                    onChanged: disabled ? null : (v) => update(detect: v),
                  ),
                ),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  CladeSetRow(
                    leading: Icon(Icons.schedule_rounded, color: warm.primary, size: 19),
                    title: l.careHours,
                    subtitle: l.careHoursHint,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                    child: Wrap(spacing: 18, runSpacing: 10, children: [
                      CladeHourDropdown(
                        key: const ValueKey('care-start'),
                        label: l.careFrom,
                        value: p.startHour,
                        onChanged: disabled ? null : (v) => update(start: v),
                      ),
                      CladeHourDropdown(
                        key: const ValueKey('care-end'),
                        label: l.careUntil,
                        value: p.endHour,
                        onChanged: disabled ? null : (v) => update(end: v),
                      ),
                    ]),
                  ),
                ]),
              ]),
              const SizedBox(height: 28),
              Text(l.careQueue, style: CladeFonts.serif(context, size: 21)),
              const SizedBox(height: 6),
              Text(l.carePolicy, style: TextStyle(color: warm.muted, fontSize: 13, height: 1.5)),
              const SizedBox(height: 14),
              if (data.events.isEmpty)
                CladeEmptyState(icon: Icons.event_note_outlined, title: l.careNone),
              for (final event in data.events) ...[
                _event(state, event, disabled: disabled),
                const SizedBox(height: 12),
              ],
            ],
          );
        },
      ),
    );
  }
}
