part of 'local_store.dart';

// SQLite's (persona_id, created_at) index has an implicit rowid suffix. Query
// equal-time ties separately to seek directly by rowid even at import scale.
typedef _HistoryKey = (int, int);

// sqflite requires IS NULL rather than a bound null in whereArgs.
String _qqFilter(QqGroupMember? member) =>
    member == null ? 'qq_member IS NULL' : 'qq_member = ?';

mixin _MessageHistoryQueries {
  Future<Database> get _db;

  /// Optional instrumentation used by the long-history performance regression:
  /// counts rows crossing the SQLite/Dart boundary in each range seek.
  void Function(int returnedRows)? onHistoryPageRead;

  Future<int> historyRevisionFor(String personaId) async {
    final rows = await (await _db).rawQuery(
      'SELECT revision FROM model_history_revision WHERE persona_id=?',
      [personaId],
    );
    return rows.isEmpty ? 0 : rows.single['revision'] as int;
  }

  static const _keyColumns = ['created_at', 'rowid AS page_rowid'];
  static const _allColumns = ['rowid AS page_rowid', '*'];
  static const _eligible = DatabaseHelper.modelEligibleSql;

  Future<Set<String>> unreferencedChatImagePaths(
    Iterable<String> candidates,
  ) async {
    final orphaned = candidates.toSet();
    if (orphaned.isEmpty) return orphaned;
    // Read only the attachment column via its partial index. Some installations
    // use SQLite without JSON1, so decode just this projected field in Dart.
    final rows = await (await _db).query(
      'messages',
      columns: ['image_paths'],
      distinct: true,
      where: "image_paths!=''",
    );
    for (final row in rows) {
      orphaned.removeAll(ChatMessage.decodeImagePaths(row['image_paths']));
      if (orphaned.isEmpty) break;
    }
    return orphaned;
  }

  _HistoryKey _key(Map<String, Object?> row) =>
      (row['created_at'] as int, row['page_rowid'] as int);

  Future<_HistoryKey?> _messageKey(
    DatabaseExecutor db,
    String personaId,
    String id,
  ) async {
    final rows = await db.query(
      'messages',
      columns: _keyColumns,
      where: 'id=? AND persona_id=?',
      whereArgs: [id, personaId],
      limit: 1,
    );
    return rows.isEmpty ? null : _key(rows.single);
  }

  /// [start] is the open start in the direction of travel. Other range filters
  /// are included in *both* seeks, in the same transaction.
  Future<List<Map<String, Object?>>> _page(
    DatabaseExecutor db,
    String personaId, {
    required int limit,
    required bool asc,
    _HistoryKey? start,
    _HistoryKey? stop,
    bool includeStart = false,
    bool includeStop = false,
    String filter = '1',
    List<Object?> args = const [],
    List<String> columns = _allColumns,
  }) async {
    if (limit <= 0) throw ArgumentError.value(limit, 'limit');
    final direction = asc ? 'ASC' : 'DESC', op = asc ? '>' : '<';
    Future<List<Map<String, Object?>>> query(
      String extra,
      List<Object?> extraArgs,
      int take,
    ) async {
      final rows = await db.query(
        'messages',
        columns: columns,
        where: 'persona_id=? AND ($filter)$extra',
        whereArgs: [personaId, ...args, ...extraArgs],
        orderBy: 'created_at $direction, rowid $direction',
        limit: take,
      );
      onHistoryPageRead?.call(rows.length);
      return rows;
    }

    if (start == null && stop == null) return query('', const [], limit);
    final endOp = asc ? '<' : '>';
    final lastOp = includeStop ? '$endOp=' : endOp;
    final firstOp = includeStart ? '$op=' : op;
    final output = <Map<String, Object?>>[];
    final sameTime = start != null && stop != null && start.$1 == stop.$1;
    if (start != null &&
        stop != null &&
        (asc ? start.$1 > stop.$1 : start.$1 < stop.$1)) {
      return output;
    }
    if (start != null) {
      output.addAll(
        await query(
          ' AND created_at=? AND rowid $firstOp ?'
          '${sameTime ? ' AND rowid $lastOp ?' : ''}',
          [start.$1, start.$2, if (sameTime) stop.$2],
          limit,
        ),
      );
      if (sameTime || output.length == limit) return output;
    }
    output.addAll(
      await query(
        "${start == null ? '' : ' AND created_at $op ?'}"
        "${stop == null ? '' : ' AND created_at $endOp ?'}",
        [if (start != null) start.$1, if (stop != null) stop.$1],
        limit - output.length,
      ),
    );
    if (stop != null && output.length < limit) {
      output.addAll(
        await query(' AND created_at=? AND rowid $lastOp ?', [
          stop.$1,
          stop.$2,
        ], limit - output.length),
      );
    }
    return output;
  }

  Future<List<ChatMessage>> getMessagePage(
    String personaId, {
    ChatMessage? before,
    ChatMessage? after,
    int limit = 80,
  }) async {
    if (before != null && after != null) {
      throw ArgumentError('Choose one direction');
    }
    final anchor = before ?? after;
    if (anchor != null && anchor.personaId != personaId) return const [];
    return (await _db).transaction((txn) async {
      final start = anchor == null
          ? null
          : await _messageKey(txn, personaId, anchor.id);
      if (anchor != null && start == null) return <ChatMessage>[];
      final asc = after != null;
      final rows = await _page(
        txn,
        personaId,
        limit: limit,
        asc: asc,
        start: start,
      );
      return (asc ? rows : rows.reversed).map(ChatMessage.fromDbMap).toList();
    });
  }

  Future<List<ChatMessage>> getMessageWindow(
    String personaId,
    String targetId, {
    int radius = 25,
  }) async {
    if (radius < 0) throw ArgumentError.value(radius, 'radius');
    return (await _db).transaction((txn) async {
      final target = await txn.query(
        'messages',
        columns: _allColumns,
        where: 'id=? AND persona_id=?',
        whereArgs: [targetId, personaId],
        limit: 1,
      );
      if (target.isEmpty) return <ChatMessage>[];
      final key = _key(target.single);
      final older = radius == 0
          ? <Map<String, Object?>>[]
          : await _page(txn, personaId, limit: radius, asc: false, start: key);
      final newer = radius == 0
          ? <Map<String, Object?>>[]
          : await _page(txn, personaId, limit: radius, asc: true, start: key);
      return [
        ...older.reversed,
        target.single,
        ...newer,
      ].map(ChatMessage.fromDbMap).toList();
    });
  }

  Future<Map<String, ChatMessage>> getMessagesByIds(
    String personaId,
    Iterable<String> ids,
  ) async {
    final unique = ids.toSet().toList();
    if (unique.isEmpty) return {};
    return (await _db).transaction((txn) async {
      final found = <Map<String, Object?>>[];
      for (var i = 0; i < unique.length; i += 400) {
        final chunk = unique.sublist(i, (i + 400).clamp(0, unique.length));
        final rows = await txn.query(
          'messages',
          columns: _allColumns,
          where:
              'persona_id=? AND id IN (${List.filled(chunk.length, '?').join(',')})',
          whereArgs: [personaId, ...chunk],
        );
        found.addAll(rows);
      }
      found.sort((a, b) {
        final cmp = (a['created_at'] as int).compareTo(b['created_at'] as int);
        return cmp != 0
            ? cmp
            : (a['page_rowid'] as int).compareTo(b['page_rowid'] as int);
      });
      return {
        for (final row in found)
          row['id'] as String: ChatMessage.fromDbMap(row),
      };
    });
  }

  Future<List<ChatMessage>> getMarkedChatMessages(
    String personaId, {
    bool pinnedOnly = false,
    int? limit,
  }) async {
    final rows = await (await _db).query(
      'messages',
      where:
          'persona_id=? AND ${pinnedOnly ? 'pinned=1' : '(pinned=1 OR favorite=1)'}',
      whereArgs: [personaId],
      orderBy: 'created_at DESC,rowid DESC',
      limit: limit,
    );
    return rows.map(ChatMessage.fromDbMap).toList();
  }

  Future<List<String>> getPersonaMessageIds(String personaId) async =>
      (await (await _db).query(
        'messages',
        columns: ['id'],
        where: 'persona_id=?',
        whereArgs: [personaId],
        orderBy: 'created_at,rowid',
      )).map((r) => r['id'] as String).toList();

  // Explicit whole-conversation transcript export, not a view or prompt.
  Future<List<ChatMessage>> getAllPersonaMessages(String personaId) async =>
      (await (await _db).query(
        'messages',
        where: 'persona_id=?',
        whereArgs: [personaId],
        orderBy: 'created_at,rowid',
      )).map(ChatMessage.fromDbMap).toList();

  // Branching needs precisely the original prefix, including hidden metadata.
  Future<List<ChatMessage>> getMessagePrefix(
    String personaId,
    ChatMessage end,
  ) async {
    if (end.personaId != personaId) return const [];
    return (await _db).transaction((txn) async {
      final key = await _messageKey(txn, personaId, end.id);
      if (key == null) return <ChatMessage>[];
      final rows = await txn.query(
        'messages',
        where: 'persona_id=? AND (created_at,rowid)<=(?,?)',
        whereArgs: [personaId, key.$1, key.$2],
        orderBy: 'created_at,rowid',
      );
      return rows.map(ChatMessage.fromDbMap).toList();
    });
  }

  // Prefer the exact eligible row to time; when it vanished (delete/import),
  // preserve the legacy behavior that the entire watermark timestamp is cold.
  Future<(_HistoryKey?, int?)> _watermark(
    DatabaseExecutor db,
    Persona p,
  ) async {
    final id = p.compressedUntilMessageId;
    if (id != null && id.isNotEmpty) {
      final row = await db.query(
        'messages',
        columns: _allColumns,
        where: 'id=? AND persona_id=?',
        whereArgs: [id, p.id],
        limit: 1,
      );
      if (row.isNotEmpty &&
          ChatMessage.fromDbMap(row.single).isModelContextAllowed) {
        return (_key(row.single), null);
      }
    }
    return (null, p.compressedUntilTime?.millisecondsSinceEpoch);
  }

  Future<List<ChatMessage>> getEffectiveMessageTurns(
    Persona safePersona, {
    required int turnLimit,
    bool oldestFirst = false,
    ChatMessage? before,
    ChatMessage? through,
    QqGroupMember? qqMember,
  }) async {
    if (turnLimit < 0 || (before != null && through != null)) {
      throw ArgumentError('Invalid history range');
    }
    final id = safePersona.id;
    return (await _db).transaction((txn) async {
      final (low, afterTime) = await _watermark(txn, safePersona);
      final anchor = before ?? through;
      _HistoryKey? high;
      if (anchor != null) {
        if (anchor.personaId != id ||
            (high = await _messageKey(txn, id, anchor.id)) == null) {
          return <ChatMessage>[];
        }
      }
      final sql = '$_eligible AND ${_qqFilter(qqMember)}${afterTime == null ? '' : ' AND created_at>?'}';
      final args = <Object?>[?qqMember?.key, ?afterTime];
      final messages = <ChatMessage>[];
      var turns = 0;
      MessageRole? previous;
      var start = oldestFirst ? low : high;
      var inclusiveStart = !oldestFirst && through != null;
      // Complete the boundary logical turn even if it spans several pages.
      while (true) {
        final rows = await _page(
          txn,
          id,
          limit: 128,
          asc: oldestFirst,
          start: start,
          stop: oldestFirst ? high : low,
          includeStart: inclusiveStart,
          includeStop: oldestFirst && through != null,
          filter: sql,
          args: args,
        );
        for (final row in rows) {
          final m = ChatMessage.fromDbMap(row);
          if (!m.isModelContextAllowed) continue;
          if (m.role != previous) {
            if (turnLimit > 0 && turns == turnLimit) {
              return oldestFirst ? messages : messages.reversed.toList();
            }
            turns++;
            previous = m.role;
          }
          messages.add(m);
        }
        inclusiveStart = false;
        if (rows.length < 128) break;
        start = _key(rows.last);
      }
      return oldestFirst ? messages : messages.reversed.toList();
    });
  }

  Future<ChatMessage?> getLatestRenderableMessage(String personaId) async {
    return _firstMatching(
      personaId,
      "qq_member IS NULL AND is_error=0 AND (TRIM(content)!='' OR image_paths!='')",
      accept: (m) => m.isValidHistoryMessage,
    );
  }

  Future<ChatMessage?> getLastUserBefore(
    String personaId,
    ChatMessage before,
  ) async {
    if (before.personaId != personaId) return null;
    return _firstMatching(
      personaId,
      "role='user' AND $_eligible AND ${_qqFilter(before.qqMember)}",
      args: [?before.qqMember?.key],
      beforeId: before.id,
      accept: (m) => m.isModelContextAllowed,
    );
  }

  Future<ChatMessage?> _firstMatching(
    String personaId,
    String filter, {
    String? beforeId,
    List<Object?> args = const [],
    required bool Function(ChatMessage) accept,
  }) async => (await _db).transaction((txn) async {
    var start = beforeId == null
        ? null
        : await _messageKey(txn, personaId, beforeId);
    if (beforeId != null && start == null) return null;
    while (true) {
      final rows = await _page(
        txn,
        personaId,
        limit: 8,
        asc: false,
        start: start,
        filter: filter,
        args: args,
      );
      for (final row in rows) {
        final m = ChatMessage.fromDbMap(row);
        if (accept(m)) return m;
      }
      if (rows.length < 8) return null;
      start = _key(rows.last);
    }
  });

  // Private/excluded messages and assistant/IM/empty rows end the current
  // burst even though they may be absent from the model's filtered history.
  Future<List<ChatMessage>> getCurrentVisionMessages(
    String personaId, {
    int maxImages = 4,
  }) async {
    if (maxImages <= 0) return const [];
    return (await _db).transaction((txn) async {
      final stop = await txn.query(
        'messages',
        columns: _keyColumns,
        where: 'persona_id=? AND ${DatabaseHelper.visionStopSql}',
        whereArgs: [personaId],
        orderBy: 'created_at DESC,rowid DESC',
        limit: 1,
      );
      final low = stop.isEmpty ? null : _key(stop.single);
      final found = <ChatMessage>[], paths = <String>{};
      _HistoryKey? cursor;
      while (true) {
        final rows = await _page(
          txn,
          personaId,
          limit: 8,
          asc: false,
          start: cursor,
          stop: low,
          filter:
              "image_paths!='' AND role='user' AND is_error=0 AND context_excluded=0 "
              "AND COALESCE(TRIM(source),'')=''",
        );
        for (final row in rows) {
          final m = ChatMessage.fromDbMap(row);
          if (!m.hasImages || !m.isModelContextAllowed || m.source != null) {
            continue;
          }
          if (m.imagePaths.any((path) => !paths.contains(path))) {
            paths.addAll(m.imagePaths);
            found.add(m);
          }
          if (paths.length >= maxImages) return found.reversed.toList();
        }
        if (rows.length < 8) break;
        cursor = _key(rows.last);
      }
      return found.reversed.toList();
    });
  }

  /// Used only for an explicit diagnostics view (not the per-send hot path).
  /// SQLite aggregates roles; no historical message bodies cross into Dart.
  Future<({int totalValidMessages, int uncompressedMessages, int rawTurns})>
  getContextHistoryCounts(Persona safePersona) async {
    return (await _db).transaction((txn) async {
      final (low, afterTime) = await _watermark(txn, safePersona);
      final scope = low != null
          ? ' AND (created_at,rowid)>(?,?)'
          : afterTime != null
          ? ' AND created_at>?'
          : '';
      final args = [
        safePersona.id,
        if (low != null) ...[low.$1, low.$2],
        ?afterTime,
      ];
      final total =
          (await txn.rawQuery(
                'SELECT COUNT(*) AS n FROM messages WHERE persona_id=? AND qq_member IS NULL AND $_eligible',
                [safePersona.id],
              )).single['n']
              as int;
      // SQLite versions prior to 3.25 do not have LAG(). Encode just one ASCII
      // character per role and count transitions in SQL, not ChatMessage objects.
      final row = (await txn.rawQuery(
        "SELECT length(s) AS n, CASE WHEN length(s)=0 THEN 0 ELSE 1 + "
        "(length(s)-length(replace(s,'UA','')) + length(s)-length(replace(s,'AU','')))/2 END AS turns "
        "FROM (SELECT COALESCE(group_concat(r,''),'') AS s FROM "
        "(SELECT CASE role WHEN 'user' THEN 'U' ELSE 'A' END AS r FROM messages "
        "WHERE persona_id=? AND qq_member IS NULL AND $_eligible$scope ORDER BY created_at,rowid))",
        args,
      )).single;
      return (
        totalValidMessages: total,
        uncompressedMessages: row['n'] as int,
        rawTurns: row['turns'] as int,
      );
    });
  }
}
