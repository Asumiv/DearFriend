import 'dart:convert';

/// Opaque QQ IDs are local routing metadata. Never splice them into model text.
typedef QqGroupMember = ({String channelType, String channelId, String groupId, String senderId});

typedef QqMemberStats = ({
  QqGroupMember member,
  int messages,
  int memories,
  DateTime? lastInteraction,
});

extension QqMemberKey on QqGroupMember {
  String get key => jsonEncode([channelType, channelId, groupId, senderId]);

  static QqGroupMember? decode(Object? raw) {
    if (raw == null) return null;
    if (raw is! String) throw const FormatException('Invalid QQ group member');
    if (jsonDecode(raw) case
        [String type, String channel, String group, String sender]
        when [type, channel, group, sender].every((v) => v.trim().isNotEmpty)) {
      return (channelType: type, channelId: channel, groupId: group, senderId: sender);
    }
    // Never reinterpret malformed group data as private history.
    throw const FormatException('Invalid QQ group member');
  }
}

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
    this.qqMember,
    this.imagePaths = const [],
    this.updatedAt,
    this.replyToMessageId,
    this.favorite = false,
    this.pinned = false,
    this.excludedFromContext = false,
    this.alternativeToId,
    this.hasManagementMetadata = false,
  });

  final String id;
  final String personaId;
  final MessageRole role;
  final String content;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final String? replyToMessageId;
  final bool favorite;
  final bool pinned;
  final bool excludedFromContext;
  final String? alternativeToId;
  final bool hasManagementMetadata;
  bool get hasChatMetadata => hasManagementMetadata || favorite || pinned ||
      excludedFromContext || replyToMessageId != null || alternativeToId != null;

  DateTime get effectiveUpdatedAt => updatedAt ?? createdAt;

  /// Bubbles split from the same assistant reply share a groupId so regeneration
  /// or deletion can act cleanly on the whole turn when needed.
  final String? groupId;
  final bool isError;

  /// Optional origin tag (`null` = in-app local chat; `'proactive'` for
  /// friend-initiated check-ins; e.g. `'qq_official'`, `'onebot_v11'`,
  /// `'wechat_clawbot'` for external IM).
  final String? source;
  final QqGroupMember? qqMember;

  /// Optional local relative/file paths to attached images for multimodal chat.
  final List<String> imagePaths;

  static const String proactiveSource = 'proactive';
  static const String localCareSource = 'local_care';

  bool get isLocalCare => source == localCareSource;
  bool get isProactive => source == proactiveSource || isLocalCare;

  bool get isFromExternalIm =>
      source != null && source!.trim().isNotEmpty && !isProactive;

  bool get hasImages => imagePaths.isNotEmpty;

  bool get hasRenderableBody => content.trim().isNotEmpty || hasImages;

  bool get isValidHistoryMessage => !isError && hasRenderableBody;
  /// Before QQ member identity was recorded, these tags represented both
  /// private and group messages. Keep them browseable, never model context.
  static bool isLegacyQqSource(String? source) =>
      source?.trim() == 'qq_official' || source?.trim() == 'onebot_v11';

  bool get isUnattributedQq => qqMember == null && isLegacyQqSource(source);

  bool get isModelContextAllowed =>
      isValidHistoryMessage && !excludedFromContext && !isLocalCare && !isUnattributedQq;

  ChatMessage copyWith({
    String? id,
    String? personaId,
    MessageRole? role,
    String? content,
    DateTime? createdAt,
    String? groupId,
    bool? isError,
    String? source,
    QqGroupMember? qqMember,
    bool clearSource = false,
    List<String>? imagePaths,
    DateTime? updatedAt,
    String? replyToMessageId,
    bool clearReplyTo = false,
    bool? favorite,
    bool? pinned,
    bool? excludedFromContext,
    String? alternativeToId,
    bool clearAlternativeTo = false,
    bool? hasManagementMetadata,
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
      qqMember: qqMember ?? this.qqMember,
      imagePaths: imagePaths ?? this.imagePaths,
      updatedAt: updatedAt ?? this.updatedAt,
      replyToMessageId: clearReplyTo ? null : replyToMessageId ?? this.replyToMessageId,
      favorite: favorite ?? this.favorite,
      pinned: pinned ?? this.pinned,
      excludedFromContext: excludedFromContext ?? this.excludedFromContext,
      alternativeToId: clearAlternativeTo ? null : alternativeToId ?? this.alternativeToId,
      hasManagementMetadata: hasManagementMetadata ?? this.hasManagementMetadata,
    );
  }

  static List<String> decodeImagePaths(dynamic raw) {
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

  /// A pre-v10 client cannot erase metadata by reserializing an edited row.
  static ChatMessage mergeVersions(ChatMessage latest, ChatMessage other) {
    if (latest.personaId == other.personaId && latest.qqMember == null && other.qqMember != null) {
      return other;
    }
    if (latest.hasChatMetadata || !other.hasChatMetadata ||
        latest.personaId != other.personaId) {
      return latest;
    }
    return latest.copyWith(
      // A legacy export never had the hidden content or attachment paths.
      content: other.excludedFromContext ? other.content : latest.content,
      imagePaths: other.excludedFromContext ? other.imagePaths : latest.imagePaths,
      isError: other.excludedFromContext ? other.isError : latest.isError,
      replyToMessageId: other.replyToMessageId,
      favorite: other.favorite,
      pinned: other.pinned,
      excludedFromContext: other.excludedFromContext,
      alternativeToId: other.alternativeToId,
      hasManagementMetadata: true,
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
      'qq_member': qqMember?.key,
      'image_paths': imagePaths.isEmpty ? '' : jsonEncode(imagePaths),
      'updated_at': effectiveUpdatedAt.millisecondsSinceEpoch,
      'reply_to_message_id': replyToMessageId,
      'favorite': favorite ? 1 : 0,
      'pinned': pinned ? 1 : 0,
      'context_excluded': excludedFromContext ? 1 : 0,
      'alternative_to_id': alternativeToId,
      'management_version': hasChatMetadata ? 1 : 0,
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
      qqMember: QqMemberKey.decode(map['qq_member']),
      isError: (map['is_error'] as int? ?? 0) == 1,
      source: (rawSource != null && rawSource.isNotEmpty) ? rawSource : null,
      imagePaths: decodeImagePaths(map['image_paths']),
      replyToMessageId: map['reply_to_message_id'] as String?,
      favorite: map['favorite'] == 1,
      pinned: map['pinned'] == 1,
      excludedFromContext: map['context_excluded'] == 1,
      alternativeToId: map['alternative_to_id'] as String?,
      hasManagementMetadata: map['management_version'] == 1,
      updatedAt: (rawUpdated != null && rawUpdated > 0)
          ? DateTime.fromMillisecondsSinceEpoch(rawUpdated)
          : createdAt,
    );
  }

  Map<String, dynamic> toJson() {
    final hidden = excludedFromContext || qqMember != null;
    return {
      'id': id,
      'personaId': personaId,
      'role': role.name,
      // Older app versions see an empty error placeholder, not model context.
      'content': hidden ? '' : content,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': effectiveUpdatedAt.toIso8601String(),
      'groupId': groupId,
      'isError': hidden || isError,
      if (source != null && source!.isNotEmpty) 'source': source,
      if (imagePaths.isNotEmpty && !hidden) 'imagePaths': imagePaths,
      if (qqMember != null) 'qqMember': qqMember!.key,
      if (qqMember != null) 'qqBody': {
        'content': content, 'isError': isError, 'excluded': excludedFromContext,
        if (imagePaths.isNotEmpty) 'imagePaths': imagePaths,
      },
      if (hasChatMetadata) 'chatMeta': {
        'version': 1,
        if (replyToMessageId != null) 'replyTo': replyToMessageId,
        if (favorite) 'favorite': true,
        if (pinned) 'pinned': true,
        if (alternativeToId != null) 'alternativeTo': alternativeToId,
        if (excludedFromContext && qqMember == null) 'localBody': {
          'content': content, 'isError': isError,
          if (imagePaths.isNotEmpty) 'imagePaths': imagePaths,
        },
      },
    };
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawSource = (json['source'] as String?)?.trim();
    final meta = json['chatMeta'] is Map ? json['chatMeta'] as Map : const {};
    final member = QqMemberKey.decode(json['qqMember']);
    final qqBody = json['qqBody'];
    if (member == null && json.containsKey('qqBody') ||
        member != null && (qqBody is! Map || qqBody['content'] is! String ||
            qqBody['isError'] is! bool || qqBody['excluded'] is! bool)) {
      throw const FormatException('Invalid QQ chat body');
    }
    final local = member != null ? qqBody as Map
        : meta['localBody'] is Map ? meta['localBody'] as Map : null;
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
      content: (local?['content'] as String?) ?? (json['content'] as String? ?? ''),
      createdAt: createdAt,
      groupId: json['groupId'] as String?,
      qqMember: member,
      isError: (local?['isError'] as bool?) ?? (json['isError'] as bool? ?? false),
      source: (rawSource != null && rawSource.isNotEmpty) ? rawSource : null,
      imagePaths: decodeImagePaths(local == null ? json['imagePaths'] : local['imagePaths']),
      replyToMessageId: meta['replyTo'] as String?,
      favorite: meta['favorite'] == true,
      pinned: meta['pinned'] == true,
      excludedFromContext: local != null && (member == null || local['excluded'] == true),
      alternativeToId: meta['alternativeTo'] as String?,
      hasManagementMetadata: meta['version'] == 1,
      updatedAt: updatedAt,
    );
  }
}
