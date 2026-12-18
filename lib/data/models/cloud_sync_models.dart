import 'dart:convert';

import 'chat_message.dart';
import 'context_summary_chunk.dart';
import 'memory_item.dart';
import 'persona.dart';
import 'qq_wire_records.dart';

/// Supported cloud synchronization backends.
enum CloudSyncBackend {
  none,
  oneDrive,
  webDav;

  String get wireValue => switch (this) {
        CloudSyncBackend.none => 'none',
        CloudSyncBackend.oneDrive => 'onedrive',
        CloudSyncBackend.webDav => 'webdav',
      };

  static CloudSyncBackend fromWireValue(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'onedrive' => CloudSyncBackend.oneDrive,
      'webdav' => CloudSyncBackend.webDav,
      _ => CloudSyncBackend.none,
    };
  }
}

/// Quick presets for common WebDAV servers.
enum WebDavPreset {
  custom,
  jianguoyun,
  nextcloud,
  synology,
  alist;

  String get wireValue => name;

  static WebDavPreset fromWireValue(String? raw) {
    return WebDavPreset.values.firstWhere(
      (e) => e.name == raw?.trim().toLowerCase(),
      orElse: () => WebDavPreset.custom,
    );
  }

  String get sampleUrl => switch (this) {
        WebDavPreset.jianguoyun => 'https://dav.jianguoyun.com/dav',
        WebDavPreset.nextcloud =>
          'https://cloud.example.com/remote.php/dav/files/<username>',
        WebDavPreset.synology => 'https://nas.example.com:5006',
        WebDavPreset.alist => 'https://alist.example.com/dav',
        WebDavPreset.custom => 'https://dav.example.com/dav',
      };

  String get defaultRemoteDir => switch (this) {
        WebDavPreset.jianguoyun => '/DearFriend',
        _ => '/DearFriend',
      };
}

/// Entity types tracked in `sync_tombstones` so deletions propagate across
/// devices without resurrecting previously deleted records.
class SyncEntityType {
  const SyncEntityType._();

  static const String persona = 'persona';
  static const String message = 'message';
  static const String memory = 'memory';
  static const String contextSummary = 'context_summary';

  static const Set<String> all = {
    persona,
    message,
    memory,
    contextSummary,
  };
}

class SyncTombstone {
  const SyncTombstone({
    required this.entityType,
    required this.entityId,
    required this.deletedAt,
  });

  final String entityType;
  final String entityId;
  final DateTime deletedAt;

  String get compositeKey => '$entityType::$entityId';

  Map<String, dynamic> toDbMap() {
    return {
      'entity_type': entityType,
      'entity_id': entityId,
      'deleted_at': deletedAt.millisecondsSinceEpoch,
    };
  }

  factory SyncTombstone.fromDbMap(Map<String, dynamic> map) {
    return SyncTombstone(
      entityType: map['entity_type'] as String,
      entityId: map['entity_id'] as String,
      deletedAt: DateTime.fromMillisecondsSinceEpoch(
        (map['deleted_at'] as num).toInt(),
      ),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'entityType': entityType,
      'entityId': entityId,
      'deletedAt': deletedAt.toIso8601String(),
    };
  }

