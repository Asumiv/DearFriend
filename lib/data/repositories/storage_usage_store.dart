part of 'local_store.dart';

mixin _StorageUsageQueries {
  Future<Database> get _db;

  /// Logical payload weights, not a claim about SQLite page usage. The
  /// caller measures the main file and sidecars separately.
  Future<StorageDbSnapshot> inspectStorageDatabase() async {
    final db = await _db;
    const scanSize = 256;
    String bytes(String column) => 'COALESCE(LENGTH(CAST($column AS BLOB)),0)';
    return db.transaction((tx) async {
      final rows = await tx.rawQuery('''
        WITH chat_parts(persona_id, weight) AS (
          SELECT persona_id, SUM(${bytes('content')}+${bytes('image_paths')})
            FROM messages GROUP BY persona_id
          UNION ALL
          SELECT persona_id, ${bytes('text')} FROM chat_drafts
          UNION ALL
          SELECT persona_id, SUM(LENGTH(bytes)) FROM draft_image_chunks GROUP BY persona_id
          UNION ALL
          SELECT persona_id, SUM(${bytes('summary')}) FROM context_summaries GROUP BY persona_id
        ), chat AS (
          SELECT persona_id,SUM(weight) AS weight FROM chat_parts GROUP BY persona_id
        ), memory AS (
          SELECT persona_id,SUM(${bytes('content')}+${bytes('source_text')}) AS weight
            FROM memories GROUP BY persona_id
        )
        SELECT p.id,p.name,p.avatar_image_path,
          COALESCE(chat.weight,0)+${bytes('p.conversation_summary')} AS chat_bytes,
          COALESCE(memory.weight,0) AS memory_bytes
        FROM personas p LEFT JOIN chat ON p.id=chat.persona_id
          LEFT JOIN memory ON p.id=memory.persona_id
        ORDER BY p.updated_at DESC,p.id
      ''');

      final friends = <StorageDbFriend>[];
      final owners = <String, Set<String>>{};
      final ids = <String>{};
      var complete = true;
      void record(Object? raw, String owner) {
        if (raw is! String || raw.contains(String.fromCharCode(0))) {
          complete = false;
          return;
        }
        final path = raw.trim();
        if (path.isNotEmpty) {
          // Preserve case, slash direction and absolute paths so the importer
          // can resolve legacy aliases before deciding what is safe to remove.
          (owners[path] ??= {}).add(owner);
        }
      }

      for (final row in rows) {
        final id = row['id'] as String;
        ids.add(id);
        friends.add(
          StorageDbFriend(
            id: id,
            name: row['name'] as String,
            chatBytes: row['chat_bytes'] as int,
            memoryBytes: row['memory_bytes'] as int,
          ),
        );
        final avatar = row['avatar_image_path'];
        if (avatar != null) record(avatar, id);
      }

      // No message bodies or draft image chunks cross into Dart. Read all
      // attachment paths, including excluded/alternate and archived history.
      // Keyset pagination keeps memory bounded apart from the resulting paths.
      int? cursor;
      try {
        while (true) {
          // Force rowid seek order, not repeated scans/sorts of the
          // persona-time attachment index when many messages share images.
          final page = await tx.rawQuery(
            """
            SELECT rowid AS storage_row,persona_id,image_paths
            FROM messages NOT INDEXED
            WHERE image_paths<>'' ${cursor == null ? '' : 'AND rowid>?'}
            ORDER BY rowid LIMIT ?
          """,
            [?cursor, scanSize],
          );
          for (final row in page) {
            final id = row['persona_id'] as String;
            if (!ids.contains(id)) complete = false;
            final paths = row['image_paths'];
            if (paths is! String) {
              complete = false;
              continue;
            }
            if (paths.trim().isEmpty) continue;
            try {
              final decoded = jsonDecode(paths);
              if (decoded is! List) {
                complete = false;
                continue;
              }
              for (final path in decoded) {
                record(path, id);
              }
            } on FormatException {
              complete = false;
            }
          }
          if (page.length < scanSize) break;
          cursor = page.last['storage_row'] as int;
        }
      } on DatabaseException {
        // A partial projection must never authorize orphan cleanup.
        complete = false;
      }

      return StorageDbSnapshot(
        databasePath: db.path == inMemoryDatabasePath ? null : db.path,
        friends: List.unmodifiable(friends),
        mediaOwners: Map.unmodifiable({
          for (final entry in owners.entries)
            entry.key: Set<String>.unmodifiable(entry.value),
        }),
        referencesComplete: complete,
      );
    }, exclusive: false);
  }
}
