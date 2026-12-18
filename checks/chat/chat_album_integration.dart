import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/local_storage_l10n.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/chat_album.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/local_storage_report.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_album_storage.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/screens/home/chat_pane_header.dart';
import 'package:dear_friend/ui/widgets/chat_album_storage_dialog.dart';
import 'package:dear_friend/ui/widgets/chat_album_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _path = 'chat_images/synthetic/saved.png';
const _pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
    '/x8AAwMCAO+j2ioAAAAASUVORK5CYII=';

Widget _english(Widget home) => AppL10nScope(
  l10n: AppL10n.en,
  child: MaterialApp(theme: AppTheme.build(Brightness.light), home: home),
);

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var count = 0; count < 100 && !ready(); count++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
  }
  expect(ready(), isTrue);
  await tester.pump(const Duration(milliseconds: 350));
}

ChatAlbumEntry _entry(String path, int index) => ChatAlbumEntry(
  messageId: 'synthetic-message',
  path: path,
  createdAt: DateTime.utc(2026, 10, 2),
  attachmentIndex: index,
);

const _cursor = ChatAlbumCursor(
  personaId: 'synthetic-friend',
  messageId: 'synthetic-message',
  createdAtMillis: 100,
  rowId: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();

  test(
    'album disk counts local files once and rechecks a changed revision',
    () async {
      final root = await Directory.systemTemp.createTemp('df_album_stat_test_');
      addTearDown(() => root.delete(recursive: true));
      final shared = await File.fromUri(root.uri.resolve('shared.png'))
          .writeAsBytes([1, 2, 3, 4]);
      final other = await File.fromUri(root.uri.resolve('other.png'))
          .writeAsBytes([5, 6]);
      var reads = 0;
      var pages = 0;
      final measured = await ChatAlbumStorage.measure(
        readRevision: () async => reads++ == 0 ? 1 : 2,
        stillOpen: () => true,
        load: (cursor) async {
          pages++;
          if (cursor == null) {
            return ChatAlbumPage(
              entries: [_entry('shared', 0)],
              nextCursor: _cursor,
            );
          }
          return ChatAlbumPage(
            entries: [
              _entry('shared', 1),
              _entry('legacy-alias', 2),
              _entry('missing', 3),
              _entry('other', 4),
            ],
          );
        },
        resolve: (path) async => switch (path) {
          'shared' || 'legacy-alias' => shared,
          'other' => other,
          _ => null,
        },
      );
      expect(measured, 6);
      expect(pages, 4);
      expect(reads, 4);
    },
  );

  testWidgets(
    'shared-media inspection is read-only and cache requires confirmation',
    (tester) async {
      var clearCalls = 0;
      const preview = LocalCacheCleanupPreview(entries: 2, bytes: 25);
      const report = LocalStorageReport(
        bytesByKind: {},
        friends: [],
        cacheMemoryBytes: 25,
        cacheEntries: 2,
        filesWithoutDbReferences: [
          StorageUnreferencedFile(
            relativePath: 'chat_images/synthetic/inspect-only.png',
            bytes: 10,
            kind: LocalStorageKind.chatImages,
          ),
          StorageUnreferencedFile(
            relativePath: 'avatars/not-in-album.png',
            bytes: 20,
            kind: LocalStorageKind.avatars,
          ),
        ],
        possibleUnreferencedCount: 2,
        inventoryComplete: true,
      );
      await tester.pumpWidget(
        _english(
          Scaffold(
            body: ChatAlbumStorageInspection(
              inspect: () async => report,
              previewCache: () => preview,
              clearCache: (confirmed) {
                expect(identical(confirmed, preview), isTrue);
                clearCalls++;
                return const LocalCacheCleanupResult(
                  removedEntries: 2,
                  releasedBytes: 25,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('chat_images/synthetic/inspect-only.png'),
        findsOneWidget,
      );
      expect(find.text('avatars/not-in-album.png'), findsNothing);
      expect(
        find.text(AppL10n.en.chatAlbumStorageInspectScope),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.delete_outline), findsNothing);
      final cache = find.byKey(
        const ValueKey('chat-album-clear-preview-cache'),
      );
      await tester.tap(cache);
      await tester.pumpAndSettle();
      await tester.tap(find.text(AppL10n.en.cancel).last);
      await tester.pumpAndSettle();
      expect(clearCalls, 0);
      await tester.tap(cache);
      await tester.pumpAndSettle();
      await tester.tap(find.text(AppL10n.en.localStorageConfirmClear).last);
      await tester.pumpAndSettle();
      expect(clearCalls, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'chat menu album opens an older source without replacing reading origin',
    (tester) async {
      late AppState state;
      late DatabaseHelper db;
      late Directory root;
      await tester.runAsync(() async {
        SharedPreferences.setMockInitialValues({'app_language': 'en'});
        root = await Directory.systemTemp.createTemp('df_album_chat_entry_');
        final localFile = File.fromUri(root.uri.resolve(_path));
        await localFile.parent.create(recursive: true);
        await localFile.writeAsBytes(base64Decode(_pixel));
        db = DatabaseHelper(customPath: inMemoryDatabasePath);
        final store = LocalStore(db, secretStore: InMemorySecretStore());
        await store.seedDefaultsIfEmpty();
        final friends = await store.getPersonas();
        final friend = friends.first;
        for (var i = 0; i < 101; i++) {
          await store.insertMessage(
            ChatMessage(
              id: 'sample-$i',
              personaId: friend.id,
              role: MessageRole.user,
              content: 'Message $i',
              createdAt: DateTime.utc(2026, 3, 1).add(Duration(minutes: i)),
              imagePaths: i == 0 ? const [_path] : const [],
            ),
          );
        }
        await store.insertMessage(
          ChatMessage(
            id: 'other-friend-picture',
            personaId: friends.last.id,
            role: MessageRole.user,
            content: 'Other friend only',
            createdAt: DateTime.utc(2026, 5, 1),
            imagePaths: const ['chat_images/other/hidden.png'],
          ),
        );
        state = AppState(
          store: store,
          chatService: OpenAiChatService(),
          imageStore: ChatImageStore(customRootDir: root),
        );
        await state.initialize();
        await state.selectPersona(friend.id);
      });
      addTearDown(() async {
        state.dispose();
        await db.close();
        await root.delete(recursive: true);
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: _english(const HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(state.messages.any((entry) => entry.id == 'sample-0'), isFalse);
      await tester.tap(
        find.descendant(
          of: find.byType(ChatPaneHeader),
          matching: find.byTooltip(AppL10n.en.moreActions),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(AppL10n.en.chatAlbumTitle));
      await _waitFor(
        tester,
        () => find.byType(ChatAlbumView).evaluate().isNotEmpty,
      );
      final album = tester.widget<ChatAlbumView>(find.byType(ChatAlbumView));
      final page = await tester.runAsync(() => album.loadPage(null));
      expect(page?.entries.map((entry) => entry.messageId), ['sample-0']);
      final tile = find.byKey(const ValueKey('chat-album-image-sample-0-0'));
      await _waitFor(tester, () => tile.evaluate().isNotEmpty);
      await tester.tap(tile);
      final source = find.byKey(const ValueKey('chat-album-source'));
      await _waitFor(tester, () => source.evaluate().isNotEmpty);
      await tester.tap(source);
      await _waitFor(
        tester,
        () =>
            state.chatAnchorId == 'sample-0' &&
            find.byType(ChatAlbumView).evaluate().isEmpty,
      );
      expect(find.byType(ChatAlbumView), findsNothing);
      expect(find.byKey(const ValueKey('chat-hit-sample-0')), findsOneWidget);
      expect(find.text('Message 0'), findsOneWidget);
      expect(find.text('Back to reading'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
