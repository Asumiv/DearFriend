import 'chat_message.dart';

enum MemoryImportance {
  core,
  important,
  normal,
  temporary;

  static MemoryImportance fromWire(Object? value) =>
      values.where((level) => level.name == value).firstOrNull ?? normal;
}

/// An actual user chat bubble supplied as evidence during extraction, not a
/// model-generated quote or a date inferred from when the memory was saved.
class MemorySource {
  const MemorySource(this.messageId, this.createdAt, this.text, {
    this.role = MessageRole.user,
  });

  final String messageId;
  final DateTime createdAt;
  final String text;
  final MessageRole role;

  Map<String, Object> toJson() => {
        'messageId': messageId,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'text': text,
        if (role != MessageRole.user) 'role': role.name,
      };

  static MemorySource? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['messageId'];
    final date = _jsonDate(raw['createdAt']);
    final text = raw['text'];
    return id is String && id.isNotEmpty &&
            date != null && text is String
        ? MemorySource(id, date, text, role: raw['role'] == 'assistant'
            ? MessageRole.assistant : MessageRole.user)
        : null;
  }
}

class MemoryItem {
  const MemoryItem({
    required this.id,
    required this.personaId,
    required this.content,
    this.category = '其他',
    this.enabled = true,
    required this.createdAt,
    this.updatedAt,
    this.importance = MemoryImportance.normal,
    this.pinned = false,
    this.source,
    this.qqMember,
    this.qqLegacyUnsafe = false,
    this.lastUsedAt,
    this.expiresAt,
    this.archivedAt,
    this.conflictWithId,
    this.resolvedFromId,
    this.contentEdited = false,
    this.hasMetadata = true,
  });

  static const int maxContentLength = 800;
  static const Duration defaultTemporaryLifetime = Duration(days: 7);

  final String id;
  final String personaId;
  final String content;
  final String category;
  final bool enabled;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final MemoryImportance importance;
  final bool pinned;
  final MemorySource? source;
  final QqGroupMember? qqMember;
  final bool qqLegacyUnsafe;
  bool get requiresProtectedQqWire => qqMember != null || qqLegacyUnsafe;
  final DateTime? lastUsedAt;
  final DateTime? expiresAt;
  final DateTime? archivedAt;
  final String? conflictWithId;
  final String? resolvedFromId;
  final bool contentEdited;

  /// Older snapshots have no 2.0 metadata. Modern edits set this even when
  /// all new fields are default, so sync can distinguish a real reset.
  final bool hasMetadata;

  DateTime get effectiveUpdatedAt => updatedAt ?? createdAt;

  bool get isPendingConflict => conflictWithId != null && archivedAt == null;

  DateTime? get effectiveExpiry => importance == MemoryImportance.temporary
      ? expiresAt ?? createdAt.add(defaultTemporaryLifetime)
      : null;

  bool isExpiredAt(DateTime now) =>
      !(effectiveExpiry?.isAfter(now) ?? true);

  bool isArchivedAt(DateTime now) =>
      archivedAt != null || isExpiredAt(now);

  bool isUsableAt(DateTime now) =>
      enabled && !qqLegacyUnsafe && !isPendingConflict && !isArchivedAt(now) &&
      content.trim().isNotEmpty;

  static const List<String> categories = ['偏好', '经历', '关系', '约定', '其他'];

  MemoryItem copyWith({
    String? id,
    String? personaId,
    String? content,
    String? category,
    bool? enabled,
    DateTime? createdAt,
    DateTime? updatedAt,
    MemoryImportance? importance,
    bool? pinned,
    MemorySource? source,
    bool? qqLegacyUnsafe,
    DateTime? lastUsedAt,
    DateTime? expiresAt,
    DateTime? archivedAt,
    String? conflictWithId,
    String? resolvedFromId,
    bool? contentEdited,
    bool? hasMetadata,
    bool clearLastUsed = false,
    bool clearExpiry = false,
    bool clearArchive = false,
    bool clearConflict = false,
  }) => MemoryItem(
        id: id ?? this.id,
        personaId: personaId ?? this.personaId,
        content: content ?? this.content,
        category: category ?? this.category,
        enabled: enabled ?? this.enabled,
        createdAt: createdAt ?? this.createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        importance: importance ?? this.importance,
        pinned: pinned ?? this.pinned,
        source: source ?? this.source,
        qqMember: qqMember,
        qqLegacyUnsafe: this.qqLegacyUnsafe || qqLegacyUnsafe == true,
        lastUsedAt: clearLastUsed ? null : lastUsedAt ?? this.lastUsedAt,
        expiresAt: clearExpiry ? null : expiresAt ?? this.expiresAt,
        archivedAt: clearArchive ? null : archivedAt ?? this.archivedAt,
        conflictWithId:
            clearConflict ? null : conflictWithId ?? this.conflictWithId,
        resolvedFromId: resolvedFromId ?? this.resolvedFromId,
        contentEdited: contentEdited ?? this.contentEdited,
        hasMetadata: hasMetadata ?? this.hasMetadata,
      );

