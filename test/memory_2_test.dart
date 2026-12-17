import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/cloud_sync_models.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/llm_response_utils.dart';
import 'package:dear_friend/services/memory_extractor.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/services/sync/cloud_sync_engine.dart';
import 'package:dear_friend/services/token_estimator.dart';
import 'package:dear_friend/ui/screens/memory_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _now = DateTime(2026, 12, 17, 17);
const _provider = ApiProviderConfig(
  id: 'mock', name: 'Mock', model: 'mock-model',
  baseUrl: 'https://api.example.com/v1', apiKey: 'fake-for-test',
  maxTokens: 80, contextTokenLimit: 4000,
);

Persona _persona([String id = 'p']) => Persona(
  id: id, name: 'Friend', tagline: '', systemPrompt: 'Be kind.',
  greeting: '', humanizedPacing: false, createdAt: _now, updatedAt: _now,
);

ChatMessage _message(String id, String text, {
  String persona = 'p', MessageRole role = MessageRole.user, DateTime? at,
}) => ChatMessage(id: id, personaId: persona, role: role,
    content: text, createdAt: at ?? _now);

MemoryItem _memory(String id, String fact, {
  String persona = 'p', MemoryImportance importance = MemoryImportance.normal,
  MemorySource? source, String? conflictWith, DateTime? expires,
  bool pinned = false, bool enabled = true,
}) => MemoryItem(
  id: id, personaId: persona, content: fact, category: '偏好',
  createdAt: _now, importance: importance, source: source,
  conflictWithId: conflictWith, expiresAt: expires, pinned: pinned, enabled: enabled,
);

MemorySource _source(ChatMessage message, [String? quote]) =>
    MemorySource(message.id, message.createdAt, quote ?? message.content);

