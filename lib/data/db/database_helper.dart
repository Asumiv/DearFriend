import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class DatabaseHelper {
  DatabaseHelper({this.customPath});

  /// Allows passing `inMemoryDatabasePath` in unit tests.
  final String? customPath;

  static const _dbName = 'dear_friend.db';
  static const _dbVersion = 17;

  Database? _database;
  Future<Database>? _openingDatabase;

  static bool _ffiInitialized = false;

  static void ensurePlatformInitialized() {
    if (_ffiInitialized) return;
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    _ffiInitialized = true;
  }

  Future<Database> get database async {
    if (_database != null && _database!.isOpen) {
      return _database!;
    }
    final inFlight = _openingDatabase;
    if (inFlight != null) {
      return inFlight;
    }
    final opening = _openDatabase();
    _openingDatabase = opening;
    try {
      final db = await opening;
      _database = db;
      return db;
    } finally {
      if (identical(_openingDatabase, opening)) {
        _openingDatabase = null;
      }
    }
  }

  Future<Database> _openDatabase() async {
    ensurePlatformInitialized();
    final dbPath = await _resolveDbPath();
    return openDatabase(
      dbPath,
      version: _dbVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
        if (dbPath != inMemoryDatabasePath) {
          try {
            await db.rawQuery('PRAGMA journal_mode = WAL');
            await db.execute('PRAGMA synchronous = NORMAL');
          } catch (_) {
            // Fall back to default journal mode if platform/filesystem rejects WAL.
          }
        }
      },
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  Future<String> _resolveDbPath() async {
    if (customPath != null) return customPath!;
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      final dir = await getApplicationSupportDirectory();
      await dir.create(recursive: true);
      return p.join(dir.path, _dbName);
    }
    final dbDir = await getDatabasesPath();
    return p.join(dbDir, _dbName);
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE api_providers (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        base_url TEXT NOT NULL,
        api_key TEXT NOT NULL DEFAULT '',
        model TEXT NOT NULL,
        protocol TEXT NOT NULL DEFAULT 'openai',
        temperature REAL NOT NULL DEFAULT 0.85,
        max_tokens INTEGER NOT NULL DEFAULT 2048,
        context_message_limit INTEGER NOT NULL DEFAULT 60,
        context_token_limit INTEGER NOT NULL DEFAULT 32000,
        created_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE personas (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        tagline TEXT NOT NULL DEFAULT '',
        system_prompt TEXT NOT NULL DEFAULT '',
        greeting TEXT NOT NULL DEFAULT '',
        avatar_emoji TEXT NOT NULL DEFAULT '🌿',
        avatar_color INTEGER NOT NULL DEFAULT 12873038,
        avatar_image_path TEXT,
        user_nickname TEXT NOT NULL DEFAULT '',
        humanized_pacing INTEGER NOT NULL DEFAULT 1,
        provider_id TEXT,
        conversation_summary TEXT NOT NULL DEFAULT '',
        turns_since_memory_extract INTEGER NOT NULL DEFAULT 0,
        compressed_until_message_id TEXT,
        compressed_until_time INTEGER,
        proactive_enabled INTEGER NOT NULL DEFAULT 1,
        proactive_idle_hours INTEGER NOT NULL DEFAULT 8,
        last_proactive_at INTEGER,
        roster_meta TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE messages (
        id TEXT PRIMARY KEY,
        persona_id TEXT NOT NULL,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        group_id TEXT,
        is_error INTEGER NOT NULL DEFAULT 0,
        source TEXT,
        image_paths TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (persona_id) REFERENCES personas(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE INDEX idx_messages_persona_time
      ON messages(persona_id, created_at)
    ''');

    await db.execute('''
      CREATE INDEX idx_messages_persona_group
      ON messages(persona_id, group_id)
      WHERE group_id IS NOT NULL
    ''');

    await _addMemoryV9Columns(db);
    await _createContextSummariesTable(db);
    await _addChatV10Columns(db);
    await _createCareTables(db);
    await _createImChannelsTable(db);
    await _createSyncTombstonesTable(db);
    await _createDraftTables(db);
    await _createHistoryAccess(db);
    await _createChatReadState(db);
    await _createChatAlbumIndex(db);
    await _addQqMemberColumns(db);
  }

  Future<void> _addQqMemberColumns(Database db) async {
    for (final table in ['messages', 'memories']) {
      final columns = (await db.rawQuery('PRAGMA table_info($table)'))
          .map((row) => row['name']).toSet();
      if (columns.isEmpty) continue;
      await _addColumnIfMissing(db, table, 'qq_member', 'TEXT');
      if (columns.containsAll({'persona_id', 'created_at'})) {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_${table}_qq_time '
            'ON $table(persona_id,qq_member,created_at)');
      }
      if (table == 'messages') {
        // Local scheduling only. One marker on the last bubble of each reply.
        await _addColumnIfMissing(db, table, 'qq_turn_pending', 'INTEGER NOT NULL DEFAULT 0');
        if (columns.contains('persona_id')) {
          await db.execute('CREATE INDEX IF NOT EXISTS idx_qq_pending '
              'ON messages(persona_id,qq_member) WHERE qq_turn_pending=1');
        }
      }
    }
  }

  static const _memoryV9Columns = <String, String>{
    'importance': 'TEXT',
    'pinned': 'INTEGER NOT NULL DEFAULT 0',
    'source_message_id': 'TEXT',
    'source_created_at': 'INTEGER',
    'source_text': 'TEXT',
    'last_used_at': 'INTEGER',
    'expires_at': 'INTEGER',
    'archived_at': 'INTEGER',
    'conflict_with_id': 'TEXT',
    'resolved_from_id': 'TEXT',
    'content_edited': 'INTEGER NOT NULL DEFAULT 0',
  };

  Future<void> _addMemoryV9Columns(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS memories (
        id TEXT PRIMARY KEY,
        persona_id TEXT NOT NULL,
        content TEXT NOT NULL,
        category TEXT NOT NULL DEFAULT '其他',
        enabled INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (persona_id) REFERENCES personas(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_memories_persona_time
      ON memories(persona_id, created_at)
    ''');

    for (final column in _memoryV9Columns.entries) {
      await _addColumnIfMissing(db, 'memories', column.key, column.value);
    }
  }

  Future<void> _addChatV10Columns(Database db) async {
    const fields = <String, String>{
      'reply_to_message_id': 'TEXT',
      'favorite': 'INTEGER NOT NULL DEFAULT 0',
      'pinned': 'INTEGER NOT NULL DEFAULT 0',
      'context_excluded': 'INTEGER NOT NULL DEFAULT 0',
      'alternative_to_id': 'TEXT',
      'management_version': 'INTEGER NOT NULL DEFAULT 0',
    };
    // Some historical databases and migration fixtures are partial.
    if ((await db.rawQuery('PRAGMA table_info(messages)')).isNotEmpty) {
      for (final field in fields.entries) {
        await _addColumnIfMissing(db, 'messages', field.key, field.value);
      }
    }
    if ((await db.rawQuery('PRAGMA table_info(personas)')).isNotEmpty) {
      await _addColumnIfMissing(db, 'personas', 'model_context_barrier', 'INTEGER');
      await _addColumnIfMissing(db, 'personas', 'rolling_summary_at', 'INTEGER');
      await _addColumnIfMissing(db, 'personas', 'rolling_summary_barrier', 'INTEGER');
    }
    if ((await db.rawQuery('PRAGMA table_info(memories)')).isNotEmpty) {
      await _addColumnIfMissing(db, 'memories', 'source_role', 'TEXT');
    }
    if ((await db.rawQuery('PRAGMA table_info(context_summaries)')).isNotEmpty) {
      await _addColumnIfMissing(db, 'context_summaries', 'model_context_barrier', 'INTEGER');
    }
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _addColumnIfMissing(
        db,
        'api_providers',
        'context_token_limit',
        'INTEGER NOT NULL DEFAULT 32000',
      );
      await _addColumnIfMissing(
        db,
        'personas',
        'compressed_until_message_id',
        'TEXT',
      );
      await _addColumnIfMissing(
        db,
        'personas',
        'compressed_until_time',
        'INTEGER',
      );
      await _createContextSummariesTable(db);
    }
    if (oldVersion < 3) {
      await _addColumnIfMissing(db, 'messages', 'source', 'TEXT');
      await _createImChannelsTable(db);
    }
    if (oldVersion < 4) {
      await _addColumnIfMissing(
        db,
        'messages',
        'image_paths',
        "TEXT NOT NULL DEFAULT ''",
      );
    }
    if (oldVersion < 5) {
      await _addColumnIfMissing(
        db,
        'personas',
        'proactive_enabled',
        'INTEGER NOT NULL DEFAULT 1',
      );
      await _addColumnIfMissing(
        db,
        'personas',
        'proactive_idle_hours',
        'INTEGER NOT NULL DEFAULT 8',
      );
      await _addColumnIfMissing(
        db,
        'personas',
        'last_proactive_at',
        'INTEGER',
      );
      await _addColumnIfMissing(
        db,
        'im_channels',
        'last_sender_id',
        "TEXT NOT NULL DEFAULT ''",
      );
      await _addColumnIfMissing(
        db,
        'im_channels',
        'last_context_token',
        "TEXT NOT NULL DEFAULT ''",
      );
    }
    if (oldVersion < 6) {
      await _addColumnIfMissing(
        db,
        'api_providers',
        'protocol',
        "TEXT NOT NULL DEFAULT 'openai'",
      );
    }
    if (oldVersion < 7) {
      await _addColumnIfMissing(
        db,
        'messages',
        'updated_at',
        'INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'UPDATE messages SET updated_at = created_at WHERE updated_at = 0',
      );
      await _addColumnIfMissing(
        db,
        'memories',
        'updated_at',
        'INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'UPDATE memories SET updated_at = created_at WHERE updated_at = 0',
      );
      await _addColumnIfMissing(
        db,
        'context_summaries',
        'updated_at',
        'INTEGER NOT NULL DEFAULT 0',
      );
      await db.execute(
        'UPDATE context_summaries SET updated_at = created_at WHERE updated_at = 0',
      );
      await _createSyncTombstonesTable(db);
    }

    if (oldVersion < 9) {
      await _addMemoryV9Columns(db);
    }
    if (oldVersion < 12) {
      await _addChatV10Columns(db);
      await _createCareTables(db);
      await _createDraftTables(db);
    }
    if (oldVersion < 13 && (await db.rawQuery('PRAGMA table_info(personas)')).isNotEmpty) {
      await _addColumnIfMissing(db, 'personas', 'roster_meta', 'TEXT');
    }
    if (oldVersion < 14) await _createHistoryAccess(db);
    if (oldVersion < 15) await _createChatReadState(db, baselineExisting: true);
    if (oldVersion < 16) await _createChatAlbumIndex(db);
    if (oldVersion < 17) await _addQqMemberColumns(db);
    if (oldVersion < 8) {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_messages_persona_group
        ON messages(persona_id, group_id)
        WHERE group_id IS NOT NULL
      ''');
    }
  }

  // The local album includes context-excluded and alternative rows that
  // can be shown at their exact message ID. Error placeholders are not photos.
  static const chatAlbumCandidateSql =
      "is_error=0 AND image_paths NOT IN ('','[]')";
  static const chatAlbumIndex = 'idx_messages_chat_album_time';

  Future<void> _createChatAlbumIndex(Database db) async {
    final columns = (await db.rawQuery('PRAGMA table_info(messages)'))
        .map((row) => row['name']).toSet();
    // Some synthetic upgrade fixtures implement only part of the old schema.
    if (!columns.containsAll({'id', 'persona_id', 'created_at', 'is_error', 'image_paths'})) {
      return;
    }
    await db.execute('CREATE INDEX IF NOT EXISTS $chatAlbumIndex '
        'ON messages(persona_id,created_at) WHERE $chatAlbumCandidateSql');
  }

  // Vision may only look backwards through a contiguous burst of local,
  // non-empty user messages. Errors are skipped, never used as boundaries.
  static const _whiteSpace = 'char(9,10,11,12,13,32,133,160,5760,8192,8193,8194,8195,'
      '8196,8197,8198,8199,8200,8201,8202,8232,8233,8239,8287,12288,65279)';
  static const _emptyBody = "TRIM(content,$_whiteSpace)='' AND image_paths IN ('','[]')";
  static const visionStopSql = "is_error=0 AND (role!='user' OR context_excluded!=0 "
      "OR COALESCE(TRIM(source,$_whiteSpace),'')!='' OR ($_emptyBody))";
  static const modelEligibleSql = "is_error=0 AND context_excluded=0 "
      "AND COALESCE(TRIM(source,$_whiteSpace),'')!='local_care' AND NOT ($_emptyBody)";

  // Read progress is device-local. This ledger records newly received
  // assistant or external messages, not every row in a restored history.
  static const chatIncomingSql = "is_error=0 AND alternative_to_id IS NULL "
      "AND NOT ($_emptyBody) AND (role='assistant' OR "
      "(role='user' AND COALESCE(TRIM(source,$_whiteSpace),'') "
      "NOT IN ('','proactive','local_care')))";

  Future<void> _createChatReadState(Database db, {bool baselineExisting = false}) async {
    await db.execute("""CREATE TABLE IF NOT EXISTS chat_read_cursors (
      persona_id TEXT PRIMARY KEY REFERENCES personas(id) ON DELETE CASCADE,
      message_id TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      position INTEGER NOT NULL
    )""");
    await db.execute("""CREATE TABLE IF NOT EXISTS chat_unread_messages (
      message_id TEXT PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
      persona_id TEXT NOT NULL REFERENCES personas(id) ON DELETE CASCADE,
      created_at INTEGER NOT NULL,
      position INTEGER NOT NULL
    )""");
    await db.execute('CREATE INDEX IF NOT EXISTS idx_chat_unread_persona_position '
        'ON chat_unread_messages(persona_id,created_at,position)');
    final cols = (await db.rawQuery('PRAGMA table_info(messages)')).map((r) => r['name']).toSet();
    if (!cols.containsAll({'id','persona_id','created_at','role','content','is_error',
        'source','image_paths','alternative_to_id'})) {
      return;
    }
    // Reordering/edits do not manufacture new unread events. A row that is no
    // longer a genuine incoming message is removed from the ledger.
    await db.execute("""CREATE TRIGGER IF NOT EXISTS chat_unread_after_message_update
        AFTER UPDATE ON messages BEGIN
        DELETE FROM chat_unread_messages WHERE message_id=OLD.id AND (
          NEW.id!=OLD.id OR NEW.persona_id!=OLD.persona_id OR NOT EXISTS (
            SELECT 1 FROM messages WHERE id=NEW.id AND ($chatIncomingSql)
          )
        );
        UPDATE chat_unread_messages SET created_at=NEW.created_at,position=NEW.rowid
          WHERE message_id=NEW.id;
      END""");
    final personaCols = await db.rawQuery('PRAGMA table_info(personas)');
    if (!baselineExisting || !personaCols.any((r) => r['name'] == 'id')) return;
    // One indexed tail lookup per friend. Upgrading must not turn existing
    // transcripts into thousands of new notifications.
    await db.execute("""INSERT OR IGNORE INTO chat_read_cursors
      (persona_id,message_id,created_at,position)
      SELECT p.id,m.id,m.created_at,m.rowid FROM personas p
      JOIN messages m ON m.rowid = (
        SELECT rowid FROM messages WHERE persona_id=p.id
        ORDER BY created_at DESC,rowid DESC LIMIT 1
      )""");
  }

  // A transactionally consistent revision for request-scoped snapshots. Triggers
  // also see database imports, cascade deletes and writes from other connections.
  Future<void> _createHistoryAccess(Database db) async {
    await db.execute('CREATE TABLE IF NOT EXISTS model_history_revision ('
        'persona_id TEXT PRIMARY KEY, revision INTEGER NOT NULL)');
    for (final table in ['messages', 'memories', 'personas', 'context_summaries']) {
      final cols = await db.rawQuery('PRAGMA table_info($table)');
      final owner = table == 'personas' ? 'id' : 'persona_id';
      if (!cols.any((r) => r['name'] == owner)) continue; // Partial historic fixtures.
      String bump(String id) => 'UPDATE model_history_revision SET revision=revision+1 WHERE persona_id=$id; '
          'INSERT INTO model_history_revision(persona_id,revision) SELECT $id,1 '
          'WHERE NOT EXISTS(SELECT 1 FROM model_history_revision WHERE persona_id=$id);';
      for (final event in ['INSERT', 'DELETE', 'UPDATE']) {
        final who = event=='DELETE' ? 'OLD.$owner' : 'NEW.$owner';
        await db.execute('CREATE TRIGGER IF NOT EXISTS rev_${table}_$event '
            'AFTER $event ON $table BEGIN ${bump(who)} END');
      }
      // Preserve invalidation on either side of an unusual owner reassignment.
      await db.execute('CREATE TRIGGER IF NOT EXISTS rev_${table}_move AFTER UPDATE OF $owner '
          'ON $table WHEN NEW.$owner != OLD.$owner BEGIN ${bump("OLD.$owner")} END');
      if (owner != 'id' && cols.any((r) => r['name'] == 'id')) {
        // INSERT OR REPLACE can delete the old owner without DELETE triggers
        // when recursive_triggers is off. Invalidate that owner before replacement.
        final previous = '(SELECT $owner FROM $table WHERE id=NEW.id)';
        await db.execute('CREATE TRIGGER IF NOT EXISTS rev_${table}_replace BEFORE INSERT '
            'ON $table WHEN $previous != NEW.$owner BEGIN ${bump(previous)} END');
      }
      if (table == 'messages') {
        final names = cols.map((r) => r['name']).toSet();
        if (!names.containsAll({'persona_id','updated_at','created_at','context_excluded','alternative_to_id','source'})) continue;
        await db.execute("CREATE INDEX IF NOT EXISTS idx_messages_private_barrier "
            "ON messages(persona_id, CASE WHEN updated_at > 0 THEN updated_at ELSE created_at END) "
            "WHERE context_excluded=1 AND alternative_to_id IS NULL "
            "AND COALESCE(TRIM(source), '') != 'local_care'");
        await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_persona_time ON messages(persona_id,created_at)');
        if (names.containsAll({'pinned', 'favorite'})) {
          await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_pinned_time '
              'ON messages(persona_id,created_at) WHERE pinned=1');
          await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_marked_time '
              'ON messages(persona_id,created_at) WHERE pinned=1 OR favorite=1');
        }
        if (names.containsAll({'image_paths', 'content', 'role', 'is_error'})) {
          await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_model_time ON messages(persona_id,created_at) WHERE $modelEligibleSql');
          await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_vision_stop ON messages(persona_id,created_at) WHERE $visionStopSql');
          await db.execute("CREATE INDEX IF NOT EXISTS idx_messages_image_time ON messages(persona_id,created_at) "
              "WHERE image_paths != ''");
        }
      }
    }
  }

  // Local-only: no backup/sync serializers or tombstones for unsent content.
  Future<void> _createDraftTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS chat_drafts (
        persona_id TEXT PRIMARY KEY REFERENCES personas(id) ON DELETE CASCADE,
        text TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS draft_image_chunks (
        persona_id TEXT NOT NULL REFERENCES chat_drafts(persona_id) ON DELETE CASCADE,
        image_no INTEGER NOT NULL, chunk_no INTEGER NOT NULL,
        file_name TEXT, bytes BLOB NOT NULL,
        PRIMARY KEY (persona_id, image_no, chunk_no)
      )
    ''');
  }

  Future<void> _createCareTables(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS care_preferences(
      persona_id TEXT PRIMARY KEY REFERENCES personas(id) ON DELETE CASCADE,
      detect_events INTEGER NOT NULL DEFAULT 0,
      start_hour INTEGER NOT NULL DEFAULT 0, end_hour INTEGER NOT NULL DEFAULT 0
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS care_events(
      source_id TEXT PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
      persona_id TEXT NOT NULL REFERENCES personas(id) ON DELETE CASCADE,
      kind TEXT NOT NULL, event_at INTEGER NOT NULL, due_at INTEGER NOT NULL,
      status TEXT NOT NULL DEFAULT 'proposed',
      UNIQUE(persona_id, kind, event_at)
    )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_care_due ON care_events(persona_id,status,due_at)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_care_expiry ON care_events(due_at)');
    await db.execute("""CREATE TRIGGER IF NOT EXISTS care_invalidate_edit
      AFTER UPDATE OF content ON messages WHEN NEW.content != OLD.content
      BEGIN DELETE FROM care_events WHERE source_id=NEW.id; END""");
    // v10+ message-management schema: an exclusion revokes prior approval,
    // even if the user later re-includes the source.
    final cols = await db.rawQuery('PRAGMA table_info(messages)');
    if (cols.any((row) => row['name'] == 'context_excluded')) {
      await db.execute("""CREATE TRIGGER IF NOT EXISTS care_invalidate_excluded
        AFTER UPDATE OF context_excluded ON messages WHEN NEW.context_excluded=1
        BEGIN DELETE FROM care_events WHERE source_id=NEW.id; END""");
    }
  }

  Future<void> _createImChannelsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS im_channels (
        id TEXT PRIMARY KEY,
        persona_id TEXT NOT NULL,
        channel_type TEXT NOT NULL,
        display_name TEXT NOT NULL DEFAULT '',
        enabled INTEGER NOT NULL DEFAULT 0,
        app_id TEXT NOT NULL DEFAULT '',
        endpoint_url TEXT NOT NULL DEFAULT '',
        allowed_sender_ids TEXT NOT NULL DEFAULT '',
        sandbox INTEGER NOT NULL DEFAULT 0,
        allow_group_at INTEGER NOT NULL DEFAULT 0,
        pacing_mode TEXT NOT NULL DEFAULT 'follow_persona',
        min_reply_interval_ms INTEGER NOT NULL DEFAULT 1500,
        last_sender_id TEXT NOT NULL DEFAULT '',
        last_context_token TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (persona_id) REFERENCES personas(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_im_channels_persona
      ON im_channels(persona_id, created_at)
    ''');
  }

  Future<void> _createContextSummariesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS context_summaries (
        id TEXT PRIMARY KEY,
        persona_id TEXT NOT NULL,
        summary TEXT NOT NULL,
        from_message_id TEXT,
        to_message_id TEXT,
        from_created_at INTEGER NOT NULL,
        to_created_at INTEGER NOT NULL,
        message_count INTEGER NOT NULL DEFAULT 0,
        estimated_tokens INTEGER NOT NULL DEFAULT 0,
        level INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (persona_id) REFERENCES personas(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_context_summaries_persona_time
      ON context_summaries(persona_id, to_created_at, created_at)
    ''');
  }

  Future<void> _createSyncTombstonesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_tombstones (
        entity_type TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        deleted_at INTEGER NOT NULL,
        PRIMARY KEY (entity_type, entity_id)
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sync_tombstones_time
      ON sync_tombstones(deleted_at)
    ''');
  }

  Future<void> _addColumnIfMissing(
    Database db,
    String table,
    String column,
    String definition,
  ) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    final exists = rows.any((row) => row['name'] == column);
    if (!exists) {
      await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
    }
  }

  Future<void> close() async {
    final opening = _openingDatabase;
    if (opening != null) {
      try {
        await opening;
      } catch (_) {}
    }
    if (_database != null && _database!.isOpen) {
      await _database!.close();
      _database = null;
    }
  }
}
