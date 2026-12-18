import 'dart:io';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/cloud_sync_models.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../providers/provider_routing_runtime.dart' show Harness, answer;

ChatMessage _message(
  String id,
  String owner,
  DateTime time, {
  MessageRole role = MessageRole.assistant,
  String? source,
  bool isError = false,
  String? alternativeTo,
  String content = 'genuine message',
}) => ChatMessage(
  id: id,
  personaId: owner,
  role: role,
  createdAt: time,
  content: content,
  source: source,
  isError: isError,
  alternativeToId: alternativeTo,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'navigation alone never reads an incoming assistant or IM message',
    () async {
      final h = Harness((_) => answer('done'));
      await h.open();
      addTearDown(h.close);
      final state = h.state;
      final active = state.activePersonaId!;
      final peer = state.personas.firstWhere((v) => v.id != active).id;
      expect(state.unreadChatCount(active), 0);
      expect(
        state.unreadChatCount(peer),
        0,
        reason: 'preset greetings are not new arrivals',
      );

      final time = DateTime.now();
      await h.store.insertMessage(
        _message('my-turn', peer, time, role: MessageRole.user),
      );
      await h.store.insertMessage(_message('arrival-1', peer, time));
      await h.store.insertMessage(
        _message(
          'im-arrival',
          peer,
          time,
          role: MessageRole.user,
          source: 'onebot_v11',
        ),
      );
      await h.store.insertMessage(_message('error', peer, time, isError: true));
      await h.store.insertMessage(
        _message('alternative', peer, time, alternativeTo: 'arrival-1'),
      );
      await h.store.insertMessage(
        _message('blank', peer, time, content: '\r\n\t'),
      );
      await h.store.insertMessage(
        _message(
          'my-unknown-local',
          peer,
          time,
          role: MessageRole.user,
          source: 'local_care',
        ),
      );
      await state.chatUnreadSettled;
      expect(state.unreadChatCount(peer), 2);
      expect(state.firstUnreadChatId(peer), 'arrival-1');
      await state.markChatReadThrough(peer, 'im-arrival');
      expect(
        state.unreadChatCount(peer),
        2,
        reason: 'inactive chats cannot be marked',
      );
      await state.selectPersona(peer);
      expect(
        state.unreadChatCount(peer),
        2,
        reason: 'being selected does not prove visibility',
      );

      var checks = 0;
      await state.markChatReadThrough(
        peer,
        'im-arrival',
        mayMarkRead: () => ++checks < 4,
      );
      expect(
        checks,
        4,
        reason: 'visibility checked again after SQLite writes, before commit',
      );
      expect(state.unreadChatCount(peer), 2);
      expect(
        (await h.store.getChatUnreadStatuses())[peer]?.count,
        2,
        reason: 'if app loses visibility during the write it rolls back',
      );

      await state.markChatReadThrough(
        peer,
        'arrival-1',
        mayMarkRead: () => true,
      );
      expect(state.unreadChatCount(peer), 1);
      expect(
        state.firstUnreadChatId(peer),
        'im-arrival',
        reason: 'same-time later row untouched',
      );
      await state.markChatReadThrough(peer, 'im-arrival');
      expect(state.unreadChatCount(peer), 0);
      expect(state.firstUnreadChatId(peer), isNull);
    },
  );

  test(
    'migration ignores existing history; unread state survives SQLite reopen',
    () async {
      final dir = await Directory.systemTemp.createTemp('dear_friend_unread_');
      final path = p.join(dir.path, 'test.sqlite');
      final initial = DatabaseHelper(customPath: path);
      final old = LocalStore(initial, secretStore: InMemorySecretStore());
      final owner = LocalStore.defaultDaFeiYuId;
      final time = DateTime.now().subtract(const Duration(minutes: 1));
      await old.seedDefaultsIfEmpty();
      await old.insertMessage(_message('v14-assistant', owner, time));

      // This is the previous schema shape: all chat data remains, but there are
      // no v15-only receipt tables or update trigger.
      final db = await initial.database;
      await db.execute('DROP TRIGGER chat_unread_after_message_update');
      await db.execute('DROP TABLE chat_unread_messages');
      await db.execute('DROP TABLE chat_read_cursors');
      await db.execute('PRAGMA user_version = 14');
      await initial.close();

      final upgraded = DatabaseHelper(customPath: path);
      final current = LocalStore(upgraded, secretStore: InMemorySecretStore());
      final reopened = DatabaseHelper(customPath: path);
      addTearDown(() async {
        await upgraded.close();
        await reopened.close();
        await dir.delete(recursive: true);
      });
      expect(await current.getChatUnreadStatuses(), isEmpty);
      expect(
        (await current.getMessages(owner)).any((m) => m.id == 'v14-assistant'),
        isTrue,
      );
      final migrated = await (await upgraded.database).query(
        'chat_read_cursors',
        where: 'persona_id=?',
        whereArgs: [owner],
      );
      expect(migrated, hasLength(1));

      final freshTime = DateTime.now();
      await current.insertMessage(_message('new-a', owner, freshTime));
      await current.insertMessage(_message('new-b', owner, freshTime));
      expect(await current.markChatReadThrough(owner, 'new-a'), isTrue);
      await upgraded.close();

      final restored = LocalStore(reopened, secretStore: InMemorySecretStore());
      final unread = (await restored.getChatUnreadStatuses())[owner]!;
      expect(unread.count, 1);
      expect(unread.firstId, 'new-b');
      final receipt = (await (await reopened.database).query(
        'chat_read_cursors',
        where: 'persona_id=?',
        whereArgs: [owner],
      )).single;
      expect(receipt['message_id'], 'new-a');
      await restored.deleteMessage('new-a');
      expect((await restored.getChatUnreadStatuses())[owner]?.count, 1);
      expect(await restored.markChatReadThrough(owner, 'new-a'), isFalse);
    },
  );

  test('sync/merge preserve matching unread IDs; historical imports do not add unread', () async {
    final h = Harness((_) => answer('done'));
    await h.open();
    addTearDown(h.close);
    final store = h.store;
    final owner = h.state.activePersonaId!;
    final time = DateTime.now();
    final unread = _message('pending-id', owner, time);
    final acked = _message('read-id', owner, time);
    final history = _message(
      'synced-history',
      owner,
      time.add(const Duration(seconds: 2)),
    );
    await store.insertMessage(acked);
    await store.insertMessage(unread);
    await store.markChatReadThrough(owner, acked.id);
    final old = await store.exportSyncSnapshot(deviceId: 'local-test');
    final incoming = CloudSyncSnapshotPayload(
      exportedAt: time,
      deviceId: 'other-device',
      personas: old.personas,
      messages: [...old.messages.reversed, history],
      memories: old.memories,
      contextSummaries: old.contextSummaries,
      tombstones: old.tombstones,
    );
    await store.applySyncSnapshot(incoming);
    expect(await store.getChatUnreadStatuses(personaId: owner), {
      owner: (count: 1, firstId: unread.id),
    });
    expect(incoming.toJson().containsKey('chatReadCursors'), isFalse);
    final merged = BackupBundle(
      exportedAt: time,
      personas: old.personas,
      messages: [
        unread.copyWith(
          content: 'edited on backup',
          updatedAt: time.add(const Duration(seconds: 4)),
        ),
        _message('backup-history', owner, time.add(const Duration(seconds: 3))),
      ],
      memories: const [],
    );
    await store.importBackup(merged);
    expect(await store.getChatUnreadStatuses(personaId: owner), {
      owner: (count: 1, firstId: unread.id),
    });
    await store.deleteSelectedChatMessages(owner, {unread.id});
    expect(await store.getChatUnreadStatuses(personaId: owner), isEmpty);
    await store.insertMessage(_message('later-real-arrival', owner, time));
    expect(
      (await store.getChatUnreadStatuses(personaId: owner))[owner]?.count,
      1,
    );
    await store.importBackup(merged, mode: ImportMode.replace);
    expect(await store.getChatUnreadStatuses(personaId: owner), isEmpty);
  });
}
