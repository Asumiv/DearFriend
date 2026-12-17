import 'dart:convert';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/memory_extractor.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/settings_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('provider editor requires explicit LAN consent before fetching models', (tester) async {
    SharedPreferences.setMockInitialValues({});
    DatabaseHelper.ensurePlatformInitialized();
    final requests = <Uri>[];
    late DatabaseHelper db;
    late AppState state;
    await tester.runAsync(() async {
      db = DatabaseHelper(customPath: inMemoryDatabasePath);
      state = AppState(
        store: LocalStore(db, secretStore: InMemorySecretStore()),
        chatService: OpenAiChatService(client: MockClient((request) async {
          requests.add(request.url);
          return http.Response('{"data":[{"id":"local-model"}]}', 200);
        })),
      );
      await state.initialize();
    });
    addTearDown(() async {
      await tester.runAsync(() async {
        state.dispose();
        await db.close();
      });
    });
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }

    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: const SettingsScreen(),
        ),
      ),
    );
    final l10n = AppL10n.zhHans;
    await settle();
    await tester.tap(find.text(l10n.addProvider));
    await settle();

    final urlField = find.byType(TextFormField).at(1);
    final fetch = find.text(l10n.fetchModels);
    Future<void> tapFetch() async {
      await tester.ensureVisible(fetch);
      await tester.tap(fetch);
      await settle();
    }

    await tester.enterText(urlField, 'http://192.168.1.44:8080');
    await tapFetch();
    expect(find.text(l10n.lanHttpTitle), findsOneWidget);
    expect(requests, isEmpty);
    await tester.tap(find.text(l10n.cancel).last);
    await settle();
    expect(requests, isEmpty);

    await tapFetch();
    await tester.tap(find.text(l10n.allowLanHttp));
    await settle();
    expect(requests.map((uri) => uri.toString()),
        ['http://192.168.1.44:8080/v1/models']);
    expect(find.text(l10n.lanHttpTitle), findsNothing);

    await tester.enterText(urlField, 'http://api.example.com');
    await tapFetch();
    expect(find.text(l10n.apiEndpointError(ApiEndpointSecurity.blockedHttp)), findsOneWidget);
    expect(requests, hasLength(1));
  });

  test('reverse paging preserves the memory extractor transcript', () async {
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    addTearDown(db.close);
    final store = LocalStore(db, secretStore: InMemorySecretStore());
    final time = DateTime(2026, 12, 17);
    final persona = Persona(
      id: 'memory',
      name: 'Friend',
      tagline: '',
      systemPrompt: 'Be kind.',
      greeting: '',
      createdAt: time,
      updatedAt: time,
    );
    await store.upsertPersona(persona);
    for (var turn = 0; turn < 39; turn++) {
      final role = turn.isEven ? MessageRole.user : MessageRole.assistant;
      final other = turn.isEven ? MessageRole.assistant : MessageRole.user;
      for (var bubble = 0; bubble < (turn == 15 || turn == 37 ? 17 : 3); bubble++) {
        await store.insertMessage(ChatMessage(
          id: '$turn-$bubble',
          personaId: persona.id,
          role: role,
          content: bubble == 0 ? 'turn-$turn: ' : 'bubble-$bubble',
          createdAt: time.add(Duration(seconds: turn ~/ 4)),
        ));
      }
      await store.insertMessage(ChatMessage(
        id: '$turn-error',
        personaId: persona.id,
        role: other,
        content: 'invalid split',
        createdAt: time.add(Duration(seconds: turn ~/ 4)),
        isError: true,
      ));
      await store.insertMessage(ChatMessage(
        id: '$turn-empty',
        personaId: persona.id,
        role: other,
        content: '   ',
        createdAt: time.add(Duration(seconds: turn ~/ 4)),
      ));
      if (turn == 15 || turn == 37) {
        await store.insertMessage(ChatMessage(
          id: '$turn-image',
          personaId: persona.id,
          role: role,
          content: '',
          imagePaths: const ['one.png', 'two.png'],
          createdAt: time.add(Duration(seconds: turn ~/ 4)),
        ));
      }
    }

    // Explicit unbounded reference oracle; getMessages now returns the UI page.
    final all = await store.getAllPersonaMessages(persona.id);
    final paged = await store.getRecentMessageTurns(
      persona.id,
      turnLimit: MemoryExtractor.recentTurnLimit,
      pageSize: 5,
    );
    expect(paged.first.id, '15-0');
    expect(paged.last.id, '38-2');
    expect(paged.length, lessThan(all.length));
    expect(
      (await store.getRecentMessageTurns(persona.id, turnLimit: 80, pageSize: 7))
          .map((m) => m.id),
      all.where((m) => m.isValidHistoryMessage).map((m) => m.id),
    );

    final sent = <Object?>[];
    final service = OpenAiChatService(client: MockClient((request) async {
      sent.add(jsonDecode(request.body)['messages']);
      return http.Response(
        '{"choices":[{"message":{"content":"{\\"memories\\":[]}"}}]}',
        200,
      );
    }));
    final extractor = MemoryExtractor(service);
    for (final history in [all, paged]) {
      final result = await extractor.extract(
        provider: const ApiProviderConfig(
          id: 'memory-provider',
          name: 'Mock',
          baseUrl: 'https://example.com/v1',
          model: 'test',
          apiKey: '',
        ),
        persona: persona,
        existingMemories: const [],
        recentMessages: history,
      );
      expect(result.parsed, isTrue);
    }
    expect(sent, hasLength(2));
    expect(sent.last, sent.first);
    expect(sent.last.toString(), contains('"imageCount":"2"'));
    expect(sent.last.toString(), isNot(contains('invalid split')));
  });

  test('HTTP policy is shared by list, test, and chat; consent is URL-scoped', () async {
    SharedPreferences.setMockInitialValues({});
    final attempted = <String>[];
    final service = OpenAiChatService(client: MockClient((request) async {
      expect(request.followRedirects, isFalse);
      attempted.add(request.url.toString());
      return http.Response(
        request.method == 'GET'
            ? '{"data":[{"id":"test"}]}'
            : '{"choices":[{"message":{"content":"OK"}}]}',
        200,
      );
    }));
    const config = ApiProviderConfig(
      id: 'http-policy',
      name: 'Mock',
      baseUrl: 'http://192.168.1.25:8000',
      model: 'test',
      apiKey: '',
    );
    final unsafe = config.copyWith(baseUrl: 'http://api.example.com');
    const messages = [{'role': 'user', 'content': 'Hi'}];
    for (final provider in [config, unsafe]) {
      await expectLater(service.fetchModels(provider), throwsA(isA<ApiEndpointPolicyException>()));
      expect((await service.testConnection(provider)).success, isFalse);
      await expectLater(
        service.streamChatCompletion(provider: provider, messages: messages),
        emitsError(isA<ApiEndpointPolicyException>()),
      );
    }
    expect(attempted, isEmpty);
    expect(await service.confirmLanHttp(unsafe), isFalse);
    expect(await service.confirmLanHttp(config), isTrue);
    expect(await service.fetchModels(config), ['test']);
    expect((await service.testConnection(config)).success, isTrue);
    await expectLater(
      service.fetchModels(config.copyWith(baseUrl: 'http://192.168.1.25:8001')),
      throwsA(isA<ApiEndpointPolicyException>()),
    );
    await expectLater(
      service.fetchModels(config.copyWith(id: 'new-id')),
      throwsA(isA<ApiEndpointPolicyException>()),
    );
    expect(await service.fetchModels(config.copyWith(baseUrl: 'http://[::1]:8000')), ['test']);
    expect(await service.fetchModels(config.copyWith(baseUrl: 'https://api.example.com')), ['test']);
    expect(attempted, hasLength(4));
  });
}
