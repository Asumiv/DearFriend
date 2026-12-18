part of 'local_store.dart';

typedef _AlbumPath = ({int index, String path});

mixin _ChatAlbumQueries on _MessageHistoryQueries {
  /// Read bounded slices from the photo-only timeline, newest source first
  /// and in displayed attachment order within a source. No message bodies
  /// are projected, and JSON1 is not required on the platform SQLite.
  Future<ChatAlbumPage> getChatAlbumPage(
    String personaId, {
    ChatAlbumCursor? after,
    int limit = 40,
  }) async {
    if (limit < 1 || limit > 200) {
      throw RangeError.range(limit, 1, 200, 'limit');
    }
    if (after != null && after.personaId != personaId) {
      throw ArgumentError('An album cursor belongs to one friend');
    }
    return (await _db).transaction((txn) async {
      final entries = <ChatAlbumEntry>[];
      ChatAlbumCursor? lastEntry;
      ChatAlbumCursor? boundary = after;
      var rowsLeft = limit * 2 + 8;

      Future<List<Map<String, Object?>>> query(
        String range,
        List<Object> args,
        int size,
      ) async {
        final rows = await txn.rawQuery(
          '''
          SELECT id,created_at,rowid AS album_rowid,image_paths
          FROM messages INDEXED BY ${DatabaseHelper.chatAlbumIndex}
          WHERE persona_id=? AND ${DatabaseHelper.chatAlbumCandidateSql} $range
          ORDER BY created_at DESC,rowid DESC LIMIT ?
        ''',
          [personaId, ...args, size],
        );
        onHistoryPageRead?.call(rows.length);
        rowsLeft -= rows.length;
        return rows;
      }

      ChatAlbumCursor makeCursor(Map<String, Object?> row, {int? nextIndex}) =>
          ChatAlbumCursor(
            personaId: personaId,
            messageId: row['id'] as String,
            createdAtMillis: row['created_at'] as int,
            rowId: row['album_rowid'] as int,
            nextAttachmentIndex: nextIndex,
          );

      // Return true once an extra usable photo proves there is another page.
      bool consume(Map<String, Object?> row, {int startIndex = 0}) {
        final paths = _albumPaths(row['image_paths']);
        for (var i = 0; i < paths.length; i++) {
          final photo = paths[i];
          if (photo.index < startIndex) continue;
          if (entries.length == limit) return true;
          final resume = makeCursor(
            row,
            nextIndex: i + 1 < paths.length ? paths[i + 1].index : null,
          );
          entries.add(
            ChatAlbumEntry(
              messageId: resume.messageId,
              path: photo.path,
              createdAt: DateTime.fromMillisecondsSinceEpoch(
                resume.createdAtMillis,
              ),
              attachmentIndex: photo.index,
            ),
          );
          lastEntry = resume;
        }
        return false;
      }

      ChatAlbumPage result([ChatAlbumCursor? cursor]) => ChatAlbumPage(
        entries: List.unmodifiable(entries),
        nextCursor: cursor,
      );

      if (after?.nextAttachmentIndex case final index?) {
        // If the source vanished/reordered before paging, continue below its
        // old key without ever reusing a replacement row's attachments.
        final resume = after!;
        final rows = await query('AND created_at=? AND rowid=? AND id=?', [
          resume.createdAtMillis,
          resume.rowId,
          resume.messageId,
        ], 1);
        if (rows.isNotEmpty && consume(rows.single, startIndex: index)) {
          return result(lastEntry);
        }
      }

      while (rowsLeft > 0) {
        final requested = (limit - entries.length + 1).clamp(8, 32);
        final take = rowsLeft < requested ? rowsLeft : requested;
        final key = boundary;
        final List<Map<String, Object?>> page;
        if (key == null) {
          page = await query('', const [], take);
        } else {
          // The index has an implicit rowid tail. Seek equal-time rows and
          // older timestamps separately to stay indexed even in huge ties.
          final ties = await query('AND created_at=? AND rowid<?', [
            key.createdAtMillis,
            key.rowId,
          ], take);
          page = ties.length == take
              ? ties
              : [
                  ...ties,
                  ...await query('AND created_at<?', [
                    key.createdAtMillis,
                  ], take - ties.length),
                ];
        }
        for (final row in page) {
          if (consume(row)) return result(lastEntry);
          boundary = makeCursor(row);
        }
        if (page.length < take) return result();
      }

      // Old malformed image lists can be absent from the logical album
      // despite reaching the index. Resume strictly after the examined
      // rows rather than burning through unlimited bad data in one call.
      return result(boundary);
    }, exclusive: false);
  }

  static List<_AlbumPath> _albumPaths(Object? value) {
    if (value is! String) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(value);
    } on FormatException {
      return const [];
    }
    if (decoded is! List) return const [];
    final paths = <_AlbumPath>[];
    var displayIndex = 0;
    for (final raw in decoded) {
      // The legacy bubble parser stringifies non-string values. Count them
      // for index parity, without exposing them as valid attachment paths.
      if (raw is! String) {
        displayIndex++;
        continue;
      }
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      final index = displayIndex++;
      if (!trimmed.contains('\u0000')) {
        paths.add((index: index, path: trimmed));
      }
    }
    return paths;
  }
}
