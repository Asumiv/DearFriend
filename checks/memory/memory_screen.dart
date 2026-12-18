import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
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