  /// Last use is separate telemetry. It does not decide who wins a real edit.
  static MemoryItem mergeVersions(MemoryItem winner, MemoryItem other) {
    if (winner.personaId == other.personaId && winner.qqMember == null && other.qqMember != null) {
      return other.copyWith(qqLegacyUnsafe: winner.qqLegacyUnsafe);
    }
    var merged = winner;
    if (!winner.hasMetadata && other.hasMetadata) {
      merged = winner.copyWith(
        importance: other.importance,
        pinned: other.pinned,
        source: other.source,
        expiresAt: other.expiresAt,
        archivedAt: other.archivedAt,
        conflictWithId: other.conflictWithId,
        resolvedFromId: other.resolvedFromId,
        contentEdited: other.contentEdited || winner.content != other.content,
        hasMetadata: true,
      );
    }
    if (other.personaId == merged.personaId && other.qqLegacyUnsafe) {
      merged = merged.copyWith(qqLegacyUnsafe: true);
    }
    final otherUsed = other.lastUsedAt;
    return otherUsed != null &&
            (merged.lastUsedAt == null || otherUsed.isAfter(merged.lastUsedAt!))
        ? merged.copyWith(lastUsedAt: otherUsed)
        : merged;
  }

  Map<String, dynamic> toDbMap() => {
        'id': id,
        'persona_id': personaId,
        'content': content,
        'category': category,
        'enabled': enabled ? 1 : 0,
        'created_at': createdAt.millisecondsSinceEpoch,
        'updated_at': effectiveUpdatedAt.millisecondsSinceEpoch,
        'importance': hasMetadata ? importance.name : null,
        'pinned': pinned ? 1 : 0,
        'source_message_id': source?.messageId,
        'qq_member': qqMember?.key,
        'qq_legacy_unsafe': qqLegacyUnsafe ? 1 : 0,
        'source_created_at': source?.createdAt.millisecondsSinceEpoch,
        'source_text': source?.text,
        'source_role': source?.role.name,
        'last_used_at': lastUsedAt?.millisecondsSinceEpoch,
        'expires_at': expiresAt?.millisecondsSinceEpoch,
        'archived_at': archivedAt?.millisecondsSinceEpoch,
        'conflict_with_id': conflictWithId,
        'resolved_from_id': resolvedFromId,
        'content_edited': contentEdited ? 1 : 0,
      };

  factory MemoryItem.fromDbMap(Map<String, dynamic> map) {
    final created = _dbDate(map['created_at'])!;
    final sourceId = map['source_message_id'] as String?;
    final sourceDate = _dbDate(map['source_created_at']);
    final sourceText = map['source_text'] as String?;
    return MemoryItem(
      id: map['id'] as String,
      personaId: map['persona_id'] as String,
      content: map['content'] as String,
      category: map['category'] as String? ?? '其他',
      enabled: (map['enabled'] as int? ?? 1) == 1,
      createdAt: created,
      updatedAt: map['updated_at'] == 0 ? created : _dbDate(map['updated_at']),
      importance: MemoryImportance.fromWire(map['importance']),
      pinned: map['pinned'] == 1,
      qqMember: QqMemberKey.decode(map['qq_member']),
      qqLegacyUnsafe: map['qq_legacy_unsafe'] == 1,
      source: sourceId != null && sourceDate != null && sourceText != null
          ? MemorySource(sourceId, sourceDate, sourceText, role:
              map['source_role'] == 'assistant' ? MessageRole.assistant : MessageRole.user)
          : null,
      lastUsedAt: _dbDate(map['last_used_at']),
      expiresAt: _dbDate(map['expires_at']),
      archivedAt: _dbDate(map['archived_at']),
      conflictWithId: map['conflict_with_id'] as String?,
      resolvedFromId: map['resolved_from_id'] as String?,
      contentEdited: map['content_edited'] == 1,
      hasMetadata: map['importance'] != null,
    );
  }

