import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _now = DateTime.utc(2026, 12, 18);

Persona _friend(String id) => Persona(
  id: id,
  name: id,
  tagline: '',
  greeting: '',
  systemPrompt: '',
  createdAt: _now,
  updatedAt: _now,
);

ChatMessage _message(
  String id,
  List<String> photos, {
  String personaId = 'a',
  int seconds = 0,
  bool hiddenFromModel = false,
  String? alternativeTo,
  bool isError = false,
}) => ChatMessage(
  id: id,
  personaId: personaId,
  role: MessageRole.assistant,
  content: 'Synthetic content',
  createdAt: _now.add(Duration(seconds: seconds)),
  imagePaths: photos,
  excludedFromContext: hiddenFromModel,
  alternativeToId: alternativeTo,
  isError: isError,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatabaseHelper db;
  late LocalStore store;

  setUp(() async {
    db = DatabaseHelper(customPath: inMemoryDatabasePath);
    store = LocalStore(db, secretStore: InMemorySecretStore());
    addTearDown(db.close);
    await store.upsertPersona(_friend('a'));
    await store.upsertPersona(_friend('b'));
  });

  Future<void> append(ChatMessage row) =>
      store.insertMessage(row, trackUnread: false);

  test(
    'album preserves exact sources, same-time rowid ties and split photo rows',
    () async {
      await append(_message('older', ['chat_images/a/older.png'], seconds: -1));
      await append(
        _message('context-excluded', [
          'chat_images/a/hidden.png',
        ], hiddenFromModel: true),
      );
      final alternative = _message(
        'alternative',
        [
          'chat_images/a/photo-1.png',
          'chat_images/a/photo-1.png',
          'chat_images/a/photo-2.png',
        ],
        hiddenFromModel: true,
        alternativeTo: 'older',
      );
      await append(alternative);
      await append(
        _message(
          'error',
          ['chat_images/a/error.png'],
          seconds: 1,
          isError: true,
        ),
      );
      await append(_message('text-only', [], seconds: 2));
      await append(
        _message(
          'other-photo',
          ['chat_images/b/private.png'],
          personaId: 'b',
          seconds: 3,
        ),
      );

      final first = await store.getChatAlbumPage('a', limit: 2);
      expect(first.entries.map((e) => e.messageId), [
        'alternative',
        'alternative',
      ]);
      expect(first.entries.map((e) => e.attachmentIndex), [0, 1]);
      expect(
        first.entries.map((e) => e.path),
        ['chat_images/a/photo-1.png', 'chat_images/a/photo-1.png'],
        reason: 'distinct occurrences of a shared path retain distinct indexes',
      );
      expect(first.entries.first.createdAt.isAtSameMomentAs(_now), isTrue);
      final second = await store.getChatAlbumPage(
        'a',
        after: first.nextCursor,
        limit: 2,
      );
      expect(second.entries.map((e) => e.messageId), [
        'alternative',
        'context-excluded',
      ]);
      expect(second.entries.map((e) => e.attachmentIndex), [2, 0]);
      final last = await store.getChatAlbumPage(
        'a',
        after: second.nextCursor,
        limit: 2,
      );
      expect(last.entries.map((e) => e.messageId), ['older']);
      expect(last.nextCursor, isNull);

      for (final entry in [
        ...first.entries,
        ...second.entries,
        ...last.entries,
      ]) {
        final window = await store.getMessageWindow(
          'a',
          entry.messageId,
          radius: 0,
        );
        expect(window.single.imagePaths[entry.attachmentIndex], entry.path);
      }
      final copied = alternative.copyWith(
        id: 'copied-branch-row',
        personaId: 'branch',
        clearAlternativeTo: true,
      );
      await store.createChatBranch(_friend('branch'), [copied]);
      final branch = await store.getChatAlbumPage('branch');
      expect(branch.entries.map((e) => e.messageId).toSet(), {
        'copied-branch-row',
      });
      expect(
        (await store.getMessageWindow(
          'branch',
          branch.entries.first.messageId,
        )).single.id,
        copied.id,
      );
      expect(
        (await store.getChatAlbumPage('b')).entries.single.messageId,
        'other-photo',
      );
      await expectLater(
        store.getChatAlbumPage('b', after: first.nextCursor),
        throwsArgumentError,
      );
    },
  );

  test(
    'deleting the cursor source still paginates below its old key',
    () async {
      await append(_message('older-row', ['chat_images/a/stays.png']));
      await append(
        _message('will-delete', [
          'chat_images/a/one.png',
          'chat_images/a/two.png',
        ]),
      );
      final first = await store.getChatAlbumPage('a', limit: 1);
      expect(first.entries.single.messageId, 'will-delete');
      expect(first.nextCursor, isNotNull);
      await store.deleteMessage('will-delete');
      await append(
        _message('replacement', [
          'chat_images/a/next.png',
          'chat_images/a/unseen.png',
        ]),
      );

      final afterDelete = await store.getChatAlbumPage(
        'a',
        after: first.nextCursor,
      );
      expect(afterDelete.entries.map((e) => e.messageId), ['older-row']);
      expect(afterDelete.nextCursor, isNull);
      expect(
        (await store.getChatAlbumPage('a')).entries.first.messageId,
        'replacement',
      );
    },
  );

  test(
    'malformed attachment rows do not stall scrolling or defeat bounded reads',
    () async {
      final database = await db.database;
      await database.transaction((tx) async {
        final batch = tx.batch();
        batch.insert('messages', {
          ..._message('partial', []).toDbMap(),
          'image_paths': jsonEncode([
            '',
            null,
            ' chat_images/a/valid.png ',
            33,
            'chat_images/a/next.png',
          ]),
        });
        for (var n = 0; n < 25; n++) {
          batch.insert('messages', {
            ..._message('bad-$n', []).toDbMap(),
            'image_paths': '{"malformed"',
          });
        }
        await batch.commit(noResult: true);
      });
      var returnedRows = 0;
      store.onHistoryPageRead = (count) => returnedRows += count;
      final first = await store.getChatAlbumPage('a', limit: 2);
      expect(first.entries, isEmpty);
      expect(first.nextCursor, isNotNull);
      expect(returnedRows, lessThanOrEqualTo(12));
      final middle = await store.getChatAlbumPage(
        'a',
        limit: 2,
        after: first.nextCursor,
      );
      expect(middle.entries, isEmpty);
      expect(middle.nextCursor, isNotNull);
      final last = await store.getChatAlbumPage(
        'a',
        limit: 2,
        after: middle.nextCursor,
      );
      expect(last.entries.map((e) => e.path), [
        'chat_images/a/valid.png',
        'chat_images/a/next.png',
      ]);
      expect(last.entries.map((e) => e.attachmentIndex), [1, 3]);
      expect(last.nextCursor, isNull);
    },
  );

  test(
    'partial index seeks across a long chat without reading its message bodies',
    () async {
      final database = await db.database;
      await database.transaction((tx) async {
        final batch = tx.batch();
        for (var n = 0; n < 10000; n++) {
          batch.insert('messages', _message('text-$n', []).toDbMap());
        }
        for (var n = 0; n < 350; n++) {
          batch.insert(
            'messages',
            _message('photo-$n', ['chat_images/a/$n.png']).toDbMap(),
          );
        }
        await batch.commit(noResult: true);
      });
      for (final predicate in [
        'AND created_at=? AND rowid<?',
        'AND created_at<?',
      ]) {
        final explain = await database.rawQuery(
          '''
        EXPLAIN QUERY PLAN SELECT id,created_at,rowid,image_paths
        FROM messages INDEXED BY ${DatabaseHelper.chatAlbumIndex}
        WHERE persona_id=? AND ${DatabaseHelper.chatAlbumCandidateSql} $predicate
        ORDER BY created_at DESC,rowid DESC LIMIT ?
      ''',
          [
            'a',
            _now.millisecondsSinceEpoch,
            if (predicate.contains('rowid')) 10336,
            16,
          ],
        );
        expect(
          explain.map((r) => r['detail']).join(' '),
          contains(DatabaseHelper.chatAlbumIndex),
        );
        expect(
          explain.map((r) => r['detail']).join(' '),
          isNot(contains('TEMP B-TREE')),
        );
      }
      var returnedRows = 0;
      store.onHistoryPageRead = (count) => returnedRows += count;
      final first = await store.getChatAlbumPage('a');
      expect(first.entries, hasLength(40));
      expect(first.entries.first.messageId, 'photo-349');
      expect(first.entries.last.messageId, 'photo-310');
      final older = await store.getChatAlbumPage('a', after: first.nextCursor);
      expect(older.entries.first.messageId, 'photo-309');
      expect(older.entries.last.messageId, 'photo-270');
      expect(returnedRows, lessThanOrEqualTo(96));
    },
  );

  test('opening an existing v15 database only adds the album index', () async {
    final dir = await Directory.systemTemp.createTemp('df_album_upgrade_');
    final disk = p.join(dir.path, 'fixture.sqlite');
    final v15 = DatabaseHelper(customPath: disk);
    final v16 = DatabaseHelper(customPath: disk);
    addTearDown(() async {
      await v15.close();
      await v16.close();
      await dir.delete(recursive: true);
    });

    final oldStore = LocalStore(v15, secretStore: InMemorySecretStore());
    await oldStore.upsertPersona(_friend('a'));
    final picture = _message('already-saved', ['chat_images/a/still-here.png']);
    await oldStore.insertMessage(picture, trackUnread: false);
    final oldDb = await v15.database;
    await oldDb.execute('DROP INDEX ${DatabaseHelper.chatAlbumIndex}');
    await oldDb.execute('PRAGMA user_version=15');
    await v15.close();

    final upgraded = LocalStore(v16, secretStore: InMemorySecretStore());
    final album = await upgraded.getChatAlbumPage('a');
    expect(album.entries.single.messageId, 'already-saved');
    final row = (await upgraded.getMessageWindow('a', 'already-saved')).single;
    expect(row.content, picture.content);
    expect(row.imagePaths, picture.imagePaths);
  });
}
