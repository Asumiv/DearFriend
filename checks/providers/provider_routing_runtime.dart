import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/provider_routing.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const primary = ApiProviderConfig(
  id: 'a', name: 'Alpha', baseUrl: 'https://alpha.example/v1', apiKey: 'fake-a', model: 'chat-a',
);
const backup = ApiProviderConfig(
  id: 'b', name: 'Bravo', baseUrl: 'https://bravo.example/v1', apiKey: 'fake-b', model: 'chat-b',
);
const vision = ApiProviderConfig(
  id: 'c', name: 'Charlie', baseUrl: 'https://charlie.example/v1', apiKey: 'fake-c', model: 'vision-c',
);
const image = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

http.Response answer(String text, {bool reported = false}) => http.Response(
  jsonEncode({
    'choices': [{'message': {'content': text}}],
    if (reported) 'usage': {'prompt_tokens': 50, 'completion_tokens': 10},
  }),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response failed(int status, String text) => http.Response(
  jsonEncode({'error': {'message': text}}), status,
  headers: {'content-type': 'application/json'},
);

class _DelayedProviderStore extends LocalStore {
  _DelayedProviderStore(super.db, this.entered, this.release)
      : super(secretStore: InMemorySecretStore());

  final Completer<void> entered;
  final Completer<void> release;

  @override
  Future<void> upsertProvider(ApiProviderConfig provider) async {
    if (provider.apiKey == 'replacement-fake-key') {
      entered.complete();
      await release.future;
    }
    await super.upsertProvider(provider);
  }
}

class Harness {
  Harness(this.response, {this.makeStore});
  final LocalStore Function(DatabaseHelper)? makeStore;
  final FutureOr<http.Response> Function(http.Request) response;
  final requests = <http.Request>[];
  final db = DatabaseHelper(customPath: inMemoryDatabasePath);
  late final LocalStore store = makeStore?.call(db) ??
      LocalStore(db, secretStore: InMemorySecretStore());
  late Directory dir;
  late AppState state;

  Future<void> open({bool first = true}) async {
    if (first) {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('df_provider_routes_');
    }
    state = AppState(
      store: store,
      imageStore: ChatImageStore(customRootDir: dir),
      chatService: OpenAiChatService(client: MockClient((request) async {
        requests.add(request);
        return response(request);
      })),
    );
    await state.initialize();
    if (first) {
      await state.setAutoMemorySettings(enabled: false, interval: 10);
      final persona = state.activePersona!;
      if (persona.humanizedPacing) await state.toggleHumanizedPacingForActive();
      for (final provider in [primary,backup,vision]) {
        await state.saveProvider(provider);
      }
    }
  }

  List<String> get hosts => [for (final request in requests) request.url.host];
  List<ChatMessage> get userTurns =>
      state.messages.where((message) => message.role == MessageRole.user).toList();

  Future<void> close() async {
    await state.providerUsageSettled;
    state.dispose();
    await db.close();
    await dir.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('chat falls back once only after explicit local consent and never loops', () async {
    final h = Harness((request) => failed(503, 'Service temporarily unavailable'));
    await h.open();
    addTearDown(h.close);
    await h.state.sendMessage('without secondary consent');
    expect(h.hosts, ['alpha.example']);
    expect(h.state.messages.last.isError, isTrue);
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback);
    await h.state.setProviderRoute(backup, primary, kind: ProviderRouteKind.fallback);
    await h.state.sendMessage('after explicitly approving fallback');
    expect(h.hosts, ['alpha.example', 'alpha.example', 'bravo.example']);
    expect(h.userTurns.map((m) => m.content), [
      'without secondary consent', 'after explicitly approving fallback',
    ]);
    expect(h.state.messages.last.isError, isTrue);
    expect(h.state.providerUsage.modelAttempts, 3);

    await h.state.saveProvider(backup.copyWith(baseUrl: 'https://changed.example/v1'));
    expect(h.state.providerRoute(primary, ProviderRouteKind.fallback), isNull);
    await h.state.sendMessage('changed recipient needs another decision');
    expect(h.hosts.last, 'alpha.example');
    expect(h.hosts, hasLength(4));
  });

  test('an approved fallback uses its own budget; invalid context and auth never transfer', () async {
    var status = 503;
    final h = Harness((_) => failed(
      status, status == 401 ? 'Invalid API key'
          : status == 400 ? 'context_length_exceeded: maximum context length'
          : 'Service temporarily unavailable',
    ));
    await h.open();
    addTearDown(h.close);
    await h.state.setProviderModelOverride(backup, const ProviderModelOverride(contextTokens: 32));
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback);
    await h.state.sendMessage('must not be silently clipped to fit another endpoint');
    expect(h.hosts, ['alpha.example']);
    expect(h.state.messages.last.isError, isTrue);

    await h.state.setProviderModelOverride(backup, const ProviderModelOverride());
    status = 401;
    await h.state.sendMessage('credential error');
    status = 400;
    await h.state.sendMessage('context error');
    expect(h.hosts, ['alpha.example', 'alpha.example', 'alpha.example']);
    expect(h.userTurns, hasLength(3));
  });

  test('an OpenAI stream that emitted text never switches after failing', () async {
    final h = Harness((_) => http.Response(
      'data: {"choices":[{"delta":{"content":"Partial text"}}]}\n\n'
      'data: {"error":{"message":"Provider failed after starting"}}\n\n',
      200, headers: {'content-type': 'text/event-stream'},
    ));
    await h.open();
    addTearDown(h.close);
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback);
    await h.state.sendMessage('one original turn');
    expect(h.hosts, ['alpha.example']);
    expect(h.userTurns, hasLength(1));
    expect(h.state.messages.last.isError, isTrue);
  });

  test('stopping during the source request never starts the backup', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final h = Harness((request) async {
      entered.complete();
      await release.future;
      return failed(503, 'Server failed');
    });
    await h.open();
    addTearDown(h.close);
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback);
    final send = h.state.sendMessage('stop this');
    await entered.future;
    final stopped = h.state.stopGeneration();
    release.complete();
    await Future.wait([send, stopped]).timeout(const Duration(seconds: 2));
    expect(h.hosts, ['alpha.example']);
    expect(h.userTurns, hasLength(1));
  });

  test('fallback raw images require explicit permission and known vision', () async {
    final h = Harness((request) => request.url.host == 'alpha.example'
        ? failed(429, 'Try later') : answer('backup replied'));
    await h.open();
    addTearDown(h.close);
    Future<void> send() => h.state.sendMessage('current photo', images: [
      PendingChatImage(bytes: base64Decode(image), fileName: 'test.png'),
    ]);

    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback);
    await send();
    expect(h.hosts, ['alpha.example','bravo.example']);
    expect(h.requests.first.body, contains('data:image'));
    expect(h.requests.last.body, isNot(contains('data:image')));
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback, allowImages: true);
    await send();
    expect(h.requests.last.body, isNot(contains('data:image')));
    await h.state.setProviderModelOverride(backup, const ProviderModelOverride(vision: true));
    await send();
    expect(h.requests.last.body, contains('data:image'));
    expect(h.userTurns, hasLength(3));
  });

  test('independent vision receives only current images; fallback gets neither raw images nor descriptions', () async {
    final h = Harness((request) => switch (request.url.host) {
      'charlie.example' => answer('caption-from-vision-only'),
      'alpha.example' => failed(503, 'Service unavailable'),
      _ => answer('backup\nreplied'),
    });
    await h.open();
    addTearDown(h.close);
    await h.state.setProviderRoute(primary, vision, kind: ProviderRouteKind.vision);
    await h.state.setProviderModelOverride(backup, const ProviderModelOverride(vision: true));
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback, allowImages: true);
    final old = h.state.activePersonaId!;
    await h.store.insertMessage(ChatMessage(
      id: 'excluded-visual-secret',
      personaId: old, role: MessageRole.user, content: 'secret-old-turn',
      excludedFromContext: true, createdAt: DateTime.now().subtract(const Duration(seconds: 1)),
    ));
    await h.state.sendMessage('private-new-text', images: [
      PendingChatImage(bytes: base64Decode(image), fileName: 'test.png'),
    ]);
    expect(h.hosts, ['charlie.example','alpha.example','bravo.example']);
    expect(h.requests[0].body, contains('data:image'));
    expect(h.requests[0].body, isNot(contains('private-new-text')));
    expect(h.requests[1].body, contains('caption-from-vision-only'));
    expect(h.requests[1].body, isNot(contains('data:image')));
    expect(h.requests[2].body, contains('private-new-text'));
    expect(h.requests[2].body, isNot(contains('caption-from-vision-only')));
    expect(h.requests[2].body, isNot(contains('data:image')));
    expect(h.requests.map((request) => request.body).join(), isNot(contains('secret-old-turn')));
    expect(h.state.messages.where((m) => m.content.contains('caption-from-vision-only')), isEmpty);
    final generated = h.state.messages.last;
    expect(generated.isError, isFalse);
    expect(generated.content, 'backup replied');
    expect((await h.store.getChatMessage(old, generated.id))?.content, generated.content);
  });

  test('reported and estimated counters and priced currency totals persist without entering backup', () async {
    var reported = true;
    final h = Harness((request) => answer('result', reported: reported));
    await h.open();
    addTearDown(h.close);
    await h.state.sendMessage('first unpriced usage');
    expect(h.state.providerUsage.costs, isEmpty);
    await h.state.setProviderTokenPrice(primary, const ProviderTokenPrice(
      currency: 'JPY', inputPerMillion: 1000, outputPerMillion: 2000,
    ));
    await h.state.sendMessage('with usage metadata');
    reported = false;
    await h.state.sendMessage('proxy does not report usage');
    final usage = h.state.providerUsage;
    expect(usage.modelAttempts, 3);
    expect(usage.reportedInputTokens, 100);
    expect(usage.reportedOutputTokens, 20);
    expect(usage.estimatedInputTokens, greaterThan(0));
    expect(usage.estimatedOutputTokens, greaterThan(0));
    expect(usage.costs.single.currency, 'JPY');
    expect(usage.costs.single.reported, closeTo(.07, 0.000001));
    expect(usage.costs.single.estimated, greaterThan(0));
    await h.state.providerUsageSettled;
    h.state.dispose();
    await h.open(first: false);
    expect(h.state.providerUsage.modelAttempts, 3);
    expect(h.state.providerUsage.costs.single.currency, 'JPY');
    expect((await h.store.exportBackup()).toPrettyJson(), isNot(contains('JPY')));
  });

  test('the normal model picker reuses discovered metadata without an extra API request', () async {
    final h = Harness((request) => http.Response(
      jsonEncode({'data': [
        {'id': primary.model, 'context_window': 24000, 'supports_vision': false},
      ]}), 200, headers: {'content-type': 'application/json'},
    ));
    await h.open();
    addTearDown(h.close);
    expect(h.state.providerCapability(primary).vision, isNull);
    expect(await h.state.fetchModels(primary), [primary.model]);
    await h.state.saveProvider(primary);
    final caps = h.state.providerCapability(primary);
    expect(caps.contextTokens, 24000);
    expect(caps.contextSource, ProviderCapabilityOrigin.metadata);
    expect(caps.vision, isFalse);
    expect(h.state.resolveProviderFor(h.state.activePersona)?.contextTokenLimit, 24000);
    expect(h.requests, hasLength(1));
    expect(h.state.providerUsage.modelListAttempts, 1);
  });

  test('importing a new credential at the same destination invalidates both route grants', () async {
    final h = Harness((_) => failed(503, 'Provider unavailable'));
    await h.open();
    addTearDown(h.close);
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback);
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.vision);
    await h.state.restoreBackup(
      BackupBundle(
        exportedAt: DateTime.now(), personas: const [], messages: const [],
        memories: const [], providers: [backup.copyWith(apiKey: 'new-account-fake')],
      ),
      importProviders: true,
    );
    expect(h.state.providerRoute(primary, ProviderRouteKind.fallback), isNull);
    expect(h.state.providerRoute(primary, ProviderRouteKind.vision), isNull);
    await h.state.sendMessage('do not give this to the newly imported account');
    expect(h.hosts, ['alpha.example']);
    expect(h.state.providers.firstWhere((p) => p.id == backup.id).apiKey, 'new-account-fake');
  });

  test('an in-flight credential save fences stale approvals and secondary dispatch', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final h = Harness(
      (_) => failed(503, 'Primary unavailable'),
      makeStore: (db) => _DelayedProviderStore(db, entered, release),
    );
    await h.open();
    addTearDown(h.close);
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback);
    final edit = h.state.saveProvider(backup.copyWith(apiKey: 'replacement-fake-key'));
    await entered.future;
    try {
      await expectLater(
        h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback),
        throwsStateError,
      );
      await expectLater(
        h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.vision),
        throwsStateError,
      );
    } finally {
      release.complete();
      await edit;
    }
    expect(h.state.providerRoute(primary, ProviderRouteKind.fallback), isNull);
    expect(h.state.providerRoute(primary, ProviderRouteKind.vision), isNull);
    await h.state.sendMessage('must not route to a new account without review');
    expect(h.hosts, ['alpha.example']);
  });

  test('revoking consent while the primary is pending blocks the alternate route', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final h = Harness((request) async {
      if (request.url.host != 'alpha.example') return answer('unexpected backup');
      entered.complete();
      await release.future;
      return failed(502, 'Gateway unavailable');
    });
    await h.open();
    addTearDown(h.close);
    await h.state.setProviderRoute(primary, backup, kind: ProviderRouteKind.fallback);
    final send = h.state.sendMessage('pending while permission changes');
    await entered.future;
    await h.state.clearProviderRoute(primary.id, ProviderRouteKind.fallback);
    release.complete();
    await send;
    expect(h.hosts, ['alpha.example']);
  });
}
