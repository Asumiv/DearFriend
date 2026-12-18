import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/models/chat_album.dart';
import 'package:dear_friend/ui/widgets/chat_album_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Finder _key(String suffix) => find.byKey(ValueKey('chat-album-$suffix'));

ChatAlbumEntry _shot(String id, int month, {int attachment = 0}) =>
    ChatAlbumEntry(
      messageId: id, path: '$id-$attachment.png',
      attachmentIndex: attachment, createdAt: DateTime(2026, month, 11),
    );

Future<void> _boot(WidgetTester tester, ChatAlbumView album,
    {Size size = const Size(960, 850)}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppL10nScope(
      l10n: AppL10n.en,
      child: MaterialApp(
        theme: AppTheme.build(Brightness.dark),
        home: Scaffold(body: Builder(builder: (context) => TextButton(
          onPressed: () => showChatAlbum(context, album),
          child: const Text('Open album'),
        ))),
      ),
    ),
  );
  await tester.tap(find.text('Open album'));
  await tester.pumpAndSettle();
}

ChatAlbumView _fixture({
  required Future<ChatAlbumPage> Function(ChatAlbumCursor?) loadPage,
  Future<bool> Function(String)? jump,
  Future<bool> Function(String)? save,
  Future<bool> Function(String)? copy,
  Future<({int saved, int failed})?> Function(Iterable<String>)? export,
  Future<int?> Function()? bytes,
  Future<void> Function()? inspect,
}) => ChatAlbumView(
  personaName: 'Sample friend',
  loadPage: loadPage,
  resolve: (_) async => null,
  saveOriginal: save ?? (_) async => true,
  copyImage: copy,
  exportOriginals: export,
  loadStorageBytes: bytes ?? () async => 0,
  inspectUnreferenced: inspect ?? () async {},
  jumpToMessage: jump ?? (_) async => true,
);

void main() {
  const second = ChatAlbumCursor(
    personaId: 'friend', messageId: 'new', createdAtMillis: 1, rowId: 6,
  );
  const third = ChatAlbumCursor(
    personaId: 'friend', messageId: 'old', createdAtMillis: 2, rowId: 7,
  );

  testWidgets('ordered months, empty cursor page, and on-demand storage', (tester) async {
    final seen = <ChatAlbumCursor?>[];
    var storageOpens = 0;
    var inspections = 0;
    await _boot(tester, _fixture(
      loadPage: (cursor) async {
        seen.add(cursor);
        if (cursor == null) {
          return ChatAlbumPage(entries: [_shot('new', 12)], nextCursor: second);
        }
        if (identical(cursor, second)) {
          return const ChatAlbumPage(entries: [], nextCursor: third);
        }
        return ChatAlbumPage(entries: [_shot('old', 11)]);
      },
      bytes: () async { storageOpens++; return 4096; },
      inspect: () async { inspections++; },
    ));
    expect(seen, [null]);
    expect(storageOpens, 0);
    expect(find.text('December 2026'), findsOneWidget);
    expect(find.text('November 2026'), findsNothing);
    await tester.tap(_key('more'));
    await tester.pumpAndSettle();
    expect(seen, [null, second]);
    expect(_key('more'), findsOneWidget);
    await tester.tap(_key('more'));
    await tester.pumpAndSettle();
    expect(seen, [null, second, third]);
    expect(tester.getTopLeft(find.text('December 2026')).dy,
        lessThan(tester.getTopLeft(find.text('November 2026')).dy));
    expect(_key('more'), findsNothing);
    await tester.tap(_key('storage'));
    await tester.pumpAndSettle();
    expect(storageOpens, 1);
    expect(find.textContaining('4 KiB'), findsOneWidget);
    await tester.tap(_key('inspect'));
    await tester.pumpAndSettle();
    expect(inspections, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keyboard, swipe, original actions, and selective route dismissal',
      (tester) async {
    final saved = <String>[];
    final copied = <String>[];
    final jumped = <String>[];
    final shots = [_shot('one', 12), _shot('two', 12, attachment: 1), _shot('three', 12)];
    await _boot(tester, _fixture(
      loadPage: (_) async => ChatAlbumPage(entries: shots),
      jump: (id) async { jumped.add(id); return jumped.length == 2; },
      save: (path) async { saved.add(path); return true; },
      copy: (path) async { copied.add(path); return true; },
    ));
    await tester.tap(_key('image-one-0'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.drag(_key('viewer-pages'), const Offset(-550, 0));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);

    await tester.tap(_key('save'));
    await tester.pumpAndSettle();
    expect(saved, ['three-0.png']);
    await tester.tap(_key('copy'));
    await tester.pumpAndSettle();
    expect(copied, ['three-0.png']);

    await tester.tap(_key('source'));
    await tester.pumpAndSettle();
    expect(jumped, ['three']);
    expect(find.text(AppL10n.en.chatAlbumSourceMissing), findsOneWidget);
    expect(_key('viewer-pages'), findsOneWidget);
    await tester.tap(_key('source'));
    await tester.pumpAndSettle();
    expect(jumped, ['three', 'three']);
    expect(_key('viewer-pages'), findsNothing);
    expect(_key('grid'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('retry works, and narrow-layout selection exports chosen paths', (tester) async {
    var reads = 0;
    final exports = <List<String>>[];
    await _boot(tester, _fixture(
      loadPage: (_) async {
        if (++reads == 1) throw StateError('simulated failed scan');
        return ChatAlbumPage(entries: [_shot('multi', 12), _shot('multi', 12, attachment: 1)]);
      },
      export: (files) async {
        final paths = files.toList();
        exports.add(paths);
        return (saved: paths.length, failed: 0);
      },
    ), size: const Size(380, 740));
    expect(find.text(AppL10n.en.chatAlbumLoadFailed), findsOneWidget);
    await tester.tap(_key('retry'));
    await tester.pumpAndSettle();
    expect(reads, 2);
    await tester.tap(_key('select'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(_key('export')).onPressed, isNull);
    await tester.tap(_key('image-multi-0'));
    await tester.tap(_key('image-multi-1'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(_key('export'));
    await tester.pumpAndSettle();
    expect(exports, [['multi-0.png', 'multi-1.png']]);
    expect(_key('export'), findsNothing);
    final error = tester.takeException();
    expect(error, isNull, reason: error is FlutterError ? error.toStringDeep() : null);
  });

  testWidgets('thumbnails resolve lazily and no unavailable platform actions show',
      (tester) async {
    final rows = [for (var i = 0; i < 120; i++) _shot('older-$i', 12)];
    final resolved = <String>{};
    await _boot(tester, ChatAlbumView(
      personaName: 'Sample friend',
      loadPage: (_) async => ChatAlbumPage(entries: rows),
      resolve: (path) async { resolved.add(path); return null; },
      saveOriginal: (_) async => false,
      copyImage: null,
      exportOriginals: null,
      loadStorageBytes: () async => null,
      inspectUnreferenced: () async {},
      jumpToMessage: (_) async => false,
    ), size: const Size(380, 700));
    expect(resolved, isNotEmpty);
    expect(resolved.length, lessThan(40));
    expect(find.byIcon(Icons.image_not_supported_outlined), findsWidgets);
    expect(_key('select'), findsNothing);
    await tester.tap(_key('image-older-0-0'));
    await tester.pumpAndSettle();
    expect(_key('save'), findsOneWidget);
    expect(_key('copy'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
