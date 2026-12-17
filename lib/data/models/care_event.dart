enum CareKind { interview, exam, presentation, appointment, meeting }

class CarePreferences {
  const CarePreferences({
    this.detectEvents = false,
    this.startHour = 0,
    this.endHour = 0,
  });

  /// Only new, in-app messages are considered. No retrospective scan.
  final bool detectEvents;
  final int startHour;
  final int endHour;

  bool permits(DateTime t) {
    final hour = t.toLocal().hour;
    return startHour == endHour ||
        (startHour < endHour
            ? hour >= startHour && hour < endHour
            : hour >= startHour || hour < endHour);
  }

  factory CarePreferences.fromMap(Map<String, Object?> row) => CarePreferences(
    detectEvents: row['detect_events'] == 1,
    startHour: row['start_hour'] as int,
    endHour: row['end_hour'] as int,
  );
}

class CareEvent {
  const CareEvent({
    required this.sourceId,
    required this.kind,
    required this.eventAt,
    required this.dueAt,
    this.approved = false,
  });
  final String sourceId;
  final CareKind kind;
  final DateTime eventAt;
  final DateTime dueAt;
  final bool approved;

  factory CareEvent.fromMap(Map<String, Object?> row) => CareEvent(
    sourceId: row['source_id'] as String,
    kind: CareKind.values.byName(row['kind'] as String),
    eventAt: DateTime.fromMillisecondsSinceEpoch(row['event_at'] as int),
    dueAt: DateTime.fromMillisecondsSinceEpoch(row['due_at'] as int),
    approved: row['status'] == 'approved',
  );
}
