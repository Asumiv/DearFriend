import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/screens/memory_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  testWidgets('member selection scopes the empty state editor and hides private facts', (tester) async {
    SharedPreferences.setMockInitialValues({});
    DatabaseHelper.ensurePlatformInitialized();
    late DatabaseHelper db;
    late AppState state;
    const member = (channelType: 'onebot_v11', channelId: 'bot', groupId: '123', senderId: '456');
    await tester.runAsync(() async {
      db = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(db, secretStore: InMemorySecretStore());
      state = AppState(store: store, chatService: OpenAiChatService());
      await state.initialize();
      await store.insertMessage(ChatMessage(
        id: 'other-group', personaId: state.activePersonaId!, role: MessageRole.user,
        qqMember: (channelType: 'onebot_v11', channelId: 'bot', groupId: '999', senderId: '456'),
        content: 'hello', createdAt: DateTime.now(),
      ));
      await state.saveMemory(MemoryItem(id: 'private', personaId: state.activePersonaId!,
          content: 'private note', createdAt: DateTime.now()));
      await state.saveMemory(MemoryItem(id: 'archived', personaId: state.activePersonaId!,
          qqMember: member, content: 'old note', createdAt: DateTime.now(), archivedAt: DateTime.now()));
    });
    tester.view.physicalSize = const Size(1100, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: state,
      child: AppL10nScope(l10n: AppL10n.zhHans, child: MaterialApp(
        theme: AppTheme.build(Brightness.light), home: const Scaffold(body: MemoryView()),
      )),
    ));
    // The decorative backdrop animates continuously.
    Future<void> advance() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }
    // Wait for the member directory's SQLite read before opening the picker.
    await tester.runAsync(() => state.qqMemberDirectory(state.activePersonaId!));
    await advance();
    expect(find.text('private note'), findsOneWidget);
    expect(find.text(AppL10n.zhHans.memoryViewOriginal), findsNothing);
    final filter = find.byKey(const ValueKey('memory-member-filter'));
    final filterY = tester.getTopLeft(filter).dy;
    expect(tester.getSize(filter).width, lessThan(400));
    await tester.tap(find.text(AppL10n.zhHans.memoryAllChats));
    await advance();
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(find.textContaining(AppL10n.zhHans.qqStats(0, 1)), findsOneWidget);
    tester.view.physicalSize = const Size(360, 780);
    await advance();
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(1100, 1400);
    await advance();
    final otherMember = find.text(AppL10n.zhHans.qqMemberLabel('999', '456'));
    expect(otherMember, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('qq-group-filter')));
    await advance();
    await tester.tap(find.textContaining('123 · OneBot').last);
    await advance();
    expect(otherMember, findsNothing);
    final search = find.byKey(const ValueKey('qq-member-search'));
    final searchOrigin = tester.getTopLeft(search);
    expect(find.textContaining(' · bot'), findsNothing);
    await tester.enterText(search, '789');
    await advance();
    expect(find.text(AppL10n.zhHans.qqNoMatches), findsOneWidget);
    expect(tester.getTopLeft(search), searchOrigin);
    await tester.enterText(search, '456');
    await advance();
    await tester.tap(find.text(AppL10n.zhHans.qqMemberLabel('123', '456')).last);
    await advance();
    expect(find.text('private note'), findsNothing);
    expect(tester.getTopLeft(filter).dy, filterY);
    await tester.tap(find.text(AppL10n.zhHans.addFirstMemory));
    await advance();
    expect(find.text(AppL10n.zhHans.qqMemberLabel('123', '456')), findsNWidgets(2));
    await tester.tap(find.text(AppL10n.zhHans.cancel));
    await advance();
    await tester.tap(find.byTooltip(AppL10n.zhHans.qqClear));
    await advance();
    expect(find.textContaining(AppL10n.zhHans.qqConfirmClear(1)), findsOneWidget);
    await tester.tap(find.text(AppL10n.zhHans.cancel));
    await advance();
    expect(state.memories.any((m) => m.id == 'archived'), isTrue);
    await tester.tap(find.text(AppL10n.zhHans.qqMemberLabel('123', '456')));
    await advance();
    expect(otherMember, findsNothing);
    expect(find.textContaining('123 · OneBot'), findsOneWidget);
    await tester.tap(find.text(AppL10n.zhHans.memoryAllChats).last);
    await advance();
    expect(find.text('private note'), findsOneWidget);
    await tester.runAsync(() async {
      state.dispose();
      await db.close();
    });
  });

  testWidgets(
    'MemoryView paints all rows including the last rounded row without border error',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      late DatabaseHelper dbHelper;
      late AppState state;

      await tester.runAsync(() async {
        dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
        final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
        state = AppState(
          store: store,
          chatService: OpenAiChatService(),
        );
        await state.initialize();

        final personaId = state.activePersona!.id;
        final baseTime = DateTime(2026, 12, 14, 12, 0);
        final items = [
          MemoryItem(
            id: 'mem-1',
            personaId: personaId,
            content: '第一条偏好记忆',
            category: '偏好',
            createdAt: baseTime,
          ),
          MemoryItem(
            id: 'mem-2',
            personaId: personaId,
            content: '第二条经历记忆',
            category: '经历',
            createdAt: baseTime.add(const Duration(minutes: 1)),
          ),
          MemoryItem(
            id: 'mem-3',
            personaId: personaId,
            content: '第三条偏好记忆',
            category: '偏好',
            createdAt: baseTime.add(const Duration(minutes: 2)),
          ),
          MemoryItem(
            id: 'mem-4',
            personaId: personaId,
            content: '第四条关系记忆（末行）',
            category: '关系',
            createdAt: baseTime.add(const Duration(minutes: 3)),
          ),
        ];
        for (final item in items) {
          await state.saveMemory(item);
        }
      });

      // Use a tall viewport so all 4 memory rows are painted on screen.
      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: AppL10nScope(
            l10n: AppL10n.zhHans,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: const Scaffold(body: MemoryView()),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byType(CustomScrollView)).right,
        closeTo(1200.0, 0.5),
      );
      expect(find.text('第一条偏好记忆'), findsOneWidget);
      expect(find.text('第二条经历记忆'), findsOneWidget);
      expect(find.text('第三条偏好记忆'), findsOneWidget);
      expect(find.text('第四条关系记忆（末行）'), findsOneWidget);

      // Filter down to a single item (isFirst && isLast) and verify painting.
      await tester.tap(find.text('关系').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(tester.takeException(), isNull);
      expect(find.text('第四条关系记忆（末行）'), findsOneWidget);
      expect(find.text('第一条偏好记忆'), findsNothing);

      await tester.runAsync(() async {
        state.dispose();
        await dbHelper.close();
      });
    },
  );

  testWidgets(
    'Memory and Friends tabs align scrollbars to the far right edge without controller conflict',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      late DatabaseHelper dbHelper;
      late AppState state;

      await tester.runAsync(() async {
        dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
        final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
        state = AppState(
          store: store,
          chatService: OpenAiChatService(),
        );
        await state.initialize();
      });

      tester.view.physicalSize = const Size(1400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: AppL10nScope(
            l10n: AppL10n.zhHans,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: const HomeScreen(),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // Visit Friends tab (wide window > 1120px) -> ListView must span full 1400px width.
      await tester.tap(find.text('朋友').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final friendsListFinder = find.byType(ListView);
      expect(friendsListFinder, findsOneWidget);
      expect(tester.getRect(friendsListFinder).right, closeTo(1400.0, 0.5));
      expect(
        tester.widget<ListView>(friendsListFinder).controller,
        isNotNull,
      );

      // Visit Memory tab while Friends stays kept-alive -> CustomScrollView must
      // span full 1400px width with its own ScrollController and zero errors.
      await tester.tap(find.text('记忆').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final memoryScrollFinder = find.byType(CustomScrollView);
      expect(memoryScrollFinder, findsOneWidget);
      expect(tester.getRect(memoryScrollFinder).right, closeTo(1400.0, 0.5));
      expect(
        tester.widget<CustomScrollView>(memoryScrollFinder).controller,
        isNotNull,
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() async {
        state.dispose();
        await dbHelper.close();
      });
    },
  );
}
