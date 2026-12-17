enum HistoryKind { messages, memories, images }

/// Both endpoints are inclusive local calendar days.
class HistoryQuery {
  const HistoryQuery({
    required this.kind,
    this.keyword = '',
    this.personaId,
    this.startDay,
    this.endDay,
    this.limit = 30,
    this.offset = 0,
  });

  final HistoryKind kind;
  final String keyword;
  final String? personaId;
  final DateTime? startDay;
  final DateTime? endDay;
  final int limit;
  final int offset;
}

class HistoryHit {
  const HistoryHit({
    required this.kind,
    required this.id,
    required this.personaId,
    required this.content,
    required this.createdAt,
    this.imagePath,
  });

  final HistoryKind kind;
  final String id;
  final String personaId;
  final String content;
  final DateTime createdAt;
  final String? imagePath;
}
