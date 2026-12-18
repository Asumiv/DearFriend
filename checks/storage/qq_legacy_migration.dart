import 'dart:io';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/context_summary_chunk.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_context_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('schema 16 upgrade keeps old QQ data visible but rejects derived model data permanently', () async {
    final dir = await Directory.systemTemp.createTemp(
      'dearfriend-qq-legacy-schema-',
    );
    addTearDown(() async => dir.delete(recursive: true));
    final file = p.join(dir.path, 'synthetic.db');
    final initial = DatabaseHelper(customPath: file);
    final old = LocalStore(initial, secretStore: InMemorySecretStore());
    final at = DateTime(2026, 12, 15, 10);
    Persona persona(String id) => Persona(
      id: id,
      name: id,
      tagline: '',
      greeting: '',
      systemPrompt: '',
      createdAt: at,
      updatedAt: at,
      conversationSummary: 'Rolling $id',
      modelContextBarrier: at,
      rollingSummaryBarrier: at,
      rollingSummaryAt: at,
    );

    for (final id in ['affected', 'unrelated']) {
      await old.upsertPersona(persona(id));
      await old.upsertMemory(
        MemoryItem(
          id: 'fact-$id',
          personaId: id,
          content: 'Fact $id',
          createdAt: at,
        ),
      );
      await old.upsertContextSummary(
        ContextSummaryChunk(
          id: 'chunk-$id',
          personaId: id,
          summary: 'Chunk $id',
          fromCreatedAt: at,
          toCreatedAt: at,
          createdAt: at,
          modelContextBarrier: at,
        ),
      );
    }
    await old.insertMessage(
      ChatMessage(
        id: 'legacy',
        personaId: 'affected',
        role: MessageRole.user,
        content: 'Readable but ambiguous',
        createdAt: at,
        source: 'onebot_v11',
      ),
    );
    await old.insertMessage(
      ChatMessage(
        id: 'local',
        personaId: 'affected',
        role: MessageRole.user,
        content: 'Ordinary saved local history',
        createdAt: at,
        source: null,
      ),
    );
    final oldDb = await initial.database;
    // Keep the real preexisting schema except for columns/indices introduced
    // with scope attribution. Opening through DatabaseHelper runs the DDL.
    for (final index in [
      'idx_messages_model_time',
      'idx_messages_qq_time',
      'idx_memories_qq_time',
      'idx_qq_pending',
    ]) {
      await oldDb.execute('DROP INDEX IF EXISTS $index');
    }
    for (final target in [
      (table: 'messages', column: 'qq_member'),
      (table: 'messages', column: 'qq_turn_pending'),
      (table: 'memories', column: 'qq_member'),
      (table: 'memories', column: 'qq_legacy_unsafe'),
      (table: 'personas', column: 'qq_legacy_guarded'),
    ]) {
      await oldDb.execute(
        'ALTER TABLE ${target.table} DROP COLUMN ${target.column}',
      );
    }
    await oldDb.execute('PRAGMA user_version=16');
    await initial.close();

    final upgraded = DatabaseHelper(customPath: file);
    addTearDown(upgraded.close);
    final store = LocalStore(upgraded, secretStore: InMemorySecretStore());
    expect(
      (await (await upgraded.database).rawQuery('PRAGMA user_version'))
          .single['user_version'],
      18,
    );
    final legacy = await store.getChatMessage('affected', 'legacy');
    expect(legacy!.content, 'Readable but ambiguous');
    expect(legacy.isModelContextAllowed, isFalse);
    final guarded = (await store.getPersona('affected'))!;
    expect(guarded.conversationSummary, 'Rolling affected');
    expect(guarded.hasBlockedLegacyQqSummary, isTrue);
    final chunks = await store.getContextSummaries('affected');
    expect(chunks.single.summary, 'Chunk affected');
    expect(
      ChatContextPolicy.summaries(chunks, guarded.modelContextBarrier),
      isEmpty,
    );
    expect((await store.getMemories('affected')).single.qqLegacyUnsafe, isTrue);
    expect(
      await store.getModelMemories('affected', contextInvalidated: false),
      isEmpty,
    );
    expect(
      (await store.getEffectiveMessageTurns(
        guarded,
        turnLimit: 10,
      )).map((m) => m.id),
      ['local'],
    );
    // A stale save from before an import/guard update cannot undo privacy.
    await store.upsertPersona(persona('affected'));
    await store.upsertMemory(
      MemoryItem(
        id: 'fact-affected',
        personaId: 'affected',
        content: 'Fact affected',
        createdAt: at,
      ),
    );
    expect(
      (await store.getPersona('affected'))!.modelContextBarrier,
      guarded.modelContextBarrier,
    );
    expect((await store.getMemories('affected')).single.qqLegacyUnsafe, isTrue);
    await store.deleteMessage('legacy');
    expect(
      (await store.getPersona('affected'))!.hasBlockedLegacyQqSummary,
      isTrue,
    );
    expect(
      await store.getModelMemories('affected', contextInvalidated: false),
      isEmpty,
    );
    expect((await store.getPersona('unrelated'))!.qqLegacyGuarded, isFalse);
    expect(
      (await store.getModelMemories(
        'unrelated',
        contextInvalidated: false,
      )).single.id,
      'fact-unrelated',
    );
  });
}