  factory SyncTombstone.fromJson(Map<String, dynamic> json) {
    return SyncTombstone(
      entityType: json['entityType'] as String? ?? '',
      entityId: json['entityId'] as String? ?? '',
      deletedAt: json['deletedAt'] != null
          ? DateTime.tryParse(json['deletedAt'] as String) ??
              DateTime.fromMillisecondsSinceEpoch(0)
          : DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// Non-secret cloud sync preferences stored in `SharedPreferences`.
/// Sensitive credentials (WebDAV password, OneDrive tokens, E2EE passphrase)
/// are stored exclusively in `SecretStore`.
class CloudSyncConfig {
  const CloudSyncConfig({
    this.backend = CloudSyncBackend.none,
    this.autoSyncOnStartup = true,
    this.autoSyncAfterReply = true,
    this.syncImages = true,
    this.e2eeEnabled = false,
    this.deviceId = '',
    this.deviceName = '',
    this.webDavPreset = WebDavPreset.custom,
    this.webDavUrl = '',
    this.webDavRemoteDir = '/DearFriend',
    this.webDavUsername = '',
    this.oneDriveCustomClientId = '',
    this.oneDriveAccountName = '',
    this.oneDriveAccountEmail = '',
    this.oneDriveAccountId = '',
    this.lastSyncedRevision = 0,
    this.lastSyncedAt,
    this.lastRemoteEtag,
    this.lastSnapshotHash,
    this.hasLocalChanges = false,
  });

  final CloudSyncBackend backend;
  final bool autoSyncOnStartup;
  final bool autoSyncAfterReply;
  final bool syncImages;
  final bool e2eeEnabled;
  final String deviceId;
  final String deviceName;

  // WebDAV
  final WebDavPreset webDavPreset;
  final String webDavUrl;
  final String webDavRemoteDir;
  final String webDavUsername;

  // OneDrive
  final String oneDriveCustomClientId;
  final String oneDriveAccountName;
  final String oneDriveAccountEmail;
  final String oneDriveAccountId;

  // Sync cursors
  final int lastSyncedRevision;
  final DateTime? lastSyncedAt;
  final String? lastRemoteEtag;
  final String? lastSnapshotHash;
  final bool hasLocalChanges;

  bool get isEnabled => backend != CloudSyncBackend.none;

  bool get isWebDavConfigured =>
      webDavUrl.trim().isNotEmpty && webDavUsername.trim().isNotEmpty;

  bool get isOneDriveSignedIn =>
      oneDriveAccountEmail.trim().isNotEmpty ||
      oneDriveAccountId.trim().isNotEmpty;

  String get normalizedWebDavRemoteDir {
    final trimmed = webDavRemoteDir.trim();
    if (trimmed.isEmpty || trimmed == '/') return '/DearFriend';
    final cleaned = trimmed.replaceAll(RegExp(r'/+$'), '');
    return cleaned.startsWith('/') ? cleaned : '/$cleaned';
  }

  CloudSyncConfig copyWith({
    CloudSyncBackend? backend,
    bool? autoSyncOnStartup,
    bool? autoSyncAfterReply,
    bool? syncImages,
    bool? e2eeEnabled,
    String? deviceId,
    String? deviceName,
    WebDavPreset? webDavPreset,
    String? webDavUrl,
    String? webDavRemoteDir,
    String? webDavUsername,
    String? oneDriveCustomClientId,
    String? oneDriveAccountName,
    String? oneDriveAccountEmail,
    String? oneDriveAccountId,
    int? lastSyncedRevision,
    DateTime? lastSyncedAt,
    bool clearLastSyncedAt = false,
    String? lastRemoteEtag,
    bool clearLastRemoteEtag = false,
    String? lastSnapshotHash,
    bool clearLastSnapshotHash = false,
    bool? hasLocalChanges,
  }) {
    return CloudSyncConfig(
      backend: backend ?? this.backend,
      autoSyncOnStartup: autoSyncOnStartup ?? this.autoSyncOnStartup,
      autoSyncAfterReply: autoSyncAfterReply ?? this.autoSyncAfterReply,
      syncImages: syncImages ?? this.syncImages,
      e2eeEnabled: e2eeEnabled ?? this.e2eeEnabled,
      deviceId: deviceId ?? this.deviceId,
      deviceName: deviceName ?? this.deviceName,
      webDavPreset: webDavPreset ?? this.webDavPreset,
      webDavUrl: webDavUrl ?? this.webDavUrl,
      webDavRemoteDir: webDavRemoteDir ?? this.webDavRemoteDir,
      webDavUsername: webDavUsername ?? this.webDavUsername,
      oneDriveCustomClientId:
          oneDriveCustomClientId ?? this.oneDriveCustomClientId,
      oneDriveAccountName: oneDriveAccountName ?? this.oneDriveAccountName,
      oneDriveAccountEmail: oneDriveAccountEmail ?? this.oneDriveAccountEmail,
      oneDriveAccountId: oneDriveAccountId ?? this.oneDriveAccountId,
      lastSyncedRevision: lastSyncedRevision ?? this.lastSyncedRevision,
      lastSyncedAt:
          clearLastSyncedAt ? null : (lastSyncedAt ?? this.lastSyncedAt),
      lastRemoteEtag:
          clearLastRemoteEtag ? null : (lastRemoteEtag ?? this.lastRemoteEtag),
      lastSnapshotHash: clearLastSnapshotHash
          ? null
          : (lastSnapshotHash ?? this.lastSnapshotHash),
      hasLocalChanges: hasLocalChanges ?? this.hasLocalChanges,
    );
  }
}

/// Lightweight metadata file stored at `<root>/manifest.json`.
class CloudSyncManifest {
  const CloudSyncManifest({
    this.formatVersion = legacyFormatVersion,
    required this.revision,
    required this.updatedAt,
    required this.deviceId,
    required this.deviceName,
    required this.encrypted,
    required this.snapshotPath,
    required this.snapshotSha256,
    this.personasCount = 0,
    this.messagesCount = 0,
    this.memoriesCount = 0,
    this.summariesCount = 0,
    this.mediaFiles = const [],
    this.committedSnapshots = const [],
  });

  static const int legacyFormatVersion = 1;
  static const int scopedFormatVersion = 2;
  // v2.1 cloud history restore never checked numeric formatVersion. Its
  // manifest parser casts this field to num, before listing or writing
  // checkpoints. A string marker intentionally rejects both old entry points.
  static const _scopedFormatMarker = '2-qq-member-scope';

  final int formatVersion;
  bool get requiresScopedClient => formatVersion == scopedFormatVersion;
  final int revision;
  final DateTime updatedAt;
  final String deviceId;
  final String deviceName;
  final bool encrypted;
  final String snapshotPath;
  final String snapshotSha256;
  final int personasCount;
  final int messagesCount;
  final int memoriesCount;
  final int summariesCount;
  final List<String> mediaFiles, committedSnapshots;

  Map<String, dynamic> toJson() {
    return {
      'app': 'DearFriend',
      'formatVersion': requiresScopedClient ? _scopedFormatMarker : formatVersion,
      'revision': revision,
      'updatedAt': updatedAt.toUtc().toIso8601String(),
      'deviceId': deviceId,
      'deviceName': deviceName,
      'encrypted': encrypted,
      'snapshotPath': snapshotPath,
      'snapshotSha256': snapshotSha256,
      'counts': {
        'personas': personasCount,
        'messages': messagesCount,
        'memories': memoriesCount,
        'summaries': summariesCount,
      },
      'mediaFiles': mediaFiles,
      if (committedSnapshots.isNotEmpty) 'committedSnapshots': committedSnapshots,
    };
  }

  String toJsonString() => jsonEncode(toJson());

  factory CloudSyncManifest.fromJson(Map<String, dynamic> json) {
    final format = switch (json['formatVersion']) {
      null || legacyFormatVersion => legacyFormatVersion,
      _scopedFormatMarker => scopedFormatVersion,
      _ => throw const FormatException('Unsupported cloud manifest version'),
    };
    final counts = json['counts'] is Map
        ? Map<String, dynamic>.from(json['counts'] as Map)
        : const <String, dynamic>{};
    final mediaRaw = (json['mediaFiles'] as List<dynamic>? ?? const []);
    return CloudSyncManifest(
      formatVersion: format,
      revision: (json['revision'] as num?)?.toInt() ?? 0,
      updatedAt: json['updatedAt'] != null
          ? DateTime.tryParse(json['updatedAt'] as String)?.toLocal() ??
              DateTime.now()
          : DateTime.now(),
      deviceId: json['deviceId'] as String? ?? '',
      deviceName: json['deviceName'] as String? ?? '',
      encrypted: json['encrypted'] as bool? ?? false,
      snapshotPath: json['snapshotPath'] as String? ?? 'snapshots/latest.json.gz',
      snapshotSha256: json['snapshotSha256'] as String? ?? '',
      personasCount: (counts['personas'] as num?)?.toInt() ?? 0,
      messagesCount: (counts['messages'] as num?)?.toInt() ?? 0,
      memoriesCount: (counts['memories'] as num?)?.toInt() ?? 0,
      summariesCount: (counts['summaries'] as num?)?.toInt() ?? 0,
      committedSnapshots: (json['committedSnapshots'] as List? ?? []).whereType<String>().toList(),
      mediaFiles: mediaRaw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false),
    );
  }

  factory CloudSyncManifest.fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('云端同步清单格式无效');
    }
    return CloudSyncManifest.fromJson(decoded);
  }
}

