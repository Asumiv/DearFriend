class ContextSummaryChunk {
  const ContextSummaryChunk({
    required this.id,
    required this.personaId,
    required this.summary,
    this.fromMessageId,
    this.toMessageId,
    required this.fromCreatedAt,
    required this.toCreatedAt,
    this.messageCount = 0,
    this.estimatedTokens = 0,
    this.level = 0,
    required this.createdAt,
    this.updatedAt,
    this.modelContextBarrier,
  });

  final String id;
  final String personaId;
  final String summary;
  final String? fromMessageId;
  final String? toMessageId;
  final DateTime fromCreatedAt;
  final DateTime toCreatedAt;
  final int messageCount;
  final int estimatedTokens;

  /// `0` for direct message-batch compression; `1+` for archived merges of
  /// older chunks.
  final int level;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final DateTime? modelContextBarrier;

  DateTime get effectiveUpdatedAt => updatedAt ?? createdAt;

  ContextSummaryChunk copyWith({
    String? id,
    String? personaId,
    String? summary,
    String? fromMessageId,
    String? toMessageId,
    DateTime? fromCreatedAt,
    DateTime? toCreatedAt,
    int? messageCount,
    int? estimatedTokens,
    int? level,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? modelContextBarrier,
  }) {
    return ContextSummaryChunk(
      id: id ?? this.id,
      personaId: personaId ?? this.personaId,
      summary: summary ?? this.summary,
      fromMessageId: fromMessageId ?? this.fromMessageId,
      toMessageId: toMessageId ?? this.toMessageId,
      fromCreatedAt: fromCreatedAt ?? this.fromCreatedAt,
      toCreatedAt: toCreatedAt ?? this.toCreatedAt,
      messageCount: messageCount ?? this.messageCount,
      estimatedTokens: estimatedTokens ?? this.estimatedTokens,
      level: level ?? this.level,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      modelContextBarrier: modelContextBarrier ?? this.modelContextBarrier,
    );
  }

  Map<String, dynamic> toDbMap() {
    return {
      'id': id,
      'persona_id': personaId,
      'summary': summary,
      'from_message_id': fromMessageId,
      'to_message_id': toMessageId,
      'from_created_at': fromCreatedAt.millisecondsSinceEpoch,
      'to_created_at': toCreatedAt.millisecondsSinceEpoch,
      'message_count': messageCount,
      'estimated_tokens': estimatedTokens,
      'level': level,
      'created_at': createdAt.millisecondsSinceEpoch,
      'updated_at': effectiveUpdatedAt.millisecondsSinceEpoch,
      'model_context_barrier': modelContextBarrier?.millisecondsSinceEpoch,
    };
  }

  factory ContextSummaryChunk.fromDbMap(Map<String, dynamic> map) {
    final now = DateTime.now();
    final createdAt = map['created_at'] != null
        ? DateTime.fromMillisecondsSinceEpoch(
            (map['created_at'] as num).toInt(),
          )
        : now;
    final rawUpdated = (map['updated_at'] as num?)?.toInt();
    return ContextSummaryChunk(
      id: map['id'] as String,
      personaId: map['persona_id'] as String,
      summary: map['summary'] as String? ?? '',
      fromMessageId: map['from_message_id'] as String?,
      toMessageId: map['to_message_id'] as String?,
      fromCreatedAt: map['from_created_at'] != null
          ? DateTime.fromMillisecondsSinceEpoch(
              (map['from_created_at'] as num).toInt(),
            )
          : now,
      toCreatedAt: map['to_created_at'] != null
          ? DateTime.fromMillisecondsSinceEpoch(
              (map['to_created_at'] as num).toInt(),
            )
          : now,
      messageCount: (map['message_count'] as num?)?.toInt() ?? 0,
      estimatedTokens: (map['estimated_tokens'] as num?)?.toInt() ?? 0,
      level: (map['level'] as num?)?.toInt() ?? 0,
      createdAt: createdAt,
      modelContextBarrier: map['model_context_barrier'] is int
          ? DateTime.fromMillisecondsSinceEpoch(map['model_context_barrier'] as int) : null,
      updatedAt: (rawUpdated != null && rawUpdated > 0)
          ? DateTime.fromMillisecondsSinceEpoch(rawUpdated)
          : createdAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'personaId': personaId,
      'summary': summary,
      'fromMessageId': fromMessageId,
      'toMessageId': toMessageId,
      'fromCreatedAt': fromCreatedAt.toIso8601String(),
      'toCreatedAt': toCreatedAt.toIso8601String(),
      'messageCount': messageCount,
      'estimatedTokens': estimatedTokens,
      'level': level,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': effectiveUpdatedAt.toIso8601String(),
      if (modelContextBarrier != null) 'modelContextBarrier': modelContextBarrier!.toUtc().toIso8601String(),
    };
  }

  factory ContextSummaryChunk.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final createdAt = json['createdAt'] != null
        ? DateTime.tryParse(json['createdAt'] as String) ?? now
        : now;
    final updatedAt = json['updatedAt'] != null
        ? DateTime.tryParse(json['updatedAt'] as String) ?? createdAt
        : createdAt;
    return ContextSummaryChunk(
      id: json['id'] as String,
      personaId: json['personaId'] as String,
      summary: json['summary'] as String? ?? '',
      fromMessageId: json['fromMessageId'] as String?,
      toMessageId: json['toMessageId'] as String?,
      fromCreatedAt: json['fromCreatedAt'] != null
          ? DateTime.tryParse(json['fromCreatedAt'] as String) ?? now
          : now,
      toCreatedAt: json['toCreatedAt'] != null
          ? DateTime.tryParse(json['toCreatedAt'] as String) ?? now
          : now,
      messageCount: (json['messageCount'] as num?)?.toInt() ?? 0,
      estimatedTokens: (json['estimatedTokens'] as num?)?.toInt() ?? 0,
      level: (json['level'] as num?)?.toInt() ?? 0,
      createdAt: createdAt,
      updatedAt: updatedAt,
      modelContextBarrier: json['modelContextBarrier'] is String
          ? DateTime.tryParse(json['modelContextBarrier'] as String) : null,
    );
  }
}
