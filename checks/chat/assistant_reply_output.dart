import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/widgets/message_bubble.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _first = '你骂人连名字都打不对';
const _second = '智商低的是你';
const _joined = '$_first $_second';

const _provider = ApiProviderConfig(
  id: 'assistant-reply-fixture', name: 'Mock service',
  baseUrl: 'https://assistant-reply.example/v1',
  apiKey: 'fixture-only', model: 'mock-model',
);

class _Harness {
  _Harness(this._client, this._mediaRoot, this._pickPacingTarget);

  final http.Client _client;
  final Directory _mediaRoot;
  final int Function() _pickPacingTarget;
  final db = DatabaseHelper(customPath: inMemoryDatabasePath);
  late final store = LocalStore(db, secretStore: InMemorySecretStore());
  late final state = AppState(
    store: store,
    chatService: OpenAiChatService(client: _client),
    imageStore: ChatImageStore(customRootDir: _mediaRoot),
    pickPacingTarget: _pickPacingTarget,
  );

  static Future<_Harness> open(http.Client client, {
    bool pacing = false,
    int Function()? pickPacingTarget,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final h = _Harness(client,
        await Directory.systemTemp.createTemp('assistant_reply_fixture_'),
        pickPacingTarget ?? () => 2);
    await h.state.initialize();
    await h.state.setAutoMemorySettings(enabled: false, interval: 10);
    await h.state.setAutoCompressEnabled(false);
    await h.state.saveProvider(_provider);
    await h.state.savePersona(h.state.activePersona!.copyWith(
      providerId: _provider.id, humanizedPacing: pacing,
    ));
    return h;
  }

  String get owner => state.activePersonaId!;
  List<ChatMessage> get generated => [
    for (final row in state.messages)
      if (row.role == MessageRole.assistant && row.groupId != null) row,
  ];

  Future<String> rawBody(ChatMessage row) async {
    final engine = await db.database;
    final results = await engine.query('messages',
        columns: ['content'], where: 'id = ?', whereArgs: [row.id]);
    return results.single['content']! as String;
  }

  Future<void> close() async {
    await state.providerUsageSettled;
    state.dispose();
    await db.close();
    await _mediaRoot.delete(recursive: true);
  }
}

class _Wire {
  final _data = StreamController<List<int>>();
  final requested = Completer<void>();

  http.Client get client => MockClient.streaming((request, body) async {
    final payload = jsonDecode(await body.bytesToString()) as Map;
    expect(payload['stream'], isTrue);
    expect(request.url.host, 'assistant-reply.example');
    requested.complete();
    return http.StreamedResponse(
      _data.stream, 200, headers: {'content-type': 'text/event-stream; charset=utf-8'},
    );
  });

  void delta(String text) {
    final raw = utf8.encode('data: ${jsonEncode({
      'choices': [{'delta': {'content': text}}],
    })}\r\n\r\n');
    // Split framing too, so a model delta does not have to arrive in a single
    // HTTP chunk and CR/LF handling is exercised at both layers.
    _data.add(raw.sublist(0, raw.length - 3));
    _data.add(raw.sublist(raw.length - 3));
  }

  void done() {
    _data.add(utf8.encode('data: [DONE]\r\n\r\n'));
    close();
  }

  void close() {
    if (!_data.isClosed) unawaited(_data.close());
  }
}

Future<void> _until(bool Function() ready, String when) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 3)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue, reason: 'timed out waiting for $when');
}

