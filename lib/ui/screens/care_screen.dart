import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../data/models/care_event.dart';

class CareScreen extends StatefulWidget {
  const CareScreen({super.key, required this.personaId});
  final String personaId;
  @override
  State<CareScreen> createState() => _CareScreenState();
}

class _CareScreenState extends State<CareScreen> {
  bool _busy = false;
  Future<void> _save(Future<void> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await write();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(context.l10n.careError)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changeTime(AppState state, CareEvent e) async {
    final now = state.clock().toLocal();
    final first = e.eventAt.isAfter(now) ? e.eventAt : now;
    final day = await showDatePicker(
      context: context,
      firstDate: DateUtils.dateOnly(first),
      lastDate: DateTime(first.year, first.month + 2, first.day),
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
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.careInvalidTime)));
      return;
    }
    await _save(() => state.changeCareTime(widget.personaId, e.sourceId, when));
  }

  String _time(DateTime d) {
    final f = MaterialLocalizations.of(context);
    return '${f.formatShortDate(d.toLocal())} ${f.formatTimeOfDay(TimeOfDay.fromDateTime(d.toLocal()))}';
  }

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    final id = widget.personaId;
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.careTitle)),
      body: SafeArea(
        child: Selector<AppState, int>(
          selector: (_, s) => s.careRevision,
          builder: (_, revision, _) => FutureBuilder(
            future: state.careDashboard(id),
            builder: (context, snap) {
              if (snap.hasError) {
                return Center(
                  child: TextButton(
                    onPressed: () => setState(() {}),
                    child: Text(l.careError),
                  ),
                );
              }
              final data = snap.data;
              if (data == null) {
                return const Center(child: CircularProgressIndicator());
              }
              final p = data.prefs;
              Widget hour(String label, int v, bool start) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label),
                  const SizedBox(width: 8),
                  DropdownButton<int>(
                    key: ValueKey(start ? 'care-start' : 'care-end'),
                    value: v,
                    items: List.generate(
                      24,
                      (h) => DropdownMenuItem(
                        value: h,
                        child: Text('${h.toString().padLeft(2, '0')}:00'),
                      ),
                    ),
                    onChanged: _busy
                        ? null
                        : (h) {
                            if (h != null) {
                              _save(
                                () => state.updateCarePreferences(
                                  id,
                                  CarePreferences(
                                    detectEvents: p.detectEvents,
                                    startHour: start ? h : p.startHour,
                                    endHour: start ? p.endHour : h,
                                  ),
                                ),
                              );
                            }
                          },
                  ),
                ],
              );
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SwitchListTile(
                    key: const ValueKey('care-opt-in'),
                    title: Text(l.careDetect),
                    subtitle: Text(l.careConsent),
                    value: p.detectEvents,
                    onChanged: _busy
                        ? null
                        : (v) => _save(
                            () => state.updateCarePreferences(
                              id,
                              CarePreferences(
                                detectEvents: v,
                                startHour: p.startHour,
                                endHour: p.endHour,
                              ),
                            ),
                          ),
                  ),
                  const Divider(),
                  Text(
                    l.careHours,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(l.careHoursHint),
                  Wrap(
                    spacing: 24,
                    children: [
                      hour(l.careFrom, p.startHour, true),
                      hour(l.careUntil, p.endHour, false),
                    ],
                  ),
                  const Divider(),
                  Text(
                    l.careQueue,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(l.carePolicy),
                  if (data.events.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(l.careNone),
                    ),
                  for (final e in data.events)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${l.kindLabel(e.kind)} · ${_time(e.eventAt)}',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            Text(
                              '${e.approved ? l.careApproved : l.careProposed} · ${l.careWhen}: ${_time(e.dueAt)}',
                            ),
                            Wrap(
                              children: [
                                TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _changeTime(state, e),
                                  child: Text(l.careChangeTime),
                                ),
                                if (!e.approved)
                                  TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _save(
                                            () =>
                                                state.allowCare(id, e.sourceId),
                                          ),
                                    child: Text(l.careAllow),
                                  ),
                                TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _save(
                                          () =>
                                              state.dismissCare(id, e.sourceId),
                                        ),
                                  child: Text(l.cancel),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