/// Complete text-state snapshot synchronized across devices.
/// Never contains API provider secrets or IM channel bindings.
class CloudSyncSnapshotPayload {
  const CloudSyncSnapshotPayload({
    this.schemaVersion = legacySchemaVersion,
    required this.exportedAt,
    required this.deviceId,
    required this.personas,
    required this.messages,
    required this.memories,
    this.contextSummaries = const [],
    this.tombstones = const [],
  });

  static const int legacySchemaVersion = 1;
  static const int scopedSchemaVersion = 2;

  final int schemaVersion;
  bool get isProtectedQqFormat => schemaVersion == scopedSchemaVersion;
  bool get hasProtectedQqData => personas.any((p) => p.qqLegacyGuarded) ||
      messages.any((m) => m.qqMember != null) ||
      memories.any((m) => m.requiresProtectedQqWire);
  final DateTime exportedAt;
  final String deviceId;
  final List<Persona> personas;
  final List<ChatMessage> messages;
  final List<MemoryItem> memories;
  final List<ContextSummaryChunk> contextSummaries;
  final List<SyncTombstone> tombstones;

  CloudSyncSnapshotPayload copyWith({
    int? schemaVersion,
    List<Persona>? personas,
    List<MemoryItem>? memories,
  }) => CloudSyncSnapshotPayload(
    schemaVersion: schemaVersion ?? this.schemaVersion,
    exportedAt: exportedAt,
    deviceId: deviceId,
    personas: personas ?? this.personas,
    messages: messages,
    memories: memories ?? this.memories,
    contextSummaries: contextSummaries,
    tombstones: tombstones,
  );

