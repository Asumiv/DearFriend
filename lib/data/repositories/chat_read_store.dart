part of 'local_store.dart';

typedef ChatUnreadStatus = ({int count, String? firstId});

class _ChatReadCanceled implements Exception {
  const _ChatReadCanceled();
}

extension ChatReadStore on LocalStore {
  /// The sparse ledger contains local arrivals only. The database can find
  /// the first unread row and count its range without decoding chat history.
  Future<Map<String, ChatUnreadStatus>> getChatUnreadStatuses({
    String? personaId,
  }) async {
    final rows = await (await _db).rawQuery(
      '''
      SELECT u.persona_id,COUNT(*) AS count,
        (SELECT f.message_id FROM chat_unread_messages f
         WHERE f.persona_id=u.persona_id
         ORDER BY f.created_at,f.position LIMIT 1) AS first_id
      FROM chat_unread_messages u
      ${personaId == null ? '' : 'WHERE u.persona_id=?'}
      GROUP BY u.persona_id
    ''',
      [?personaId],
    );
    return {
      for (final row in rows)
        row['persona_id'] as String: (
          count: row['count'] as int,
          firstId: row['first_id'] as String?,
        ),
    };
  }

  Future<void> _recordIncomingChat(DatabaseExecutor tx, String id) async {
    await tx.execute(
      '''
      INSERT OR IGNORE INTO chat_unread_messages(message_id,persona_id,created_at,position)
      SELECT id,persona_id,created_at,rowid FROM messages
      WHERE id=? AND ${DatabaseHelper.chatIncomingSql}
    ''',
      [id],
    );
  }

  /// May only advance through an existing row belonging to [personaId].
  /// A message arriving after this boundary, including at the same time,
  /// has a later row position and remains unread.
  Future<bool> markChatReadThrough(
    String personaId,
    String messageId, {
    bool Function()? mayAdvance,
  }) async {
    void check() {
      if (mayAdvance?.call() == false) throw const _ChatReadCanceled();
    }

    try {
      final changed = await (await _db).transaction((tx) async {
        check();
        final found = await tx.query(
          'messages',
          columns: ['created_at', 'rowid AS position'],
          where: 'id=? AND persona_id=?',
          whereArgs: [messageId, personaId],
          limit: 1,
        );
        if (found.isEmpty) return false;
        check();
        final time = found.single['created_at'] as int;
        final position = found.single['position'] as int;
        final older = await tx.delete(
          'chat_unread_messages',
          where: 'persona_id=? AND created_at < ?',
          whereArgs: [personaId, time],
        );
        final ties = await tx.delete(
          'chat_unread_messages',
          where: 'persona_id=? AND created_at=? AND position<=?',
          whereArgs: [personaId, time, position],
        );
        await tx.execute(
          '''
          INSERT OR IGNORE INTO chat_read_cursors(persona_id,message_id,created_at,position)
          VALUES (?,?,?,?)
        ''',
          [personaId, messageId, time, position],
        );
        await tx.execute(
          '''
          UPDATE chat_read_cursors SET message_id=?,created_at=?,position=?
          WHERE persona_id=? AND (created_at < ? OR (created_at=? AND position<?))
        ''',
          [messageId, time, position, personaId, time, time, position],
        );
        check();
        return older + ties > 0;
      });
      if (changed) onChatUnreadChanged?.call(personaId);
      return changed;
    } on _ChatReadCanceled {
      return false; // Transaction rolled back if the friend changed while waiting.
    }
  }

  Future<void> _snapshotUnreadBeforeSync(DatabaseExecutor tx) async {
    await tx.execute(
      'CREATE TEMP TABLE chat_unread_before_sync AS '
      'SELECT message_id,persona_id FROM chat_unread_messages',
    );
  }

  Future<void> _restoreUnreadAfterSync(DatabaseExecutor tx) async {
    // Same-ID messages retain unread state through SQLite's bulk row swap.
    // New remote/restore history is not a local arrival.
    await tx.execute('''
      INSERT OR IGNORE INTO chat_unread_messages(message_id,persona_id,created_at,position)
      SELECT m.id,m.persona_id,m.created_at,m.rowid
      FROM chat_unread_before_sync u JOIN messages m
        ON m.id=u.message_id AND m.persona_id=u.persona_id
      WHERE ${DatabaseHelper.chatIncomingSql}
    ''');
    await tx.execute('DROP TABLE chat_unread_before_sync');
    await tx.execute('''
      UPDATE chat_read_cursors SET
        created_at=(SELECT created_at FROM messages m WHERE m.id=message_id
            AND m.persona_id=chat_read_cursors.persona_id),
        position=(SELECT rowid FROM messages m WHERE m.id=message_id
            AND m.persona_id=chat_read_cursors.persona_id)
      WHERE EXISTS (SELECT 1 FROM messages m WHERE m.id=message_id
          AND m.persona_id=chat_read_cursors.persona_id)
    ''');
  }
}
