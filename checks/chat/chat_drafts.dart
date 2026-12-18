import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/repositories/chat_draft_store.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/clipboard_image_service.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/widgets/chat_composer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

class _SlowImageStore extends ChatImageStore {
  _SlowImageStore(Directory root) : super(customRootDir: root);
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<String> saveImageBytes({
    required String personaId,
    required Uint8List bytes,
    String? originalFileName,
  }) async {
    started.complete();
    await release.future;
    return super.saveImageBytes(
      personaId: personaId,
      bytes: bytes,
      originalFileName: originalFileName,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('switch while preparing a photo does not create a user turn or call a provider', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('df_delayed_image_');
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final store = LocalStore(db, secretStore: InMemorySecretStore());
    final images = _SlowImageStore(dir);
    var requests = 0;
    final state = AppState(
      store: store,
      imageStore: images,
      chatService: OpenAiChatService(
        client: MockClient((r) async {
          requests++;
          return http.Response('', 500);
        }),
      ),
    );
    addTearDown(() async {
      state.dispose();
      await db.close();
      await dir.delete(recursive: true);
    });
    await state.initialize();
    final a = state.activePersonaId!;
    final b = state.personas.firstWhere((p) => p.id != a).id;
    final draft = ChatDraft(
      images: [PendingChatImage(bytes: png, fileName: 'photo.png')],
    );
    await state.saveDraft(a, draft, imagesChanged: true);
    var accepted = false;
    final task = state.sendMessage(
      '',
      images: draft.images,
      consumeDraftFor: a,
      onAccepted: () => accepted = true,
    );
    await images.started.future;
    await state.selectPersona(b);
    images.release.complete();
    await task;
    expect(accepted, false);
    expect(requests, 0);
    expect(
      (await store.getMessages(a)).where((m) => m.role == MessageRole.user),
      isEmpty,
    );
    expect(
      (await store.getMessages(b)).where((m) => m.role == MessageRole.user),
      isEmpty,
    );
    expect((await store.drafts.read(a)).images.single.bytes, png);
    expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('device-only drafts survive DB reopen including chunked image-only drafts; cascades reclaim bytes', () async {
    final dir = await Directory.systemTemp.createTemp('df_draft_reopen_');
    final path = '${dir.path}/draft-test.db';
    var db = DatabaseHelper(customPath: path);
    var store = LocalStore(db, secretStore: InMemorySecretStore());
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    await store.seedDefaultsIfEmpty();
    final ids = (await store.getPersonas()).map((p) => p.id).toList();
    final bytes = Uint8List.fromList(
      List<int>.generate(600001, (i) => i % 251),
    );
    final img = PendingChatImage(
      bytes: bytes,
      fileName: 'unused/../sample.png',
    );
    await store.drafts.save(
      ids.first,
      ChatDraft(images: [img]),
      imagesChanged: true,
    );
    await Future.wait([
      store.drafts.save(
        ids.last,
        const ChatDraft(text: 'private-draft-0'),
        imagesChanged: false,
      ),
      store.drafts.save(
        ids.last,
        const ChatDraft(text: 'private-draft-1'),
        imagesChanged: false,
      ),
    ]);
    await db.close();
    db = DatabaseHelper(customPath: path);
    store = LocalStore(db, secretStore: InMemorySecretStore());
    expect((await store.drafts.read(ids.first)).images.single.bytes, bytes);
    expect((await store.drafts.read(ids.last)).text, 'private-draft-1');
    expect(await store.drafts.listIds(), ids.toSet());
    expect(
      (await store.exportBackup()).toPrettyJson(),
      isNot(contains('private-draft')),
    );
    expect(
      (await store.exportSyncSnapshot(deviceId: 'mock')).toJsonString(),
      isNot(contains('private-draft')),
    );

    await store.deletePersona(ids.first);
    final raw = await db.database;
    expect(await raw.query('draft_image_chunks'), isEmpty);
    expect(await store.drafts.listIds(), {ids.last});
  });

  test('local validation failure preserves draft; provider retry reuses committed text and image without a second user turn', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('df_draft_retry_');
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    final store = LocalStore(db, secretStore: InMemorySecretStore());
    final requests = <Map>[];
    final client = MockClient((r) async {
      requests.add(jsonDecode(r.body) as Map);
      if (requests.length == 1) return http.Response('temporary failure', 400);
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'reply'},
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final state = AppState(
      store: store,
      chatService: OpenAiChatService(client: client),
      imageStore: ChatImageStore(customRootDir: dir),
    );
    addTearDown(() async {
      state.dispose();
      await db.close();
      await dir.delete(recursive: true);
    });
    await state.initialize();
    await state.setAutoMemorySettings(enabled: false, interval: 10);
    await state.saveProvider(
      const ApiProviderConfig(
        id: 'mock',
        name: 'mock',
        baseUrl: 'https://mock.example/v1',
        apiKey: 'example',
        model: 'mock',
      ),
    );
    final id = state.activePersonaId!;
    final valid = PendingChatImage(bytes: png, fileName: 'a.png');
    final draft = ChatDraft(text: 'keep my photo', images: [valid]);
    final badDraft = ChatDraft(
      text: draft.text,
      images: [
        valid,
        PendingChatImage(bytes: Uint8List.fromList([1]), fileName: 'bad.txt'),
      ],
    );
    await state.saveDraft(id, badDraft, imagesChanged: true);
    await expectLater(
      state.sendMessage(
        draft.text,
        images: badDraft.images,
        consumeDraftFor: id,
      ),
      throwsFormatException,
    );
    expect(requests, isEmpty);
    expect((await store.drafts.read(id)).images.first.bytes, png);
    expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
    final staleRevision = state.draftRevision;
    await state.saveDraft(id, draft, imagesChanged: true);
    await state.sendMessage(
      draft.text,
      images: draft.images,
      consumeDraftFor: id,
      expectedDraftRevision: staleRevision,
    );
    expect(requests, isEmpty);
    await state.sendMessage(
      draft.text,
      images: draft.images,
      consumeDraftFor: id,
    );
    final error = state.messages.last;
    expect(error.isError, true);
    await state.sendMessage(
      draft.text,
      images: draft.images,
      consumeDraftFor: id,
    );
    expect(requests, hasLength(1));
    expect((await store.drafts.read(id)).hasContent, false);
    await Future.wait([
      state.retryFailedReply(id, error.id),
      state.retryFailedReply(id, error.id),
    ]);
    expect(requests.length, 2);
    expect(requests[1]['messages'].last, requests[0]['messages'].last);
    expect(
      state.messages.where((m) => m.role == MessageRole.user),
      hasLength(1),
    );
    expect(state.messages.last.isError, false);
  });

  testWidgets(
    'mobile Return stays multiline and the send button dispatches immediately',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final sent = <String>[];
      await tester.pumpWidget(
        AppL10nScope(
          l10n: AppL10n.en,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: Scaffold(
              body: ChatComposer(
                personaName: 'A',
                isGenerating: false,
                ctrlEnterToSend: true,
                onStop: () {},
                onDispatch: (text, _, _, accept) async {
                  sent.add(text);
                  accept();
                },
              ),
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      expect(
        tester.widget<TextField>(field).textInputAction,
        TextInputAction.newline,
      );
      await tester.enterText(field, 'a\nb');
      await tester.testTextInput.receiveAction(TextInputAction.newline);
      await tester.pump();
      expect(sent, isEmpty);
      final send = find.byIcon(Icons.arrow_upward_rounded);
      await tester.tap(send);
      expect(sent, ['a\nb']);
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'desktop shortcut sends immediately except during IME composition or in background',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      var calls = 0;
      final localCommit = Completer<void>();
      await tester.pumpWidget(
        AppL10nScope(
          l10n: AppL10n.en,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: Scaffold(
              body: ChatComposer(
                personaName: 'A',
                isGenerating: false,
                ctrlEnterToSend: true,
                onDispatch: (_, _, _, accept) async {
                  calls++;
                  await localCommit.future;
                  accept();
                },
                onStop: () {},
              ),
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      await tester.enterText(field, 'draft');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(calls, 0);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'かな',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        ),
      );
      await tester.pump();
      Future<void> chord() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
      }

      await chord();
      expect(calls, 0);
      await tester.enterText(field, 'confirmed');
      final send = find.byIcon(Icons.arrow_upward_rounded);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.tap(send);
      expect(calls, 0);
      expect(tester.widget<TextField>(field).controller!.text, 'confirmed');

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.tap(field);
      await tester.pump();
      await chord();
      expect(calls, 1);
      await tester.tap(send);
      await chord();
      expect(calls, 1);
      expect(tester.widget<TextField>(field).controller!.text, 'confirmed');
      localCommit.complete();
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Home chat input, friend badge, persona switching and restart restore the correct text and pending photo',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late Directory root;
      late DatabaseHelper db;
      late LocalStore store;
      late AppState state;
      var requests = 0;
      Future<void> open() async {
        db = DatabaseHelper(customPath: '${root.path}/chat.db');
        store = LocalStore(db, secretStore: InMemorySecretStore());
        state = AppState(
          store: store,
          imageStore: ChatImageStore(customRootDir: root),
          chatService: OpenAiChatService(
            client: MockClient((r) async {
              requests++;
              return http.Response('offline', 400);
            }),
          ),
        );
        await state.initialize();
        await state.setAutoMemorySettings(enabled: false, interval: 10);
        if (state.providers.isEmpty) {
          await state.saveProvider(
            const ApiProviderConfig(
              id: 'mock',
              name: 'mock',
              baseUrl: 'https://mock.example/v1',
              apiKey: 'example',
              model: 'mock',
            ),
          );
        }
      }

      Future<void> mount() async {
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
        await tester.pump(const Duration(milliseconds: 300));
      }

      Future<void> spinUntil(bool Function() predicate) async {
        for (var i = 0; i < 150; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 8)),
          );
          await tester.pump(const Duration(milliseconds: 16));
          if (predicate()) return;
        }
        fail('Timed out waiting for app state');
      }

      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('df_draft_home_');
        await open();
      });
      final a = state.activePersona!;
      final b = state.personas.firstWhere((p) => p.id != a.id);
      await mount();
      final field = find.descendant(
        of: find.byType(ChatComposer),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, 'only for A');
      ClipboardImageService.debugReaderOverride = () async => [
        PendingChatImage(bytes: png, fileName: 'draft.png'),
      ];
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(state.activeDraft.images, hasLength(1));
      expect(find.text('Draft'), findsWidgets);

      // A cached composer must still consult the live tab before dispatching,
      // even if an input event retained its old callback.
      final send = find.byIcon(Icons.arrow_upward_rounded).last;
      final staleTap = tester.widgetList<GestureDetector>(
        find.ancestor(of: send, matching: find.byType(GestureDetector)),
      ).singleWhere((widget) => widget.child is TweenAnimationBuilder<double>).onTap!;
      final countBeforeLeaving = state.messages.length;
      await tester.tap(find.text(AppL10n.en.navFriends).first);
      await tester.pump();
      staleTap();
      await tester.pump(const Duration(milliseconds: 350));
      expect(state.messages, hasLength(countBeforeLeaving));
      expect(requests, 0);
      await tester.tap(find.text(AppL10n.en.navChat).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.widget<TextField>(field).controller!.text, 'only for A');
      expect(state.activeDraft.images.single.bytes, png);

      await tester.tap(find.text(b.name).first);
      await spinUntil(() => state.draftReady(b.id));
      await tester.pump();
      expect(requests, 0);
      expect(tester.widget<TextField>(field).controller!.text, '');
      expect(state.activeDraft.images, isEmpty);
      await tester.enterText(field, 'only for B');
      await tester.tap(find.byTooltip('Change send shortcut'));
      await tester.pump();
      expect(state.ctrlEnterToSend, true);
      await tester.tap(find.text(a.name).first);
      await spinUntil(() => state.draftReady(a.id));
      expect(tester.widget<TextField>(field).controller!.text, 'only for A');
      expect(state.activeDraft.images.single.bytes, png);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await state.draftWritesSettled;
        state.dispose();
        await db.close();
        await open();
      });
      await mount();
      expect(state.ctrlEnterToSend, true);
      expect(tester.widget<TextField>(field).controller!.text, 'only for A');
      expect(state.activeDraft.images.single.bytes, png);
      expect(
        (await tester.runAsync(() => store.drafts.read(b.id)))!.text,
        'only for B',
      );
      // The normal Home send reaches the provider in less than 3 seconds of
      // fake time; spinUntil advances at most 2.4 seconds.
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded).last);
      expect(find.text('Sending in 3 seconds'), findsNothing);
      await spinUntil(() => state.messages.lastOrNull?.isError ?? false);
      expect(requests, 1);
      final userTurn = state.messages.singleWhere((m) => m.role == MessageRole.user);
      expect(userTurn.content, 'only for A');
      expect(userTurn.imagePaths, hasLength(1));
      expect(find.text('Retry last reply'), findsOneWidget);
      await tester.tap(find.text('Retry last reply'));
      final before = state.messages.last.id;
      await spinUntil(
        () => state.messages.last.isError && state.messages.last.id != before,
      );
      expect(
        state.messages.where((m) => m.role == MessageRole.user),
        hasLength(1),
      );
      expect(requests, 2);
      expect(state.hasDraft(a.id), false);
      expect(state.hasDraft(b.id), true);
      await tester.pumpWidget(const SizedBox());
      ClipboardImageService.debugReaderOverride = null;
      debugDefaultTargetPlatformOverride = null;
      await tester.runAsync(() async {
        state.dispose();
        await db.close();
        await root.delete(recursive: true);
      });
    },
  );
}
