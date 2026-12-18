import 'dart:async';

import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home/chat_message_list.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _GatedPageStore extends LocalStore {
  _GatedPageStore(super.db) : super(secretStore: InMemorySecretStore());
  Completer<void>? olderGate;
  Completer<void>? windowGate;
  int windowReads = 0;

  @override
  Future<List<ChatMessage>> getMessageWindow(
    String personaId,
    String targetId, {
    int radius = 25,
  }) async {
    windowReads++;
    final gate = windowGate;
    if (gate != null) await gate.future;
    return super.getMessageWindow(personaId, targetId, radius: radius);
  }

  @override
  Future<List<ChatMessage>> getMessagePage(
    String personaId, {
    ChatMessage? before,
    ChatMessage? after,
    int limit = 80,
  }) async {
    if (before != null && olderGate != null) await olderGate!.future;
    return super.getMessagePage(
      personaId,
      before: before,
      after: after,
      limit: limit,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();
  late DatabaseHelper db;
  late _GatedPageStore store;
  late AppState state;
  late String owner;

  Future<void> seed() async {
    SharedPreferences.setMockInitialValues({});
    db = DatabaseHelper(customPath: inMemoryDatabasePath);
    store = _GatedPageStore(db);
    await store.seedDefaultsIfEmpty();
    owner = (await store.getPersonas()).first.id;
    await store.clearMessages(owner);
    final database = await db.database;
    await database.transaction((txn) async {
      final batch = txn.batch();
      for (var i = 0; i < 360; i++) {
        batch.insert(
          'messages',
          ChatMessage(
            id: 'm$i',
            personaId: owner,
            role: i.isEven ? MessageRole.user : MessageRole.assistant,
            createdAt: DateTime.fromMillisecondsSinceEpoch(5000),
            content: 'bubble $i',
            replyToMessageId: i == 357 ? 'm2' : null,
            pinned: i == 6,
            favorite: i == 7,
          ).toDbMap(),
        );
      }
      await batch.commit(noResult: true);
    });
    state = AppState(store: store, chatService: OpenAiChatService());
    await state.initialize();
  }

  test(
    'latest, pages and hit windows never mix even across tied timestamps',
    () async {
      await seed();
      addTearDown(db.close);
      addTearDown(state.dispose);
      expect(state.messages, hasLength(80));
      expect(state.messages.first.id, 'm280');
      expect(state.quotedChatMessage('m2')?.content, 'bubble 2');
      expect(state.latestPinnedMessage?.id, 'm6');
      expect((await state.markedChatMessages(owner)).map((m) => m.id), [
        'm7',
        'm6',
      ]);
      expect(await state.allChatMessageIds(owner), hasLength(360));
      expect(
        (await state.selectedChatMessages(owner, {
          'm350',
          'm17',
        })).map((m) => m.id),
        ['m17', 'm350'],
      );
      expect(await state.allChatMessagesForExport(owner), hasLength(360));

      await Future.wait([state.loadChatPage(), state.loadChatPage()]);
      expect(state.messages.map((m) => m.id), [
        for (var i = 230; i < 360; i++) 'm$i',
      ]);
      expect(await state.openChatMessage(owner, 'm60'), isTrue);
      expect(state.visibleChatMessages.map((m) => m.id), [
        for (var i = 35; i <= 85; i++) 'm$i',
      ]);
      await state.loadChatPage();
      await state.loadChatPage(newer: true);
      expect(state.visibleChatMessages.map((m) => m.id), [
        for (var i = 0; i <= 135; i++) 'm$i',
      ]);
      expect(state.messages.last.id, 'm359');
      expect(await state.openChatMessage(owner, 'deleted-missing'), isFalse);
      final quote = await store.getChatMessage(owner, 'm2');
      await state.updateChatMessage(quote!, content: 'edited quote');
      expect(state.quotedChatMessage('m2')?.content, 'edited quote');
      expect(state.visibleChatMessages[2].content, 'edited quote');
      state.backToLatestChat();
      expect(state.visibleChatMessages.first.id, 'm230');
      expect(state.visibleChatMessages.last.id, 'm359');
      final other = (await store.getPersonas())
          .firstWhere((p) => p.id != owner)
          .id;
      final jump = state.openChatMessage(owner, 'm2');
      await state.selectPersona(other);
      await jump;
      expect(state.chatAnchorId, isNull);
      expect(
        state.visibleChatMessages.every((m) => m.personaId == other),
        isTrue,
      );
      expect(state.quotedChatMessage('m2'), isNull);
    },
  );

  test('restoring a saved reader anchor is bounded and distinct from search', () async {
    await seed();
    addTearDown(db.close);
    addTearDown(state.dispose);
    expect(await state.restoreChatReading(owner, 'm111'), isTrue);
    expect(state.isChatReadingRestored, isTrue);
    expect(state.chatAnchorId, 'm111');
    expect(state.visibleChatMessages.map((m) => m.id),
        [for (var n = 86; n <= 136; n++) 'm$n']);
    expect(state.messages.last.id, 'm359');
    expect(store.windowReads, 1);

    expect(await state.openChatMessage(owner, 'm300'), isTrue);
    expect(state.isChatReadingRestored, isFalse);
    final cancel = Completer<void>();
    store.windowGate = cancel;
    var permitted = true;
    final lateRestore = state.restoreChatReading(owner, 'm111',
        mayPublish: () => permitted);
    permitted = false;
    cancel.complete();
    expect(await lateRestore, isFalse);
    expect(state.chatAnchorId, 'm300');
    expect(state.isChatReadingRestored, isFalse);
    state.backToLatestChat();
    expect(state.chatAnchorId, isNull);
    expect(state.visibleChatMessages.last.id, 'm359');
  });

  test('a rapid tap back to the current friend cancels a pending switch', () async {
    await seed();
    addTearDown(db.close);
    addTearDown(state.dispose);
    final other = (await store.getPersonas()).firstWhere((p) => p.id != owner).id;
    final delayedSwitch = state.selectPersona(other);
    await state.selectPersona(owner);
    await delayedSwitch;
    expect(state.activePersonaId, owner);
    expect(state.messages.last.id, 'm359');
  });

  testWidgets(
    'scrolling to the older edge loads fifty without jumping to newest',
    (tester) async {
      await tester.runAsync(seed);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: state,
              builder: (_, _) => ChatMessageList(
                state: state,
                persona: state.activePersona!,
                scrollSignal: 0,
                selectedIds: const {},
                onMessageAction: (_, _) {},
                onOpenQuote: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(ValueKey('chat-stream-$owner'));
      final controller = tester.widget<ListView>(list).controller!;
      expect(controller.offset, 0);
      final offset = controller.position.maxScrollExtent - 100;
      store.olderGate = Completer<void>();
      controller.jumpTo(offset);
      // Let Flutter settle its estimate of the preexisting variable-height
      // list before asserting that adding the page leaves that position alone.
      await tester.pumpAndSettle();
      final beforePage = controller.offset;
      expect(beforePage, greaterThan(500));
      final currentRow = find.text('bubble 282');
      expect(currentRow, findsOneWidget);
      final y = tester.getCenter(currentRow).dy;
      store.olderGate!.complete();
      for (var i = 0; i < 60 && state.messages.length == 80; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
      expect(state.messages.length, 130);
      expect(state.messages.first.id, 'm230');
      expect(controller.offset, closeTo(beforePage, 2));
      expect(tester.getCenter(currentRow).dy, closeTo(y, 2));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
      await tester.runAsync(db.close);
    },
  );
}
