class Persona {
  const Persona({
    required this.id,
    required this.name,
    required this.tagline,
    required this.systemPrompt,
    required this.greeting,
    this.avatarEmoji = '🌿',
    this.avatarColor = 0xFFC46D4E,
    this.avatarImagePath,
    this.userNickname = '',
    this.humanizedPacing = true,
    this.providerId,
    this.conversationSummary = '',
    this.turnsSinceMemoryExtract = 0,
    this.compressedUntilMessageId,
    this.compressedUntilTime,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String tagline;
  final String systemPrompt;
  final String greeting;
  final String avatarEmoji;
  final int avatarColor;
  final String? avatarImagePath;
  final String userNickname;
  final bool humanizedPacing;
  final String? providerId;
  final String conversationSummary;
  final int turnsSinceMemoryExtract;

  /// Watermark: ID of the last message already folded into `context_summaries`.
  final String? compressedUntilMessageId;

  /// Fallback watermark timestamp if `compressedUntilMessageId` was deleted.
  final DateTime? compressedUntilTime;
  final DateTime createdAt;
  final DateTime updatedAt;

  Persona copyWith({
    String? id,
    String? name,
    String? tagline,
    String? systemPrompt,
    String? greeting,
    String? avatarEmoji,
    int? avatarColor,
    String? avatarImagePath,
    bool clearAvatarImage = false,
    String? userNickname,
    bool? humanizedPacing,
    String? providerId,
    bool clearProviderId = false,
    String? conversationSummary,
    int? turnsSinceMemoryExtract,
    String? compressedUntilMessageId,
    DateTime? compressedUntilTime,
    bool clearCompressionWatermark = false,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Persona(
      id: id ?? this.id,
      name: name ?? this.name,
      tagline: tagline ?? this.tagline,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      greeting: greeting ?? this.greeting,
      avatarEmoji: avatarEmoji ?? this.avatarEmoji,
      avatarColor: avatarColor ?? this.avatarColor,
      avatarImagePath:
          clearAvatarImage ? null : (avatarImagePath ?? this.avatarImagePath),
      userNickname: userNickname ?? this.userNickname,
      humanizedPacing: humanizedPacing ?? this.humanizedPacing,
      providerId: clearProviderId ? null : (providerId ?? this.providerId),
      conversationSummary: conversationSummary ?? this.conversationSummary,
      turnsSinceMemoryExtract:
          turnsSinceMemoryExtract ?? this.turnsSinceMemoryExtract,
      compressedUntilMessageId: clearCompressionWatermark
          ? null
          : (compressedUntilMessageId ?? this.compressedUntilMessageId),
      compressedUntilTime: clearCompressionWatermark
          ? null
          : (compressedUntilTime ?? this.compressedUntilTime),
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toDbMap() {
    return {
      'id': id,
      'name': name,
      'tagline': tagline,
      'system_prompt': systemPrompt,
      'greeting': greeting,
      'avatar_emoji': avatarEmoji,
      'avatar_color': avatarColor,
      'avatar_image_path': avatarImagePath,
      'user_nickname': userNickname,
      'humanized_pacing': humanizedPacing ? 1 : 0,
      'provider_id': providerId,
      'conversation_summary': conversationSummary,
      'turns_since_memory_extract': turnsSinceMemoryExtract,
      'compressed_until_message_id': compressedUntilMessageId,
      'compressed_until_time': compressedUntilTime?.millisecondsSinceEpoch,
      'created_at': createdAt.millisecondsSinceEpoch,
      'updated_at': updatedAt.millisecondsSinceEpoch,
    };
  }

  factory Persona.fromDbMap(Map<String, dynamic> map) {
    return Persona(
      id: map['id'] as String,
      name: map['name'] as String,
      tagline: map['tagline'] as String? ?? '',
      systemPrompt: map['system_prompt'] as String? ?? '',
      greeting: map['greeting'] as String? ?? '',
      avatarEmoji: map['avatar_emoji'] as String? ?? '🌿',
      avatarColor: (map['avatar_color'] as num?)?.toInt() ?? 0xFFC46D4E,
      avatarImagePath: map['avatar_image_path'] as String?,
      userNickname: map['user_nickname'] as String? ?? '',
      humanizedPacing: (map['humanized_pacing'] as int? ?? 1) == 1,
      providerId: map['provider_id'] as String?,
      conversationSummary: map['conversation_summary'] as String? ?? '',
      turnsSinceMemoryExtract:
          (map['turns_since_memory_extract'] as num?)?.toInt() ?? 0,
      compressedUntilMessageId: map['compressed_until_message_id'] as String?,
      compressedUntilTime: map['compressed_until_time'] != null
          ? DateTime.fromMillisecondsSinceEpoch(
              (map['compressed_until_time'] as num).toInt(),
            )
          : null,
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(map['updated_at'] as int),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'tagline': tagline,
      'systemPrompt': systemPrompt,
      'greeting': greeting,
      'avatarEmoji': avatarEmoji,
      'avatarColor': avatarColor,
      if (avatarImagePath != null && avatarImagePath!.startsWith('assets/'))
        'avatarImagePath': avatarImagePath,
      'userNickname': userNickname,
      'humanizedPacing': humanizedPacing,
      'providerId': providerId,
      'conversationSummary': conversationSummary,
      'turnsSinceMemoryExtract': turnsSinceMemoryExtract,
      if (compressedUntilMessageId != null)
        'compressedUntilMessageId': compressedUntilMessageId,
      if (compressedUntilTime != null)
        'compressedUntilTime': compressedUntilTime!.toIso8601String(),
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  factory Persona.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    return Persona(
      id: json['id'] as String,
      name: json['name'] as String? ?? 'Friend',
      tagline: json['tagline'] as String? ?? '',
      systemPrompt: json['systemPrompt'] as String? ?? '',
      greeting: json['greeting'] as String? ?? '',
      avatarEmoji: json['avatarEmoji'] as String? ?? '🌿',
      avatarColor: (json['avatarColor'] as num?)?.toInt() ?? 0xFFC46D4E,
      avatarImagePath: (json['avatarImagePath'] is String &&
              (json['avatarImagePath'] as String).startsWith('assets/'))
          ? json['avatarImagePath'] as String
          : null,
      userNickname: json['userNickname'] as String? ?? '',
      humanizedPacing: json['humanizedPacing'] as bool? ?? true,
      providerId: json['providerId'] as String?,
      conversationSummary: json['conversationSummary'] as String? ?? '',
      turnsSinceMemoryExtract:
          (json['turnsSinceMemoryExtract'] as num?)?.toInt() ?? 0,
      compressedUntilMessageId: json['compressedUntilMessageId'] as String?,
      compressedUntilTime: json['compressedUntilTime'] != null
          ? DateTime.tryParse(json['compressedUntilTime'] as String)
          : null,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'] as String) ?? now
          : now,
      updatedAt: json['updatedAt'] != null
          ? DateTime.tryParse(json['updatedAt'] as String) ?? now
          : now,
    );
  }
}
