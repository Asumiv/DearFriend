import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/cloud_sync_models.dart';
import 'package:dear_friend/data/models/im_channel_binding.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/assistant_reply_text.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/im/im_channel_adapter.dart';
import 'package:dear_friend/services/im/im_channel_manager.dart';
import 'package:dear_friend/services/im/wechat_clawbot_adapter.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/pacing_engine.dart';
import 'package:dear_friend/services/sync/cloud_sync_coordinator.dart';
import 'package:dear_friend/services/sync/cloud_sync_engine.dart';
import 'package:dear_friend/services/sync/cloud_sync_transport.dart';
import 'package:dear_friend/services/sync/onedrive_auth_service.dart';
import 'package:dear_friend/services/sync/onedrive_transport.dart';
import 'package:dear_friend/services/sync/webdav_transport.dart';
import 'package:dear_friend/ui/screens/memory_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StreamingMockClient extends http.BaseClient {
  _StreamingMockClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
      _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _handler(request);
}

class _ProactiveFakeAdapter implements ImChannelAdapter {
  _ProactiveFakeAdapter(this._binding, {String? initialLastSeen})
      : _status = ImChannelRuntimeStatus(
          channelId: _binding.id,
          state: ImConnectionState.connected,
          lastSeenSenderId: initialLastSeen,
        );

  final ImChannelBinding _binding;
  final _inboundCtrl = StreamController<ImInboundMessage>.broadcast();
  final _statusCtrl = StreamController<ImChannelRuntimeStatus>.broadcast();
  ImChannelRuntimeStatus _status;
  final List<({ImReplyTarget target, String text})> sent = [];

  @override
  ImChannelBinding get binding => _binding;

  @override
  Stream<ImInboundMessage> get inboundMessages => _inboundCtrl.stream;

  @override
  Stream<ImChannelRuntimeStatus> get statusStream => _statusCtrl.stream;

  @override
  ImChannelRuntimeStatus get currentStatus => _status;

  @override
  Future<void> connect() async {
    _status = _status.copyWith(state: ImConnectionState.connected);
    _statusCtrl.add(_status);
  }

  @override
  Future<void> disconnect() async {
    _status = _status.copyWith(state: ImConnectionState.disconnected);
    _statusCtrl.add(_status);
  }

  @override
  Future<ImConnectionTestResult> testConnection() async =>
      const ImConnectionTestResult(success: true, message: 'ok');

  @override
  Future<void> sendText(
    ImReplyTarget target,
    String text, {
    int sequence = 1,
  }) async {
    sent.add((target: target, text: text));
  }

  @override
  Future<void> sendTyping(ImReplyTarget target, {required bool isTyping}) async {}

  @override
  Future<void> dispose() async {
    await _inboundCtrl.close();
    await _statusCtrl.close();
  }
}

class _HookedCloudTransport implements CloudSyncTransport {
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final Map<String, String> etags = <String, String>{};
  int _etagSeq = 0;

  Future<void> Function(String relativePath)? onBeforeGetFile;
  Future<void> Function(String relativePath)? onBeforePutFile;
  bool failPutManifest = false;

  @override
  String get backendDisplayName => 'HookedMock';

  @override
  Future<CloudAccountInfo> testConnection() async =>
      const CloudAccountInfo(displayName: 'HookedMock');

  @override
  Future<void> ensureDirectory(String relativeDirPath) async {}

  @override
  Future<RemoteObject?> getFile(String relativePath) async {
    if (onBeforeGetFile != null) {
      await onBeforeGetFile!(relativePath);
    }
    final bytes = files[relativePath];
    if (bytes == null) return null;
    return RemoteObject(
      bytes: Uint8List.fromList(bytes),
      eTag: etags[relativePath],
      lastModified: DateTime.now(),
    );
  }

