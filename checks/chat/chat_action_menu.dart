import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home/chat_pane_header.dart';
import 'package:dear_friend/ui/screens/home/conversation_pane.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _menu = find.byKey(const ValueKey('chat-action-menu'));
Finder _item(String id) => find.byKey(ValueKey('chat-action-$id'));
Finder _format(String id) => find.byKey(ValueKey('chat-export-choice-$id'));
const _english = AppL10n.en;
const _anchor = 'fixture-chat-1';

class _SavePicker extends FilePickerPlatform {
  final requests = <({String name, String type, Uint8List bytes})>[];

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    requests.add((name: fileName, type: mimeType, bytes: bytes));
    return null; // Don't invoke or write to the actual native save dialog.
  }
}

Future<void> _mount(
  WidgetTester tester, {
  required Widget Function(AppState) child,
  bool anchor = false,
  Size size = const Size(980, 800),
}) async {
  late DatabaseHelper db;
  late Directory images;
  late AppState state;
  await tester.runAsync(() async {
    SharedPreferences.setMockInitialValues({'app_language': 'en'});
    images = await Directory.systemTemp.createTemp('df_action_menu_test_');
    db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final store = LocalStore(db, secretStore: InMemorySecretStore());
    await store.seedDefaultsIfEmpty();
    final owner = (await store.getPersonas()).first.id;
    for (var i = 0; i < 3; i++) {
      await store.insertMessage(
        ChatMessage(
          id: 'fixture-chat-$i',
          personaId: owner,
          role: MessageRole.user,
          content: 'synthetic transcript row $i',
          createdAt: DateTime(2026, 3, 12, 9, i),
        ),
        trackUnread: false,
      );
    }
    state = AppState(store: store, chatService: OpenAiChatService(),
      imageStore: ChatImageStore(customRootDir: images));
    await state.initialize();
    await state.selectPersona(owner);
    if (anchor) expect(await state.openChatMessage(owner, _anchor), isTrue);
  });
  addTearDown(() async {
    state.dispose();
    await db.close();
    await images.delete(recursive: true);
  });
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ChangeNotifierProvider.value(
    value: state,
    child: AppL10nScope(
      l10n: _english,
      child: MaterialApp(
        theme: AppTheme.build(Brightness.dark),
        home: Scaffold(body: child(state)),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 16));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 6)));
  }
  expect(ready(), isTrue);
  await tester.pumpAndSettle();
}

Widget _pane(AppState state) => ConversationPane(
  state: state,
  isWide: false,
  sidebarOpen: false,
  scrollSignal: 0,
  isChatActive: () => true,
  canReadChat: () => true,
  onReadingPosition: (_) {},
  restorePosition: null,
  onBackToReading: null,
  onJumpToLatest: state.backToLatestChat,
  onToggleSidebar: () {},
  onNewFriend: () {},
  onEdit: (_) {},
  onOpenMemory: () {},
  onOpenSettings: () {},
  onOpenChat: (_) {},
  onOpenAlbumMessage: (_, _) async => false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();

  testWidgets('narrow overflow menu has accessible keyboard entry and separated groups',
      (tester) async {
    final picked = <String>[];
    await _mount(tester, size: const Size(390, 760), child: (state) => Align(
      alignment: Alignment.topCenter,
      child: ChatPaneHeader(
        state: state,
        persona: state.activePersona!,
        isWide: false,
        sidebarOpen: false,
        onToggleSidebar: () {},
        onContext: () {},
        onMemory: () {},
        onEdit: () {},
        onMenuAction: picked.add,
      ),
    ));

    final entries = tester.widget<PopupMenuButton<String>>(_menu)
        .itemBuilder(tester.element(_menu));
    expect(entries.map((entry) => entry is PopupMenuItem<String> ? entry.value : '|'),
        ['album', 'favorites', 'export', '|', 'proactive', 'compress', 'memory', '|',
          'edit', 'settings', '|', 'clear']);
    expect(entries.whereType<PopupMenuDivider>(), hasLength(3));

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_item('album'), findsOneWidget);
    expect(_item('clear'), findsOneWidget);
    expect(find.text(_english.chatExportText), findsNothing);
    expect(find.text(_english.chatExportImage), findsNothing);
    for (final id in ['album', 'favorites', 'export', 'proactive', 'compress',
        'memory', 'edit', 'settings', 'clear']) {
      final icons = find.descendant(of: _item(id), matching: find.byType(Icon));
      expect(icons, findsNWidgets(id == 'export' ? 2 : 1));
      final title = find.descendant(of: _item(id), matching: find.byType(Text)).first;
      expect(tester.getCenter(icons.first).dx, lessThan(tester.getCenter(title).dx));
    }
    final clearIcon = find.descendant(of: _item('clear'), matching: find.byType(Icon));
    final iconElement = tester.element(clearIcon);
    final danger = AppTheme.build(Brightness.dark).extension<WarmPalette>()!.danger;
    expect(tester.widget<Icon>(clearIcon).color ?? IconTheme.of(iconElement).color, danger);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_item('album'), findsNothing);
    expect(picked, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('single export route reaches both original formats without moving the chat',
      (tester) async {
    final picker = _SavePicker();
    final previous = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = previous);
    await _mount(tester, child: _pane, anchor: true);
    final anchor = find.byKey(const ValueKey('chat-hit-$_anchor'));
    final originalY = tester.getTopLeft(anchor).dy;

    Future<void> showChoices() async {
      await _tap(tester, _menu);
      expect(find.text(_english.chatExportText), findsNothing);
      expect(find.text(_english.chatExportImage), findsNothing);
      await _tap(tester, _item('export'));
      expect(find.text(_english.chatExportText), findsOneWidget);
      expect(find.text(_english.chatExportImage), findsOneWidget);
      expect(_item('clear'), findsNothing);
    }

    await showChoices();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_format('text'), findsNothing);
    expect(picker.requests, isEmpty);

    await showChoices();
    await _tap(tester, _format('text'));
    await _waitFor(tester, () => picker.requests.length == 1);
    final text = picker.requests.single;
    expect(text.type, 'text/plain');
    expect(text.name, endsWith('.txt'));
    expect(utf8.decode(text.bytes), contains('synthetic transcript row 0'));
    expect(utf8.decode(text.bytes), contains('synthetic transcript row 2'));
    expect(_format('text'), findsNothing);
    expect(tester.getTopLeft(anchor).dy, closeTo(originalY, 1));

    await showChoices();
    await _tap(tester, _format('image'));
    await _waitFor(tester, () => picker.requests.length == 2);
    final image = picker.requests.last;
    expect(image.type, 'image/png');
    expect(image.name, endsWith('.png'));
    expect(image.bytes.take(8), orderedEquals([137, 80, 78, 71, 13, 10, 26, 10]));
    expect(_format('image'), findsNothing);
    expect(tester.getTopLeft(anchor).dy, closeTo(originalY, 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('destructive last item still requires confirmation and cancel preserves chat',
      (tester) async {
    late AppState state;
    await _mount(tester, child: (value) {
      state = value;
      return _pane(value);
    }, anchor: true);
    final persona = state.activePersona!;
    final count = state.messages.length;
    await _tap(tester, _menu);
    await _tap(tester, _item('clear'));
    expect(find.text(_english.clearChatTitle(persona.name)), findsOneWidget);
    expect(find.widgetWithText(FilledButton, _english.confirmClear), findsOneWidget);
    expect(state.messages.length, count);
    await _tap(tester, find.widgetWithText(TextButton, _english.cancel));
    expect(state.messages.length, count);
    expect(state.chatAnchorId, _anchor);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
