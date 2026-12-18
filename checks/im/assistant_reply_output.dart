import 'dart:async';
import 'dart:convert';

import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/im_channel_binding.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/im/im_channel_adapter.dart';
import 'package:dear_friend/services/im/im_channel_manager.dart';
import 'package:dear_friend/services/im/qq_official_bot_adapter.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _qqHost = 'qq-reply-fixture.invalid';
const _modelHost = 'model-reply-fixture.invalid';
const _peer = 'fixture-peer';

/// Keeps the outbound QQ JSON serializer real while replacing gateway
/// connect, inbound messages and typing with deterministic test inputs.
class _OfflineQqAdapter extends QqOfficialBotAdapter {
  _OfflineQqAdapter(super.binding, http.Client client)
    : super(
        httpClient: client,
        tokenEndpoint: 'https://$_qqHost/token',
        apiBaseOverride: 'https://$_qqHost',
        webSocketConnector: (_, {headers}) async {
          throw StateError('No gateway connection belongs in this test.');
        },
      );

  final _inbound = StreamController<ImInboundMessage>.broadcast();
  final _finished = Completer<void>();

  @override
  Future<void> connect() async {}

  @override
  Stream<ImInboundMessage> get inboundMessages => _inbound.stream;

  @override
  Stream<ImChannelRuntimeStatus> get statusStream => const Stream.empty();

  @override
  ImChannelRuntimeStatus get currentStatus => ImChannelRuntimeStatus(
    channelId: binding.id,
    state: ImConnectionState.connected,
  );

  @override
  Future<void> sendTyping(
    ImReplyTarget target, {
    required bool isTyping,
  }) async {
    if (!isTyping && !_finished.isCompleted) _finished.complete();
  }

  Future<void> sendFixtureInbound(String text, String id) async {
    _inbound.add(
      ImInboundMessage(
        channelId: binding.id,
        personaId: binding.personaId,
        channelType: binding.type,
        messageId: id,
        text: text,
        target: ImReplyTarget(senderId: _peer, replyToMessageId: id),
        receivedAt: DateTime.now(),
      ),
    );
    await _finished.future.timeout(const Duration(seconds: 5));
  }

  @override
  Future<void> dispose() async {
    await _inbound.close();
    await super.dispose();
  }
}

class _Fixture {
  _Fixture(String assistantReply) {
    qq = MockClient((request) async {
      expect(request.url.host, _qqHost);
      if (request.url.path == '/token') {
        return http.Response(
          '{"access_token":"fixture-token","expires_in":7200}',
          200,
        );
      }
      expect(request.method, 'POST');
      expect(request.url.path, '/v2/users/$_peer/messages');
      payloads.add(
        jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>,
      );
      return http.Response('{"id":"fixture-outbound"}', 200);
    });
    model = MockClient((request) async {
      expect(request.url.host, _modelHost);
      modelCalls++;
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': assistantReply},
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    state = AppState(
      store: store,
      chatService: OpenAiChatService(client: model),
      imChannelManager: ImChannelManager(
        adapterFactory: (binding) => adapter = _OfflineQqAdapter(binding, qq),
        delayFn: (_) async {},
      ),
      defaultMessageDebounceEnabled: false,
    );
  }

  final db = DatabaseHelper(customPath: inMemoryDatabasePath);
  late final LocalStore store = LocalStore(
    db,
    secretStore: InMemorySecretStore(),
  );
  late final MockClient qq;
  late final MockClient model;
  late final AppState state;
  late _OfflineQqAdapter adapter;
  final payloads = <Map<String, dynamic>>[];
  int modelCalls = 0;

  String get personaId => state.activePersonaId!;

  Future<void> open({required ImPacingMode pacing}) async {
    await state.initialize();
    await state.saveProvider(
      const ApiProviderConfig(
        id: 'fixture-provider',
        name: 'Fixture',
        baseUrl: 'https://$_modelHost/v1',
        apiKey: 'fixture-key',
        model: 'fixture-chat',
      ),
    );
    final now = DateTime.now();
    await state.saveImChannel(
      ImChannelBinding(
        id: 'fixture-qq',
        personaId: personaId,
        type: ImChannelType.qqOfficial,
        enabled: true,
        appId: 'fixture-app',
        secret: 'fixture-secret',
        pacingMode: pacing,
        lastSenderId: _peer,
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  Future<void> close() async {
    state.dispose();
    await db.close();
    model.close();
    qq.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DatabaseHelper.ensurePlatformInitialized();
  });

  test('fresh QQ reply has the same copyable text, stored raw text and payload; old LF remains', () async {
    const raw = '你骂人连名字都打不对\n智商低的是你';
    const expected = '你骂人连名字都打不对 智商低的是你';
    const incoming = 'Fixture question\nwith its own newline';
    final f = _Fixture(raw);
    addTearDown(f.close);
    await f.open(pacing: ImPacingMode.singleMessage);

    const oldId = 'historical-assistant';
    await f.store.insertMessage(
      ChatMessage(
        id: oldId,
        personaId: f.personaId,
        role: MessageRole.assistant,
        content: raw,
        source: ImChannelType.qqOfficial.messageSource,
        createdAt: DateTime.utc(2020),
      ),
      trackUnread: false,
    );
    await f.adapter.sendFixtureInbound(incoming, 'fixture-inbound');
    expect(f.modelCalls, 1);

    final rows = await f.store.getMessages(f.personaId);
    final fresh = rows.last;
    expect(fresh.role, MessageRole.assistant);
    expect(fresh.isError, isFalse);
    expect(fresh.source, 'qq_official_direct');
    expect(fresh.isModelContextAllowed, isTrue);
    expect(fresh.content, expected);
    // Message copy actions use this exact visible message content field.
    expect(
      f.state.messages.singleWhere((m) => m.id == fresh.id).content,
      expected,
    );
    expect(rows.singleWhere((m) => m.id == oldId).content, raw);
    expect(rows.singleWhere((m) => m.id == oldId).isModelContextAllowed, isFalse);
    expect(
      rows.where((m) => m.role == MessageRole.user).single.content,
      incoming,
    );

    expect(f.payloads, [
      {
        'content': fresh.content,
        'msg_type': 0,
        'msg_id': 'fixture-inbound',
        'msg_seq': 1,
      },
    ]);
  });

  test('proactive output folds prose locally and on QQ without flattening pacing joins', () async {
    const raw =
        'Good morning\nDrink some water ||| '
        '- First thing\n- Second thing ||| Rest a bit\r\nthen head out';
    final f = _Fixture(raw);
    addTearDown(f.close);
    await f.open(pacing: ImPacingMode.singleMessage);
    if (!f.state.activePersona!.humanizedPacing) {
      await f.state.toggleHumanizedPacingForActive();
    }
    await f.state.setProactiveSettings(deliverToIm: true);
    final outcome = await f.state.triggerProactiveCheckin(
      f.personaId,
      manual: true,
    );

    expect(outcome.sent, isTrue);
    expect(outcome.imDeliveredCount, 1);
    expect(outcome.imErrors, isEmpty);
    expect(f.modelCalls, 1);
    const expected = [
      'Good morning Drink some water',
      '- First thing\n- Second thing\nRest a bit then head out',
    ];
    final persisted = (await f.store.getMessages(f.personaId))
        .where((m) => m.isProactive)
        .map((m) => m.content)
        .toList();
    expect(persisted, expected);
    expect(
      f.state.messages.where((m) => m.isProactive).map((m) => m.content),
      expected,
    );
    expect(f.payloads, [
      {'content': persisted.join('\n'), 'msg_type': 0, 'msg_seq': 1},
    ]);
  });
}
