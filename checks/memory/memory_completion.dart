import 'dart:convert';

import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/context_compressor.dart';
import 'package:dear_friend/services/memory_extractor.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _provider = ApiProviderConfig(
  id: 'test', name: 'Test', model: 'deepseek-v4-flash',
  baseUrl: 'https://proxy.example/v1', apiKey: '', maxTokens: 2048,
);
final _now = DateTime(2026, 12, 18);
final _persona = Persona(id: 'p', name: 'P', tagline: '', systemPrompt: '',
    greeting: '', createdAt: _now, updatedAt: _now);
final _turn = [
  ChatMessage(id: 'u', personaId: 'p', role: MessageRole.user,
      content: '我喜欢骑车', createdAt: _now),
  ChatMessage(id: 'a', personaId: 'p', role: MessageRole.assistant,
      content: '好的', createdAt: _now),
];
final _answer = jsonEncode({
  'summary': '喜欢骑车',
  'memories': [{'content': '喜欢骑车', 'sourceId': 'u', 'sourceQuote': '喜欢骑车'}],
});

http.Response _reply(String? text, {String finish = 'stop'}) => http.Response(
  jsonEncode({'choices': [{
    'finish_reason': finish,
    'message': {'reasoning_content': 'hidden', 'content': text},
  }]}), 200, headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<MemoryExtractionResult> _extract(OpenAiChatService service, {ApiProviderConfig provider = _provider}) =>
    MemoryExtractor(service).extract(provider: provider, persona: _persona,
        existingMemories: const [], recentMessages: _turn);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('memory extraction retries a reasoning-only length stop within the configured limit', () async {
    final requests = <Map>[];
    final outcomes = <bool>[];
    final service = OpenAiChatService(onRequestUsage: (attempt) => outcomes.add(attempt.succeeded),
        client: MockClient((request) async {
      requests.add(jsonDecode(request.body));
      return requests.length == 1 ? _reply(null, finish: 'length') : _reply(_answer);
    }));
    final result = await _extract(service);
    expect(requests.map((r) => r['max_tokens']), [1024, 2048]);
    expect(requests.first['messages'], requests.last['messages']);
    expect(requests.first['thinking'], {'type': 'disabled'});
    expect(outcomes, [false, true]);
    expect(result.newMemories.single.content, '喜欢骑车');
    expect(result.updatedSummary, '喜欢骑车');
  });

  test('memory extraction reads forced SSE without using reasoning deltas', () async {
    final chunks = [
      {'reasoning_content': 'hidden'},
      {'content': _answer.substring(0, 10)},
      {'content': _answer.substring(10)},
    ];
    final events = chunks.map((delta) => jsonEncode({'choices': [{'delta': delta}]}));
    final service = OpenAiChatService(client: MockClient((_) async =>
        http.Response.bytes(utf8.encode('data: ${events.join('\n\ndata: ')}\n\ndata: [DONE]\n\n'), 200)));
    final result = await _extract(service);
    expect(result.newMemories.single.source!.messageId, 'u');
    expect(result.updatedSummary, '喜欢骑车');
  });

  test('ordinary chat stays unchanged and proxies can reject the thinking extension', () async {
    final requests = <Map>[];
    final service = OpenAiChatService(client: MockClient((request) async {
      requests.add(jsonDecode(request.body));
      if (requests.last.containsKey('thinking')) {
        return http.Response('{"error":{"message":"Unknown parameter: thinking"}}', 400);
      }
      return _reply(_answer);
    }));
    await service.completeChat(provider: _provider, messages: const []);
    expect(requests.single.containsKey('thinking'), isFalse);
    final result = await _extract(service);
    expect(result.newMemories.single.content, '喜欢骑车');
    expect(requests, hasLength(3));
    expect(requests.last.containsKey('thinking'), isFalse);
    expect(requests.last['messages'], requests[1]['messages']);
  });

  test('compression checks dispatch again before retrying and rejects a partial summary', () async {
    var calls = 0;
    final compressor = ContextCompressor(OpenAiChatService(client: MockClient((request) async {
      calls++;
      expect(jsonDecode(request.body)['thinking'], {'type': 'disabled'});
      return _reply('{"summary":"unfinished', finish: 'length');
    })));
    await expectLater(compressor.compressBatch(
      provider: _provider, persona: _persona, messagesToCompress: _turn,
      mayDispatch: () async => calls == 0,
    ), throwsA(isA<DispatchNotAuthorized>()));
    expect(calls, 1);
    for (final text in ['{"summary":"unfinished', '<think>{"summary":"hidden"}']) {
      expect(() => compressor.parseCompressionResponse(raw: text,
          personaId: 'p', existingMemories: const []), throwsA(MemoryReplyIssue.invalid));
    }
  });

  test('small limits, refusals and broken responses never trigger unbounded retries', () async {
    final cases = [
      (_reply(null, finish: 'content_filter'), MemoryReplyIssue.blocked),
      (_reply(null, finish: 'length'), MemoryReplyIssue.truncated),
      (_reply('{"invalid":true}'), MemoryReplyIssue.invalid),
      (http.Response('{"choices":[{"message":{"content":"  "}}]}', 200), MemoryReplyIssue.empty),
      (http.Response('{"error":{"message":"private data"}}', 200), MemoryReplyIssue.invalid),
      (http.Response('data: {"choices":[{"delta":{"content":"partial"}}]}', 200), MemoryReplyIssue.invalid),
    ];
    for (final (response, error) in cases) {
      var calls = 0;
      final service = OpenAiChatService(client: MockClient((request) async {
        calls++;
        final body = jsonDecode(request.body) as Map;
        expect(body['max_tokens'], 512);
        expect(body.containsKey('thinking'), isFalse);
        return response;
      }));
      await expectLater(_extract(service, provider: _provider.copyWith(model: 'other', maxTokens: 512)),
          throwsA(error));
      expect(calls, 1);
    }
  });

  test('failed QQ extraction keeps pending turns and original summary for a later attempt', () async {
    SharedPreferences.setMockInitialValues({});
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final store = LocalStore(db, secretStore: InMemorySecretStore());
    var calls = 0;
    final state = AppState(store: store, chatService: OpenAiChatService(client: MockClient((_) async {
      calls++;
      return calls <= 2 ? _reply(null, finish: 'length') : _reply(_answer);
    })));
    addTearDown(() async {
      await state.chatUnreadSettled;
      state.dispose();
      await db.close();
    });
    await state.initialize();
    await state.saveProvider(_provider.copyWith(apiKey: 'fixture-key'));
    await state.updateConversationSummary('existing');
    final id = state.activePersonaId!;
    const member = (channelType: 'onebot_v11', channelId: 'bot', groupId: 'group', senderId: 'member');
    for (final message in _turn) {
      await store.insertMessage(message.copyWith(personaId: id, qqMember: member),
          completedQqTurn: message.role == MessageRole.assistant);
    }
    await expectLater(state.extractMemoriesNow(qqMember: member), throwsA(MemoryReplyIssue.truncated));
    expect(calls, 2);
    expect((await store.pendingQqTurns(id)).keys.single, member);
    expect(await store.getMemories(id), isEmpty);
    expect(await state.extractMemoriesNow(qqMember: member), 1);
    expect(await store.pendingQqTurns(id), isEmpty);
    expect((await store.getMemories(id)).single.qqMember, member);
    expect((await store.getPersona(id))!.conversationSummary, 'existing');
  });
}
