import 'dart:convert';

import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/cloud_sync_models.dart';
import 'package:dear_friend/data/models/context_summary_chunk.dart';
import 'package:dear_friend/data/models/im_channel_binding.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/im/im_channel_adapter.dart';
import 'package:dear_friend/services/im/im_channel_manager.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Adapter extends Fake implements ImChannelAdapter {
  @override
  Future<void> sendTyping(ImReplyTarget target, {required bool isTyping}) async {}

  @override
  Future<void> sendText(ImReplyTarget target, String text, {int sequence = 1}) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppState state;
  late ImChannelManager manager;
  late LocalStore store;
  late String id;
  late List<String> chats;
  late List<String> extractions;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    store = LocalStore(db, secretStore: InMemorySecretStore());
    manager = ImChannelManager(delayFn: (_) async {});
    chats = [];
    extractions = [];
    final model = MockClient((request) async {
      final messages = jsonDecode(utf8.decode(request.bodyBytes))['messages'] as List;
      final body = jsonEncode(messages);
      String reply;
      if (messages.first['content'].contains('sourceQuote')) {
        extractions.add(body);
        final data = jsonDecode(messages.last['content']);
        final evidence = (data['history'] as List).firstWhere((m) => m['speaker'] == 'user');
        reply = jsonEncode({
          'summary': 'group-only-summary',
          'memories': [{
            'content': 'fact-${evidence['text']}', 'category': '偏好', 'importance': 'core',
            'sourceId': evidence['id'], 'sourceQuote': evidence['text'],
          }],
        });
      } else {
        chats.add(body);
        reply = 'answer-${chats.length}';
      }
      return http.Response(jsonEncode({'choices': [
        {'message': {'content': reply}},
      ]}), 200, headers: {'content-type': 'application/json; charset=utf-8'});
    });
    state = AppState(store: store, chatService: OpenAiChatService(client: model),
        imChannelManager: manager);
    addTearDown(() async {
      await state.chatUnreadSettled;
      state.dispose();
      await db.close();
      model.close();
    });
    await state.initialize();
    id = state.activePersonaId!;
    await state.saveProvider(const ApiProviderConfig(
      id: 'test', name: 'Test', baseUrl: 'https://fixture.invalid/v1',
      apiKey: 'fixture-key', model: 'test',
    ));
    await state.setAutoMemorySettings(enabled: false, interval: 2);
    await state.savePersona(state.activePersona!.copyWith(userNickname: 'private-nickname'));
    await state.updateConversationSummary('private-summary');
    await state.saveMemory(MemoryItem(id: 'mine', personaId: id, pinned: true,
        content: 'private-fact', createdAt: DateTime.now()));
  });

  Future<void> send(String sender, String text, {String? group = 'group-one',
      String channel = 'channel-one', ImChannelType type = ImChannelType.qqOfficial}) async {
    final now = DateTime.now();
    final binding = ImChannelBinding(id: channel, personaId: id, type: type,
        pacingMode: ImPacingMode.singleMessage, createdAt: now, updatedAt: now);
    await manager.onInboundMessage!(binding, _Adapter(), ImInboundMessage(
      channelId: channel, personaId: id, channelType: type, messageId: text, text: text,
      target: ImReplyTarget(senderId: sender, groupId: group), receivedAt: now,
    ));
    expect(state.messages.last.isError, isFalse);
  }

  for (final type in [ImChannelType.qqOfficial, ImChannelType.oneBotV11]) {
    test('$type isolates group history, summaries, extraction, recall and private chats', () async {
      await send('sender-a', '喜欢咖啡', type: type);
      await send('sender-b', '不喜欢咖啡', type: type);
      expect(chats.last, isNot(contains('answer-1')));
      expect(await state.extractMemoriesNow(), 2);
      expect(extractions, hasLength(2));
      for (final request in extractions) {
        expect(request.contains('answer-1'), isNot(request.contains('answer-2')));
        expect(request, isNot(contains('private-')));
      }
      expect(state.activePersona!.conversationSummary, 'private-summary');
      expect(state.memories.any((m) => m.isPendingConflict), isFalse);
      await send('sender-a', '我喜欢什么', type: type);
      expect(chats.last, contains('fact-喜欢咖啡'));
      expect(chats.last, isNot(contains('不喜欢咖啡')));
      expect(chats.last, contains('answer-1'));
      expect(chats.last, isNot(contains('answer-2')));
      await send('sender-b', '我的偏好呢', type: type);
      expect(chats.last, contains('fact-不喜欢咖啡'));
      expect(chats.last, isNot(contains('fact-喜欢咖啡')));
      await send('sender-a', '另一个群', group: 'group-two', type: type);
      await send('sender-a', '另一个连接', channel: 'channel-two', type: type);
      for (final request in chats.skip(4)) {
        expect(request, isNot(contains('咖啡')));
        expect(request, isNot(contains('answer-')));
      }
      for (final request in [...chats, ...extractions]) {
        expect(request, isNot(contains('sender-')));
        expect(request, isNot(contains('group-one')));
        expect(request, isNot(contains('private-')));
      }
      await send('sender-a', 'private-chat', group: null, type: type);
      expect(chats.last, contains('private-summary'));
      expect(chats.last, contains('private-nickname'));
      expect(chats.last, contains('private-fact'));
      expect(chats.last, isNot(contains('咖啡')));
      expect(chats.last, isNot(contains('answer-')));
      expect(chats.last, isNot(contains('group-only-summary')));
    });
  }

  test('identical facts survive per member, manual drafts and backup round trips', () async {
    await send('a', '喜欢骑车');
    await send('b', '喜欢骑车');
    expect(await state.extractMemoriesNow(), 2);
    final facts = state.memories.where((m) => m.qqMember != null).toList();
    expect(facts.map((m) => m.qqMember!.senderId).toSet(), {'a', 'b'});
    final source = await store.getMemoryOriginal(facts.first);
    final draft = (await state.memoryDraftFromMessage(source!))!;
    expect(draft.qqMember, facts.first.qqMember);
    expect(await state.saveMemory(draft.copyWith(content: '手动记忆', pinned: true)), isTrue);
    final copy = ChatMessage.fromJson(source.toJson());
    expect(copy.qqMember, draft.qqMember);
    expect(copy.content, source.content);
    expect(copy.isModelContextAllowed, isTrue);
    expect(source.toJson()['content'], isEmpty);
    expect(facts.first.toJson()['enabled'], isFalse);
    final restored = MemoryItem.fromJson(facts.first.toJson());
    expect(restored.qqMember, draft.qqMember);
    expect(restored.enabled, isTrue);
    await store.clearMessages(id);
    await send(draft.qqMember!.senderId, '骑车');
    expect(chats.last, contains('手动记忆'));
    expect(chats.last, contains('fact-喜欢骑车'));
    await send(facts.last.qqMember!.senderId, '骑车');
    expect(chats.last, isNot(contains('手动记忆')));
    expect(chats.last, contains('fact-喜欢骑车'));
  });

  test('automatic extraction counts completed replies per member', () async {
    await state.setAutoMemorySettings(enabled: true, interval: 2);
    await send('a', '喜欢喝茶');
    await send('b', '喜欢看书');
    expect(await store.pendingQqTurns(id, minimum: 2), isEmpty);
    expect(extractions, isEmpty);
    await send('a', '今天喝茶');
    for (var i = 0; i < 200; i++) {
      if (!state.isExtractingMemory && (await store.pendingQqTurns(id)).length == 1) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(extractions.single, contains('喜欢喝茶'));
    expect(extractions.single, isNot(contains('喜欢看书')));
    expect((await store.pendingQqTurns(id)).keys.single.senderId, 'b');
    expect(state.activePersona!.turnsSinceMemoryExtract, 0);
    expect(state.memories.singleWhere((m) => m.qqMember != null).qqMember!.senderId, 'a');
  });

  test('scoped extraction and sync preserve other members and pending turns', () async {
    await send('alice', '我喜欢骑车');
    await send('bob', '我喜欢游泳');
    final alice = state.messages.firstWhere((m) => m.content == '我喜欢骑车').qqMember!;
    expect(await state.extractMemoriesNow(qqMember: alice), 1);
    expect(extractions.single, isNot(contains('游泳')));
    final snapshot = await store.exportSyncSnapshot(deviceId: 'local');
    await store.applySyncSnapshot(CloudSyncSnapshotPayload.fromJson(snapshot.toJson()));
    expect((await store.pendingQqTurns(id)).keys.single.senderId, 'bob');
    final backup = BackupBundle.fromJsonString((await store.exportBackup()).toPrettyJson());
    await store.importBackup(backup, mode: ImportMode.replace);
    expect((await store.getModelMemories(id, contextInvalidated: false)).single.id, 'mine');
    final fact = (await store.getModelMemories(id, contextInvalidated: false, qqMember: alice)).single;
    expect((await store.getMemoryOriginal(fact))!.qqMember, alice);
    expect((await store.getRecentMessageTurns(id, turnLimit: 1, forModel: true, qqMember: alice))
        .single.content, 'answer-1');
  });

  test('legacy backup stays browseable but never enters new QQ replies or extraction', () async {
    final at = DateTime(2026, 12, 15, 11);
    final lesson = state.activePersona!.copyWith(
      conversationSummary: 'LEGACY_ROLLING_SECRET',
      rollingSummaryAt: at,
    );
    ChatMessage stored(String idSuffix, String text, {String? source}) => ChatMessage(
      id: 'legacy-$idSuffix', personaId: id, role: MessageRole.user,
      content: text, createdAt: at, source: source,
    );
    final ambiguous = stored('qq', 'LEGACY_QQ_CHAT_SECRET', source: 'qq_official');
    final ordinary = stored('private', 'SAFE_LOCAL_CONTEXT');
    final bundle = BackupBundle(
      schemaVersion: 2, exportedAt: at, personas: [lesson],
      messages: [ambiguous, ordinary],
      memories: [MemoryItem(id: 'legacy-fact', personaId: id,
        content: 'LEGACY_EXTRACTED_SECRET', pinned: true, createdAt: at)],
      contextSummaries: [ContextSummaryChunk(id: 'legacy-chunk', personaId: id,
        summary: 'LEGACY_COMPRESSED_SECRET', fromCreatedAt: at,
        toCreatedAt: at, createdAt: at, messageCount: 2)],
    );
    await state.restoreBackup(bundle);
    expect(state.activePersona!.hasBlockedLegacyQqSummary, isTrue);
    expect((await store.getChatMessage(id, ambiguous.id))!.content, ambiguous.content);
    expect((await store.getContextSummaries(id)).single.summary, 'LEGACY_COMPRESSED_SECRET');
    expect((await store.getMemories(id)).singleWhere((m) => m.id == 'legacy-fact').qqLegacyUnsafe, isTrue);

    // Both adapters' new direct events can still steer their own reply.
    await send('new-qq', 'SAFE_QQ_DIRECT', group: null);
    expect(chats.last, contains('SAFE_QQ_DIRECT'));
    await send('new-onebot', 'SAFE_ONEBOT_DIRECT', group: null, type: ImChannelType.oneBotV11);
    expect(chats.last, contains('SAFE_ONEBOT_DIRECT'));
    expect(chats.last, contains('SAFE_QQ_DIRECT'));
    expect(chats.last, contains('SAFE_LOCAL_CONTEXT'));
    expect(chats.last, isNot(contains('LEGACY_')));
    expect(await state.extractMemoriesNow(), 1);
    expect(extractions.single, contains('SAFE_ONEBOT_DIRECT'));
    expect(extractions.single, isNot(contains('LEGACY_')));

    // Deleting the unresolved source cannot reactivate its old derivatives.
    await store.deleteMessage(ambiguous.id);
    expect((await store.getPersona(id))!.qqLegacyGuarded, isTrue);
    await send('new-qq', 'NEXT_SAFE_QQ_DIRECT', group: null);
    expect(chats.last, isNot(contains('LEGACY_')));
  });

  test('member citations and conflict approvals cannot cross identities', () async {
    await send('a', '喜欢咖啡');
    await send('b', '喜欢茶');
    final a = state.messages.firstWhere((m) => m.content == '喜欢咖啡');
    final b = state.messages.firstWhere((m) => m.content == '喜欢茶');
    final draft = (await state.memoryDraftFromMessage(a))!;
    final wrongSource = draft.copyWith(source: MemorySource(b.id, b.createdAt, b.content));
    expect(await state.saveMemory(wrongSource), isFalse);
    expect(await store.insertExtractedMemories(id, [wrongSource]), 0);
    final proposed = draft.copyWith(conflictWithId: 'mine');
    final old = state.memories.singleWhere((m) => m.id == 'mine');
    await store.upsertMemory(proposed);
    final pending = (await store.getMemories(id)).singleWhere((m) => m.id == draft.id);
    expect(await state.resolveMemoryConflict(pending, old, accept: true), isFalse);
    expect((await store.getModelMemories(id, contextInvalidated: false)).single.archivedAt, isNull);
  });
}