http.Client _completions(String raw, {void Function(String)? capture}) =>
    MockClient((request) async {
      expect(request.url.host, 'assistant-reply.example');
      final decoded = jsonDecode(request.body) as Map;
      expect(decoded['stream'] != true, isTrue);
      capture?.call(request.body);
      return http.Response(
        jsonEncode({'choices': [{'message': {'content': raw}}]}),
        200, headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();

  testWidgets('live CR/LF deltas, stored assistant reply, and whole-message copy agree',
      (tester) async {
    const authorInput = 'Keep this user line.\nIt must stay a newline.';
    final fixture = await tester.runAsync(() async {
      // Create MockClient, controller and request inside the same real clock
      // zone. A controller or completer created by the widget's fake clock
      // can otherwise queue its events while the real timer is waiting.
      final wire = _Wire();
      final h = await _Harness.open(wire.client);
      addTearDown(() async => tester.runAsync(h.close));
      addTearDown(wire.close);
      final send = h.state.sendMessage(authorInput);
      try {
        await wire.requested.future.timeout(const Duration(seconds: 3));
        wire.delta(_first);
        await _until(() => h.state.streamingContentNotifier.value == _first, 'the first delta');
        wire.delta('\r');
        wire.delta('\n');
        wire.delta(_second);
        await _until(() => h.state.streamingContentNotifier.value == _joined,
            'the two lines to display on one line before completion');
        expect(h.generated, isEmpty);
      } finally {
        wire.done();
        await send.timeout(const Duration(seconds: 3));
      }
      final persisted = h.generated.single;
      expect(persisted.content, _joined);
      expect(await h.rawBody(persisted), _joined);
      expect((await h.store.getChatMessage(h.owner, persisted.id))?.content, _joined);
      final author = h.state.messages.lastWhere((m) => m.role == MessageRole.user);
      expect(await h.rawBody(author), authorInput);
      return (persona: h.state.activePersona!, reply: persisted);
    });
    // runAsync reports its exception through the widget test binding.
    if (fixture == null) return;

    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(call.arguments['text'] as String);
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(AppL10nScope(
      l10n: AppL10n.en,
      child: MaterialApp(theme: AppTheme.build(Brightness.light), home: Scaffold(
        body: ListView(children: [
          MessageBubble(message: fixture.reply, persona: fixture.persona),
        ]),
      )),
    ));
    await tester.pumpAndSettle();
    expect(find.text(_joined, findRichText: true), findsOneWidget);
    final surface = find.byKey(ValueKey('managed-message-${fixture.reply.id}'));
    final bounds = tester.getRect(surface);
    // Click the bubble's action surface, not the nested selectable Markdown.
    await tester.tapAt(Offset(bounds.left + 6, bounds.center.dy),
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppL10n.en.copyContent));
    await tester.pumpAndSettle();
    expect(copied, [_joined]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('stop persists the same normalized partial output once', () async {
    final wire = _Wire();
    final h = await _Harness.open(wire.client);
    addTearDown(h.close);
    addTearDown(wire.close);
    final send = h.state.sendMessage('Stop my test reply.');
    await wire.requested.future.timeout(const Duration(seconds: 3));
    wire.delta('An unfinished line\n');
    wire.delta('wrapped across two deltas');
    const partial = 'An unfinished line wrapped across two deltas';
    await _until(() => h.state.streamingContentNotifier.value == partial, 'partial output');
    expect(h.generated, isEmpty);
    final stopped = h.state.stopGeneration();
    await Future.wait([send, stopped]).timeout(const Duration(seconds: 3));
    final saved = h.generated.single;
    expect(saved.content, partial);
    expect(await h.rawBody(saved), partial);
    final stored = (await h.store.getMessages(h.owner)).where((row) =>
        row.role == MessageRole.assistant && row.groupId != null);
    expect(stored.map((row) => row.id), [saved.id]);
    expect((await h.store.getPersona(h.owner))!.turnsSinceMemoryExtract, 1);
    expect(h.state.streamingContent, isEmpty);
  });

  test('each turn uses one pacing target for the prompt and saved bubbles', () async {
    final requests = <String>[];
    var draws = 0;
    final h = await _Harness.open(
      _completions('甲 ||| 乙 ||| 丙 ||| 丁 ||| 戊', capture: requests.add),
      pacing: true,
      pickPacingTarget: () => ++draws,
    );
    addTearDown(h.close);
    for (var count = 1; count <= 4; count++) {
      final before = h.generated.length;
      final send = h.state.sendMessage('第 $count 轮');
      if (count > 1) {
        await _until(() => h.state.isPacingBubbles, 'paced reply');
        h.state.skipPacing();
      }
      await send.timeout(const Duration(seconds: 3));
      expect(draws, count);
      final system = jsonDecode(requests.last)['messages'][0]['content'] as String;
      expect(system, contains('本轮日常聊天请回复 $count 句'));
      expect(system, isNot(contains('刚刚看到你的消息啦')));
      final bubbles = h.generated.skip(before).toList();
      expect(bubbles, hasLength(count));
      final stored = await Future.wait(bubbles.map(h.rawBody));
      expect(bubbles.map((bubble) => bubble.content), stored);
      expect(stored.join(' '), '甲 乙 丙 丁 戊');
    }
  });

  test('paced bubbles normalize prose without swallowing the split marker', () async {
    final h = await _Harness.open(
      _completions('第一段开始\n继续说。 ||| 第二段开始\n也接着说。'),
      pacing: true,
    );
    addTearDown(h.close);
    final send = h.state.sendMessage('Two paced bubbles, please.');
    await _until(() => h.state.isPacingBubbles, 'separate bubbles to be scheduled');
    h.state.skipPacing();
    await send.timeout(const Duration(seconds: 3));
    final generated = h.generated;
    expect(generated.map((m) => m.content), ['第一段开始 继续说。', '第二段开始 也接着说。']);
    expect(generated.map((m) => m.groupId).toSet(), hasLength(1));
    expect(await Future.wait(generated.map(h.rawBody)), ['第一段开始 继续说。', '第二段开始 也接着说。']);
  });

  test('historical regeneration only normalizes new prose; markdown breaks survive', () async {
    const raw = 'Wrapped opening\ncontinues here.\n\n'
        'Explicit hard break  \nafter the hard break.\n\n'
        '- first list item\n- second list item\n\n'
        '> first quote\n> second quote\n\n'
        '```dart\n  var x = 1;\n  print(x);\n```';
    final requests = <String>[];
    final h = await _Harness.open(_completions(raw, capture: requests.add));
    addTearDown(h.close);
    final at = DateTime(2024, 2, 3);
    final prompt = ChatMessage(
      id: 'old-question', personaId: h.owner, role: MessageRole.user,
      content: 'Older question\nwith an intentional break', createdAt: at,
    );
    final original = ChatMessage(
      id: 'older-reply', personaId: h.owner, role: MessageRole.assistant,
      content: 'Existing saved line\nremains unchanged.',
      createdAt: at.add(const Duration(minutes: 1)),
    );
    final later = ChatMessage(
      id: 'newer-question', personaId: h.owner, role: MessageRole.user,
      content: 'Future message not included here.', createdAt: at.add(const Duration(minutes: 2)),
    );
    for (final row in [prompt, original, later]) {
      await h.store.insertMessage(row, trackUnread: false);
    }
    expect(await h.state.regenerateMessageVersion(original), isTrue);
    expect(requests.single, isNot(contains(later.content)));
    expect(await h.rawBody(prompt), prompt.content);
    expect(await h.rawBody(original), original.content);
    final reply = (await h.store.getAllPersonaMessages(h.owner))
        .singleWhere((m) => m.alternativeToId == original.id);
    expect(reply.excludedFromContext, isTrue);
    final expected = raw.replaceFirst('Wrapped opening\ncontinues', 'Wrapped opening continues');
    expect(reply.content, expected);
    expect(await h.rawBody(reply), expected);
  });
}
