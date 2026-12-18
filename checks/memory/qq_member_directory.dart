import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('directory spans pages and clear is scoped to the reviewed identities', () async {
    DatabaseHelper.ensurePlatformInitialized();
    final helper = DatabaseHelper(customPath: inMemoryDatabasePath);
    addTearDown(helper.close);
    final store = LocalStore(helper, secretStore: InMemorySecretStore());
    await store.seedDefaultsIfEmpty();
    final friends = await store.getPersonas();
    final owner = friends.first.id;
    final other = friends.last.id;
    QqGroupMember member({String channel = 'bot', String group = '1',
        String sender = 'a', String type = 'onebot_v11'}) =>
        (channelType: type, channelId: channel, groupId: group, senderId: sender);
    final target = member();
    final old = member(sender: 'old');
    final now = DateTime.fromMillisecondsSinceEpoch(1000);
    final batch = (await helper.database).batch();
    for (var i = 0; i < 85; i++) {
      batch.insert('messages', ChatMessage(
        id: 'msg$i', personaId: owner, role: MessageRole.user, content: 'x',
        createdAt: now.add(Duration(seconds: i)),
        qqMember: i == 0 ? old : i < 3 ? target : member(group: '2'),
      ).toDbMap());
    }
    await batch.commit(noResult: true);
    Future<void> note(String id, QqGroupMember? who, {String? persona}) =>
        store.upsertMemory(MemoryItem(id: id, personaId: persona ?? owner,
            qqMember: who, content: id, createdAt: now, archivedAt: id == 'y' ? now : null));
    await note('x', target);
    await note('y', target);
    await note('private', null);
    await note('channel', member(channel: 'other'));
    await note('protocol', member(type: 'qq_official'));
    await note('group', member(group: '2'));
    await note('sender', member(sender: 'b'));
    await note('persona', target, persona: other);
    expect((await store.getMessages(owner)).any((m) => m.qqMember == old), isFalse);
    final rows = await store.qqMemberDirectory(owner);
    expect(rows.length, 6);
    expect(rows.first.member, member(group: '2'));
    expect(rows[1], (member: target, messages: 2, memories: 2,
        lastInteraction: now.add(const Duration(seconds: 2))));
    expect(rows[2], (member: old, messages: 1, memories: 0, lastInteraction: now));
    expect(rows.last.lastInteraction, isNull);
    expect(await store.clearQqMemberMemories(owner, target, {'x', 'stale'}), isFalse);
    expect(await store.clearQqMemberMemories(owner, target, {'x', 'y'}), isTrue);
    final remaining = (await store.getMemories(owner)).map((m) => m.id);
    expect(remaining, containsAll(['private', 'channel', 'protocol', 'group', 'sender']));
    expect(remaining, isNot(contains('x')));
    expect(remaining, isNot(contains('y')));
    expect((await store.getMemories(other)).map((m) => m.id), contains('persona'));
    expect((await store.getTombstones()).map((t) => t.entityId), containsAll(['x', 'y']));
    final after = (await store.qqMemberDirectory(owner))[1];
    expect(after.messages, 2);
    expect(after.memories, 0);
  });
}
