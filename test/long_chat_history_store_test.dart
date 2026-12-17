import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(DatabaseHelper.ensurePlatformInitialized);
  late DatabaseHelper helper;
  late LocalStore store;
  late Database db;
  late Persona persona;
  setUp(() async {
    helper = DatabaseHelper(customPath: inMemoryDatabasePath);
    store = LocalStore(helper, secretStore: InMemorySecretStore());
    db = await helper.database;
    final now = DateTime.fromMillisecondsSinceEpoch(1000);
    persona = Persona(
      id: 'A',
      name: 'A',
      tagline: '',
      systemPrompt: '',
      greeting: '',
      createdAt: now,
      updatedAt: now,
    );
    await store.upsertPersona(persona);
    await store.upsertPersona(persona.copyWith(id: 'B', name: 'B'));
  });
  tearDown(() => helper.close());

  Future<void> seed(int n, {bool allTied = false}) async {
    // All ties is intentional: rowid rather than UUID or timestamp is the
    // pre-existing ordering for imports and alternate versions.
    await db.execute(
      '''
      WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM seq WHERE n<?)
      INSERT INTO messages(id,persona_id,role,content,created_at,updated_at)
      SELECT 'm'||n,'A',CASE WHEN n%2=1 THEN 'user' ELSE 'assistant' END,
             'fixture locally generated '||n,${allTied ? '1000' : '1000+n/17'},1000 FROM seq''',
      [n],
    );
  }

  for (final size in [10000, 50000, 100000]) {
    test('bounded indexed long-chat reads at $size messages', () async {
      await seed(size, allTied: true);
      final timings = <String, int>{};
      final rowCounts = <String, int>{};
      Future<T> time<T>(String label, Future<T> Function() read) async {
        var rows = 0;
        store.onHistoryPageRead = (count) => rows += count;
        final sw = Stopwatch()..start();
        try {
          return await read();
        } finally {
          timings[label] = sw.elapsedMicroseconds;
          rowCounts[label] = rows;
          store.onHistoryPageRead = null;
        }
      }

      final first = await time('tail80', () => store.getMessages('A'));
      expect(first.length, 80);
      expect(first.last.id, 'm$size');
      expect(first.first.id, 'm${size - 79}');
      final older = await time(
        'older50',
        () => store.getMessagePage('A', before: first.first, limit: 50),
      );
      expect(older.map((m) => m.id), [
        for (int n = size - 129; n <= size - 80; n++) 'm$n',
      ]);
      final hit = await time(
        'search51',
        () => store.getMessageWindow('A', 'm${size ~/ 2}'),
      );
      expect(hit.map((m) => m.id), [
        for (int n = size ~/ 2 - 25; n <= size ~/ 2 + 25; n++) 'm$n',
      ]);
      final next = await store.getMessagePage('A', after: hit.last, limit: 50);
      expect(next.first.id, 'm${size ~/ 2 + 26}');
      final mapped = await store.getMessagesByIds('A', [
        first.last.id,
        hit.first.id,
        first.first.id,
      ]);
      expect(mapped.keys, [hit.first.id, first.first.id, first.last.id]);

      final marked = persona.copyWith(
        compressedUntilMessageId: 'm${size - 75}',
        compressedUntilTime: persona.createdAt,
      );
      final hot = await time(
        'request60',
        () => store.getEffectiveMessageTurns(marked, turnLimit: 60),
      );
      expect(hot.map((m) => m.id), [
        for (int n = size - 59; n <= size; n++) 'm$n',
      ]);
      final batch = await time(
        'compression20',
        () => store.getEffectiveMessageTurns(
          marked,
          turnLimit: 20,
          oldestFirst: true,
        ),
      );
      expect(batch.map((m) => m.id), [
        for (int n = size - 74; n <= size - 55; n++) 'm$n',
      ]);
      expect(rowCounts['tail80'], 80);
      expect(rowCounts['older50'], 50);
      expect(rowCounts['search51'], 50); // Plus the one PK target lookup.
      expect(rowCounts['request60'], lessThanOrEqualTo(128));
      expect(rowCounts['compression20'], lessThanOrEqualTo(128));

      final counts = await store.getContextHistoryCounts(marked);
      expect(counts, (
        totalValidMessages: size,
        uncompressedMessages: 75,
        rawTurns: 75,
      ));
      expect(
        await store.getEffectiveMessageTurns(
          marked.copyWith(compressedUntilMessageId: 'deleted-id'),
          turnLimit: 60,
        ),
        isEmpty,
      );
      final queryPlan = (await db.rawQuery(
        'EXPLAIN QUERY PLAN SELECT * FROM messages '
        'WHERE persona_id=? AND created_at=? AND rowid<? ORDER BY rowid DESC LIMIT 50',
        ['A', 1000, size ~/ 2],
      )).map((r) => r['detail']).join();
      expect(queryPlan, contains('idx_messages_persona_time'));
      expect(queryPlan, contains('rowid<'));
      final barrierPlan = (await db.rawQuery(
        "EXPLAIN QUERY PLAN SELECT CASE WHEN updated_at>0 THEN updated_at ELSE created_at END "
        "FROM messages WHERE persona_id=? AND context_excluded=1 AND alternative_to_id IS NULL "
        "AND COALESCE(TRIM(source),'')!='local_care' ORDER BY CASE WHEN updated_at>0 THEN updated_at ELSE created_at END DESC LIMIT 1",
        ['A'],
      )).map((r) => r['detail']).join();
      expect(barrierPlan, contains('idx_messages_private_barrier'));

      final all = await time(
        'fullReference',
        () => store.getAllPersonaMessages('A'),
      );
      expect(all.length, size);
      expect(first.map((m) => m.id), all.skip(size - 80).map((m) => m.id));
      // ignore: avoid_print
      print('LONG_CHAT size=$size microseconds=$timings pageRows=$rowCounts');
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  test(
    'no gaps at ties; full backup and exact prefix keep excluded versions',
    () async {
      await seed(222);
      await db.rawUpdate(
        "UPDATE messages SET context_excluded=1, alternative_to_id='m5',reply_to_message_id='m2' WHERE id='m6'",
      );
      final pages = <ChatMessage>[];
      var page = await store.getMessagePage('A', limit: 80);
      while (page.isNotEmpty) {
        pages.insertAll(0, page);
        page = await store.getMessagePage('A', before: page.first, limit: 50);
      }
      expect(pages.map((m) => m.id), [for (int i = 1; i <= 222; i++) 'm$i']);
      final branch = await store.getMessagePrefix('A', pages[27]);
      expect(branch.length, 28);
      expect(branch[5].excludedFromContext, true);
      expect(branch[5].alternativeToId, 'm5');
      expect(branch[5].replyToMessageId, 'm2');
      final bundle = await store.exportBackup();
      expect(bundle.messages.length, 222);
      expect(bundle.messages[5].id, 'm6');
      expect(
        (await store.getEffectiveMessageTurns(persona, turnLimit: 0)).length,
        221,
      );
      expect(await store.getMessageWindow('B', 'm28'), isEmpty);
      expect(await store.getMessagePage('B', before: pages[30]), isEmpty);
    },
  );

  test('privacy boundary and revisions reflect edits/imports but not unrelated friends', () async {
    await seed(4);
    final a = await store.historyRevisionFor('A'),
        b = await store.historyRevisionFor('B');
    await db.rawUpdate(
      "UPDATE messages SET image_paths='[\"one.jpg\"]' WHERE id='m3'",
    );
    expect(await store.historyRevisionFor('A'), greaterThan(a));
    expect(await store.historyRevisionFor('B'), b);
    await db.rawDelete("DELETE FROM messages WHERE id='m4'");
    expect((await store.getCurrentVisionMessages('A')).single.id, 'm3');
    await db.rawInsert(
      "INSERT INTO messages(id,persona_id,role,content,created_at,context_excluded) "
      "VALUES ('hidden','A','user','private',2000,1)",
    );
    expect(await store.getCurrentVisionMessages('A'), isEmpty);
    expect(
      (await store.inferredModelContextBarrier('A'))!.millisecondsSinceEpoch,
      2000,
    );
    expect(
      (await store.getEffectiveMessageTurns(
        persona,
        turnLimit: 60,
      )).any((m) => m.id == 'hidden'),
      false,
    );
    final before = await store.historyRevisionFor('A');
    await store.upsertPersona(persona.copyWith(id: 'B', name: 'changed'));
    expect(await store.historyRevisionFor('A'), before);
    await db.rawUpdate("UPDATE messages SET persona_id='B' WHERE id='hidden'");
    expect(await store.historyRevisionFor('A'), greaterThan(before));
    expect((await store.getCurrentVisionMessages('A')).single.id, 'm3');
    final previouslyOwnedByB = await store.historyRevisionFor('B');
    await db.rawInsert(
      "INSERT OR REPLACE INTO messages(id,persona_id,role,content,created_at) "
      "VALUES ('hidden','A','user','back in A',3000)",
    );
    expect(
      await store.historyRevisionFor('B'),
      greaterThan(previouslyOwnedByB),
    );
    expect(await store.unreferencedChatImagePaths(['one.jpg', 'gone.jpg']), {
      'gone.jpg',
    });
  });

  test(
    'complete logical turns can span page sizes without crossing watermark',
    () async {
      await seed(400, allTied: true);
      await db.rawUpdate("UPDATE messages SET role='assistant' WHERE id!='m1'");
      final hot = await store.getEffectiveMessageTurns(persona, turnLimit: 1);
      expect(hot.length, 399);
      final marked = persona.copyWith(
        compressedUntilMessageId: 'm299',
        compressedUntilTime: persona.createdAt,
      );
      expect(
        (await store.getEffectiveMessageTurns(marked, turnLimit: 1)).length,
        101,
      );
      expect(
        (await store.getEffectiveMessageTurns(
          marked,
          turnLimit: 1,
          oldestFirst: true,
        )).length,
        101,
      );
    },
  );
}
