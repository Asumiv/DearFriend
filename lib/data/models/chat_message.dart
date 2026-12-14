enum MessageRole {
  user,
  assistant,
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.personaId,
    required this.role,
    required this.content,
    required this.createdAt,
    this.groupId,
    this.isError = false,
    this.source,
  });

  final String id;
  final String personaId;
  final MessageRole role;
  final String content;
  final DateTime createdAt;

  /// Bubbles split from the same assistant reply share a groupId so regeneration
  /// or deletion can act cleanly on the whole turn when needed.
  final String? groupId;
  final bool isError;

  /// Optional origin channel tag (`null` = in-app local chat; e.g.
  /// `'qq_official'` or `'onebot_v11'` for messages synced via external IM).
  final String? source;

  bool get isFromExternalIm => source != null && source!.trim().isNotEmpty;

  ChatMessage copyWith({
    String? id,
    String? personaId,
    MessageRole? role,
    String? content,
    DateTime? createdAt,
    String? groupId,
    bool? isError,
    String? source,
    bool clearSource = false,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      personaId: personaId ?? this.personaId,
      role: role ?? this.role,
      content: content ?? this.content,
      createdAt: createdAt ?? this.createdAt,
      groupId: groupId ?? this.groupId,
      isError: isError ?? this.isError,
      source: clearSource ? null : (source ?? this.source),
    );
  }

  Map<String, dynamic> toDbMap() {
    return {
      'id': id,
      'persona_id': personaId,
      'role': role.name,
      'content': content,
      'created_at': createdAt.millisecondsSinceEpoch,
      'group_id': groupId,
      'is_error': isError ? 1 : 0,
      'source': source,
    };
  }

  factory ChatMessage.fromDbMap(Map<String, dynamic> map) {
    final rawSource = (map['source'] as String?)?.trim();
    return ChatMessage(
      id: map['id'] as String,
      personaId: map['persona_id'] as String,
      role: (map['role'] as String) == 'user'
          ? MessageRole.user
          : MessageRole.assistant,
      content: map['content'] as String,
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      groupId: map['group_id'] as String?,
      isError: (map['is_error'] as int? ?? 0) == 1,
      source: (rawSource != null && rawSource.isNotEmpty) ? rawSource : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'personaId': personaId,
      'role': role.name,
      'content': content,
      'createdAt': createdAt.toIso8601String(),
      'groupId': groupId,
      'isError': isError,
      if (source != null && source!.isNotEmpty) 'source': source,
    };
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawSource = (json['source'] as String?)?.trim();
    return ChatMessage(
      id: json['id'] as String,
      personaId: json['personaId'] as String,
      role: (json['role'] as String) == 'user'
          ? MessageRole.user
          : MessageRole.assistant,
      content: json['content'] as String? ?? '',
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'] as String) ?? DateTime.now()
          : DateTime.now(),
      groupId: json['groupId'] as String?,
      isError: json['isError'] as bool? ?? false,
      source: (rawSource != null && rawSource.isNotEmpty) ? rawSource : null,
    );
  }
}
