import 'dart:convert';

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
    this.imagePaths = const [],
    this.updatedAt,
  });

  final String id;
  final String personaId;
  final MessageRole role;
  final String content;
  final DateTime createdAt;
  final DateTime? updatedAt;

  DateTime get effectiveUpdatedAt => updatedAt ?? createdAt;

  /// Bubbles split from the same assistant reply share a groupId so regeneration
  /// or deletion can act cleanly on the whole turn when needed.
  final String? groupId;
  final bool isError;

  /// Optional origin tag (`null` = in-app local chat; `'proactive'` for
  /// friend-initiated check-ins; e.g. `'qq_official'`, `'onebot_v11'`,
  /// `'wechat_clawbot'` for external IM).
  final String? source;

  /// Optional local relative/file paths to attached images for multimodal chat.
  final List<String> imagePaths;

  static const String proactiveSource = 'proactive';

  bool get isProactive => source == proactiveSource;

  bool get isFromExternalIm =>
      source != null && source!.trim().isNotEmpty && !isProactive;

  bool get hasImages => imagePaths.isNotEmpty;

  bool get hasRenderableBody => content.trim().isNotEmpty || hasImages;

  bool get isValidHistoryMessage => !isError && hasRenderableBody;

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
    List<String>? imagePaths,
    DateTime? updatedAt,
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
      imagePaths: imagePaths ?? this.imagePaths,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  static List<String> _decodeImagePaths(dynamic raw) {
    if (raw == null) return const [];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return const [];
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) {
          return decoded
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList(growable: false);
        }
      } catch (_) {}
    }
    return const [];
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
      'image_paths': imagePaths.isEmpty ? '' : jsonEncode(imagePaths),
      'updated_at': effectiveUpdatedAt.millisecondsSinceEpoch,
    };
  }

  factory ChatMessage.fromDbMap(Map<String, dynamic> map) {
    final rawSource = (map['source'] as String?)?.trim();
    final createdAt = DateTime.fromMillisecondsSinceEpoch(
      map['created_at'] as int,
    );
    final rawUpdated = (map['updated_at'] as num?)?.toInt();
    return ChatMessage(
      id: map['id'] as String,
      personaId: map['persona_id'] as String,
      role: (map['role'] as String) == 'user'
          ? MessageRole.user
          : MessageRole.assistant,
      content: map['content'] as String,
      createdAt: createdAt,
      groupId: map['group_id'] as String?,
      isError: (map['is_error'] as int? ?? 0) == 1,
      source: (rawSource != null && rawSource.isNotEmpty) ? rawSource : null,
      imagePaths: _decodeImagePaths(map['image_paths']),
      updatedAt: (rawUpdated != null && rawUpdated > 0)
          ? DateTime.fromMillisecondsSinceEpoch(rawUpdated)
          : createdAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'personaId': personaId,
      'role': role.name,
      'content': content,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': effectiveUpdatedAt.toIso8601String(),
      'groupId': groupId,
      'isError': isError,
      if (source != null && source!.isNotEmpty) 'source': source,
      if (imagePaths.isNotEmpty) 'imagePaths': imagePaths,
    };
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawSource = (json['source'] as String?)?.trim();
    final createdAt = json['createdAt'] != null
        ? DateTime.tryParse(json['createdAt'] as String) ?? DateTime.now()
        : DateTime.now();
    final updatedAt = json['updatedAt'] != null
        ? DateTime.tryParse(json['updatedAt'] as String) ?? createdAt
        : createdAt;
    return ChatMessage(
      id: json['id'] as String,
      personaId: json['personaId'] as String,
      role: (json['role'] as String) == 'user'
          ? MessageRole.user
          : MessageRole.assistant,
      content: json['content'] as String? ?? '',
      createdAt: createdAt,
      groupId: json['groupId'] as String?,
      isError: json['isError'] as bool? ?? false,
      source: (rawSource != null && rawSource.isNotEmpty) ? rawSource : null,
      imagePaths: _decodeImagePaths(json['imagePaths']),
      updatedAt: updatedAt,
    );
  }
}