  // Unlike portable backups, cloud snapshots may reference content under
  // the application's synced avatar folder. Never import an arbitrary file path.
  static final _safeAvatar = RegExp(r'^avatars/[A-Za-z0-9_-]+\.(png|jpeg|jpg|webp|gif)$',caseSensitive:false);
  static Map<String,dynamic> personaWire(Persona p) => {
    ...p.toJson(),
    if (_safeAvatar.hasMatch(p.avatarImagePath ?? '')) 'avatarImagePath':p.avatarImagePath,
  };
  static Persona _readPersona(Map<String,dynamic> row) {
    final p = Persona.fromJson(row);
    final avatar = row['avatarImagePath'];
    return avatar is String && _safeAvatar.hasMatch(avatar) ? p.copyWith(avatarImagePath:avatar) : p;
  }

  Map<String, dynamic> toJson({bool requireScopedClient = false}) {
    final protected = requireScopedClient || isProtectedQqFormat || hasProtectedQqData;
    return {
      'app': 'DearFriend',
      'schemaVersion': protected ? scopedSchemaVersion : legacySchemaVersion,
      'exportedAt': exportedAt.toUtc().toIso8601String(),
      'deviceId': deviceId,
      'personas': personas.map(personaWire).toList(),
      'messages': QqWireRecords.encode(messages.map((e) => e.toJson()), protected: protected),
      'memories': QqWireRecords.encode(memories.map((e) => e.toJson()), protected: protected),
      'contextSummaries': contextSummaries.map((e) => e.toJson()).toList(),
      'tombstones': tombstones.map((e) => e.toJson()).toList(),
    };
  }

