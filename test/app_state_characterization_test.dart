import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/repositories/chat_draft_store.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

ApiProviderConfig _provider(String id) => ApiProviderConfig(
  id: id,
  name: id,
  baseUrl: 'https://api.example.com',
  apiKey: 'test-placeholder',
  model: 'test-model',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('a stale composer commit cannot consume a newer identical draft', () async {
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final store = LocalStore(db, secretStore: InMemorySecretStore());
    var requests = 0;
    final state = AppState(
      store: store,
      chatService: OpenAiChatService(client: MockClient((request) async {
        requests++;
        return http.Response(
          'data: {"choices":[{"delta":{"content":"收到"}}]}\n\n'
          'data: [DONE]\n\n',
          200, headers: {'content-type': 'text/event-stream; charset=utf-8'},
        );
      })),
    );
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    await state.initialize();
    await state.setAutoMemorySettings(enabled: false, interval: 10);
    await state.setAutoCompressEnabled(false);
    await state.setMessageDebounceSettings(enabled: false, delayMs: 1500);
    await state.saveProvider(_provider('mock'));
    final persona = state.activePersona!;
    await state.savePersona(persona.copyWith(humanizedPacing: false));

    const draft = ChatDraft(text: '相同文本，独立的两次输入');
    await state.saveDraft(persona.id, draft, imagesChanged: false);
    final firstRevision = state.draftRevision;
    var accepted = 0;
    Future<void> dispatch(int revision) => state.sendMessage(
      draft.text,
      consumeDraftFor: persona.id,
      expectedDraftRevision: revision,
      onAccepted: () => accepted++,
    );

    await dispatch(firstRevision);
    expect(accepted, 1);
    expect(requests, 1);
    expect(state.hasDraft(persona.id), isFalse);

    await state.saveDraft(persona.id, draft, imagesChanged: false);
    final newRevision = state.draftRevision;
    expect(newRevision, greaterThan(firstRevision));
    await dispatch(firstRevision);
    expect(accepted, 1);
    expect(requests, 1);
    expect(state.activeDraft.text, draft.text);
    expect((await store.drafts.read(persona.id)).text, draft.text);

    await dispatch(newRevision);
    expect(accepted, 2);
    expect(requests, 2);
    expect(state.messages.where((m) => m.role == MessageRole.user), hasLength(2));
    expect(state.hasDraft(persona.id), isFalse);
  });

  test('provider routing preserves explicit friend, default and compression precedence', () async {
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final store = LocalStore(db, secretStore: InMemorySecretStore());
    final state = AppState(
      store: store,
      chatService: OpenAiChatService(client: MockClient((_) async {
        fail('Local provider selection must not contact a provider');
      })),
    );
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    await state.initialize();
    await state.saveProvider(_provider('default'));
    await state.saveProvider(_provider('friend'));
    await state.saveProvider(_provider('compressor'));
    await state.setDefaultProvider('default');
    final active = state.activePersona!;
    final withOverride = active.copyWith(providerId: 'friend');

    expect(state.resolveProviderFor(withOverride)?.id, 'friend');
    expect(state.resolveProviderFor(active.copyWith(clearProviderId: true))?.id, 'default');
    expect(state.resolveProviderFor(active.copyWith(providerId: 'not-saved'))?.id, 'default');
    expect(state.resolveCompressionProviderFor(withOverride)?.id, 'friend');

    await state.setCompressProviderId('compressor');
    expect(state.resolveCompressionProviderFor(withOverride)?.id, 'compressor');
    await state.deleteProvider('compressor');
    expect(state.compressProviderId, isNull);
    expect(state.resolveCompressionProviderFor(withOverride)?.id, 'friend');
    await state.deleteProvider('friend');
    expect(state.resolveProviderFor(withOverride)?.id, 'default');
  });

  test('restored device preference bounds and public setters stay consistent', () async {
    SharedPreferences.setMockInitialValues({
      'app_language': 'en',
      'composer_ctrl_enter_to_send': true,
      'auto_memory_interval': 500,
      'message_debounce_enabled': true,
      'message_debounce_ms': 5,
      'proactive_quiet_hours_start': -7,
      'proactive_quiet_hours_end': 24,
    });
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final state = AppState(
      store: LocalStore(db, secretStore: InMemorySecretStore()),
      chatService: OpenAiChatService(client: MockClient((_) async {
        fail('Loading preferences must not contact a model');
      })),
    );
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    await state.initialize();
    expect(state.language.code, 'en');
    expect(state.ctrlEnterToSend, isTrue);
    expect(state.autoMemoryInterval, 50);
    expect(state.messageDebounceEnabled, isTrue);
    expect(state.messageDebounceMs, AppState.minMessageDebounceMs);
    expect(state.quietHoursStart, 0);
    expect(state.quietHoursEnd, 23);

    await state.setMessageDebounceSettings(enabled: false, delayMs: 80000);
    await state.setCtrlEnterToSend(false);
    final prefs = await SharedPreferences.getInstance();
    expect(state.messageDebounceMs, AppState.maxMessageDebounceMs);
    expect(prefs.getInt('message_debounce_ms'), AppState.maxMessageDebounceMs);
    expect(prefs.getBool('message_debounce_enabled'), isFalse);
    expect(prefs.getBool('composer_ctrl_enter_to_send'), isFalse);
  });
}