  @override
  Future<String?> putFile(
    String relativePath,
    Uint8List bytes, {
    String? contentType,
    String? ifMatchETag,
    bool ifAbsent = false,
  }) async {
    if (ifAbsent && files.containsKey(relativePath)) {
      throw const CloudSyncTransportException('Already exists', isConflict:true,statusCode:412);
    }
    if (onBeforePutFile != null) {
      await onBeforePutFile!(relativePath);
    }
    if (failPutManifest && relativePath == CloudSyncEngine.manifestPath) {
      throw const CloudSyncTransportException('Simulated manifest push error');
    }
    if (ifMatchETag != null &&
        etags[relativePath] != null &&
        etags[relativePath] != ifMatchETag) {
      throw const CloudSyncTransportException(
        'ETag mismatch',
        statusCode: 412,
        isConflict: true,
      );
    }
    files[relativePath] = Uint8List.fromList(bytes);
    final nextEtag = '"etag-${++_etagSeq}"';
    etags[relativePath] = nextEtag;
    return nextEtag;
  }

  @override
  Future<void> deleteFile(String relativePath) async {
    files.remove(relativePath);
    etags.remove(relativePath);
  }

  @override
  Future<List<RemoteFileEntry>> listDirectory(String relativeDirPath) async {
    final prefix = relativeDirPath.isEmpty ? '' : '$relativeDirPath/';
    return files.entries
        .where((e) => e.key.startsWith(prefix))
        .map(
          (e) => RemoteFileEntry(
            name: e.key.substring(prefix.length),
            relativePath: e.key,
            isDirectory: false,
            sizeBytes: e.value.length,
            eTag: etags[e.key],
            lastModified: DateTime.now(),
          ),
        )
        .toList();
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('P0-1 & P0-5: Streaming abort, idle timeout, and error redaction', () {
    test('stopping streaming generation completes sendMessage and aborts request',
        () async {
      SharedPreferences.setMockInitialValues({});
      final streamCtrl = StreamController<List<int>>();
      final firstChunkDelivered = Completer<void>();
      var abortTriggered = false;

      final client = _StreamingMockClient((req) async {
        if (req is http.AbortableRequest && req.abortTrigger != null) {
          unawaited(
            req.abortTrigger!.then((_) {
              abortTriggered = true;
            }),
          );
        }
        streamCtrl.add(
          utf8.encode(
            'data: {"choices":[{"delta":{"content":"你好"}}]}\n\n',
          ),
        );
        return http.StreamedResponse(streamCtrl.stream, 200);
      });

      final store = LocalStore(
        DatabaseHelper(customPath: inMemoryDatabasePath),
        secretStore: InMemorySecretStore(),
      );
      final appState = AppState(
        store: store,
        chatService: OpenAiChatService(client: client),
        defaultMessageDebounceEnabled: false,
      );
      await appState.initialize();

      const provider = ApiProviderConfig(
        id: 'p-stream',
        name: 'Mock',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-test-key',
        model: 'gpt-4o-mini',
      );
      await appState.saveProvider(provider);
      await appState.setDefaultProvider(provider.id);

      final active = appState.activePersona!;
      await appState.savePersona(active.copyWith(humanizedPacing: false));

      appState.addListener(() {
        if (appState.streamingContent.contains('你好') &&
            !firstChunkDelivered.isCompleted) {
          firstChunkDelivered.complete();
        }
      });

      final sendFuture = appState.sendMessage('测试打断流式');
      await firstChunkDelivered.future.timeout(const Duration(seconds: 2));

      final stopped = appState.stopGeneration();

      // Before the fix, sendFuture hung forever because streamDone never completed.
      await Future.wait([sendFuture, stopped]).timeout(const Duration(seconds: 2));
      expect(abortTriggered, isTrue);
      expect(appState.isGenerating, isFalse);

      await streamCtrl.close();
      appState.dispose();
    });

    test('streamChatCompletion enforces idle timeout and redacts mid-stream errors',
        () async {
      final hangingCtrl = StreamController<List<int>>();
      final timeoutService = OpenAiChatService(
        client: _StreamingMockClient(
          (_) async => http.StreamedResponse(hangingCtrl.stream, 200),
        ),
        streamIdleTimeout: const Duration(milliseconds: 120),
      );
      const provider = ApiProviderConfig(
        id: 'p-timeout',
        name: 'Timeout',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-super-secret-token',
        model: 'gpt-4o-mini',
      );

      await expectLater(
        timeoutService
            .streamChatCompletion(
              provider: provider,
              messages: const [
                {'role': 'user', 'content': 'hi'},
              ],
            )
            .toList(),
        throwsA(
          isA<OpenAiApiException>().having(
            (e) => e.message,
            'message',
            contains('超时'),
          ),
        ),
      );
      await hangingCtrl.close();

      final failingService = OpenAiChatService(
        client: _StreamingMockClient((_) async {
          final ctrl = StreamController<List<int>>();
          ctrl.addError(
            const SocketException(
              'Broken pipe with Bearer sk-super-secret-token and ?key=raw-k',
            ),
          );
          unawaited(ctrl.close());
          return http.StreamedResponse(ctrl.stream, 200);
        }),
      );

      await expectLater(
        failingService
            .streamChatCompletion(
              provider: provider,
              messages: const [
                {'role': 'user', 'content': 'hi'},
              ],
            )
            .toList(),
        throwsA(
          isA<OpenAiApiException>()
              .having(
                (e) => e.message,
                'no secret',
                isNot(contains('sk-super-secret-token')),
              )
              .having(
                (e) => e.message,
                'no query key',
                isNot(contains('raw-k')),
              ),
        ),
      );
    });
  });

  group('P0-3: IM proactive whitelist enforcement & WeChat context token guard', () {
    test('proactive IM delivery refuses strangers and honors OneBot empty whitelist',
        () async {
      final now = DateTime.now();
      final oneBotBinding = ImChannelBinding(
        id: 'ch-onebot',
        personaId: 'persona-1',
        type: ImChannelType.oneBotV11,
        enabled: true,
        endpointUrl: 'ws://127.0.0.1:3001',
        allowedSenderIdsRaw: '',
        createdAt: now,
        updatedAt: now,
      );
      final qqBinding = ImChannelBinding(
        id: 'ch-qq',
        personaId: 'persona-2',
        type: ImChannelType.qqOfficial,
        enabled: true,
        appId: 'app-1',
        secret: 'sec-1',
        allowedSenderIdsRaw: 'vip-openid',
        pacingMode: ImPacingMode.singleMessage,
        createdAt: now,
        updatedAt: now,
      );

      final adapters = <String, _ProactiveFakeAdapter>{};
      final manager = ImChannelManager(
        adapterFactory: (binding) {
          final adapter = _ProactiveFakeAdapter(
            binding,
            initialLastSeen: 'stranger-id',
          );
          adapters[binding.id] = adapter;
          return adapter;
        },
      );

      await manager.syncBindings([oneBotBinding, qqBinding]);

      final oneBotResult = await manager.sendProactiveSegmentsForPersona(
        personaId: 'persona-1',
        bindings: [oneBotBinding, qqBinding],
        segments: const ['hello onebot'],
      );
      expect(oneBotResult.deliveredCount, 0);
      expect(adapters['ch-onebot']!.sent, isEmpty);

      final muted = await manager.sendProactiveSegmentsForPersona(
        personaId: 'persona-2', bindings: [qqBinding],
        segments: const ['should remain silent'], maySend: () async => false,
      );
      expect(muted.deliveredCount, 0);
      expect(adapters['ch-qq']!.sent, isEmpty);

      final qqResult = await manager.sendProactiveSegmentsForPersona(
        personaId: 'persona-2',
        bindings: [oneBotBinding, qqBinding],
        segments: const ['hello', 'vip'],
      );
      expect(qqResult.deliveredCount, 1);
      expect(adapters['ch-qq']!.sent, hasLength(1));
      expect(adapters['ch-qq']!.sent.single.target.senderId, 'vip-openid');
      expect(adapters['ch-qq']!.sent.single.text, 'hello\nvip');

      final proactiveParts = AssistantReplyText.prepareParts(
        'first\nline\r\n\r\nsecond\nline',
      );
      final storedBubbles = PacingEngine.groupParts(proactiveParts, maxBubbles: 2)
          .map(AssistantReplyText.joinParts).toList(growable: false);
      final formatted = await manager.sendProactiveSegmentsForPersona(
        personaId: 'persona-2',
        bindings: [qqBinding],
        segments: storedBubbles,
        singleMessageText: AssistantReplyText.joinParts(proactiveParts, preserveParagraphs: true),
      );
      expect(formatted.deliveredCount, 1);
      expect(storedBubbles, ['first line', 'second line']);
      expect(adapters['ch-qq']!.sent.last.text, 'first line\r\n\r\nsecond line');
      expect(adapters['ch-qq']!.sent.last.target.senderId, 'vip-openid');

      await manager.dispose();
    });

    test('WechatClawBotAdapter does not cache context_token for non-whitelisted sender',
        () async {
      final now = DateTime.now();
      final binding = ImChannelBinding(
        id: 'ch-wx',
        personaId: 'persona-wx',
        type: ImChannelType.wechatClawBot,
        enabled: true,
        secret: 'bot-token',
        allowedSenderIdsRaw: 'allowed@im.wechat',
        createdAt: now,
        updatedAt: now,
      );

      var pollCount = 0;
      final firstPollDelivered = Completer<void>();
      final stopLongPoll = Completer<void>();
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/ilink/bot/getupdates')) {
          pollCount++;
          if (pollCount == 1) {
            return http.Response(
              jsonEncode({
                'ret': 0,
                'get_updates_buf': 'buf-1',
                'msgs': [
                  {
                    'message_id': 'm-stranger',
                    'message_type': 1,
                    'from_user_id': 'stranger@im.wechat',
                    'context_token': 'ctx-stranger',
                    'item_list': [
                      {
                        'type': 1,
                        'text_item': {'text': 'hi'},
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (!firstPollDelivered.isCompleted) {
            firstPollDelivered.complete();
          }
          await stopLongPoll.future;
          return http.Response(
            jsonEncode({'ret': 0, 'get_updates_buf': 'buf-1', 'msgs': []}),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final adapter = WechatClawBotAdapter(binding, httpClient: client);
      await adapter.connect();
      await firstPollDelivered.future.timeout(const Duration(seconds: 2));

      expect(adapter.currentStatus.lastSeenSenderId, 'stranger@im.wechat');
      await expectLater(
        adapter.sendText(
          const ImReplyTarget(senderId: 'stranger@im.wechat'),
          'reply',
        ),
        throwsA(isA<ImAdapterException>()),
      );

      stopLongPoll.complete();
      await adapter.dispose();
    });
  });

  group('P0-4: Cloud sync transport security & WebDAV body timeout', () {
    test('CloudSyncTransport.redactError sanitizes embedded URL credentials and JSON tokens',
        () {
      final redacted = CloudSyncTransport.redactError(
        'Failed https://alice:s3cr3t@dav.example.com/sync?access_token=abc&status_code=200 '
        'body={"refresh_token":"r-xyz"}',
      );
      expect(redacted, isNot(contains('s3cr3t')));
      expect(redacted, isNot(contains('abc')));
      expect(redacted, isNot(contains('r-xyz')));
      expect(redacted, contains('status_code=200'));
    });

    test('OneDriveTransport rejects untrusted @odata.nextLink and non-HTTPS downloadUrl',
        () async {
      final secretStore = InMemorySecretStore();
      await secretStore.write(
        'dearfriend_onedrive_tokens_v1',
        jsonEncode({
          'accessToken': 'od-secret-token',
          'refreshToken': 'od-refresh',
          'expiresAtMs':
              DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
        }),
      );

      var evilRequested = false;
      final client = MockClient((req) async {
        if (req.url.host == 'evil.example') {
          evilRequested = true;
          return http.Response('{}', 200);
        }
        if (req.url.path.endsWith('/children')) {
          return http.Response(
            jsonEncode({
              'value': [],
              '@odata.nextLink': 'https://evil.example/steal-token',
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'eTag': '"e1"',
            '@microsoft.graph.downloadUrl': 'http://insecure.example/file',
          }),
          200,
        );
      });

      final auth = OneDriveAuthService(
        secretStore: secretStore,
        client: client,
      );
      final transport = OneDriveTransport(
        authService: auth,
        clientId: 'client-1',
        client: client,
      );

      await expectLater(
        transport.listDirectory('history'),
        throwsA(isA<CloudSyncTransportException>()),
      );
      expect(evilRequested, isFalse);

      await expectLater(
        transport.getFile('manifest.json'),
        throwsA(isA<CloudSyncTransportException>()),
      );
    });

    test('WebDavTransport enforces timeout while reading response body stream',
        () async {
      final hangingBody = StreamController<List<int>>();
      final transport = WebDavTransport(
        baseUrl: 'https://dav.example.com/dav',
        remoteDir: '/DearFriend',
        username: 'u',
        password: 'p',
        requestTimeout: const Duration(milliseconds: 100),
        client: _StreamingMockClient(
          (_) async => http.StreamedResponse(hangingBody.stream, 200),
        ),
      );

      await expectLater(
        transport.getFile('manifest.json'),
        throwsA(
          isA<CloudSyncTransportException>().having(
            (e) => e.message,
            'message',
            contains('超时'),
          ),
        ),
      );
      await hangingBody.close();
    });
  });

  group('P0-2: Cloud sync concurrent mutation preservation & restore safety', () {
    test('local message written during pull is preserved instead of overwritten',
        () async {
      final dirA = await Directory.systemTemp.createTemp('df_p0_sync_a_');
      final dirB = await Directory.systemTemp.createTemp('df_p0_sync_b_');
      addTearDown(() async {
        if (await dirA.exists()) await dirA.delete(recursive: true);
        if (await dirB.exists()) await dirB.delete(recursive: true);
      });

      final storeA = LocalStore(
        DatabaseHelper(customPath: inMemoryDatabasePath),
        secretStore: InMemorySecretStore(),
      );
      final storeB = LocalStore(
        DatabaseHelper(customPath: inMemoryDatabasePath),
        secretStore: InMemorySecretStore(),
      );
      final transport = _HookedCloudTransport();
      final t0 = DateTime(2026, 6, 1, 10, 0);

      final persona = Persona(
        id: 'persona-sync',
        name: '小满',
        tagline: '暖心老友',
        systemPrompt: '你是温和的朋友',
        greeting: '你好呀',
        createdAt: t0,
        updatedAt: t0,
      );
      await storeA.upsertPersona(persona);
      await storeA.insertMessage(
        ChatMessage(
          id: 'msg-remote',
          personaId: persona.id,
          role: MessageRole.user,
          content: 'from device A',
          createdAt: t0,
          updatedAt: t0,
        ),
      );

      final engineA = CloudSyncEngine(
        store: storeA,
        imageStore: ChatImageStore(customRootDir: dirA),
        clock: () => t0,
      );
      await engineA.sync(
        transport: transport,
        config: const CloudSyncConfig(
          backend: CloudSyncBackend.webDav,
          deviceId: 'dev-a',
        ),
      );

      // Device B has same persona and starts a pull, while a local message is
      // written mid-flight before applySyncSnapshot runs.
      await storeB.upsertPersona(persona);
      var mutationEpoch = 0;
      var injected = false;
      transport.onBeforeGetFile = (path) async {
        if (!injected && path.startsWith('snapshots/')) {
          injected = true;
          await storeB.insertMessage(
            ChatMessage(
              id: 'msg-local-inflight',
              personaId: persona.id,
              role: MessageRole.user,
              content: 'written during sync',
              createdAt: t0.add(const Duration(seconds: 5)),
              updatedAt: t0.add(const Duration(seconds: 5)),
            ),
          );
          mutationEpoch++;
        }
      };

      final engineB = CloudSyncEngine(
        store: storeB,
        imageStore: ChatImageStore(customRootDir: dirB),
        clock: () => t0.add(const Duration(seconds: 10)),
      );
      await engineB.sync(
        transport: transport,
        config: const CloudSyncConfig(
          backend: CloudSyncBackend.webDav,
          deviceId: 'dev-b',
          lastSyncedRevision: 0,
        ),
        readLocalMutationEpoch: () => mutationEpoch,
      );

      final messagesB = await storeB.getMessages(persona.id);
      final ids = messagesB.map((m) => m.id).toSet();
      expect(ids, containsAll(['msg-remote', 'msg-local-inflight']));
    });

    test('restoreHistorySnapshot does not overwrite local DB when cloud push fails',
        () async {
      final dir = await Directory.systemTemp.createTemp('df_p0_restore_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      final store = LocalStore(
        DatabaseHelper(customPath: inMemoryDatabasePath),
        secretStore: InMemorySecretStore(),
      );
      final transport = _HookedCloudTransport();
      final t0 = DateTime(2026, 6, 2, 10, 0);
      final persona = Persona(
        id: 'persona-r',
        name: '原角色',
        tagline: '测试',
        systemPrompt: 'prompt',
        greeting: 'hi',
        createdAt: t0,
        updatedAt: t0,
      );
      await store.upsertPersona(persona);
      await store.insertMessage(
        ChatMessage(
          id: 'msg-v1',
          personaId: persona.id,
          role: MessageRole.user,
          content: 'v1',
          createdAt: t0,
          updatedAt: t0,
        ),
      );

      final engine = CloudSyncEngine(
        store: store,
        imageStore: ChatImageStore(customRootDir: dir),
        clock: () => t0,
      );
      final firstOutcome = await engine.sync(
        transport: transport,
        config: const CloudSyncConfig(
          backend: CloudSyncBackend.webDav,
          deviceId: 'dev-r',
        ),
      );
      final history = await engine.listHistory(transport);
      expect(history, isNotEmpty);

      // Mutate locally so local DB differs from v1.
      await store.insertMessage(
        ChatMessage(
          id: 'msg-v2',
          personaId: persona.id,
          role: MessageRole.user,
          content: 'v2 local',
          createdAt: t0.add(const Duration(minutes: 1)),
          updatedAt: t0.add(const Duration(minutes: 1)),
        ),
      );

      transport.failPutManifest = true;
      await expectLater(
        engine.restoreHistorySnapshot(
          transport: transport,
          config: CloudSyncConfig(
            backend: CloudSyncBackend.webDav,
            deviceId: 'dev-r',
            lastSyncedRevision: firstOutcome.revision,
          ),
          historyRelativePath: history.first.relativePath,
        ),
        throwsA(isA<CloudSyncTransportException>()),
      );

      final messagesAfterFailure = await store.getMessages(persona.id);
      expect(
        messagesAfterFailure.map((m) => m.id),
        contains('msg-v2'),
      );
    });

    test('CloudSyncCoordinator surfaces error to concurrent manual syncNow when silent fails',
        () async {
      SharedPreferences.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp('df_p0_coord_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      final store = LocalStore(
        DatabaseHelper(customPath: inMemoryDatabasePath),
        secretStore: InMemorySecretStore(),
      );
      final gate = Completer<void>();
      final transport = _HookedCloudTransport()
        ..onBeforeGetFile = (_) async {
          await gate.future;
          throw const CloudSyncTransportException('network down');
        };

      final coordinator = CloudSyncCoordinator(
        store: store,
        imageStore: ChatImageStore(customRootDir: dir),
        transportFactory: (_, _, _) => transport,
      );
      await coordinator.initialize();
      await coordinator.saveWebDavSettings(
        preset: WebDavPreset.custom,
        url: 'https://dav.example.com/dav',
        remoteDir: '/DearFriend',
        username: 'u',
        password: 'p',
      );

      final silentFuture = coordinator.syncNow(silent: true);
      final manualFuture = coordinator.syncNow(silent: false);
      gate.complete();

      final silentOutcome = await silentFuture;
      expect(silentOutcome.action, CloudSyncAction.upToDate);
      await expectLater(
        manualFuture,
        throwsA(isA<CloudSyncTransportException>()),
      );
      coordinator.dispose();
    });
  });

  group('P0-6: MemoryScreen modal controller lifecycle during exit transition', () {
    testWidgets('closing summary editor modal does not throw during exit animation',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      late AppState appState;
      await tester.runAsync(() async {
        final store = LocalStore(
          DatabaseHelper(customPath: inMemoryDatabasePath),
          secretStore: InMemorySecretStore(),
        );
        appState = AppState(
          store: store,
          chatService: OpenAiChatService(
            client: MockClient((_) async => http.Response('{}', 200)),
          ),
          defaultMessageDebounceEnabled: false,
        );
        await appState.initialize();
      });
      addTearDown(appState.dispose);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: appState,
          child: AppL10nScope(
            l10n: AppL10n.of(appState.language),
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: const Scaffold(body: MemoryView()),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final l10n = AppL10n.of(appState.language);
      await tester.tap(find.text(l10n.edit).first);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l10n.editSummaryTitle), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, '我们常一起聊乌龙茶');
      await tester.pump();
      await tester.tap(find.text(l10n.saveSummary));
      // Alternate pump (advances exit animation & FakeAsync microtasks) and
      // runAsync (lets sqflite FFI isolate round-trips complete).
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
      }
      await tester.pump(const Duration(seconds: 3));

      expect(tester.takeException(), isNull);
      expect(appState.activePersona!.conversationSummary, '我们常一起聊乌龙茶');
    });
  });
}
