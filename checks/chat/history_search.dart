import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/history_search.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();
  late DatabaseHelper db;
  late LocalStore store;
  late String first;
  late String second;
  final day = DateTime(2025, 12, 15);
  final next = DateTime(2025, 12, 16);

  Future<void> seed() async {
    db = DatabaseHelper(customPath: inMemoryDatabasePath);
    store = LocalStore(db, secretStore: InMemorySecretStore());
    await store.seedDefaultsIfEmpty();
    final friends = await store.getPersonas();
    first = friends.first.id;
    second = friends.last.id;
    await store.upsertMemory(MemoryItem(
      id: 'memory', personaId: second, content: '喜欢看海旅行', createdAt: day,
    ));
  }

  Future<void> add(String id, String owner, String text, DateTime time,
      {bool image = false, bool error = false}) {
    return store.insertMessage(ChatMessage(
      id: id, personaId: owner, content: text, createdAt: time,
      role: MessageRole.user, isError: error,
      imagePaths: image ? ['chat_images/test.png'] : [],
    ));
  }

  test('literal search, inclusive local days, stable pages and image captions', () async {
    await seed();
    addTearDown(db.close);
    await add('a', first, '看海 ABC%_?', day, image: true);
    await add('b', first, '看海', day);
    await add('c', first, '看海', next.subtract(const Duration(milliseconds: 1)));
    await add('d', first, '看海', next);
    await add('e', second, '看海', day);
    await add('f', first, '', day, image: true);
    await add('error', first, '看海', day, error: true);
    await add('before', first, '看海', day.subtract(const Duration(milliseconds: 1)));

    Future<List<String>> ids(int offset) async {
      final hits = await store.searchHistory(HistoryQuery(
        kind: HistoryKind.messages, keyword: ' 看海 ', personaId: first,
        startDay: day, endDay: day, limit: 2, offset: offset,
      ));
      return hits.map((h) => h.id).toList();
    }
    expect(await ids(0), ['c', 'b']);
    expect(await ids(2), ['a']);
    final images = await store.searchHistory(const HistoryQuery(kind: HistoryKind.images));
    expect(images.map((h) => h.id), ['f', 'a']);
    expect(images.first.imagePath, 'chat_images/test.png');
    expect((await store.searchHistory(const HistoryQuery(
      kind: HistoryKind.images, keyword: 'abc%_?',
    ))).single.id, 'a');
    expect((await store.searchHistory(const HistoryQuery(
      kind: HistoryKind.messages, keyword: '%',
    ))).single.id, 'a');
    expect(await store.searchHistory(const HistoryQuery(
      kind: HistoryKind.messages, keyword: "' OR 1=1 --",
    )), isEmpty);
    expect((await store.searchHistory(const HistoryQuery(
      kind: HistoryKind.memories, keyword: '看海',
    ))).single.id, 'memory');
    expect(await store.searchHistory(HistoryQuery(
      kind: HistoryKind.memories, keyword: '看海', personaId: first,
    )), isEmpty);
  });

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (finder.evaluate().isNotEmpty) return;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(finder, findsWidgets);
  }

  Future<void> shortcut(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('ESC'), findsOneWidget);
  }

  testWidgets('drawer remains reachable up to the wide layout and search survives lost focus',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    late AppState state;
    await tester.runAsync(() async {
      await seed();
      state = AppState(store: store, chatService: OpenAiChatService());
      await state.initialize();
    });
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: state,
      child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const HomeScreen()),
    ));
    for (final width in [699.0, 700.0, 760.0, 819.0]) {
      tester.view.physicalSize = Size(width, 780);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.menu_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsOneWidget);
      await tester.tapAt(const Offset(500, 260));
      await tester.pumpAndSettle();
    }
    tester.view.physicalSize = const Size(820, 780);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.menu_open_rounded), findsOneWidget);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    // The web key map includes the IME Process key and a separate scan code.
    await tester.sendKeyEvent(LogicalKeyboardKey.process,
      platform: 'web', physicalKey: PhysicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('ESC'), findsOneWidget);
    // A second shortcut inside the dialog must not stack another route.
    await shortcut(tester, LogicalKeyboardKey.keyK);
    await tester.tap(find.text('ESC'));
    await tester.pumpAndSettle();
    expect(find.text('ESC'), findsNothing);
    await shortcut(tester, LogicalKeyboardKey.keyF);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('ESC'), findsNothing);

    final l = AppL10n.zhHans;
    await tester.tap(find.text(l.navMemory));
    await tester.pump();
    await tester.pump(CladeMotion.page);
    // Drain the directory read before disposing the page and its test database.
    await tester.runAsync(() => state.qqMemberDirectory(state.activePersonaId!));
    await tester.pump();
    expect(find.text(l.chunksCountTag(0)), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
    await tester.runAsync(db.close);
  });

  testWidgets('Ctrl+F scopes results, Ctrl+K jumps across friends and opens memory',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    late AppState state;
    await tester.runAsync(() async {
      await seed();
      await add('local', first, '本地看海', day);
      for (var i = 0; i < 90; i++) {
        await add('other-$i', second, i == 7 ? '一起看海吧' : '气泡$i',
            day.add(Duration(minutes: i)));
      }
      state = AppState(store: store, chatService: OpenAiChatService());
      await state.initialize();
    });
    tester.view.physicalSize = const Size(1200, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: state,
      child: MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: const HomeScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await shortcut(tester, LogicalKeyboardKey.keyF);
    final search = find.byType(TextField).last;
    await tester.enterText(search, '看海');
    final local = find.text('本地看海', findRichText: true);
    await waitFor(tester, find.byWidgetPredicate((widget) =>
        widget is Text && widget.textSpan?.toPlainText() == '本地看海'));
    expect(local, findsWidgets);
    expect(find.text('一起看海吧', findRichText: true), findsNothing);
    expect(find.text('喜欢看海旅行', findRichText: true), findsNothing);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    await shortcut(tester, LogicalKeyboardKey.keyK);
    await tester.enterText(search, '看海');
    final hit = find.text('一起看海吧');
    await waitFor(tester, hit);
    final span = tester.widget<Text>(hit).textSpan as TextSpan;
    expect(span.children!.whereType<TextSpan>().any((s) =>
        s.text == '看海' && s.style?.backgroundColor != null), isTrue);
    expect(find.text('喜欢看海旅行', findRichText: true), findsOneWidget);
    await tester.tap(hit);
    final target = find.byKey(const ValueKey('chat-hit-other-7'));
    await waitFor(tester, target);
    await tester.pumpAndSettle();
    expect(state.activePersonaId, second);
    expect(tester.getTopLeft(target).dy, inInclusiveRange(100, 540));
    expect(find.text('气泡89'), findsNothing);
    await tester.tap(find.text('回到最新消息'));
    await tester.pumpAndSettle();
    expect(find.text('气泡89'), findsOneWidget);

    await shortcut(tester, LogicalKeyboardKey.keyK);
    await tester.enterText(search, '看海旅行');
    final memory = find.text('喜欢看海旅行', findRichText: true);
    await waitFor(tester, memory);
    await tester.tap(memory);
    await waitFor(tester, find.text('编辑记忆'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('编辑记忆'), findsOneWidget);
    expect(find.text('喜欢看海旅行'), findsWidgets);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
    await tester.runAsync(db.close);
  });

  testWidgets('narrow palette supports images, friend filters, dates and commands',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    late AppState state;
    await tester.runAsync(() async {
      await seed();
      await add('photo', second, '海边照片', day, image: true);
      state = AppState(store: store, chatService: OpenAiChatService());
      await state.initialize();
    });
    tester.view.physicalSize = const Size(390, 840);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: state,
      child: MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: const HomeScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search_rounded).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('图片'));
    await waitFor(tester, find.text('海边照片'));
    await tester.tap(find.text('所有朋友'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(state.activePersona!.name).last);
    await waitFor(tester, find.text('没有找到匹配的结果'));
    expect(find.text('海边照片'), findsNothing);
    await tester.pumpAndSettle();
    await tester.tap(find.text(state.activePersona!.name).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('所有朋友').last);
    await waitFor(tester, find.text('海边照片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('日期范围'));
    await tester.pumpAndSettle();
    expect(find.byType(DateRangePickerDialog), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
    final firstDay = find.descendant(
      of: find.byType(DateRangePickerDialog),
      matching: find.text('1'),
    ).hitTestable().first;
    await tester.tap(firstDay);
    await tester.pump();
    await tester.tap(firstDay);
    await tester.pump();
    await tester.tap(find.text('保存'));
    await waitFor(tester, find.byTooltip('清除日期范围'));
    await waitFor(tester, find.text('没有找到匹配的结果'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('清除日期范围'));
    await waitFor(tester, find.text('海边照片'));
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await shortcut(tester, LogicalKeyboardKey.keyK);
    await tester.enterText(find.byType(TextField).last, '切换到炭黑');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(state.themeMode, ThemeMode.dark);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
    await tester.runAsync(db.close);
  });
}