LocalStore _store(DatabaseHelper db) =>
    LocalStore(db, secretStore: InMemorySecretStore());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SQLite v8 migration and legacy backup keep original notes without invented sources', () async {
    DatabaseHelper.ensurePlatformInitialized();
    final dir = await Directory.systemTemp.createTemp('df-memory-v8-');
    final path = '${dir.path}${Platform.pathSeparator}v8.db';
    final old = await databaseFactory.openDatabase(path, options: OpenDatabaseOptions(
      version: 8,
      onCreate: (db, _) async {
        await db.execute('CREATE TABLE personas (id TEXT PRIMARY KEY)');
        await db.execute('CREATE TABLE messages (id TEXT PRIMARY KEY, persona_id TEXT NOT NULL, content TEXT NOT NULL)');
        await db.execute('''
          CREATE TABLE memories (id TEXT PRIMARY KEY, persona_id TEXT NOT NULL,
            content TEXT NOT NULL, category TEXT NOT NULL, enabled INTEGER NOT NULL,
            created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)
        ''');
        await db.insert('memories', {
          'id': 'legacy', 'persona_id': 'p', 'content': '旧版喜欢咖啡',
          'category': '偏好', 'enabled': 0,
          'created_at': _now.millisecondsSinceEpoch, 'updated_at': _now.millisecondsSinceEpoch,
        });
      },
    ));
    await old.close();
    final db = DatabaseHelper(customPath: path);
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(path);
      await dir.delete();
    });
    expect(await (await db.database).getVersion(), greaterThanOrEqualTo(9));
    final item = (await _store(db).getMemories('p')).single;
    expect(item.content, '旧版喜欢咖啡');
    expect(item.enabled, isFalse);
    expect(item.importance, MemoryImportance.normal);
    expect(item.source, isNull);
    expect(item.lastUsedAt, isNull);
    final bundle = BackupBundle.fromJson({
      'memories': [{'id': 'old', 'personaId': 'p', 'content': '无来源的旧备份'}],
    });
    expect(bundle.memories.single.source, isNull);
    expect(bundle.memories.single.hasMetadata, isFalse);
  });

  test('round-trip backup preserves V2 fields; a legacy merge cannot unarchive or unpin', () async {
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final restoredDb = DatabaseHelper(customPath: inMemoryDatabasePath);
    addTearDown(db.close);
    addTearDown(restoredDb.close);
    final store = _store(db);
    final restored = _store(restoredDb);
    await store.upsertPersona(_persona());
    final msg = _message('source', '我喜欢喝咖啡，这是确切原文');
    await store.insertMessage(msg);
    final item = _memory('note', '喜欢咖啡', source: _source(msg, '喜欢喝咖啡'),
      importance: MemoryImportance.core, pinned: true).copyWith(
        archivedAt: _now, lastUsedAt: _now.subtract(const Duration(days: 3)),
      );
    await store.upsertMemory(item);
    final bundle = BackupBundle.fromJsonString((await store.exportBackup()).toPrettyJson());
    await restored.importBackup(bundle);
    final roundTrip = (await restored.getMemories('p')).single;
    expect(roundTrip.archivedAt, _now);
    expect(roundTrip.pinned, isTrue);
    expect(roundTrip.importance, MemoryImportance.core);
    expect(roundTrip.source?.text, '喜欢喝咖啡');
    expect(roundTrip.lastUsedAt, item.lastUsedAt);
    expect((await restored.getMemoryOriginal(roundTrip))?.content, msg.content);

    final legacy = BackupBundle.fromJson({
      'personas': [_persona().toJson()],
      'memories': [{
        'id': 'note', 'personaId': 'p', 'enabled': true, 'content': '新版手动改文',
        'createdAt': _now.toIso8601String(),
        'updatedAt': DateTime.now().add(const Duration(days: 10)).toIso8601String(),
      }],
    });
    await restored.importBackup(legacy);
    final merged = (await restored.getMemories('p')).single;
    expect(merged.content, '新版手动改文');
    expect(merged.pinned, isTrue);
    expect(merged.contentEdited, isTrue);
    expect(merged.archivedAt, _now);
    expect(merged.lastUsedAt, item.lastUsedAt);
    await restored.clearMessages('p');
    expect(await restored.getMemoryOriginal(merged), isNull);
    expect((await restored.getMemories('p')).single.source?.createdAt, _now);
  });

  test('extracts exact user evidence, proposes coffee change and expires tomorrow at day end', () async {
    final service = OpenAiChatService(client: MockClient((_) async => http.Response('', 500)));
    final extractor = MemoryExtractor(service);
    final source = _message('new', '最近因为睡眠问题戒掉了咖啡。明天下午有面试。');
    final response = extractor.parseExtractionResponse(
      raw: jsonEncode({'memories': [
        {'content': '最近因为睡眠问题戒掉了咖啡', 'category': '偏好',
          'sourceId': 'new', 'sourceQuote': '因为睡眠问题戒掉了咖啡'},
        {'content': '明天下午有面试', 'category': '约定', 'importance': 'temporary',
          'sourceId': 'new', 'sourceQuote': '明天下午有面试'},
        {'content': '编造引用', 'sourceId': 'new', 'sourceQuote': '从没喝过咖啡'},
        {'content': '助手消息伪造来源', 'sourceId': 'assistant', 'sourceQuote': '我来自助手'},
        {'content': '其他人的内容', 'sourceId': 'other', 'sourceQuote': '这是别人'},
        {'content': '无实际出处', 'sourceId': 'missing', 'sourceQuote': '无实际出处'},
      ]}),
      personaId: 'p',
      existingMemories: [_memory('old', '用户喜欢喝咖啡')],
      sources: {'new': source,
        'assistant': _message('assistant', '我来自助手', role: MessageRole.assistant),
        'other': _message('other', '这是别人', persona: 'not-p'),
      },
    );
    expect(response.newMemories, hasLength(2));
    final proposal = response.newMemories.first;
    expect(proposal.isPendingConflict, isTrue);
    expect(proposal.conflictWithId, 'old');
    expect(proposal.source?.createdAt, _now);
    expect(proposal.source?.text, '因为睡眠问题戒掉了咖啡');
    final temporary = response.newMemories.last;
    final boundary = DateTime(2026, 12, 19);
    expect(temporary.effectiveExpiry, boundary);
    expect(temporary.isUsableAt(boundary.subtract(const Duration(milliseconds: 1))), isTrue);
    expect(temporary.isArchivedAt(boundary), isTrue);
  });

  test('multiple pending updates require fresh review; recurring preference is not lost', () async {
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    addTearDown(db.close);
    final store = _store(db);
    await store.upsertPersona(_persona());
    final sourceA = _message('src-a', '我喜欢喝咖啡');
    final sourceB = _message('src-b', '我因为睡眠问题戒掉了咖啡',
        at: _now.add(const Duration(hours: 1)));
    final sourceC = _message('src-c', '我不再喝咖啡，但能喝一点脱因咖啡',
        at: _now.add(const Duration(hours: 2)));
    final latest = _message('src-last', '我喜欢喝咖啡',
        at: _now.add(const Duration(hours: 3)));
    for (final message in [sourceA, sourceB, sourceC, latest]) {
      await store.insertMessage(message);
    }
    await store.upsertMemory(_memory('a', sourceA.content, source: _source(sourceA)));
    final b = _memory('b', sourceB.content, source: _source(sourceB), conflictWith: 'a');
    final c = _memory('c', sourceC.content, source: _source(sourceC), conflictWith: 'a');
    expect(await store.insertExtractedMemories('p', [b, c]), 2);
    Future<MemoryItem> get(String id) async =>
      (await store.getMemories('p')).singleWhere((m) => m.id == id);
    final old = await get('a');
    final stale = await get('c');
    expect(old.enabled, isTrue);
    expect((await get('b')).isUsableAt(_now), isFalse);
    expect(await store.resolveMemoryConflict(await get('b'), old, accept: true), isTrue);
    expect(await store.resolveMemoryConflict(stale, old, accept: true), isFalse);
    expect((await get('c')).conflictWithId, 'b');

    final inflight = _memory('inflight', '我又开始喜欢喝咖啡了',
        source: _source(latest), conflictWith: 'a');
    expect(await store.insertExtractedMemories('p', [inflight]), 1);
    expect((await get('inflight')).conflictWithId, 'b');
    final revival = _memory('revival', sourceA.content, source: _source(latest), conflictWith: 'a');
    expect(await store.insertExtractedMemories('p', [revival]), 1);
    expect((await get('revival')).conflictWithId, 'b');

    await store.deleteMemory('a');
    final afterDelete = _memory('after-delete', '咖啡偏好再次发生了变化',
        source: _source(latest), conflictWith: 'a');
    expect(await store.insertExtractedMemories('p', [afterDelete]), 1);
    expect((await get('after-delete')).conflictWithId, 'b');
    final sameEvidence = revival.copyWith(id: 'same-old-evidence', source: _source(sourceA));
    expect(await store.insertExtractedMemories('p', [sameEvidence]), 0);

    final expired = _memory('expired-proposal', '咖啡计划取消', source: _source(latest),
        conflictWith: 'b', importance: MemoryImportance.temporary,
        expires: DateTime.now().subtract(const Duration(days: 1)));
    expect(await store.insertExtractedMemories('p', [expired]), 1);
    expect(await store.resolveMemoryConflict(await get('expired-proposal'), await get('b'),
        accept: true), isFalse);

    expect(await store.resolveMemoryConflict(await get('c'), await get('b'),
        accept: false), isTrue);
    expect((await get('b')).isUsableAt(DateTime.now()), isTrue);
    expect((await get('c')).isArchivedAt(DateTime.now()), isTrue);
  });

  test('cloud sync keeps latest use separately and requeues concurrent replacements', () {
    final old = _memory('a', '旧咖啡偏好').copyWith(archivedAt: _now);
    final leftFact = _memory('b', '戒掉咖啡').copyWith(
      resolvedFromId: 'a', updatedAt: _now.add(const Duration(minutes: 1)),
      lastUsedAt: _now.add(const Duration(hours: 1)),
    );
    final rightFact = _memory('c', '改成脱因咖啡').copyWith(
      resolvedFromId: 'a', updatedAt: _now.add(const Duration(minutes: 2)),
    );
    final edited = _memory('editor', '旧文本').copyWith(
      updatedAt: _now, lastUsedAt: _now.add(const Duration(hours: 1)),
    );
    final newer = _memory('editor', '新编辑').copyWith(
      pinned: true, updatedAt: _now.add(const Duration(minutes: 1)),
    );
    CloudSyncSnapshotPayload payload(String device, List<MemoryItem> items) =>
        CloudSyncSnapshotPayload(exportedAt: _now, deviceId: device,
            personas: [_persona()], messages: const [], memories: items);
    final result = CloudSyncEngine.mergeSnapshots(
      local: payload('l', [old, leftFact, edited]),
      remote: payload('r', [old, rightFact, newer]), deviceId: 'l', now: _now,
    );
    final byId = {for (final memory in result.memories) memory.id: memory};
    expect(byId['b']?.conflictWithId, 'c');
    expect(byId['b']?.isUsableAt(_now), isFalse);
    expect(byId['c']?.isUsableAt(_now), isTrue);
    expect(byId['editor']?.content, '新编辑');
    expect(byId['editor']?.pinned, isTrue);
    expect(byId['editor']?.lastUsedAt, edited.lastUsedAt);
  });

  test('local retrieval recognizes 咖啡, respects tiers, expiry and exact outbound budget', () {
    final input = [
      _memory('name', '用户叫真央', importance: MemoryImportance.core),
      _memory('pin', '固定的长期目标', pinned: true),
      _memory('coffee', '喜欢喝黑咖啡'),
      _memory('unrelated', '喜欢独自攀岩'),
      _memory('disabled', '不喜欢苦咖啡', enabled: false),
      _memory('pending', '用户戒掉咖啡', conflictWith: 'coffee'),
      _memory('temporary', '本月的咖啡比赛', importance: MemoryImportance.temporary,
          expires: _now),
      _memory('wrong', '别人的咖啡偏好', persona: 'not-p', pinned: true),
      _memory('oversized', List.filled(5000, '大').join(), pinned: true),
    ];
    var selected = <String>[];
    final persona = _persona().copyWith(conversationSummary: '记录了之前的计划');
    final payload = PromptBuilder.buildRequestMessages(
      persona: persona, memories: input,
      history: [_message('query', '咖啡')], contextLimit: 0,
      contextTokenLimit: 360, now: _now,
      onMemoriesSelected: (ids) => selected = ids,
    );
    expect(selected, ['pin', 'name', 'coffee']);
    expect(payload.first['content'], isNot(contains('之前的计划')));
    expect(payload.first['content'], isNot(contains('固定的长期目标')));
    expect(payload[1]['role'], 'user');
    expect(payload[1]['content'], contains('喜欢喝黑咖啡'));
    expect(payload.last['content'], '咖啡');
    expect(TokenEstimator.estimateMessages(payload),
        lessThanOrEqualTo(360 - ApiProviderConfig.outputTokenBudget(360, null)));
  });

  test('compression can advance past a huge first logical turn within budget', () {
    final huge = List.filled(20000, '很长').join();
    final provider = _provider.copyWith(contextTokenLimit: 350);
    final input = LlmResponseUtils.prepareEvidence(
      provider: provider, requestedOutput: 100,
      system: 'Summarize prior messages as descriptive data.', personaId: 'p',
      oldestFirst: true, memories: const [], summaries: const [],
      history: [_message('huge1', huge), _message('huge2', huge),
        _message('next', 'second turn', role: MessageRole.assistant)],
    );
    expect(input, isNotNull);
    expect(input!.covered.map((m) => m.id).take(2), ['huge1', 'huge2']);
    expect(input.messages.last['content'], contains('truncated'));
    expect(TokenEstimator.estimateMessages(input.messages),
        lessThanOrEqualTo(LlmResponseUtils.inputBudget(provider, 100)));
  });

  test('ordinary chat records only the selected facts after provider acceptance', () async {
    SharedPreferences.setMockInitialValues({});
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final store = _store(db);
    var count = 0;
    final state = AppState(
      store: store,
      chatService: OpenAiChatService(client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        final messages = body['messages'] as List;
        expect(messages.first['content'].toString(), isNot(contains('喜欢喝黑咖啡')));
        expect(messages[1]['content'].toString(), contains('喜欢喝黑咖啡'));
        expect(messages[1]['content'].toString(), isNot(contains('喜欢滑雪')));
        count++;
        if (count == 1) return http.Response('{"error":{"message":"not accepted"}}', 400);
        return http.Response('data: {"choices":[{"delta":{"content":"好的"}}]}\n\ndata: [DONE]\n\n',
            200, headers: {'content-type': 'text/event-stream; charset=utf-8'});
      })),
    );
    addTearDown(() async { state.dispose(); await db.close(); });
    await state.initialize();
    await state.setMessageDebounceSettings(enabled: false, delayMs: 250);
    await state.setAutoMemorySettings(enabled: false, interval: 10);
    await state.setAutoCompressEnabled(false);
    await state.saveProvider(_provider);
    final persona = state.activePersona!;
    await state.savePersona(persona.copyWith(
      humanizedPacing: false, providerId: _provider.id,
    ));
    await state.saveMemory(_memory('coffee', '喜欢喝黑咖啡', persona: persona.id));
    await state.saveMemory(_memory('snow', '喜欢滑雪', persona: persona.id));
    await state.sendMessage('咖啡');
    expect(state.memories.every((m) => m.lastUsedAt == null), isTrue);
    await state.sendMessage('咖啡');
    expect(state.memories.singleWhere((m) => m.id == 'coffee').lastUsedAt, isNotNull);
    expect(state.memories.singleWhere((m) => m.id == 'snow').lastUsedAt, isNull);
    expect(state.messages.any((m) => m.content == '好的'), isTrue);
  });

  test('automatic extraction does not persist a conflicting new fact as rolling summary', () async {
    SharedPreferences.setMockInitialValues({});
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final store = _store(db);
    final state = AppState(
      store: store,
      chatService: OpenAiChatService(client: MockClient((request) async {
        final whole = jsonDecode(request.body) as Map;
        final messages = whole['messages'] as List;
        final data = jsonDecode(messages.last['content'] as String) as Map;
        final history = data['history'] as List;
        expect(history.any((m) => m['id'] == 'current-source'), isTrue);
        return http.Response(jsonEncode({'choices': [
          {'message': {'content': jsonEncode({
            'summary': '新的档案已经确定：用户戒掉了咖啡',
            'memories': [{
              'category': '偏好', 'content': '用户最近因睡眠问题戒掉了咖啡',
              'sourceId': 'current-source', 'sourceQuote': '最近因睡眠问题戒掉了咖啡',
              'conflictsWith': 'old-coffee',
            }],
          })}},
        ]}), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      })),
    );
    addTearDown(() async { state.dispose(); await db.close(); });
    await state.initialize();
    await state.saveProvider(_provider);
    final persona = state.activePersona!;
    await state.savePersona(persona.copyWith(providerId: _provider.id));
    await state.updateConversationSummary('已验证的旧前情');
    await state.saveMemory(_memory('old-coffee', '用户喜欢咖啡', persona: persona.id));
    await store.insertMessage(_message(
        'current-source', '我最近因睡眠问题戒掉了咖啡', persona: persona.id));
    await store.insertMessage(_message('response', '理解', persona: persona.id,
        role: MessageRole.assistant, at: _now.add(const Duration(seconds: 1))));

    expect(await state.extractMemoriesNow(), 1);
    final memories = await store.getMemories(persona.id);
    expect(memories.singleWhere((m) => m.id == 'old-coffee').enabled, isTrue);
    expect(memories.where((m) => m.isPendingConflict).single.conflictWithId, 'old-coffee');
    expect((await store.getPersona(persona.id))!.conversationSummary, '已验证的旧前情');
  });

  testWidgets('memory view opens only available originals and displays expired notes in archive', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late DatabaseHelper db;
    late LocalStore store;
    late AppState state;
    late String id;
    final now = DateTime.now();
    await tester.runAsync(() async {
      db = DatabaseHelper(customPath: inMemoryDatabasePath);
      store = _store(db);
      state = AppState(store: store, chatService: OpenAiChatService());
      await state.initialize();
      id = state.activePersona!.id;
      final original = _message('original', '仅原文有的句子', persona: id, at: now);
      await store.insertMessage(original);
      await state.saveMemory(_memory('live', '咖啡笔记', persona: id, source: _source(original)));
      await state.saveMemory(_memory('short', '过期面试安排', persona: id,
          importance: MemoryImportance.temporary,
          expires: now.subtract(const Duration(days: 1))));
    });
    addTearDown(() async {
      await tester.runAsync(() async { state.dispose(); await db.close(); });
    });
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final l10n = AppL10n.zhHans;
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: state,
      child: AppL10nScope(
        l10n: l10n,
        child: MaterialApp(theme: AppTheme.build(Brightness.light),
          home: const Scaffold(body: MemoryView())),
      ),
    ));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
    }
    await settle();
    Future<void> open() async {
      await tester.runAsync(() async {
        await tester.tap(find.text(l10n.memoryViewOriginal).first);
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await settle();
    }
    await open();
    expect(find.text('仅原文有的句子'), findsOneWidget);
    await tester.tap(find.text(l10n.close));
    await settle();
    await tester.runAsync(() => store.clearMessages(id));
    await open();
    expect(find.text(l10n.memorySourceUnavailable), findsOneWidget);
    expect(find.text('仅原文有的句子'), findsNothing);
    await tester.tap(find.text(l10n.close));
    await settle();
    expect(find.text('过期面试安排'), findsNothing);
    await tester.tap(find.text(l10n.memoryArchiveLabel).first);
    await settle();
    expect(find.text('过期面试安排'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