  String toJsonString({bool requireScopedClient = false}) =>
      jsonEncode(toJson(requireScopedClient: requireScopedClient));

  factory CloudSyncSnapshotPayload.fromJson(Map<String, dynamic> json) {
    final version = json['schemaVersion'] ?? legacySchemaVersion;
    if ((version != legacySchemaVersion && version != scopedSchemaVersion) ||
        (json['app'] != null && json['app'] != 'DearFriend')) {
      throw const FormatException('Unsupported cloud snapshot version');
    }
    final protected = version == scopedSchemaVersion;
    final personasRaw = QqWireRecords.decode(json['personas'], field: 'personas');
    final messagesRaw = QqWireRecords.decode(json['messages'], field: 'messages', protected: protected);
    final memoriesRaw = QqWireRecords.decode(json['memories'], field: 'memories', protected: protected);
    final summariesRaw =
        (json['contextSummaries'] as List<dynamic>? ?? const []);
    final tombstonesRaw = (json['tombstones'] as List<dynamic>? ?? const []);

    return CloudSyncSnapshotPayload(
      schemaVersion: protected ? scopedSchemaVersion : legacySchemaVersion,
      exportedAt: json['exportedAt'] != null
          ? DateTime.tryParse(json['exportedAt'] as String)?.toLocal() ??
              DateTime.now()
          : DateTime.now(),
      deviceId: json['deviceId'] as String? ?? '',
      personas: personasRaw.map(_readPersona).toList(growable: false),
      messages: messagesRaw.map(ChatMessage.fromJson).toList(growable: false),
      memories: memoriesRaw.map(MemoryItem.fromJson).toList(growable: false),
      contextSummaries: summariesRaw
          .map(
            (e) => ContextSummaryChunk.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(growable: false),
      tombstones: tombstonesRaw
          .map(
            (e) => SyncTombstone.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .where(
            (t) =>
                SyncEntityType.all.contains(t.entityType) &&
                t.entityId.isNotEmpty,
          )
          .toList(growable: false),
    );
  }

  factory CloudSyncSnapshotPayload.fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('云端同步快照格式无效');
    }
    return CloudSyncSnapshotPayload.fromJson(decoded);
  }
}

/// Information returned when verifying a cloud backend connection.
class CloudAccountInfo {
  const CloudAccountInfo({
    required this.displayName,
    this.email = '',
    this.accountId = '',
    this.storageSummary = '',
  });

  final String displayName;
  final String email;
  final String accountId;
  final String storageSummary;
}

/// Entry representing a cloud history snapshot under `snapshots/history/`.
class CloudHistoryEntry {
  const CloudHistoryEntry({
    required this.name,
    required this.relativePath,
    this.sizeBytes = 0,
    this.lastModified,
    this.encrypted = false,
  });

  final String name;
  final String relativePath;
  final int sizeBytes;
  final DateTime? lastModified;
  final bool encrypted;
}

enum CloudSyncAction {
  upToDate,
  pushed,
  pulled,
  merged,
  restoredHistory,
}

class CloudSyncOutcome {
  const CloudSyncOutcome({
    required this.action,
    required this.revision,
    required this.syncedAt,
    this.remoteEtag,
    this.snapshotHash,
    this.personasCount = 0,
    this.messagesCount = 0,
    this.memoriesCount = 0,
    this.uploadedImages = 0,
    this.downloadedImages = 0,
    this.dataChangedLocally = false,
  });

  final CloudSyncAction action;
  final int revision;
  final DateTime syncedAt;
  final String? remoteEtag;
  final String? snapshotHash;
  final int personasCount;
  final int messagesCount;
  final int memoriesCount;
  final int uploadedImages;
  final int downloadedImages;
  final bool dataChangedLocally;
}
