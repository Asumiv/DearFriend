import 'dart:convert';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/context_summary_chunk.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_export_service.dart';
import 'package:dear_friend/services/llm_response_utils.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/proactive_checkin_service.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final base = DateTime(2026, 12, 16, 14);
const api = ApiProviderConfig(id: 'mock', name: 'Mock', baseUrl: 'https://api.example.com',
    apiKey: 'placeholder', model: 'fake', contextTokenLimit: 4000);

Persona profile(String id) => Persona(id: id, name: 'A Friend', tagline: '',
    systemPrompt: 'Be considerate.', greeting: '', createdAt: base, updatedAt: base);

ChatMessage msg(String id, String text, {
  String persona = 'p', MessageRole role = MessageRole.user,
  int minutes = 0, DateTime? updated, String? quote,
  bool hidden = false,
}) => ChatMessage(
  id: id, personaId: persona, role: role, content: text,
  createdAt: base.add(Duration(minutes: minutes)), updatedAt: updated,
  replyToMessageId: quote, excludedFromContext: hidden,
);

LocalStore makeStore(DatabaseHelper db) =>
    LocalStore(db, secretStore: InMemorySecretStore());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('metadata survives SQLite, backup merge and a legacy rewrite without exposing hidden data', () async {
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final restoredDb = DatabaseHelper(customPath: inMemoryDatabasePath);
    addTearDown(db.close);
    addTearDown(restoredDb.close);
    final store = makeStore(db);
    final restored = makeStore(restoredDb);
    await store.upsertPersona(profile('p'));
    final source = msg('a', '不能发给模型').copyWith(imagePaths: ['managed/image.png']);
    await store.insertMessage(source);
    await store.insertMessage(msg('b', '后续', minutes: 1, quote: 'a'));
    final managed = (await store.updateChatMessageManagement(
      'p', 'a', favorite: true, pinned: true, excludedFromContext: true,
    ))!;
    final persisted = (await store.getChatMessage('p', managed.id))!;
    expect(persisted.favorite && persisted.pinned && persisted.excludedFromContext, isTrue);
    expect(persisted.content, source.content);
    expect((await store.getPersona('p'))?.modelContextBarrier, isNotNull);
    final wire = persisted.toJson();
    expect(wire['content'], isEmpty);
    expect(wire['isError'], isTrue);
    expect(wire['imagePaths'], isNull);
    final restoredMemory = BackupBundle.fromJsonString((await store.exportBackup()).toPrettyJson());
    await restored.importBackup(restoredMemory);
    final locallyRestored = (await restored.getChatMessage('p', 'a'))!;
    expect(locallyRestored.content, source.content);
    expect(locallyRestored.imagePaths, source.imagePaths);
    expect((await restored.getChatMessage('p', 'b'))?.replyToMessageId, 'a');
    final legacy = ChatMessage.fromJson({...wire, 'chatMeta': null,
        'updatedAt': DateTime.now().add(const Duration(days: 1)).toIso8601String()});
    final merge = ChatMessage.mergeVersions(legacy, locallyRestored);
    expect(merge.content, source.content);
    expect(merge.excludedFromContext, isTrue);

    expect((await restored.getRecentMessageTurns('p', turnLimit: 5)).map((m) => m.id),
        contains('a'));
    expect((await restored.getRecentMessageTurns('p', turnLimit: 5, forModel: true))
        .map((m) => m.id), ['b']);
  });

  test('quoted or summarized excluded messages cannot bypass ordinary or proactive payloads', () {
    const secret = 'hidden-ref-token-38591';
    final oldBarrier = base.add(const Duration(minutes: 6));
    final newBarrier = base.add(const Duration(minutes: 9));
    final friend = profile('p').copyWith(
      modelContextBarrier: oldBarrier, rollingSummaryBarrier: oldBarrier,
      rollingSummaryAt: base.add(const Duration(minutes: 7)), conversationSummary: secret,
    );
    final hidden = msg('hidden', secret, minutes: 1, updated: newBarrier, hidden: true);
    final display = msg('public', 'Visible reference', role: MessageRole.assistant, minutes: 2);
    final quotedSafe = msg('first-quote', 'Normal reference', minutes: 3, quote: 'public');
    final quotedHidden = msg('second-quote', 'Keep this useful', minutes: 4, quote: 'hidden');
    final stale = ContextSummaryChunk(
      id: 'stale', personaId: 'p', summary: secret, fromCreatedAt: base, toCreatedAt: base,
      createdAt: base.add(const Duration(minutes: 20)), modelContextBarrier: oldBarrier,
    );
    final memory = MemoryItem(id: 'old-memory', personaId: 'p',
      content: secret, importance: MemoryImportance.core, createdAt: base,
      source: MemorySource('hidden', hidden.createdAt, secret));
    final parts = [hidden, display, quotedSafe, quotedHidden];
    final prompt = PromptBuilder.buildRequestMessages(
      persona: friend, memories: [memory], history: parts,
      contextLimit: 30, contextSummaries: [stale],
    );
    final data = jsonEncode(prompt);
    expect(data, isNot(contains(secret)));
    expect(data, contains('quotedHistorical'));
    expect(data, contains('Visible reference'));
    expect(data, contains('Keep this useful'));
    final proactive = ProactiveCheckinService.buildProactivePayload(
      persona: friend, lastInteractionAt: base, contextLimit: 30,
    );
    expect(jsonEncode(proactive), isNot(contains(secret)));

    final extraction = LlmResponseUtils.prepareEvidence(
      provider: api, requestedOutput: 100, system: 'Extract only facts',
      history: parts, memories: const [], summaries: const [], personaId: 'p',
    )!;
    expect(jsonEncode(extraction.messages), isNot(contains(secret)));
    expect(extraction.sources.containsKey(hidden.id), isFalse);
  });

  test('copy order, PNG export and hostile canvas size remain bounded locally', () async {
    final rows = [msg('1', 'first'), msg('2', 'second', minutes: 2)];
    final plain = ChatExportService.asText(
        messages: rows, personaName: 'Friend', userName: 'Me', attachmentLabel: 'Image');
    expect(plain.indexOf('first'), lessThan(plain.indexOf('second')));
    final png = await ChatExportService.asPng(
        messages: rows, personaName: 'Friend', userName: 'Me',
        attachmentLabel: 'Image', resolveImage: (_) => null);
    expect(png.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    await expectLater(ChatExportService.asPng(
      messages: List.generate(260, (i) => msg('$i', 'row $i')),
      personaName: 'Friend', userName: 'Me', attachmentLabel: 'Image', resolveImage: (_) => null,
    ), throwsA(isA<ChatExportTooLong>()));
  });

  test('historical regeneration and branching keep the original and do not send future turns', () async {
    SharedPreferences.setMockInitialValues({});
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final store = makeStore(db);
    final captured = <String>[];
    final state = AppState(store: store, chatService: OpenAiChatService(
      client: MockClient((request) async {
        captured.add(request.body);
        return http.Response('{"choices":[{"message":{"content":"alternative"}}]}',
            200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    ));
    addTearDown(() async { state.dispose(); await db.close(); });
    await state.initialize();
    await state.saveProvider(api);
    final persona = state.activePersona!;
    await state.savePersona(persona.copyWith(providerId: api.id));
    final prompt = msg('prompt', 'older question', persona: persona.id);
    final answer = msg('answer', 'original', persona: persona.id, role: MessageRole.assistant, minutes: 1);
    final later = msg('later', 'later personal detail', persona: persona.id, minutes: 3, quote: 'answer');
    for (final message in [prompt, answer, later]) { await store.insertMessage(message); }
    expect(await state.regenerateMessageVersion(answer), isTrue);
    expect(captured.single, contains(prompt.content));
    expect(captured.single, isNot(contains(later.content)));
    expect(captured.single, isNot(contains(answer.content)));
    final original = await store.getMessages(persona.id);
    expect(original.map((m) => m.content), containsAll([answer.content, later.content, 'alternative']));
    final alt = original.singleWhere((m) => m.alternativeToId == answer.id);
    expect(alt.excludedFromContext, isTrue);
    final branch = (await state.branchChatFrom(later, 'Separate branch'))!;
    final branchRows = await store.getMessages(branch.id);
    final branchPrompt = branchRows.singleWhere((m) => m.content == later.content);
    final branchAnswer = branchRows.singleWhere((m) => m.content == answer.content);
    expect(branchPrompt.replyToMessageId, branchAnswer.id);
    expect(branchAnswer.id, isNot(answer.id));
    expect(branch.proactiveEnabled, isFalse);
    await state.deleteSelectedMessages(branch.id, {branchAnswer.id});
    expect((await store.getMessages(branch.id)).map((m) => m.content), isNot(contains(answer.content)));
    expect((await store.getMessages(persona.id)).map((m) => m.content), contains(answer.content));
  });

  testWidgets('desktop right click and touch hold invoke the same message actions', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late DatabaseHelper db;
    late LocalStore store;
    late AppState state;
    late String friend;
    await tester.runAsync(() async {
      db = DatabaseHelper(customPath: inMemoryDatabasePath);
      store = makeStore(db);
      state = AppState(store: store, chatService: OpenAiChatService());
      await state.initialize();
      await state.setAutoMemorySettings(enabled: false, interval: 10);
      friend = state.activePersona!.id;
      await store.insertMessage(msg('menu-target', 'Chat actions visible', persona: friend,
          updated: DateTime.now()));
      final other = state.personas.firstWhere((p) => p.id != friend);
      await state.selectPersona(other.id);
      await state.selectPersona(friend);
    });
    addTearDown(() async {
      await tester.runAsync(() async { state.dispose(); await db.close(); });
    });
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final t = AppL10n.zhHans;
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: state, child: AppL10nScope(l10n: t, child: MaterialApp(
        theme: AppTheme.build(Brightness.light), home: const HomeScreen(),
      )),
    ));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
    }
    await settle();
    final bubble = find.byKey(const ValueKey('managed-message-menu-target'));
    Offset point() {
      final area = tester.getRect(bubble);
      return Offset(area.left + 10, area.center.dy);
    }
    await tester.tapAt(point(), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await settle();
    expect(find.text(t.chatQuoteReply), findsOneWidget);
    expect(find.text(t.chatSaveMemory), findsOneWidget);
    await tester.tap(find.text(t.chatQuoteReply));
    await settle();
    expect(find.byKey(const ValueKey('chat-reply-preview')), findsOneWidget);

    await tester.longPressAt(point());
    await settle();
    expect(find.text(t.chatQuoteReply), findsOneWidget);
    expect(find.text(t.chatExclude), findsOneWidget);
    await tester.tap(find.text(t.chatExclude));
    for (var i = 0; i < 80 && !state.messages.any(
        (m) => m.id == 'menu-target' && m.excludedFromContext); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 35));
    }
    expect(state.messages.any((m) => m.id == 'menu-target' && m.excludedFromContext), isTrue);
    final saved = await tester.runAsync(() => store.getChatMessage(friend, 'menu-target'));
    expect(saved?.excludedFromContext, isTrue);
    await settle();
    expect(find.text(t.chatLocalOnly), findsWidgets);
    await tester.tapAt(point(), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await settle();
    await tester.tap(find.text(t.chatSelect));
    await settle();
    expect(find.text(t.chatSelected(1)), findsOneWidget);
    expect(find.byTooltip(t.chatExportText), findsOneWidget);
    expect(find.byTooltip(t.chatExportImage), findsOneWidget);
    await tester.tap(find.byTooltip(t.deleteMessage));
    await settle();
    expect(find.text(t.chatDeleteSelected(1)), findsOneWidget);
    await tester.tap(find.text(t.cancel).last);
    await settle();
    expect(state.messages.any((m) => m.id == 'menu-target'), isTrue);

    // A hidden workspace keeps its UI state, but a different friend must not
    // inherit the selection or reply target when the chat pane is reused.
    final replyPreview = find.byKey(const ValueKey('chat-reply-preview'));
    await tester.tap(find.text(t.navFriends).first);
    await settle();
    expect(replyPreview, findsNothing);
    await tester.tap(find.text(t.navChat).first);
    await settle();
    expect(replyPreview, findsOneWidget);
    expect(find.text(t.chatSelected(1)), findsOneWidget);

    final otherId = state.personas.firstWhere((p) => p.id != friend).id;
    await tester.runAsync(() => state.selectPersona(otherId));
    await settle();
    expect(replyPreview, findsNothing);
    expect(find.text(t.chatSelected(1)), findsNothing);
    await tester.runAsync(() => state.selectPersona(friend));
    await settle();
    expect(replyPreview, findsOneWidget);
    expect(find.text(t.chatSelected(1)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
