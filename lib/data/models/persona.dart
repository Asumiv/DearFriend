import 'dart:convert';

import 'friend_roster.dart';
export 'friend_roster.dart';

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
    this.modelContextBarrier,
    this.qqLegacyGuarded = false,
    this.rollingSummaryAt,
    this.rollingSummaryBarrier,
    this.turnsSinceMemoryExtract = 0,
    this.compressedUntilMessageId,
    this.compressedUntilTime,
    this.proactiveEnabled = true,
    this.proactiveIdleHours = defaultProactiveIdleHours,
    this.lastProactiveAt,
    this.roster = const FriendRoster(),
    this.lastChatAt,
    required this.createdAt,
    required this.updatedAt,
  });

  static DateTime? _fromMillis(Object? raw) =>
      raw is int ? DateTime.fromMillisecondsSinceEpoch(raw) : null;
  static DateTime? _fromIso(Object? raw) => raw is String ? DateTime.tryParse(raw) : null;

  static const int defaultProactiveIdleHours = 8;
  static const List<int> proactiveIdleHourOptions = [4, 8, 12, 24, 48, 72];

  final FriendRoster roster;
  // Read-only projection of messages.created_at, never serialized or used in prompts.
  final DateTime? lastChatAt;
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
  final DateTime? modelContextBarrier;
  final bool qqLegacyGuarded;
  final DateTime? rollingSummaryAt;
  final DateTime? rollingSummaryBarrier;

  bool mayUseRollingSummary(DateTime? barrier) => barrier == null ||
      (rollingSummaryBarrier?.millisecondsSinceEpoch == barrier.millisecondsSinceEpoch &&
          !(rollingSummaryAt?.isBefore(barrier) ?? true));
  bool get hasBlockedLegacyQqSummary => qqLegacyGuarded &&
      conversationSummary.trim().isNotEmpty &&
      !mayUseRollingSummary(modelContextBarrier);
  final int turnsSinceMemoryExtract;

  /// Watermark: ID of the last message already folded into `context_summaries`.
  final String? compressedUntilMessageId;

  /// Fallback watermark timestamp if `compressedUntilMessageId` was deleted.
  final DateTime? compressedUntilTime;

  /// Whether this friend may proactively send gentle check-ins or commitment
  /// follow-ups when idle (opt-in per persona).
  final bool proactiveEnabled;

  /// Silence duration in hours before a proactive check-in may trigger.
  final int proactiveIdleHours;

  /// Timestamp of the last proactive check-in sent by this persona.
  final DateTime? lastProactiveAt;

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
    DateTime? modelContextBarrier,
    bool? qqLegacyGuarded,
    DateTime? rollingSummaryAt,
    DateTime? rollingSummaryBarrier,
    bool clearModelContextBarrier = false,
    bool clearRollingSummaryAt = false,
    int? turnsSinceMemoryExtract,
    String? compressedUntilMessageId,
    DateTime? compressedUntilTime,
    bool clearCompressionWatermark = false,
    bool? proactiveEnabled,
    int? proactiveIdleHours,
    DateTime? lastProactiveAt,
    bool clearLastProactiveAt = false,
    FriendRoster? roster,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Persona(
      id: id ?? this.id,
      roster: roster ?? this.roster,
      lastChatAt: lastChatAt,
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
      qqLegacyGuarded: qqLegacyGuarded ?? this.qqLegacyGuarded,
      modelContextBarrier: clearModelContextBarrier ? null : modelContextBarrier ?? this.modelContextBarrier,
      rollingSummaryAt: clearRollingSummaryAt ? null : rollingSummaryAt ?? this.rollingSummaryAt,
      rollingSummaryBarrier: clearRollingSummaryAt ? null : rollingSummaryBarrier ?? this.rollingSummaryBarrier,
      turnsSinceMemoryExtract:
          turnsSinceMemoryExtract ?? this.turnsSinceMemoryExtract,
      compressedUntilMessageId: clearCompressionWatermark
          ? null
          : (compressedUntilMessageId ?? this.compressedUntilMessageId),
      compressedUntilTime: clearCompressionWatermark
          ? null
          : (compressedUntilTime ?? this.compressedUntilTime),
      proactiveEnabled: proactiveEnabled ?? this.proactiveEnabled,
      proactiveIdleHours:
          (proactiveIdleHours ?? this.proactiveIdleHours).clamp(1, 168),
      lastProactiveAt: clearLastProactiveAt
          ? null
          : (lastProactiveAt ?? this.lastProactiveAt),
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toDbMap() {
    return {
      'id': id,
      'name': name,
      if (roster.revision > 0) 'roster_meta': jsonEncode(roster.toJson()),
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
      if (qqLegacyGuarded) 'qq_legacy_guarded': 1,
      'model_context_barrier': modelContextBarrier?.millisecondsSinceEpoch,
      'rolling_summary_at': rollingSummaryAt?.millisecondsSinceEpoch,
      'rolling_summary_barrier': rollingSummaryBarrier?.millisecondsSinceEpoch,
      'turns_since_memory_extract': turnsSinceMemoryExtract,
      'compressed_until_message_id': compressedUntilMessageId,
      'compressed_until_time': compressedUntilTime?.millisecondsSinceEpoch,
      'proactive_enabled': proactiveEnabled ? 1 : 0,
      'proactive_idle_hours': proactiveIdleHours.clamp(1, 168),
      'last_proactive_at': lastProactiveAt?.millisecondsSinceEpoch,
      'created_at': createdAt.millisecondsSinceEpoch,
      'updated_at': updatedAt.millisecondsSinceEpoch,
    };
  }

  factory Persona.fromDbMap(Map<String, dynamic> map) {
    return Persona(
      id: map['id'] as String,
      roster: FriendRoster.fromStorage(map['roster_meta']),
      lastChatAt: _fromMillis(map['last_chat_at']),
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
      modelContextBarrier: _fromMillis(map['model_context_barrier']),
      qqLegacyGuarded: map['qq_legacy_guarded'] == 1,
      rollingSummaryAt: _fromMillis(map['rolling_summary_at']),
      rollingSummaryBarrier: _fromMillis(map['rolling_summary_barrier']),
      turnsSinceMemoryExtract:
          (map['turns_since_memory_extract'] as num?)?.toInt() ?? 0,
      compressedUntilMessageId: map['compressed_until_message_id'] as String?,
      compressedUntilTime: map['compressed_until_time'] != null
          ? DateTime.fromMillisecondsSinceEpoch(
              (map['compressed_until_time'] as num).toInt(),
            )
          : null,
      proactiveEnabled: (map['proactive_enabled'] as int? ?? 1) == 1,
      proactiveIdleHours: ((map['proactive_idle_hours'] as num?)?.toInt() ??
              defaultProactiveIdleHours)
          .clamp(1, 168),
      lastProactiveAt: map['last_proactive_at'] != null
          ? DateTime.fromMillisecondsSinceEpoch(
              (map['last_proactive_at'] as num).toInt(),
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
      if (roster.revision > 0) 'roster': roster.toJson(),
      'systemPrompt': systemPrompt,
      'greeting': greeting,
      'avatarEmoji': avatarEmoji,
      'avatarColor': avatarColor,
      if (avatarImagePath != null && avatarImagePath!.startsWith('assets/'))
        'avatarImagePath': avatarImagePath,
      'userNickname': userNickname,
      'humanizedPacing': humanizedPacing,
      'providerId': providerId,
      'conversationSummary': mayUseRollingSummary(modelContextBarrier) ? conversationSummary : '',
      if (qqLegacyGuarded) 'qqLegacyGuarded': true,
      if (modelContextBarrier != null) 'modelContextBarrier': modelContextBarrier!.toUtc().toIso8601String(),
      if (rollingSummaryAt != null) 'rollingSummaryAt': rollingSummaryAt!.toUtc().toIso8601String(),
      if (rollingSummaryBarrier != null)
        'rollingSummaryBarrier': rollingSummaryBarrier!.toUtc().toIso8601String(),
      if (!mayUseRollingSummary(modelContextBarrier))
        'localConversationSummary': conversationSummary,
      'turnsSinceMemoryExtract': turnsSinceMemoryExtract,
      if (compressedUntilMessageId != null)
        'compressedUntilMessageId': compressedUntilMessageId,
      if (compressedUntilTime != null)
        'compressedUntilTime': compressedUntilTime!.toIso8601String(),
      'proactiveEnabled': proactiveEnabled,
      'proactiveIdleHours': proactiveIdleHours,
      if (lastProactiveAt != null)
        'lastProactiveAt': lastProactiveAt!.toIso8601String(),
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  factory Persona.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    return Persona(
      id: json['id'] as String,
      roster: FriendRoster.fromJson(json['roster']),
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
      conversationSummary: (json['localConversationSummary'] as String?) ??
          (json['conversationSummary'] as String? ?? ''),
      modelContextBarrier: _fromIso(json['modelContextBarrier']),
      qqLegacyGuarded: json['qqLegacyGuarded'] == true,
      rollingSummaryAt: _fromIso(json['rollingSummaryAt']),
      rollingSummaryBarrier: _fromIso(json['rollingSummaryBarrier']),
      turnsSinceMemoryExtract:
          (json['turnsSinceMemoryExtract'] as num?)?.toInt() ?? 0,
      compressedUntilMessageId: json['compressedUntilMessageId'] as String?,
      compressedUntilTime: json['compressedUntilTime'] != null
          ? DateTime.tryParse(json['compressedUntilTime'] as String)
          : null,
      proactiveEnabled: json['proactiveEnabled'] as bool? ?? true,
      proactiveIdleHours: ((json['proactiveIdleHours'] as num?)?.toInt() ??
              defaultProactiveIdleHours)
          .clamp(1, 168),
      lastProactiveAt: json['lastProactiveAt'] != null
          ? DateTime.tryParse(json['lastProactiveAt'] as String)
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
