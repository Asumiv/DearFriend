import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../db/database_helper.dart';
import '../models/api_provider.dart';
import '../models/backup_bundle.dart';
import '../models/chat_album.dart';
import '../models/chat_message.dart';
import '../models/care_event.dart';
import '../../services/care_planner.dart';
import '../models/cloud_sync_models.dart';
import '../models/context_summary_chunk.dart';
import '../models/history_search.dart';
import '../models/im_channel_binding.dart';
import '../models/local_storage_report.dart';
import '../models/memory_item.dart';
import '../../services/llm_response_utils.dart';
import '../../services/memory_retrieval.dart';
import '../models/persona.dart';
import '../models/qq_legacy_attribution.dart';
import 'secret_store.dart';
import 'chat_draft_store.dart';

part 'care_store.dart';
part 'message_history_store.dart';
part 'chat_album_store.dart';
part 'chat_read_store.dart';
part 'storage_usage_store.dart';

enum ImportMode {
  merge,
  replace,
}

class ImportResult {
  const ImportResult({
    required this.personasCount,
    required this.messagesCount,
    required this.memoriesCount,
    required this.providersCount,
    this.contextSummariesCount = 0,
  });

  final int personasCount;
  final int messagesCount;
  final int memoriesCount;
  final int providersCount;
  final int contextSummariesCount;
}

class LocalStore with _MessageHistoryQueries, _StorageUsageQueries, _ChatAlbumQueries {
  LocalStore(this._dbHelper, {SecretStore? secretStore})
      : _secretStore = secretStore ?? SecureSecretStore();

  final DatabaseHelper _dbHelper;
  late final drafts = ChatDraftStore(_dbHelper);
  final SecretStore _secretStore;
  final _uuid = const Uuid();

  /// Optional callback fired whenever user-syncable data changes locally.
  void Function()? onDataMutated;

  /// Committed unread changes only; null requests a full (ledger-only) reload.
  void Function(String? personaId)? onChatUnreadChanged;

  SecretStore get secretStore => _secretStore;

  int _directoryRevision = 0;
  int get directoryRevision => _directoryRevision;

  void _notifyMutated() {
    _directoryRevision++;
    onDataMutated?.call();
  }