  Map<String, dynamic> toJson() {
    final suppressed = isPendingConflict || isArchivedAt(DateTime.now());
    final wire = <String, dynamic>{
        'id': id,
        'personaId': personaId,
        'content': content,
        'category': category,
        // Older clients must never use a proposed replacement / archive.
        'enabled': enabled && !suppressed,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': effectiveUpdatedAt.toIso8601String(),
        if (hasMetadata) 'importance': importance.name,
        if (pinned) 'pinned': pinned,
        if (source != null) 'source': source!.toJson(),
        if (lastUsedAt != null) 'lastUsedAt': _wireDate(lastUsedAt!),
        if (expiresAt != null) 'expiresAt': _wireDate(expiresAt!),
        if (archivedAt != null) 'archivedAt': _wireDate(archivedAt!),
        if (conflictWithId != null) 'conflictWithId': conflictWithId,
        if (resolvedFromId != null) 'resolvedFromId': resolvedFromId,
        if (contentEdited) 'contentEdited': true,
        if (enabled && suppressed) 'enabledWhenActive': true,
      };
    if (!requiresProtectedQqWire) return wire;
    // Disable AND redact the legacy view. Otherwise an older app could show
    // the fact/citation and enable it as an ordinary private memory.
    return {
      'id': id,
      'personaId': personaId,
      'content': '',
      'enabled': false,
      'createdAt': wire['createdAt'],
      'updatedAt': wire['updatedAt'],
      if (qqMember != null) 'qqMember': qqMember!.key,
      if (qqLegacyUnsafe) 'legacyQqUnsafe': true,
      'qqBody': wire
        ..remove('id')
        ..remove('personaId')
        ..remove('createdAt')
        ..remove('updatedAt'),
    };
  }

  factory MemoryItem.fromJson(Map<String, dynamic> json) {
    final member = QqMemberKey.decode(json['qqMember']);
    final qqBody = json['qqBody'];
    final legacyUnsafe = json['legacyQqUnsafe'] == true;
    if ((json.containsKey('qqBody') || legacyUnsafe) &&
        (member == null && !legacyUnsafe || qqBody is! Map ||
            qqBody['content'] is! String || qqBody['enabled'] is! bool)) {
      throw const FormatException('Invalid QQ memory body');
    }
    // Pre-release snapshots wrote scoped facts in the flat representation.
    // Read these for upgrade but never emit them again.
    if (member != null && qqBody == null &&
        (json['qqEnabled'] is! bool || json['content'] is! String)) {
      throw const FormatException('Invalid QQ memory body');
    }
    final body = qqBody as Map? ?? json;
    final created = _jsonDate(json['createdAt']) ?? DateTime.now();
    return MemoryItem(
      id: json['id'] as String,
      personaId: json['personaId'] as String,
      content: body['content'] as String? ?? '',
      category: body['category'] as String? ?? '其他',
      qqMember: member,
      qqLegacyUnsafe: legacyUnsafe,
      enabled: member != null && qqBody == null ? json['qqEnabled'] == true
          : body['enabledWhenActive'] == true || (body['enabled'] as bool? ?? true),
      createdAt: created,
      updatedAt: _jsonDate(json['updatedAt']) ?? created,
      importance: MemoryImportance.fromWire(body['importance']),
      pinned: body['pinned'] == true,
      source: MemorySource.fromJson(body['source']),
      lastUsedAt: _jsonDate(body['lastUsedAt']),
      expiresAt: _jsonDate(body['expiresAt']),
      archivedAt: _jsonDate(body['archivedAt']),
      conflictWithId: body['conflictWithId'] is String
          ? body['conflictWithId'] as String : null,
      resolvedFromId: body['resolvedFromId'] is String
          ? body['resolvedFromId'] as String : null,
      contentEdited: body['contentEdited'] == true,
      hasMetadata: body['importance'] != null,
    );
  }
}

DateTime? _dbDate(Object? value) =>
    value is int ? DateTime.fromMillisecondsSinceEpoch(value) : null;

DateTime? _jsonDate(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toLocal() : null;

String _wireDate(DateTime value) => value.toUtc().toIso8601String();
