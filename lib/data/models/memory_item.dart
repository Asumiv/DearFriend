class MemoryItem {
  const MemoryItem({
    required this.id,
    required this.personaId,
    required this.content,
    this.category = '其他',
    this.enabled = true,
    required this.createdAt,
  });

  final String id;
  final String personaId;
  final String content;
  final String category;
  final bool enabled;
  final DateTime createdAt;

  static const List<String> categories = [
    '偏好',
    '经历',
    '关系',
    '约定',
    '其他',
  ];

  MemoryItem copyWith({
    String? id,
    String? personaId,
    String? content,
    String? category,
    bool? enabled,
    DateTime? createdAt,
  }) {
    return MemoryItem(
      id: id ?? this.id,
      personaId: personaId ?? this.personaId,
      content: content ?? this.content,
      category: category ?? this.category,
      enabled: enabled ?? this.enabled,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toDbMap() {
    return {
      'id': id,
      'persona_id': personaId,
      'content': content,
      'category': category,
      'enabled': enabled ? 1 : 0,
      'created_at': createdAt.millisecondsSinceEpoch,
    };
  }

  factory MemoryItem.fromDbMap(Map<String, dynamic> map) {
    return MemoryItem(
      id: map['id'] as String,
      personaId: map['persona_id'] as String,
      content: map['content'] as String,
      category: map['category'] as String? ?? '其他',
      enabled: (map['enabled'] as int? ?? 1) == 1,
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'personaId': personaId,
      'content': content,
      'category': category,
      'enabled': enabled,
      'createdAt': createdAt.toIso8601String(),
    };
  }

  factory MemoryItem.fromJson(Map<String, dynamic> json) {
    return MemoryItem(
      id: json['id'] as String,
      personaId: json['personaId'] as String,
      content: json['content'] as String? ?? '',
      category: json['category'] as String? ?? '其他',
      enabled: json['enabled'] as bool? ?? true,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'] as String) ?? DateTime.now()
          : DateTime.now(),
    );
  }
}