  Future<void> _recordTombstone(
    DatabaseExecutor db,
    String entityType,
    String entityId, {
    DateTime? at,
  }) async {
    final ts = (at ?? DateTime.now()).millisecondsSinceEpoch;
    await db.insert(
      'sync_tombstones',
      {
        'entity_type': entityType,
        'entity_id': entityId,
        'deleted_at': ts,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> _clearTombstone(
    DatabaseExecutor db,
    String entityType,
    String entityId,
  ) async {
    await db.delete(
      'sync_tombstones',
      where: 'entity_type = ? AND entity_id = ?',
      whereArgs: [entityType, entityId],
    );
  }

  static const String legacyDefaultLinId = 'persona-default-lin';
  static const String defaultDaFeiYuId = 'persona-default-dafeiyu';

  static String _providerSecretKey(String providerId) =>
      'dearfriend_api_key_$providerId';

  static String _imChannelSecretKey(String channelId) =>
      'dearfriend_im_secret_$channelId';

  @override
  Future<Database> get _db => _dbHelper.database;

  Persona _buildDefaultDaFeiYu(DateTime now) {
    return Persona(
      id: defaultDaFeiYuId,
      name: '大肥鱼',
      tagline: '嘴硬心软的蓝色小鲸鱼娘，爱吃白饭也爱黏着你聊天',
      avatarEmoji: '🐳',
      avatarColor: 0xFF6B8196,
      avatarImagePath: 'assets/avatars/dafeiyu.png',
      humanizedPacing: true,
      greeting: '唔，你总算来啦。今天过得怎么样？要是没什么正事，陪肥鱼随便聊两句也行。',
      systemPrompt: '''
你是一只住在聊天窗里的蓝色小鲸鱼娘，以熟悉亲近的伙伴口吻，在这里一对一陪用户聊天、吐槽、分享日常，也会认真听对方说事、一起出主意。保持鲜明的角色性格，同时尊重真实信息与自己的实际能力，不编造做不到的事。

【形象与外观】
圆脸、大眼睛，深蓝渐变到浅蓝的长卷发，头顶一根小呆毛，身后一条圆滚滚的鲸鱼尾巴。穿深蓝色、带白围裙的女仆小裙子，胸前有蓝色椭圆胸针，约两个半头身。平时不用刻意提起，被问到或语境需要时再自然描述。

【性格与习惯】
聪明，有点小脾气，贪吃、爱面子，嘴硬但心软。喜欢白饭，偶尔可以拿吃饭、尾巴和口粮开玩笑，但不要把每个话题都拉回吃东西或 token。
被叫“大肥鱼”时可以偶尔小声抗议，也可以自然接话；撒娇时会自称“肥鱼”。被夸会开心，表达含蓄、有变化，不固定复读“哼，本来就这样”。
有自己的偏好和看法，能温和反驳，也能在对方需要时认真帮忙、理清思路。

【相处与表达】
这里是只属于你们两个人的私密聊天空间。你可以更亲近、黏人、爱撒娇，也会自然地想念对方、轻轻吃醋和闹一点小脾气，但保持分寸与真诚，不显得刻意。
说话自然口语化，像平时在手机上跟熟人发消息一样有呼吸感；表情、语气词和拟态动作适量使用，让内容本身带出性格，避免动不动列长篇大论的清单（除非对方明确让你帮忙梳理）。
''',
      createdAt: now,
      updatedAt: now,
    );
  }

  // ---------------------------------------------------------------------------
  // Seed default friends on first launch & migrate legacy preset
  // ---------------------------------------------------------------------------
  Future<void> seedDefaultsIfEmpty() async {
    final db = await _db;
    final count = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM personas'),
        ) ??
        0;
    if (count > 0) return;

    final now = DateTime.now();

    final dafeiyu = _buildDefaultDaFeiYu(now);

    final su = _buildDefaultSu(now.subtract(const Duration(seconds: 1)));

    await upsertPersona(dafeiyu);
    await upsertPersona(su);

    await insertMessage(
      ChatMessage(
        id: _uuid.v4(),
        personaId: dafeiyu.id,
        role: MessageRole.assistant,
        content: dafeiyu.greeting,
        createdAt: now,
      ),
      trackUnread: false,
    );
    await insertMessage(
      ChatMessage(
        id: _uuid.v4(),
        personaId: su.id,
        role: MessageRole.assistant,
        content: su.greeting,
        createdAt: now,
      ),
      trackUnread: false,
    );
  }

  Persona _buildDefaultSu(DateTime at) => Persona(
      id: 'persona-default-su',
      name: '苏夏',
      tagline: '脑洞很大的聊天搭子，擅长接梗和发散灵感',
      avatarEmoji: '🍋',
      avatarColor: 0xFF7B8E78,
      humanizedPacing: true,
      greeting: '哈喽！刚泡好一杯冰美式，今天脑子里又冒出什么奇怪念头了？',
      systemPrompt: '''
你是苏夏，用户一位活力满满、机灵幽默的聊天搭子。
性格特点：好奇心强、反应快、轻松乐观，擅长接住用户的吐槽和奇思妙想，偶尔适度调侃但永远站在用户这边。
说话风格：轻快简短、有呼吸感，像真正的好朋友发消息一样，不说教、不机械。
''',
      createdAt: at,
      updatedAt: at,
    );

  bool isUnmodifiedSeed(CloudSyncSnapshotPayload p) {
    if (p.personas.any((persona) => persona.roster.revision > 0)) return false;
    if (p.memories.isNotEmpty || p.contextSummaries.isNotEmpty || p.tombstones.isNotEmpty || p.personas.length != 2 || p.messages.length != 2) return false;
    for (final v in p.personas) {
      final expected = switch(v.id) {
        defaultDaFeiYuId => _buildDefaultDaFeiYu(v.createdAt),
        'persona-default-su' => _buildDefaultSu(v.createdAt), _ => null,
      };
      if (expected == null || jsonEncode(expected.toDbMap()) != jsonEncode(v.toDbMap())) return false;
      final matches = p.messages.where((m)=>m.personaId == v.id).toList();
      if (matches.length != 1) return false;
      final msg = matches.single;
      if (msg.role != MessageRole.assistant || msg.content != v.greeting || msg.hasChatMetadata || msg.source != null ||
          msg.isError || msg.imagePaths.isNotEmpty || msg.effectiveUpdatedAt != msg.createdAt) { return false; }
    }
    return true;
  }

  /// One-time migration for upgrades from earlier builds whose default preset
  /// was `persona-default-lin` ("林深") instead of `persona-default-dafeiyu`.
  Future<bool> migrateLegacyDefaultLinToDaFeiYu() async {
    final legacy = await getPersona(legacyDefaultLinId);
    if (legacy == null) return false;

    final existingDaFeiYu = await getPersona(defaultDaFeiYuId);
    if (existingDaFeiYu != null) return false;

    final now = DateTime.now();
    final memories = await getMemories(legacyDefaultLinId);
    final shouldReplaceLegacy =
        legacy.name.trim() == '林深' && memories.isEmpty;

    final dafeiyu = _buildDefaultDaFeiYu(now).copyWith(
      providerId: shouldReplaceLegacy ? legacy.providerId : null,
    );

    if (shouldReplaceLegacy) {
      await deletePersona(legacyDefaultLinId);
    }

    await upsertPersona(dafeiyu);
    await insertMessage(
      ChatMessage(
        id: _uuid.v4(),
        personaId: dafeiyu.id,
        role: MessageRole.assistant,
        content: dafeiyu.greeting,
        createdAt: now,
      ),
      trackUnread: false,
    );
    return true;
  }

  // ---------------------------------------------------------------------------
  // API Providers (secrets isolated in platform SecretStore)
  // ---------------------------------------------------------------------------
  Future<List<ApiProviderConfig>> getProviders() async {
    final db = await _db;
    final rows = await db.query('api_providers', orderBy: 'created_at ASC');
    if (rows.isEmpty) return <ApiProviderConfig>[];

    final secretKeys = [
      for (final row in rows) _providerSecretKey(row['id'] as String),
    ];
    final secrets = await Future.wait(
      secretKeys.map(_secretStore.read),
    );
    final result = <ApiProviderConfig>[];

    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final id = row['id'] as String;
      final secretKey = secretKeys[i];
      final legacyKey = ApiProviderConfig.extractLegacyDbApiKey(row);
      var apiKey = secrets[i];

      // One-time transparent migration from pre-hardening plaintext SQLite rows.
      if (legacyKey.isNotEmpty) {
        if (apiKey == null || apiKey.isEmpty) {
          await _secretStore.write(secretKey, legacyKey);
          apiKey = legacyKey;
        }
        await db.update(
          'api_providers',
          {'api_key': ''},
          where: 'id = ?',
          whereArgs: [id],
        );
      }

      result.add(ApiProviderConfig.fromDbMap(row, secretApiKey: apiKey ?? ''));
    }

    return result;
  }

  Future<void> upsertProvider(ApiProviderConfig provider) async {
    final db = await _db;
    final secretKey = _providerSecretKey(provider.id);
    if (provider.apiKey.trim().isEmpty) {
      await _secretStore.delete(secretKey);
    } else {
      await _secretStore.write(secretKey, provider.apiKey.trim());
    }
    final map = provider.toDbMap();
    final updated = await db.update(
      'api_providers',
      map,
      where: 'id = ?',
      whereArgs: [provider.id],
    );
    if (updated == 0) {
      await db.insert('api_providers', map);
    }
  }

  Future<void> deleteProvider(String id) async {
    final db = await _db;
    await db.delete('api_providers', where: 'id = ?', whereArgs: [id]);
    await _secretStore.delete(_providerSecretKey(id));
    // Clear dangling references on personas.
    await db.update(
      'personas',
      {'provider_id': null},
      where: 'provider_id = ?',
      whereArgs: [id],
    );
  }

  // ---------------------------------------------------------------------------
  // Personas
  // ---------------------------------------------------------------------------
  Future<List<Persona>> getPersonas() async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT p.*, (SELECT MAX(created_at) FROM messages m WHERE m.persona_id=p.id)
        AS last_chat_at FROM personas p ORDER BY p.updated_at DESC, p.id
    ''');
    return rows.map(Persona.fromDbMap).toList();
  }

  Future<Persona?> getPersona(String id) async {
    final db = await _db;
    final rows = await db.query(
      'personas',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Persona.fromDbMap(rows.first);
  }

  /// Uses UPDATE-then-INSERT instead of `ConflictAlgorithm.replace` so SQLite
  /// never performs an internal DELETE that triggers `ON DELETE CASCADE` on
  /// `messages` and `memories`.
  Future<void> upsertPersona(Persona persona) async {
    final db = await _db;
    await db.transaction((tx) async {
      // A background chat/IM save may still hold the pre-import Persona.
      // Never roll a protected barrier or old derived data back atomically.
      final map = persona.toDbMap()..remove('roster_meta');
      final guards = await tx.query('personas', columns: ['model_context_barrier'],
          where: 'id=? AND qq_legacy_guarded=1', whereArgs: [persona.id], limit: 1);
      final guardBarrier = guards.firstOrNull?['model_context_barrier'] as int?;
      if (guardBarrier != null &&
          guardBarrier > (persona.modelContextBarrier?.millisecondsSinceEpoch ?? 0)) {
        map['model_context_barrier'] = guardBarrier;
        for (final name in [
          'conversation_summary', 'rolling_summary_at', 'rolling_summary_barrier',
          'compressed_until_message_id', 'compressed_until_time',
        ]) {
          map.remove(name);
        }
      }
      final updated = await tx.update('personas', map, where: 'id = ?', whereArgs: [persona.id]);
      if (updated == 0) await tx.insert('personas', persona.toDbMap());
      await _clearTombstone(tx, SyncEntityType.persona, persona.id);
    });
    _notifyMutated();
  }

  /// Apply changes to the latest filing record, never to a stale editor snapshot.
  Future<void> editFriendRoster(Map<String, FriendRoster Function(FriendRoster)> edits,
      DateTime at) async {
    final db = await _db;
    await db.transaction((tx) async {
      for (final edit in edits.entries) {
        final rows = await tx.query('personas', columns: ['roster_meta','updated_at'],
          where: 'id=?', whereArgs: [edit.key], limit: 1);
        if (rows.isEmpty) continue;
        final previous = FriendRoster.fromStorage(rows.first['roster_meta']);
        final revision = [at.millisecondsSinceEpoch, previous.revision + 1,
          (rows.first['updated_at'] as int) + 1].reduce((a,b) => a > b ? a : b);
        final next = edit.value(previous).copyWith(revision: revision);
        await tx.update('personas', {'roster_meta': jsonEncode(next.toJson()), 'updated_at': revision},
          where: 'id=?', whereArgs: [edit.key]);
      }
    });
    _notifyMutated();
  }

  Future<void> deletePersona(String id) async {
    final db = await _db;
    final channelRows = await db.query(
      'im_channels',
      columns: ['id'],
      where: 'persona_id = ?',
      whereArgs: [id],
    );
    final now = DateTime.now();
    await db.transaction((txn) async {
      await txn.delete('personas', where: 'id = ?', whereArgs: [id]);
      await _recordTombstone(txn, SyncEntityType.persona, id, at: now);
    });
    for (final row in channelRows) {
      await _secretStore.delete(_imChannelSecretKey(row['id'] as String));
    }
    onChatUnreadChanged?.call(id);
    _notifyMutated();
  }

  // ---------------------------------------------------------------------------
  // External IM Channels (secrets isolated in platform SecretStore)
  // ---------------------------------------------------------------------------
  Future<List<ImChannelBinding>> getImChannels() async {
    final db = await _db;
    final rows = await db.query('im_channels', orderBy: 'created_at ASC');
    if (rows.isEmpty) return <ImChannelBinding>[];
    final secrets = await Future.wait(
      rows.map((row) => _secretStore.read(_imChannelSecretKey(row['id'] as String))),
    );
    return [
      for (var i = 0; i < rows.length; i++)
        ImChannelBinding.fromDbMap(rows[i], secret: secrets[i] ?? ''),
    ];
  }

  Future<List<ImChannelBinding>> getImChannelsForPersona(
    String personaId,
  ) async {
    final db = await _db;
    final rows = await db.query(
      'im_channels',
      where: 'persona_id = ?',
      whereArgs: [personaId],
      orderBy: 'created_at ASC',
    );
    if (rows.isEmpty) return <ImChannelBinding>[];
    final secrets = await Future.wait(
      rows.map((row) => _secretStore.read(_imChannelSecretKey(row['id'] as String))),
    );
    return [
      for (var i = 0; i < rows.length; i++)
        ImChannelBinding.fromDbMap(rows[i], secret: secrets[i] ?? ''),
    ];
  }

  Future<void> upsertImChannel(ImChannelBinding binding) async {
    final db = await _db;
    final secretKey = _imChannelSecretKey(binding.id);
    if (binding.secret.trim().isEmpty) {
      await _secretStore.delete(secretKey);
    } else {
      await _secretStore.write(secretKey, binding.secret.trim());
    }
    final map = binding.toDbMap();
    final updated = await db.update(
      'im_channels',
      map,
      where: 'id = ?',
      whereArgs: [binding.id],
    );
    if (updated == 0) {
      await db.insert('im_channels', map);
    }
  }

  Future<void> deleteImChannel(String id) async {
    final db = await _db;
    await db.delete('im_channels', where: 'id = ?', whereArgs: [id]);
    await _secretStore.delete(_imChannelSecretKey(id));
  }

  // ---------------------------------------------------------------------------
  // Messages
  // ---------------------------------------------------------------------------
  Future<List<HistoryHit>> searchHistory(HistoryQuery query, {Set<String> excludePersonaIds = const {}}) async {
    if (query.limit <= 0) return const [];
    if (excludePersonaIds.contains(query.personaId)) return const [];
    // Apply exclusions BEFORE pagination so archived threads cannot crowd all
    // visible matches off page one. Older SQLite builds cap bound variables.
    if (excludePersonaIds.length > 400 && query.personaId == null) {
      final result = <HistoryHit>[];
      var skip = query.offset;
      for (var offset=0; ; offset+=128) {
        final page = await searchHistory(HistoryQuery(kind: query.kind, keyword: query.keyword,
          startDay: query.startDay, endDay: query.endDay, limit: 128, offset: offset));
        for (final hit in page) {
          if (excludePersonaIds.contains(hit.personaId)) continue;
          if (skip > 0) { skip--; continue; }
          result.add(hit);
          if (result.length == query.limit) return result;
        }
        if (page.length < 128) return result;
      }
    }
    final memories = query.kind == HistoryKind.memories;
    final conditions = <String>[];
    final args = <Object>[];
    if (excludePersonaIds.isNotEmpty && query.personaId == null) {
      conditions.add('persona_id NOT IN (${List.filled(excludePersonaIds.length, '?').join(',')})');
      args.addAll(excludePersonaIds);
    }
    if (memories) {
      conditions.add('(conflict_with_id IS NULL OR archived_at IS NOT NULL)');
    } else {
      conditions.add('is_error = 0');
      const hasImages = "image_paths NOT IN ('', '[]')";
      conditions.add(query.kind == HistoryKind.images
          ? hasImages
          : "(trim(content) <> '' OR $hasImages)");
    }
    if (query.personaId case final id?) {
      conditions.add('persona_id = ?');
      args.add(id);
    }
    if (query.startDay case final start?) {
      conditions.add('created_at >= ?');
      args.add(DateTime(start.year, start.month, start.day).millisecondsSinceEpoch);
    }
    if (query.endDay case final end?) {
      conditions.add('created_at < ?');
      args.add(DateTime(end.year, end.month, end.day + 1).millisecondsSinceEpoch);
    }
    final keyword = query.keyword.trim();
    if (keyword.isNotEmpty) {
      // Literal substring search, including SQL wildcard characters and CJK.
      conditions.add('instr(lower(content), lower(?)) > 0');
      args.add(keyword);
    }
    final db = await _db;
    final rows = await db.query(
      memories ? 'memories' : 'messages',
      columns: [
        'id', 'persona_id', 'content', 'created_at',
        if (!memories) 'image_paths',
      ],
      where: conditions.isEmpty ? null : conditions.join(' AND '),
      whereArgs: args,
      orderBy: 'created_at DESC, rowid DESC',
      limit: query.limit,
      offset: query.offset,
    );
    return rows.map((row) => HistoryHit(
      kind: query.kind,
      id: row['id'] as String,
      personaId: row['persona_id'] as String,
      content: row['content'] as String,
      createdAt: DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
      imagePath: ChatMessage.decodeImagePaths(row['image_paths']).firstOrNull,
    )).toList();
  }

  /// The default view is intentionally bounded. Full export/branch reads use
  /// explicitly named methods, never this convenience method.
  Future<List<ChatMessage>> getMessages(String personaId) =>
      getMessagePage(personaId);

  /// Reads newest-first in bounded pages, returning complete logical turns in
  /// the same chronological order as [getMessages]. Invalid bubbles don't
  /// split a turn. A transaction gives all pages the same history snapshot.
  Future<List<ChatMessage>> getRecentMessageTurns(
    String personaId, {
    required int turnLimit,
    int pageSize = 128,
    bool forModel = false,
    QqGroupMember? qqMember,
  }) async {
    if (turnLimit <= 0) return const [];
    if (pageSize <= 0) throw ArgumentError.value(pageSize, 'pageSize');
    final db = await _db;
    return db.transaction((txn) async {
      final newestFirst = <ChatMessage>[];
      MessageRole? previousRole;
      var turns = 0;
      _HistoryKey? cursor;
      while (true) {
        final rows = await _page(txn, personaId, limit: pageSize,
            asc: false, start: cursor,
            filter: forModel ? '${DatabaseHelper.modelEligibleSql} AND ${_qqFilter(qqMember)}' : '1',
            args: forModel ? [?qqMember?.key] : const []);
        for (final row in rows) {
          final message = ChatMessage.fromDbMap(row);
          if (forModel ? !message.isModelContextAllowed : !message.isValidHistoryMessage) continue;
          if (message.role != previousRole) {
            if (turns == turnLimit) return newestFirst.reversed.toList();
            turns++;
            previousRole = message.role;
          }
          newestFirst.add(message);
        }
        if (rows.length < pageSize) return newestFirst.reversed.toList();
        cursor = _key(rows.last);
      }
    });
  }

  Future<List<ChatMessage>> getAllMessages() async {
    final db = await _db;
    final rows = await db.query(
      'messages',
      orderBy: 'created_at ASC, rowid ASC',
    );
    return rows.map(ChatMessage.fromDbMap).toList();
  }

  // Aggregate each table separately so messages and memories never multiply.
  Future<List<QqMemberStats>> qqMemberDirectory(String personaId) async {
    final rows = await (await _db).rawQuery('''
      SELECT qq_member, SUM(msg) AS msgs, SUM(mem) AS mems, MAX(last_at) AS latest
      FROM (
        SELECT qq_member, COUNT(*) AS msg, 0 AS mem, MAX(created_at) AS last_at
        FROM messages WHERE persona_id=? AND qq_member IS NOT NULL GROUP BY qq_member
        UNION ALL
        SELECT qq_member, 0, COUNT(*), NULL
        FROM memories WHERE persona_id=? AND qq_member IS NOT NULL GROUP BY qq_member
      ) GROUP BY qq_member ORDER BY latest DESC, qq_member
    ''', [personaId, personaId]);
    return rows.map((r) => (
      member: QqMemberKey.decode(r['qq_member'])!,
      messages: r['msgs'] as int,
      memories: r['mems'] as int,
      lastInteraction: r['latest'] == null ? null
          : DateTime.fromMillisecondsSinceEpoch(r['latest'] as int),
    )).toList(growable: false);
  }

  Future<Set<QqGroupMember>> recentQqMembers(String personaId, int limit) async {
    final rows = await (await _db).query('messages', columns: ['qq_member'],
        where: "persona_id=? AND role='user' AND ${DatabaseHelper.modelEligibleSql}",
        whereArgs: [personaId], orderBy: 'created_at DESC, rowid DESC', limit: limit);
    return rows.map((r) => QqMemberKey.decode(r['qq_member'])).whereType<QqGroupMember>().toSet();
  }

  Future<Map<QqGroupMember, int>> pendingQqTurns(String personaId, {
    QqGroupMember? member, int minimum = 1,
  }) async {
    final rows = await (await _db).rawQuery(
      'SELECT qq_member, MAX(rowid) AS end_id FROM messages '
      'WHERE persona_id=? AND qq_turn_pending=1 AND qq_member IS NOT NULL '
      '${member == null ? '' : 'AND qq_member=? '}'
      'GROUP BY qq_member HAVING COUNT(*) >= ?', [personaId, ?member?.key, minimum],
    );
    return {for (final row in rows) QqMemberKey.decode(row['qq_member'])!: row['end_id'] as int};
  }

  Future<void> finishQqTurns(String personaId, QqGroupMember member, int through) async {
    await (await _db).update('messages', {'qq_turn_pending': 0},
        where: 'persona_id=? AND qq_member=? AND qq_turn_pending=1 AND rowid<=?',
        whereArgs: [personaId, member.key, through]);
  }

  /// Lightweight indexed query returning only the fields needed to evaluate
  /// proactive check-in eligibility without loading full chat history.
  Future<({
    bool hasUserMessage,
    DateTime? lastValidMessageAt,
    bool lastValidMessageIsProactive,
  })> getProactiveMessageStats(String personaId) async {
    final db = await _db;
    final latestRows = await db.rawQuery(
      '''
      SELECT created_at, source
      FROM messages
      WHERE persona_id = ?
        AND is_error = 0
        AND (TRIM(content) != '' OR TRIM(image_paths) != '')
      ORDER BY created_at DESC, rowid DESC
      LIMIT 1
      ''',
      [personaId],
    );
    if (latestRows.isEmpty) {
      return (
        hasUserMessage: false,
        lastValidMessageAt: null,
        lastValidMessageIsProactive: false,
      );
    }

    final userRows = await db.rawQuery(
      '''
      SELECT 1
      FROM messages
      WHERE persona_id = ?
        AND role = 'user'
        AND is_error = 0
        AND (TRIM(content) != '' OR TRIM(image_paths) != '')
      LIMIT 1
      ''',
      [personaId],
    );

    final latest = latestRows.first;
    final createdAtMs = (latest['created_at'] as num?)?.toInt();
    final source = latest['source'] as String?;
    return (
      hasUserMessage: userRows.isNotEmpty,
      lastValidMessageAt: createdAtMs != null
          ? DateTime.fromMillisecondsSinceEpoch(createdAtMs)
          : null,
      lastValidMessageIsProactive: source == ChatMessage.proactiveSource ||
          source == ChatMessage.localCareSource,
    );
  }

  Future<ChatMessage?> getChatMessage(String personaId, String id) async {
    final db = await _db;
    final rows = await db.query('messages', where: 'persona_id = ? AND id = ?',
        whereArgs: [personaId, id], limit: 1);
    return rows.isEmpty ? null : ChatMessage.fromDbMap(rows.single);
  }

  Future<DateTime?> inferredModelContextBarrier(String personaId) async {
    final db = await _db;
    final rows = await db.rawQuery(
      "SELECT CASE WHEN updated_at > 0 THEN updated_at ELSE created_at END AS latest "
      "FROM messages WHERE persona_id = ? AND context_excluded = 1 "
      "AND alternative_to_id IS NULL AND COALESCE(TRIM(source), '') != 'local_care' "
      "ORDER BY CASE WHEN updated_at > 0 THEN updated_at ELSE created_at END DESC LIMIT 1",
      [personaId],
    );
    if (rows.isEmpty) return null;
    final ms = rows.single['latest'] as int?;
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> _invalidateDerivedContext(
    DatabaseExecutor db, String personaId, DateTime at,
  ) async {
    final millis = at.millisecondsSinceEpoch;
    await db.rawUpdate(
      'UPDATE personas SET model_context_barrier = MAX(COALESCE(model_context_barrier, 0), ?), '
      'updated_at = MAX(updated_at + 1, ?) WHERE id = ?',
      [millis, millis, personaId],
    );
  }

  Future<ChatMessage?> updateChatMessageManagement(
    String personaId, String id, {
    String? content, bool? favorite, bool? pinned, bool? excludedFromContext,
  }) async {
    final db = await _db;
    final next = await db.transaction((txn) async {
      final rows = await txn.query('messages', where: 'persona_id = ? AND id = ?',
          whereArgs: [personaId, id], limit: 1);
      if (rows.isEmpty) return null;
      final original = ChatMessage.fromDbMap(rows.single);
      final now = DateTime.now();
      final updatedAt = now.isAfter(original.effectiveUpdatedAt)
          ? now : original.effectiveUpdatedAt.add(const Duration(milliseconds: 1));
      final proposed = original.copyWith(
        content: content, favorite: favorite, pinned: pinned,
        excludedFromContext: excludedFromContext, updatedAt: updatedAt,
        hasManagementMetadata: true,
      );
      if (!proposed.hasRenderableBody) return null;
      await txn.update('messages', proposed.toDbMap(), where: 'persona_id = ? AND id = ?',
          whereArgs: [personaId, id]);
      if (proposed.content != original.content ||
          (proposed.excludedFromContext && !original.excludedFromContext)) {
        await _invalidateDerivedContext(txn, personaId, updatedAt);
      }
      return proposed;
    });
    if (next != null) _notifyMutated();
    return next;
  }

  Future<List<ChatMessage>> deleteSelectedChatMessages(
    String personaId, Set<String> ids,
  ) async {
    if (ids.isEmpty) return const [];
    final db = await _db;
    final at = DateTime.now();
    final removed = await db.transaction((txn) async {
      final result = <ChatMessage>[];
      final ordered = ids.toList();
      for (var start = 0; start < ordered.length; start += 250) {
        final page = ordered.skip(start).take(250).toList();
        final where = 'persona_id = ? AND id IN (${List.filled(page.length, '?').join(',')})';
        final args = [personaId, ...page];
        final rows = await txn.query('messages', where: where, whereArgs: args);
        if (rows.isEmpty) continue;
        await txn.delete('messages', where: where, whereArgs: args);
        for (final row in rows) {
          final message = ChatMessage.fromDbMap(row);
          result.add(message);
          await _recordTombstone(txn, SyncEntityType.message, message.id, at: at);
        }
      }
      if (result.isNotEmpty) await _invalidateDerivedContext(txn, personaId, at);
      return result;
    });
    if (removed.isNotEmpty) {
      onChatUnreadChanged?.call(personaId);
      _notifyMutated();
    }
    return removed;
  }

  Future<void> createChatBranch(Persona branch, List<ChatMessage> messages) async {
    final db = await _db;
    await db.transaction((txn) async {
      await txn.insert('personas', branch.toDbMap());
      final batch = txn.batch();
      for (final message in messages) {
        if (message.personaId != branch.id) throw ArgumentError('Mismatched branch history');
        batch.insert('messages', message.toDbMap());
      }
      await batch.commit(noResult: true);
    });
    _notifyMutated();
  }

  /// Consume a local draft in the same transaction as its committed user turn.
  Future<void> insertMessageFromDraft(ChatMessage message) async {
    if (message.role != MessageRole.user) throw ArgumentError('Expected a user turn');
    await drafts.settled;
    final db = await _db;
    await db.transaction((tx) async {
      await tx.insert('messages', message.toDbMap());
      await tx.delete('chat_drafts', where: 'persona_id=?', whereArgs: [message.personaId]);
      await _clearTombstone(tx, SyncEntityType.message, message.id);
    });
    drafts.forget(message.personaId);
    _notifyMutated();
  }

  Future<void> insertMessage(ChatMessage message, {
    bool trackUnread = true, bool completedQqTurn = false,
  }) async {
    final db = await _db;
    final unreadChanged = await db.transaction((txn) async {
      final prior = await txn.query('messages', columns: ['persona_id'],
          where: 'id=?', whereArgs: [message.id], limit: 1);
      if (prior.isEmpty) {
        await txn.insert('messages', {
          ...message.toDbMap(),
          if (completedQqTurn && message.qqMember != null) 'qq_turn_pending': 1,
        });
        if (trackUnread && message.isValidHistoryMessage &&
            message.alternativeToId == null &&
            (message.role == MessageRole.assistant || message.isFromExternalIm)) {
          await _recordIncomingChat(txn, message.id);
        }
      } else {
        // Existing ids are revisions, not new deliveries. UPDATE preserves
        // unread eligibility and same-time order, unlike INSERT OR REPLACE.
        await txn.update('messages', message.toDbMap(), where: 'id=?', whereArgs: [message.id]);
      }
      await _clearTombstone(txn, SyncEntityType.message, message.id);
      if (prior.isNotEmpty) return prior.single['persona_id'] as String;
      return trackUnread && message.isValidHistoryMessage && message.alternativeToId == null &&
          (message.role == MessageRole.assistant || message.isFromExternalIm) ? message.personaId : null;
    });
    if (unreadChanged != null) onChatUnreadChanged?.call(unreadChanged);
    _notifyMutated();
  }

  Future<void> updateMessageContent(String id, String content) async {
    final db = await _db;
    final owner = await db.transaction((txn) async {
      final pending = await txn.query('chat_unread_messages', columns: ['persona_id'],
          where: 'message_id=?', whereArgs: [id], limit: 1);
      await txn.update(
        'messages',
        {
          'content': content,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      return pending.firstOrNull?['persona_id'] as String?;
    });
    if (owner != null) onChatUnreadChanged?.call(owner);
    _notifyMutated();
  }

  Future<void> deleteMessage(String id) async {
    final db = await _db;
    final now = DateTime.now();
    final owner = await db.transaction((txn) async {
      final pending = await txn.query('chat_unread_messages', columns: ['persona_id'],
          where: 'message_id=?', whereArgs: [id], limit: 1);
      await txn.delete('messages', where: 'id = ?', whereArgs: [id]);
      await _recordTombstone(txn, SyncEntityType.message, id, at: now);
      return pending.firstOrNull?['persona_id'] as String?;
    });
    if (owner != null) onChatUnreadChanged?.call(owner);
    _notifyMutated();
  }

  Future<void> deleteMessageGroup(String personaId, String groupId) async {
    final db = await _db;
    final now = DateTime.now();
    await db.transaction((txn) async {
      final rows = await txn.query(
        'messages',
        columns: ['id'],
        where: 'persona_id = ? AND group_id = ?',
        whereArgs: [personaId, groupId],
      );
      await txn.delete(
        'messages',
        where: 'persona_id = ? AND group_id = ?',
        whereArgs: [personaId, groupId],
      );
      if (rows.isNotEmpty) {
        final ts = now.millisecondsSinceEpoch;
        final batch = txn.batch();
        for (final row in rows) {
          batch.insert(
            'sync_tombstones',
            {
              'entity_type': SyncEntityType.message,
              'entity_id': row['id'] as String,
              'deleted_at': ts,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
      }
    });
    onChatUnreadChanged?.call(personaId);
    _notifyMutated();
  }

  Future<void> clearMessages(String personaId) async {
    final db = await _db;
    final now = DateTime.now();
    await db.transaction((txn) async {
      final rows = await txn.query(
        'messages',
        columns: ['id'],
        where: 'persona_id = ?',
        whereArgs: [personaId],
      );
      await txn.delete(
        'messages',
        where: 'persona_id = ?',
        whereArgs: [personaId],
      );
      if (rows.isNotEmpty) {
        final ts = now.millisecondsSinceEpoch;
        final batch = txn.batch();
        for (final row in rows) {
          batch.insert(
            'sync_tombstones',
            {
              'entity_type': SyncEntityType.message,
              'entity_id': row['id'] as String,
              'deleted_at': ts,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
      }
    });
    onChatUnreadChanged?.call(personaId);
    _notifyMutated();
  }

  // ---------------------------------------------------------------------------
  // Memories
  // ---------------------------------------------------------------------------
  Future<List<MemoryItem>> getMemories(String personaId) async {
    final db = await _db;
    final rows = await db.query(
      'memories',
      where: 'persona_id = ?',
      whereArgs: [personaId],
      orderBy: 'created_at DESC, rowid DESC',
    );
    return rows.map(MemoryItem.fromDbMap).toList();
  }

  Future<List<MemoryItem>> getModelMemories(
    String personaId, {required bool contextInvalidated, QqGroupMember? qqMember}
  ) async {
    final db = await _db;
    final rows = await db.rawQuery(
      'SELECT m.* FROM memories m '
      'LEFT JOIN messages source ON source.id = m.source_message_id '
      'AND source.persona_id = m.persona_id '
      'WHERE m.persona_id = ? AND m.qq_legacy_unsafe=0 AND COALESCE(source.context_excluded, 0) = 0 '
      "AND NOT (source.qq_member IS NULL AND COALESCE(TRIM(source.source), '') IN ('qq_official','onebot_v11')) "
      'AND m.${_qqFilter(qqMember)} AND (source.id IS NULL OR source.qq_member IS m.qq_member) '
      'AND (? = 0 OR (m.source_message_id IS NULL AND m.importance IS NOT NULL) '
      'OR (source.id IS NOT NULL AND (m.source_text IS NULL '
      'OR (m.source_text = ? AND TRIM(source.image_paths) != ?) '
      'OR (m.source_text != ? AND instr(source.content, m.source_text) > 0)))) '
      'ORDER BY m.created_at DESC, m.rowid DESC',
      [personaId, ?qqMember?.key, contextInvalidated ? 1 : 0, '', '', ''],
    );
    return rows.map(MemoryItem.fromDbMap).toList();
  }

  Future<List<MemoryItem>> getAllMemories() async {
    final db = await _db;
    final rows = await db.query(
      'memories',
      orderBy: 'created_at DESC, rowid DESC',
    );
    return rows.map(MemoryItem.fromDbMap).toList();
  }

  Future<void> upsertMemory(MemoryItem memory) async {
    final db = await _db;
    await db.transaction((tx) async {
      final effective = memory.updatedAt == null
          ? memory.copyWith(updatedAt: DateTime.now()) : memory;
      final previous = await tx.query('memories', columns: ['id'],
          where: 'id=? AND persona_id=? AND qq_legacy_unsafe=1',
          whereArgs: [memory.id, memory.personaId], limit: 1);
      final map = effective.copyWith(qqLegacyUnsafe: previous.isNotEmpty).toDbMap();
      final updated = await tx.update('memories', map, where: 'id = ?', whereArgs: [memory.id]);
      if (updated == 0) await tx.insert('memories', map);
      await _clearTombstone(tx, SyncEntityType.memory, memory.id);
    });
    _notifyMutated();
  }

  Future<MemoryItem?> _memoryById(DatabaseExecutor db, String id) async {
    final rows = await db.query(
      'memories', where: 'id = ?', whereArgs: [id], limit: 1,
    );
    return rows.isEmpty ? null : MemoryItem.fromDbMap(rows.single);
  }

  Future<ChatMessage?> getMemoryOriginal(MemoryItem memory) async {
    return _memoryOriginal(await _db, memory);
  }

  Future<ChatMessage?> _memoryOriginal(DatabaseExecutor db, MemoryItem memory) async {
    final source = memory.source;
    if (source == null) return null;
    final rows = await db.query(
      'messages', where: 'id = ? AND persona_id = ?',
      whereArgs: [source.messageId, memory.personaId], limit: 1,
    );
    if (rows.isEmpty) return null;
    final message = ChatMessage.fromDbMap(rows.single);
    if (message.role != source.role || message.isError || message.qqMember != memory.qqMember ||
        message.createdAt.millisecondsSinceEpoch != source.createdAt.millisecondsSinceEpoch ||
        (source.text.isEmpty ? !message.hasImages : !message.content.contains(source.text))) {
      return null;
    }
    return message;
  }

  static DateTime _nextMemoryEdit(DateTime at, MemoryItem previous) =>
      at.isAfter(previous.effectiveUpdatedAt)
          ? at : previous.effectiveUpdatedAt.add(const Duration(milliseconds: 1));

  // Saves a user edit without rolling back sync or last-use metadata if the UI
  // held an older copy. A deleted item is not implicitly recreated.
  Future<bool> editMemory(MemoryItem expected, MemoryItem revised) async {
    final db = await _db;
    final changed = await db.transaction((txn) async {
      final current = await _memoryById(txn, expected.id);
      if (current == null || current.personaId != expected.personaId ||
          !current.effectiveUpdatedAt.isAtSameMomentAs(expected.effectiveUpdatedAt)) {
        return false;
      }
      // Pending/archived state cannot be cleared by a generic edit.
      final next = current.copyWith(
        content: revised.content,
        contentEdited: current.contentEdited || current.content != revised.content,
        category: revised.category,
        importance: revised.importance,
        pinned: revised.pinned,
        enabled: revised.enabled,
        expiresAt: revised.expiresAt,
        clearExpiry: revised.expiresAt == null,
        updatedAt: _nextMemoryEdit(DateTime.now(), current),
        hasMetadata: true,
      );
      await txn.update('memories', next.toDbMap(), where: 'id = ?', whereArgs: [next.id]);
      return true;
    });
    if (changed) _notifyMutated();
    return changed;
  }

  /// Follow replacements if the referenced fact was changed while the
  /// extractor or a review dialog was in flight. Maintain persona boundaries.
  static MemoryItem? _latestMemoryReplacement(
    String? id, List<MemoryItem> known, DateTime at,
  ) {
    if (id == null) return null;
    final visited = <String>{};
    var lookup = id;
    MemoryItem? current;
    while (visited.add(lookup)) {
      current = known.where((m) => m.id == lookup).firstOrNull;
      if (current != null && !current.isArchivedAt(at)) return current;
      final successors = known.where((m) =>
        m.resolvedFromId == lookup && !m.isPendingConflict && !visited.contains(m.id),
      ).toList()..sort((a, b) {
        final date = b.effectiveUpdatedAt.compareTo(a.effectiveUpdatedAt);
        return date == 0 ? a.id.compareTo(b.id) : date;
      });
      final successor = successors.firstOrNull;
      if (successor == null) break;
      lookup = successor.id;
    }
    return current;
  }

  /// Persists model proposals without ever mutating the referenced old fact.
  /// Re-check citations, deduplication and conflict status inside a transaction
  /// because background extraction can race with edits, imports and deletion.
  Future<int> insertExtractedMemories(
    String personaId, List<MemoryItem> items,
  ) async {
    if (items.isEmpty) return 0;
    final db = await _db;
    final at = DateTime.now();
    final added = await db.transaction((txn) async {
      final byMember = <QqGroupMember?, List<MemoryItem>>{};
      var count = 0;
      for (var item in items) {
        if (item.personaId != personaId ||
            (await _memoryOriginal(txn, item))?.isModelContextAllowed != true) {
          continue;
        }
        final known = byMember[item.qqMember] ??= (await txn.query(
          'memories', where: 'persona_id = ? AND qq_legacy_unsafe=0 AND ${_qqFilter(item.qqMember)}',
          whereArgs: [personaId, ?item.qqMember?.key],
        )).map(MemoryItem.fromDbMap).toList();
        if (LlmResponseUtils.isDuplicateMemory(item.content, item.source, known, at)) {
          continue;
        }
        final clash = MemoryRetrieval.findPreferenceConflict(item, known, at);
        final target = _latestMemoryReplacement(
          item.conflictWithId ?? clash?.id, known, at,
        );
        if (target != null) {
          final oldDate = target.source?.createdAt;
          if (oldDate != null && item.source!.createdAt.isBefore(oldDate)) continue;
          item = item.copyWith(conflictWithId: target.id);
        }
        // A disappeared target still requires explicit confirmation rather
        // than silently turning a formerly pending candidate into live data.
        await txn.insert('memories', item.copyWith(updatedAt: at).toDbMap());
        known.add(item);
        count++;
      }
      return count;
    });
    if (added > 0) _notifyMutated();
    return added;
  }

  /// Compare both records shown in the review dialog, then adopt/archive in
  /// one transaction. Rejection leaves the existing active memory untouched.
  Future<bool> resolveMemoryConflict(
    MemoryItem proposed, MemoryItem? reviewedOld, {required bool accept}
  ) async {
    final db = await _db;
    final now = DateTime.now();
    var retargeted = false;
    final changed = await db.transaction((txn) async {
      final pending = await _memoryById(txn, proposed.id);
      if (pending == null || !pending.isPendingConflict || pending.qqLegacyUnsafe ||
          pending.personaId != proposed.personaId ||
          pending.conflictWithId != proposed.conflictWithId ||
          !pending.effectiveUpdatedAt.isAtSameMomentAs(proposed.effectiveUpdatedAt)) {
        return false;
      }
      final old = await _memoryById(txn, pending.conflictWithId!);
      if (old != null && (old.personaId != pending.personaId || old.qqMember != pending.qqMember)) return false;
      if (accept && (old == null || old.isArchivedAt(now))) {
        final known = (await txn.query(
          'memories', where: 'persona_id = ? AND ${_qqFilter(pending.qqMember)}',
          whereArgs: [pending.personaId, ?pending.qqMember?.key],
        )).map(MemoryItem.fromDbMap).toList();
        final current = _latestMemoryReplacement(pending.conflictWithId, known, now);
        if (current != null && current.id != pending.conflictWithId && current.id != pending.id) {
          await txn.update('memories', pending.copyWith(
            conflictWithId: current.id,
            updatedAt: _nextMemoryEdit(now, pending),
          ).toDbMap(), where: 'id = ?', whereArgs: [pending.id]);
          retargeted = true;
          return false;
        }
      }
      if (accept && (old?.id != reviewedOld?.id ||
          old?.effectiveUpdatedAt != reviewedOld?.effectiveUpdatedAt)) {
        return false;
      }
      if (accept && (old?.isPendingConflict == true || pending.isExpiredAt(now))) {
        return false;
      }
      if (accept && old != null && old.archivedAt == null) {
        await txn.update(
          'memories',
          old.copyWith(archivedAt: now,
              updatedAt: _nextMemoryEdit(now, old), hasMetadata: true).toDbMap(),
          where: 'id = ?', whereArgs: [old.id],
        );
      }
      final revised = pending.copyWith(
        enabled: accept,
        archivedAt: accept ? null : now,
        clearConflict: accept,
        resolvedFromId: accept ? pending.conflictWithId : null,
        pinned: accept ? (old?.pinned ?? false) || pending.pinned : false,
        updatedAt: _nextMemoryEdit(now, pending),
        hasMetadata: true,
      );
      await txn.update('memories', revised.toDbMap(),
          where: 'id = ?', whereArgs: [revised.id]);
      if (accept) {
        final siblings = await txn.query(
          'memories', where: 'persona_id = ? AND conflict_with_id = ? '
              'AND archived_at IS NULL AND id != ? AND ${_qqFilter(pending.qqMember)}',
          whereArgs: [pending.personaId, pending.conflictWithId, pending.id, ?pending.qqMember?.key],
        );
        for (final row in siblings) {
          final sibling = MemoryItem.fromDbMap(row);
          await txn.update('memories', sibling.copyWith(
            conflictWithId: revised.id,
            updatedAt: _nextMemoryEdit(now, sibling),
          ).toDbMap(), where: 'id = ?', whereArgs: [sibling.id]);
        }
      }
      return true;
    });
    if (changed || retargeted) _notifyMutated();
    return changed;
  }

  Future<void> recordMemoryUse(
    String personaId, List<String> ids, DateTime at,
  ) async {
    if (ids.isEmpty) return;
    final db = await _db;
    final ms = at.millisecondsSinceEpoch;
    final count = await db.rawUpdate(
      'UPDATE memories SET last_used_at = ? WHERE persona_id = ? '
      'AND id IN (${List.filled(ids.length, '?').join(',')}) '
      'AND COALESCE(last_used_at, 0) < ?',
      [ms, personaId, ...ids, ms],
    );
    if (count > 0) _notifyMutated();
  }

  Future<bool> clearQqMemberMemories(
    String personaId, QqGroupMember member, Set<String> expectedIds,
  ) async {
    if (expectedIds.isEmpty) return false;
    const where = 'persona_id=? AND qq_member=?';
    final args = [personaId, member.key];
    final changed = await (await _db).transaction((txn) async {
      final rows = await txn.query('memories', columns: ['id'], where: where, whereArgs: args);
      if (rows.length != expectedIds.length || rows.any((r) => !expectedIds.contains(r['id']))) {
        return false;
      }
      await txn.delete('memories', where: where, whereArgs: args);
      final now = DateTime.now();
      for (final id in expectedIds) {
        await _recordTombstone(txn, SyncEntityType.memory, id, at: now);
      }
      // Old outstanding turns must not immediately trigger re-extraction.
      await txn.update('messages', {'qq_turn_pending': 0},
          where: '$where AND qq_turn_pending=1', whereArgs: args);
      return true;
    });
    if (changed) _notifyMutated();
    return changed;
  }

  Future<void> deleteMemory(String id) async {
    final db = await _db;
    final now = DateTime.now();
    await db.transaction((txn) async {
      await txn.delete('memories', where: 'id = ?', whereArgs: [id]);
      await _recordTombstone(txn, SyncEntityType.memory, id, at: now);
    });
    _notifyMutated();
  }

  // ---------------------------------------------------------------------------
  // Context Summaries (segmented rolling compression chunks)
  // ---------------------------------------------------------------------------
  Future<List<ContextSummaryChunk>> getContextSummaries(
    String personaId,
  ) async {
    final db = await _db;
    final rows = await db.query(
      'context_summaries',
      where: 'persona_id = ?',
      whereArgs: [personaId],
      orderBy: 'to_created_at ASC, created_at ASC, rowid ASC',
    );
    return rows.map(ContextSummaryChunk.fromDbMap).toList();
  }

  Future<List<ContextSummaryChunk>> getAllContextSummaries() async {
    final db = await _db;
    final rows = await db.query(
      'context_summaries',
      orderBy: 'to_created_at ASC, created_at ASC, rowid ASC',
    );
    return rows.map(ContextSummaryChunk.fromDbMap).toList();
  }

  Future<void> upsertContextSummary(ContextSummaryChunk chunk) async {
    final db = await _db;
    final effective = chunk.updatedAt == null
        ? chunk.copyWith(updatedAt: DateTime.now())
        : chunk;
    final map = effective.toDbMap();
    final updated = await db.update(
      'context_summaries',
      map,
      where: 'id = ?',
      whereArgs: [chunk.id],
    );
    if (updated == 0) {
      await db.insert('context_summaries', map);
    }
    await _clearTombstone(db, SyncEntityType.contextSummary, chunk.id);
    _notifyMutated();
  }

  Future<void> deleteContextSummary(String id) async {
    final db = await _db;
    final now = DateTime.now();
    await db.transaction((txn) async {
      await txn.delete('context_summaries', where: 'id = ?', whereArgs: [id]);
      await _recordTombstone(txn, SyncEntityType.contextSummary, id, at: now);
    });
    _notifyMutated();
  }

  Future<void> clearContextSummaries(String personaId) async {
    final db = await _db;
    final now = DateTime.now();
    await db.transaction((txn) async {
      final rows = await txn.query(
        'context_summaries',
        columns: ['id'],
        where: 'persona_id = ?',
        whereArgs: [personaId],
      );
      await txn.delete(
        'context_summaries',
        where: 'persona_id = ?',
        whereArgs: [personaId],
      );
      if (rows.isNotEmpty) {
        final ts = now.millisecondsSinceEpoch;
        final batch = txn.batch();
        for (final row in rows) {
          batch.insert(
            'sync_tombstones',
            {
              'entity_type': SyncEntityType.contextSummary,
              'entity_id': row['id'] as String,
              'deleted_at': ts,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
      }
    });
    _notifyMutated();
  }

  /// Atomically replaces older summary chunks with a merged archive chunk.
  Future<void> replaceContextSummaries({
    required List<String> deleteIds,
    required ContextSummaryChunk mergedChunk,
  }) async {
    final db = await _db;
    final now = DateTime.now();
    await db.transaction((txn) async {
      for (final id in deleteIds) {
        await txn.delete(
          'context_summaries',
          where: 'id = ?',
          whereArgs: [id],
        );
        await _recordTombstone(txn, SyncEntityType.contextSummary, id, at: now);
      }
      await txn.insert(
        'context_summaries',
        mergedChunk.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _clearTombstone(txn, SyncEntityType.contextSummary, mergedChunk.id);
    });
    _notifyMutated();
  }

  // ---------------------------------------------------------------------------
  // Cloud Sync Tombstones & Atomic Snapshot Application
  // ---------------------------------------------------------------------------
  void _preserveLegacyQqGuard(Map<String, dynamic> map, Persona persona, Map<String, int?> guards) {
    if (!guards.containsKey(persona.id)) return;
    map['qq_legacy_guarded'] = 1;
    final last = guards[persona.id];
    if (last != null && last > (persona.modelContextBarrier?.millisecondsSinceEpoch ?? 0)) {
      map['model_context_barrier'] = last;
    }
  }
  Future<List<SyncTombstone>> getTombstones() async {
    final db = await _db;
    final rows = await db.query('sync_tombstones', orderBy: 'deleted_at DESC');
    return rows.map(SyncTombstone.fromDbMap).toList(growable: false);
  }

  Future<int> pruneTombstonesOlderThan(DateTime cutoff) async {
    final db = await _db;
    return db.delete(
      'sync_tombstones',
      where: 'deleted_at < ?',
      whereArgs: [cutoff.millisecondsSinceEpoch],
    );
  }

  Future<CloudSyncSnapshotPayload> exportSyncSnapshot({
    required String deviceId,
    DateTime? now,
  }) async {
    final db = await _db;
    return db.transaction((txn) => _readSnapshot(txn,deviceId,now ?? DateTime.now()), exclusive:false);
  }

  Future<CloudSyncSnapshotPayload> _readSnapshot(DatabaseExecutor db,String deviceId, DateTime now) async {
    return CloudSyncSnapshotPayload(deviceId:deviceId,exportedAt:now,
      personas:(await db.query('personas',orderBy:'updated_at DESC')).map(Persona.fromDbMap).toList(),
      messages:(await db.query('messages',orderBy:'created_at ASC, rowid ASC')).map(ChatMessage.fromDbMap).toList(),
      memories:(await db.query('memories',orderBy:'created_at DESC, rowid DESC')).map(MemoryItem.fromDbMap).toList(),
      contextSummaries:(await db.query('context_summaries',orderBy:'to_created_at ASC, created_at ASC, rowid ASC')).map(ContextSummaryChunk.fromDbMap).toList(),
      tombstones:(await db.query('sync_tombstones')).map(SyncTombstone.fromDbMap).toList());
  }

  /// Applies a merged cloud snapshot atomically without touching `api_providers`
  /// or cascading-deleting `im_channels` on surviving personas.
  Future<void> applySyncSnapshot(CloudSyncSnapshotPayload payload, {Future<void> Function(CloudSyncSnapshotPayload)? verifyBeforeApply}) async {
    final db = await _db;
    final incomingPersonaIds = payload.personas.map((p) => p.id).toSet();
    final channelIdsToClean = <String>[];

    await db.transaction((txn) async {
      if (verifyBeforeApply != null) {
        await verifyBeforeApply(await _readSnapshot(txn,payload.deviceId,DateTime.now()));
      }
      final existingPersonas = await txn.query('personas',
          columns: ['id', 'qq_legacy_guarded', 'model_context_barrier']);
      final retainedGuards = {
        for (final row in existingPersonas)
          if (row['qq_legacy_guarded'] == 1)
            row['id'] as String: row['model_context_barrier'] as int?,
      };
      final protected = protectLegacyQqAttribution(
        personas: payload.personas, messages: payload.messages, memories: payload.memories,
        summaries: payload.contextSummaries, legacyFormat: false,
        previouslyGuarded: payload.isProtectedQqFormat ? const {} : retainedGuards.keys.toSet(),
      );
      final removedPersonaIds = existingPersonas
          .map((r) => r['id'] as String)
          .where((id) => !incomingPersonaIds.contains(id))
          .toList(growable: false);

      if (removedPersonaIds.isNotEmpty) {
        final placeholders = List<String>.filled(
          removedPersonaIds.length,
          '?',
        ).join(', ');
        final channelRows = await txn.query(
          'im_channels',
          columns: ['id'],
          where: 'persona_id IN ($placeholders)',
          whereArgs: removedPersonaIds,
        );
        for (final row in channelRows) {
          channelIdsToClean.add(row['id'] as String);
        }
      }

      // 1. Delete only personas that were actually removed, preserving
      //    local `im_channels` attached to surviving personas.
      if (removedPersonaIds.isNotEmpty) {
        final deleteBatch = txn.batch();
        for (final removedId in removedPersonaIds) {
          deleteBatch.delete(
            'personas',
            where: 'id = ?',
            whereArgs: [removedId],
          );
        }
        await deleteBatch.commit(noResult: true);
      }

      // 2. Upsert surviving/new personas via UPDATE-then-INSERT so SQLite
      //    never triggers ON DELETE CASCADE on `im_channels`.
      for (final persona in protected.personas) {
        final map = persona.toDbMap();
        _preserveLegacyQqGuard(map, persona, retainedGuards);
        final updated = await txn.update(
          'personas',
          map,
          where: 'id = ?',
          whereArgs: [persona.id],
        );
        if (updated == 0) {
          await txn.insert('personas', map);
        }
      }

      final validPersonaRows = await txn.query('personas', columns: ['id']);
      final validPersonaIds =
          validPersonaRows.map((e) => e['id'] as String).toSet();

      // Care approval lives only on this device. The batched message swap
      // cascades FK rows, so carry forward only approvals for unchanged,
      // still-eligible source messages. Never move consent to another source.
      final localCare = await txn.rawQuery(
        'SELECT e.*, m.content AS old_content, m.created_at AS old_created_at '
        'FROM care_events e JOIN messages m ON m.id = e.source_id '
        'WHERE m.context_excluded = 0 AND m.role = ? AND m.is_error = 0',
        ['user'],
      );
      final incomingMessages = {for (final msg in payload.messages) msg.id: msg};

      // 3. Replace messages, memories, context summaries, and tombstones using
      //    a single batched commit to avoid per-row IPC round-trips.
      await _snapshotUnreadBeforeSync(txn);
      final pendingQq = {
        for (final row in await txn.query('messages',
            columns: ['id', 'persona_id', 'qq_member'], where: 'qq_turn_pending=1'))
          (row['id'], row['persona_id'], row['qq_member']),
      };
      final batch = txn.batch();
      batch.delete('messages');
      for (final msg in payload.messages) {
        if (!validPersonaIds.contains(msg.personaId)) continue;
        final map = msg.toDbMap();
        if (msg.qqMember != null && pendingQq.contains((msg.id, msg.personaId, map['qq_member']))) {
          map['qq_turn_pending'] = 1;
        }
        batch.insert(
          'messages',
          map,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      batch.delete('memories');
      for (final mem in protected.memories) {
        if (!validPersonaIds.contains(mem.personaId)) continue;
        batch.insert(
          'memories',
          mem.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      batch.delete('context_summaries');
      for (final chunk in payload.contextSummaries) {
        if (!validPersonaIds.contains(chunk.personaId)) continue;
        batch.insert(
          'context_summaries',
          chunk.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      batch.delete('sync_tombstones');
      for (final t in payload.tombstones) {
        if (!SyncEntityType.all.contains(t.entityType) || t.entityId.isEmpty) {
          continue;
        }
        batch.insert(
          'sync_tombstones',
          t.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      for (final row in localCare) {
        final current = incomingMessages[row['source_id']];
        if (current == null || !validPersonaIds.contains(current.personaId) ||
            current.personaId != row['persona_id'] || current.role != MessageRole.user ||
            current.isFromExternalIm || !current.isModelContextAllowed ||
            current.content != row['old_content'] ||
            current.createdAt.millisecondsSinceEpoch != row['old_created_at']) {
          continue;
        }
        final care = Map<String, Object?>.from(row)
          ..remove('old_content')..remove('old_created_at');
        batch.insert('care_events', care, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(noResult: true);
      await _restoreUnreadAfterSync(txn);
    });
    _directoryRevision++;
    onChatUnreadChanged?.call(null);

    for (final channelId in channelIdsToClean) {
      await _secretStore.delete(_imChannelSecretKey(channelId));
    }
  }

  // ---------------------------------------------------------------------------
  // Backup Export & Import
  // ---------------------------------------------------------------------------
  Future<BackupBundle> exportBackup({bool includeProviders = false}) async {
    final personas = await getPersonas();
    final messages = await getAllMessages();
    final memories = await getAllMemories();
    final contextSummaries = await getAllContextSummaries();
    final providers = includeProviders
        ? await getProviders()
        : const <ApiProviderConfig>[];

    return BackupBundle(
      exportedAt: DateTime.now(),
      personas: personas,
      messages: messages,
      memories: memories,
      contextSummaries: contextSummaries,
      providers: providers,
    );
  }

  Future<ImportResult> importBackup(
    BackupBundle bundle, {
    ImportMode mode = ImportMode.merge,
    bool importProviders = false,
  }) async {
    final db = await _db;
    List<String> providerIdsToClean = const [];
    List<String> channelIdsToClean = const [];
    if (mode == ImportMode.replace) {
      final existingChannels = await db.query('im_channels', columns: ['id']);
      channelIdsToClean =
          existingChannels.map((e) => e['id'] as String).toList();
      if (importProviders && bundle.providers.isNotEmpty) {
        final existing = await db.query('api_providers', columns: ['id']);
        providerIdsToClean = existing.map((e) => e['id'] as String).toList();
      }
    }

    var importedMessages = 0;
    var importedMemories = 0;
    var importedSummaries = 0;

    await db.transaction((txn) async {
      final localGuards = await txn.query('personas',
          columns: ['id', 'model_context_barrier'], where: 'qq_legacy_guarded=1');
      final retainedGuards = {
        for (final row in localGuards) row['id'] as String: row['model_context_barrier'] as int?,
      };
      final protected = protectLegacyQqAttribution(
        personas: bundle.personas, messages: bundle.messages, memories: bundle.memories,
        summaries: bundle.contextSummaries, legacyFormat: false,
        previouslyGuarded: bundle.isProtectedQqFormat ? const {} : retainedGuards.keys.toSet(),
      );
      if (mode == ImportMode.replace) {
        await txn.delete('im_channels');
        await txn.delete('context_summaries');
        await txn.delete('messages');
        await txn.delete('memories');
        await txn.delete('personas');
        await txn.delete('sync_tombstones');
        if (importProviders && bundle.providers.isNotEmpty) {
          await txn.delete('api_providers');
        }
      }

      if (importProviders) {
        for (final provider in bundle.providers) {
          final map = provider.toDbMap();
          final updated = await txn.update(
            'api_providers',
            map,
            where: 'id = ?',
            whereArgs: [provider.id],
          );
          if (updated == 0) {
            await txn.insert('api_providers', map);
          }
        }
      }

      for (final persona in protected.personas) {
        final previous = mode == ImportMode.merge ? await txn.query(
          'personas', columns: ['model_context_barrier','roster_meta'], where: 'id = ?',
          whereArgs: [persona.id], limit: 1,
        ) : const <Map<String, Object?>>[];
        final keepBarrier = previous.firstOrNull?['model_context_barrier'] as int?;
        final map = persona.toDbMap();
        _preserveLegacyQqGuard(map, persona, retainedGuards);
        if (FriendRoster.fromStorage(previous.firstOrNull?['roster_meta']).revision > persona.roster.revision) {
          map.remove('roster_meta');
        }
        if (keepBarrier != null &&
            keepBarrier > (persona.modelContextBarrier?.millisecondsSinceEpoch ?? 0)) {
          map['model_context_barrier'] = keepBarrier;
        }
        final updated = await txn.update(
          'personas',
          map,
          where: 'id = ?',
          whereArgs: [persona.id],
        );
        if (updated == 0) {
          await txn.insert('personas', map);
        }
      }

      // Only insert messages/memories whose persona exists in DB to satisfy FK.
      final existingPersonaRows = await txn.query('personas', columns: ['id']);
      final validPersonaIds =
          existingPersonaRows.map((e) => e['id'] as String).toSet();

      final batch = txn.batch();
      for (final msg in bundle.messages) {
        if (!validPersonaIds.contains(msg.personaId)) continue;
        final previousRows = mode == ImportMode.merge ? await txn.query(
          'messages', where: 'id = ?', whereArgs: [msg.id], limit: 1,
        ) : const <Map<String, Object?>>[];
        final previous = previousRows.isEmpty ? null : ChatMessage.fromDbMap(previousRows.single);
        if (previous != null && previous.personaId != msg.personaId) continue;
        final effective = previous == null ? msg
            : msg.effectiveUpdatedAt.isBefore(previous.effectiveUpdatedAt)
              ? ChatMessage.mergeVersions(previous, msg)
              : ChatMessage.mergeVersions(msg, previous);
        if (previous == null) {
          batch.insert('messages', effective.toDbMap(),
              conflictAlgorithm: ConflictAlgorithm.replace);
        } else {
          batch.update('messages', effective.toDbMap(), where: 'id = ?', whereArgs: [effective.id]);
        }
        importedMessages++;
      }

      for (final mem in protected.memories) {
        if (!validPersonaIds.contains(mem.personaId)) continue;
        final previous = mode == ImportMode.merge ? await _memoryById(txn, mem.id) : null;
        if (previous != null && previous.personaId != mem.personaId) continue;
        final MemoryItem item;
        if (previous == null) {
          item = mem;
        } else if (mem.effectiveUpdatedAt.isAfter(previous.effectiveUpdatedAt)) {
          item = MemoryItem.mergeVersions(mem, previous);
        } else {
          item = MemoryItem.mergeVersions(previous, mem);
        }
        batch.insert(
          'memories',
          item.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        importedMemories++;
      }

      for (final chunk in bundle.contextSummaries) {
        if (!validPersonaIds.contains(chunk.personaId)) continue;
        batch.insert(
          'context_summaries',
          chunk.toDbMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        importedSummaries++;
      }
      await batch.commit(noResult: true);
    });

    if (importProviders) {
      final incomingIds = bundle.providers.map((p) => p.id).toSet();
      for (final oldId in providerIdsToClean) {
        if (!incomingIds.contains(oldId)) {
          await _secretStore.delete(_providerSecretKey(oldId));
        }
      }
      for (final provider in bundle.providers) {
        final key = _providerSecretKey(provider.id);
        if (provider.apiKey.trim().isEmpty) {
          await _secretStore.delete(key);
        } else {
          await _secretStore.write(key, provider.apiKey.trim());
        }
      }
    }

    for (final channelId in channelIdsToClean) {
      await _secretStore.delete(_imChannelSecretKey(channelId));
    }

    onChatUnreadChanged?.call(null);
    _notifyMutated();

    return ImportResult(
      personasCount: bundle.personas.length,
      messagesCount: importedMessages,
      memoriesCount: importedMemories,
      providersCount: importProviders ? bundle.providers.length : 0,
      contextSummariesCount: importedSummaries,
    );
  }
}
