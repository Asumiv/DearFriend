part of 'local_store.dart';

/// Scheduling consent is local device state, not part of cloud sync or backup.
extension CareStore on LocalStore {
  Future<CarePreferences> carePreferences(String personaId) async =>
      _readCarePrefs(await _db, personaId);

  Future<CarePreferences> _readCarePrefs(DatabaseExecutor db, String id) async {
    final rows = await db.query(
      'care_preferences',
      where: 'persona_id=?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty
        ? const CarePreferences()
        : CarePreferences.fromMap(rows.first);
  }

  Future<void> saveCarePreferences(String id, CarePreferences prefs) async {
    if ([prefs.startHour, prefs.endHour].any((v) => v < 0 || v > 23)) {
      throw ArgumentError('hour');
    }
    final db = await _db;
    await db.transaction((txn) async {
      await txn.insert('care_preferences', {
        'persona_id': id,
        'detect_events': prefs.detectEvents ? 1 : 0,
        'start_hour': prefs.startHour,
        'end_hour': prefs.endHour,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (!prefs.detectEvents) {
        await txn.delete('care_events', where: 'persona_id=?', whereArgs: [id]);
      }
    });
  }

  Future<bool> proposeCareEvent(ChatMessage msg) async {
    if (msg.role != MessageRole.user || msg.isError || msg.isFromExternalIm) {
      return false;
    }
    final e = CarePlanner.recognize(msg.id, msg.content, msg.createdAt);
    if (e == null) return false;
    final db = await _db;
    return db.transaction((txn) async {
      final roster = await txn.query('personas', columns: ['roster_meta'], where: 'id=?', whereArgs: [msg.personaId]);
      if (roster.isEmpty || FriendRoster.fromStorage(roster.single['roster_meta']).quiet ||
          !(await _readCarePrefs(txn, msg.personaId)).detectEvents) {
        return false;
      }
      final rows = await txn.query(
        'messages',
        where: 'id=? AND persona_id=?',
        whereArgs: [msg.id, msg.personaId],
        limit: 1,
      );
      if (rows.isEmpty ||
          rows.first['context_excluded'] == 1 ||
          rows.first['content'] != msg.content) {
        return false;
      }
      // Only retain the category and timestamps. No copy of the source text.
      await txn.insert('care_events', {
        'source_id': msg.id,
        'persona_id': msg.personaId,
        'kind': e.kind.name,
        'event_at': e.eventAt.millisecondsSinceEpoch,
        'due_at': e.dueAt.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      return Sqflite.firstIntValue(await txn.rawQuery('SELECT changes()')) == 1;
    });
  }

  /// Check mute/archive at commit time, not only before the HTTP request.
  Future<bool> commitProactiveMessages(String id, List<ChatMessage> messages,
      DateTime at, {required bool manual}) async {
    final db = await _db;
    final sent = await db.transaction((tx) async {
      final rows = await tx.query('personas', where: 'id=?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) return false;
      final friend = Persona.fromDbMap(rows.single);
      if (friend.roster.archived || (!manual && (!friend.proactiveEnabled || friend.roster.muted))) return false;
      for (final m in messages) {
        await tx.insert('messages', m.toDbMap());
        await _recordIncomingChat(tx, m.id);
      }
      await tx.update('personas', {'last_proactive_at': at.millisecondsSinceEpoch,
        'updated_at': at.isAfter(friend.updatedAt) ? at.millisecondsSinceEpoch : friend.updatedAt.millisecondsSinceEpoch},
        where: 'id=?', whereArgs: [id]);
      return true;
    });
    if (sent) {
      onChatUnreadChanged?.call(id);
      _notifyMutated();
    }
    return sent;
  }

  Future<List<CareEvent>> upcomingCare(String id, DateTime now) async {
    final rows = await (await _db).query(
      'care_events',
      where: "persona_id=? AND status IN ('proposed','approved') AND due_at>?",
      whereArgs: [
        id,
        now.subtract(const Duration(days: 1)).millisecondsSinceEpoch,
      ],
      orderBy: 'due_at',
    );
    return rows.map(CareEvent.fromMap).toList();
  }

  /// At most one user-approved commitment, and never an unsolicited schedule.
  Future<void> approveCare(
    String id,
    String sourceId,
    DateTime now, {
    DateTime? due,
  }) async {
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'care_events',
        where: "persona_id=? AND source_id=? AND status='proposed'",
        whereArgs: [id, sourceId],
        limit: 1,
      );
      if (rows.isEmpty) return;
      final e = CareEvent.fromMap(rows.first);
      final when = due ?? e.dueAt;
      if (when.isBefore(e.eventAt) ||
          !when.add(const Duration(days: 1)).isAfter(now)) {
        return;
      }
      await txn.update(
        'care_events',
        {'status': 'approved', 'due_at': when.millisecondsSinceEpoch},
        where: 'source_id=?',
        whereArgs: [sourceId],
      );
    });
  }

  Future<void> changeCareTime(
    String id,
    String source,
    DateTime when,
    DateTime now,
  ) async {
    if (!when.isAfter(now)) {
      throw ArgumentError('Follow-up must be in the future');
    }
    final ms = when.millisecondsSinceEpoch;
    await (await _db).update(
      'care_events',
      {'due_at': ms, 'status': 'proposed'},
      where: "persona_id=? AND source_id=? AND event_at<=? AND status IN ('proposed','approved')",
      whereArgs: [id, source, ms],
    );
  }

  Future<void> cancelCare(String id, String sourceId) async {
    await (await _db).update(
      'care_events',
      {'status': 'cancelled'},
      where:
          "persona_id=? AND source_id=? AND status IN ('proposed','approved')",
      whereArgs: [id, sourceId],
    );
  }

  Future<void> pruneOldCare(DateTime now) async {
    await (await _db).delete(
      'care_events',
      where: 'due_at<=?',
      whereArgs: [now.subtract(const Duration(days: 1)).millisecondsSinceEpoch],
    );
  }

  Future<bool> hasScheduledCare(String id, DateTime now) async {
    final rows = await (await _db).query(
      'care_events',
      columns: ['source_id'],
      where: "persona_id=? AND status='approved' AND due_at>?",
      whereArgs: [
        id,
        now.subtract(const Duration(days: 1)).millisecondsSinceEpoch,
      ],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Consent, source validity, nonresponse guard and message insertion are in
  /// one SQLite transaction: a cancellation cannot race an async model call.
  Future<ChatMessage?> deliverDueCare(
    String id,
    DateTime now,
    String Function(CareKind kind) text, {
    required bool Function() mayDeliver,
  }) async {
    final db = await _db;
    final result = await db.transaction((txn) async {
      final prefs = await _readCarePrefs(txn, id);
      if (!prefs.detectEvents || !prefs.permits(now)) return null;
      final ms = now.millisecondsSinceEpoch;
      final candidates = await txn.query(
        'care_events',
        where: "persona_id=? AND status='approved' AND due_at<=? AND due_at>?",
        whereArgs: [id, ms, ms - const Duration(days: 1).inMilliseconds],
        orderBy: 'due_at',
        limit: 1,
      );
      if (candidates.isEmpty) return null;
      final e = CareEvent.fromMap(candidates.first);
      final src = await txn.query(
        'messages',
        where: 'id=? AND persona_id=? AND role=? AND is_error=0',
        whereArgs: [e.sourceId, id, 'user'],
        limit: 1,
      );
      if (src.isEmpty || src.first['context_excluded'] == 1) return null;
      final ps = await txn.query(
        'personas',
        where: 'id=? AND proactive_enabled=1',
        whereArgs: [id],
        limit: 1,
      );
      if (ps.isEmpty) return null;
      final friend = Persona.fromDbMap(ps.first);
      if (friend.roster.quiet) return null;
      final last = friend.lastProactiveAt;
      if (last != null) {
        if (now.difference(last) < Duration(hours: friend.proactiveIdleHours)) {
          return null;
        }
        final reply = await txn.query(
          'messages',
          columns: ['id'],
          where: "persona_id=? AND role='user' AND is_error=0 AND created_at>?",
          whereArgs: [id, last.millisecondsSinceEpoch],
          limit: 1,
        );
        if (reply.isEmpty) return null;
      }
      final latest = await txn.query(
        'messages',
        columns: ['source'],
        where: 'persona_id=? AND is_error=0',
        whereArgs: [id],
        orderBy: 'created_at DESC',
        limit: 1,
      );
      if (latest.isEmpty ||
          latest.first['source'] == ChatMessage.proactiveSource ||
          latest.first['source'] == ChatMessage.localCareSource ||
          !mayDeliver()) {
        return null;
      }
      final message = ChatMessage(
        id: const Uuid().v4(),
        personaId: id,
        role: MessageRole.assistant,
        content: text(e.kind),
        createdAt: now,
        source: ChatMessage.localCareSource,
        excludedFromContext: true,
      );
      await txn.insert('messages', message.toDbMap());
      await _recordIncomingChat(txn, message.id);
      await txn.update(
        'care_events',
        {'status': 'delivered'},
        where: 'source_id=?',
        whereArgs: [e.sourceId],
      );
      await txn.update(
        'personas',
        {'last_proactive_at': ms, 'updated_at': ms},
        where: 'id=?',
        whereArgs: [id],
      );
      return message;
    });
    if (result != null) {
      onChatUnreadChanged?.call(id);
      _notifyMutated();
    }
    return result;
  }
}
