import 'dart:convert';
import 'dart:typed_data';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/context_summary_chunk.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/chat_draft_store.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _time = DateTime.utc(2026, 12, 1);
int _utf8Size(String value) => utf8.encode(value).length;

Persona _friend(
  String id, {
  bool archived = false,
  String? avatar,
  String summary = '',
}) => Persona(
  id: id,
  name: id.toUpperCase(),
  greeting: '',
  systemPrompt: 'Not part of stored chat payload',
  tagline: '',
  avatarImagePath: avatar,
  conversationSummary: summary,
  roster: FriendRoster(archived: archived),
  createdAt: _time,
  updatedAt: _time,
);

ChatMessage _message(
  String id,
  String owner, {
  required String text,
  List<String> images = const [],
  bool private = false,
  String? alternativeToId,
}) => ChatMessage(
  id: id,
  personaId: owner,
  role: MessageRole.assistant,
  content: text,
  imagePaths: images,
  excludedFromContext: private,
  alternativeToId: alternativeToId,
  createdAt: _time,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DatabaseHelper helper;
  late LocalStore store;
  setUp(() {
    helper = DatabaseHelper(customPath: inMemoryDatabasePath);
    store = LocalStore(helper, secretStore: InMemorySecretStore());
    addTearDown(helper.close);
  });

  test(
    'storage weights count UTF-8 text, evidence and actual draft chunks',
    () async {
      const avatar = 'avatars/archived.png';
      const shared = 'chat_images/shared/media.png';
      const bundleAsset = 'assets/avatars/friend.png';
      const archivePath = r'C:\old\DearFriend\chat_images\friend\old.png';
      const visibleText = '聊天💬\u0000end';
      const archivedText = '备选回答🐋';
      const note = '记忆';
      const evidence = '证据💡';
      const rollup = '概要';
      const compressed = '圧縮済み';
      const draftText = '未发送📷';
      final imagesA = [shared];
      final imagesB = [shared, archivePath];

      await store.upsertPersona(
        _friend('a', avatar: bundleAsset, summary: rollup),
      );
      await store.upsertPersona(_friend('b', archived: true, avatar: avatar));
      await store.upsertPersona(_friend('empty'));
      await store.insertMessage(
        _message('visible', 'a', text: visibleText, images: imagesA),
      );
      await store.insertMessage(
        _message(
          'private-alt',
          'b',
          text: archivedText,
          images: imagesB,
          private: true,
          alternativeToId: 'missing-original',
        ),
      );
      await store.upsertMemory(
        MemoryItem(
          id: 'memory',
          personaId: 'b',
          content: note,
          source: MemorySource('private-alt', _time, evidence),
          createdAt: _time,
        ),
      );
      await store.upsertContextSummary(
        ContextSummaryChunk(
          id: 'chunk',
          personaId: 'a',
          summary: compressed,
          createdAt: _time,
          fromCreatedAt: _time,
          toCreatedAt: _time,
        ),
      );
      final draftBytes = Uint8List(256 * 1024 + 9);
      // The original filename is not filesystem ownership; only the actual
      // persisted chunk bytes contribute to this category.
      const misleadingDraftFilename = 'chat_images/a/not-a-reference.png';
      await store.drafts.save(
        'a',
        ChatDraft(
          text: draftText,
          images: [
            PendingChatImage(
              bytes: draftBytes,
              fileName: misleadingDraftFilename,
            ),
          ],
        ),
        imagesChanged: true,
      );

      final result = await store.inspectStorageDatabase();
      expect(result.databasePath, isNull);
      expect(result.referencesComplete, isTrue);
      final friends = {for (final friend in result.friends) friend.id: friend};
      expect(friends.keys.toSet(), {'a', 'b', 'empty'});
      expect(friends['a']!.name, 'A');
      expect(
        friends['a']!.chatBytes,
        _utf8Size(visibleText) +
            _utf8Size(jsonEncode(imagesA)) +
            _utf8Size(rollup) +
            _utf8Size(compressed) +
            _utf8Size(draftText) +
            draftBytes.length,
      );
      expect(friends['a']!.memoryBytes, 0);
      expect(
        friends['b']!.chatBytes,
        _utf8Size(archivedText) + _utf8Size(jsonEncode(imagesB)),
      );
      expect(friends['b']!.memoryBytes, _utf8Size(note) + _utf8Size(evidence));
      expect(friends['empty']!.chatBytes, 0);
      expect(result.mediaOwners, {
        avatar: {'b'},
        bundleAsset: {'a'},
        shared: {'a', 'b'},
        archivePath: {'b'},
      });
      expect(result.mediaOwners.containsKey(misleadingDraftFilename), isFalse);
    },
  );

  test('path projection crosses multiple keyset pages and fails closed on corruption', () async {
    await store.upsertPersona(_friend('friend', avatar: 'avatars/profile.png'));
    final db = await helper.database;
    await db.transaction((tx) async {
      final batch = tx.batch();
      for (var i = 0; i < 530; i++) {
        final msg = _message(
          'm$i',
          'friend',
          text: 'omitted',
          images: ['chat_images/friend/$i.png'],
        );
        batch.insert('messages', msg.toDbMap());
      }
      await batch.commit(noResult: true);
    });
    final complete = await store.inspectStorageDatabase();
    expect(complete.referencesComplete, isTrue);
    expect(complete.mediaOwners.length, 531);
    expect(complete.mediaOwners['chat_images/friend/255.png'], {'friend'});
    expect(complete.mediaOwners['chat_images/friend/256.png'], {'friend'});
    expect(complete.mediaOwners['chat_images/friend/529.png'], {'friend'});

    final corrupt = _message('corrupt', 'friend', text: 'test');
    final partial = _message('partially-correct', 'friend', text: 'test');
    await db.insert('messages', {
      ...corrupt.toDbMap(),
      'image_paths': '["not-closed"',
    });
    await db.insert('messages', {
      ...partial.toDbMap(),
      'image_paths': jsonEncode([r'chat_images\friend\legacy.png', 123, '']),
    });
    final incomplete = await store.inspectStorageDatabase();
    expect(incomplete.referencesComplete, isFalse);
    expect(incomplete.mediaOwners['chat_images/friend/529.png'], {'friend'});
    expect(incomplete.mediaOwners[r'chat_images\friend\legacy.png'], {
      'friend',
    });
    expect(incomplete.mediaOwners.containsKey('123'), isFalse);
  });
}
