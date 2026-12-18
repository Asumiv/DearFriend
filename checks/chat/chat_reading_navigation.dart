import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/chat_reading_l10n.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home/chat_message_list.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/widgets/message_bubble.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();

  late AppState state;
  late DatabaseHelper db;
  late Persona alpha;
  late Persona beta;

  Future<void> mount(WidgetTester tester) async {
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({
        'app_language': 'en',
        'chat_message_time_mode': 'hidden',
      });
      db = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(db, secretStore: InMemorySecretStore());
      await store.seedDefaultsIfEmpty();
      final friends = await store.getPersonas();
      alpha = friends.first;
      beta = friends.last;
      for (final friend in [alpha, beta]) {
        await store.clearMessages(friend.id);
        final prefix = friend.id == alpha.id ? 'alpha' : 'beta';
        for (var i = 0; i < 140; i++) {
          final time = switch (i) {
            < 137 => DateTime(2026, 5, 13, 23, 58),
            137 => DateTime(2026, 5, 14, 23, 58),
            _ => DateTime(2026, 5, 15, 0, 1),
          }.add(Duration(milliseconds: i));
          await store.insertMessage(
            ChatMessage(
              id: '$prefix-$i',
              personaId: friend.id,
              role: i.isOdd ? MessageRole.assistant : MessageRole.user,
              content: '$prefix-$i test message',
              createdAt: time.toUtc(),
            ),
            trackUnread: friend.id == beta.id && i == 139,
          );
        }
      }
      state = AppState(store: store, chatService: OpenAiChatService());
      await state.initialize();
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: AppL10nScope(
          l10n: AppL10n.en,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: const HomeScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> waitFor(WidgetTester tester, bool Function() predicate) async {
    for (var i = 0; i < 75 && !predicate(); i++) {
      await tester.pump(const Duration(milliseconds: 25));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(predicate(), isTrue);
    await tester.pumpAndSettle();
  }

  Finder bubble(String id) => find.byWidgetPredicate(
    (widget) => widget is MessageBubble && widget.message.id == id,
  );

  Future<void> search(WidgetTester tester, String keyword) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('ESC'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '$keyword test');
    final result = find.text('$keyword test message', findRichText: true);
    await waitFor(tester, () => result.evaluate().isNotEmpty);
    await tester.tap(result.last);
    await waitFor(
      tester,
      () => find.byKey(ValueKey('chat-hit-$keyword')).evaluate().isNotEmpty,
    );
  }

  testWidgets(
    'local calendar dates remain visible with all message clocks hidden',
    (tester) async {
      await mount(tester);
      expect(state.messageTimeMode, MessageTimeMode.hidden);
      expect(find.text('May 14, 2026'), findsOneWidget);
      expect(find.text('May 15, 2026'), findsOneWidget);
      expect(find.byType(TimeDivider), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'friend switch and repeated cross-chat searches restore the original viewport',
    (tester) async {
      await mount(tester);
      final stream = find.byKey(ValueKey('chat-stream-${alpha.id}'));
      final controller = tester.widget<ListView>(stream).controller!;
      controller.jumpTo(1270);
      await tester.pumpAndSettle();
      final visible = tester.getRect(find.byType(ChatMessageList));
      final candidates = tester.widgetList<MessageBubble>(
        find.byType(MessageBubble),
      );
      final originals = <String, double>{};
      for (final item in candidates) {
        final bounds = tester.getRect(bubble(item.message.id));
        if (bounds.top >= visible.top && bounds.bottom < visible.bottom) {
          originals[item.message.id] = bounds.top;
        }
      }
      expect(originals, isNotEmpty);
      final readingId = originals.keys.first;
      final y = originals[readingId]!;

      await tester.tap(find.text(beta.name).first);
      await waitFor(
        tester,
        () =>
            state.activePersonaId == beta.id &&
            bubble('beta-139').evaluate().isNotEmpty,
      );
      await tester.tap(find.text(alpha.name).first);
      await waitFor(
        tester,
        () =>
            state.activePersonaId == alpha.id &&
            state.isChatReadingRestored &&
            bubble(readingId).evaluate().isNotEmpty,
      );
      expect(tester.getTopLeft(bubble(readingId)).dy, closeTo(y, 3));

      await search(tester, 'beta-32');
      await search(tester, 'alpha-8');
      await tester.tap(find.text(AppL10n.en.backToReading));
      await waitFor(
        tester,
        () =>
            state.activePersonaId == alpha.id &&
            state.isChatReadingRestored &&
            bubble(readingId).evaluate().isNotEmpty,
      );
      expect(tester.getTopLeft(bubble(readingId)).dy, closeTo(y, 3));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'search does not mark even a visible latest message until Latest is selected',
    (tester) async {
      await mount(tester);
      expect(state.unreadChatCount(beta.id), 1);
      await search(tester, 'beta-139');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      expect(state.unreadChatCount(beta.id), 1);
      expect(state.firstUnreadChatId(beta.id), 'beta-139');
      expect(find.text('New messages'), findsNothing);
      expect(find.byKey(const ValueKey('chat-unread-beta-139')), findsNothing);
      expect(bubble('beta-139'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat-jump-latest')));
      await waitFor(tester, () => state.unreadChatCount(beta.id) == 0);
      expect(state.chatAnchorId, isNull);
      expect(find.byKey(const ValueKey('chat-unread-beta-139')), findsNothing);
      expect(bubble('beta-139'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'old reading position keeps its floating unread action without a timeline marker',
    (tester) async {
      await mount(tester);
      await tester.runAsync(() async {
        await state.selectPersona(beta.id);
        expect(await state.restoreChatReading(beta.id, 'beta-12'), isTrue);
      });
      final jump = find.byKey(const ValueKey('chat-jump-latest'));
      await waitFor(tester, () => jump.evaluate().isNotEmpty);
      expect(state.chatAnchorId, 'beta-12');
      expect(state.unreadChatCount(beta.id), 1);
      expect(
        find.descendant(
          of: jump,
          matching: find.text(AppL10n.en.chatUnreadJump(1)),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('chat-unread-beta-139')), findsNothing);
      await tester.tap(jump);
      await waitFor(tester, () => state.unreadChatCount(beta.id) == 0);
      expect(state.chatAnchorId, isNull);
      expect(bubble('beta-139'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-unread-beta-139')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
