import 'dart:io';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/care_event.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/cloud_sync_models.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/care_planner.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/widgets/clade_ui.dart';
import 'package:dear_friend/ui/widgets/clade_detail_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const message = '明天早上九点有个很重要的面试，有点紧张。';
final start = DateTime(2030, 2, 18, 20);

class Harness {
  Harness(this.path);
  final String path;
  DateTime now = start;
  late DatabaseHelper db;
  late LocalStore store;
  late AppState state;
  int requests = 0;
  Future<void> open() async {
    db = DatabaseHelper(customPath: path);
    store = LocalStore(db, secretStore: InMemorySecretStore());
    state = AppState(
      store: store,
      clock: () => now,
      defaultMessageDebounceEnabled: false,
      chatService: OpenAiChatService(
        client: MockClient((_) {
          requests++;
          throw StateError('unexpected model request');
        }),
      ),
    );
    await state.initialize();
  }

  String get id => state.activePersona!.id;
  Future<void> close() async {
    state.dispose();
    await db.close();
  }

  Future<void> enable({int from = 0, int until = 0}) =>
      state.updateCarePreferences(
        id,
        CarePreferences(detectEvents: true, startHour: from, endHour: until),
      );
  Future<CareEvent> propose() async {
    await state.sendMessage(message);
    return (await state.careDashboard(id)).events.single;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DatabaseHelper.ensurePlatformInitialized();
  });
  test(
    'local calendar recognizer, conservative ambiguity and hour windows',
    () {
      final c = CarePlanner.recognize('u', message, start)!;
      expect(c.eventAt, DateTime(2030, 2, 19, 9));
      expect(c.dueAt, DateTime(2030, 2, 19, 12));
      expect(
        CarePlanner.recognize(
          'u',
          'My interview tomorrow at 9:30 am',
          start,
        )!.eventAt,
        DateTime(2030, 2, 19, 9, 30),
      );
      expect(
        CarePlanner.recognize('u', '明天下午三點半要開會', start)!.eventAt,
        DateTime(2030, 2, 19, 15, 30),
      );
      for (final t in [
        '面试取消了，明天上午九点不用去了',
        '她明天上午九点有面试',
        'Interview tomorrow?',
        'my interview is at 9 am',
        '今天早上九点面试',
        '可能明天有面试',
        '明天9点面试',
        '明天下午三点有面试和会议',
      ]) {
        expect(CarePlanner.recognize('u', t, start), isNull, reason: t);
      }
      const night = CarePreferences(startHour: 22, endHour: 8);
      expect(night.permits(DateTime(2030, 1, 1, 22)), isTrue);
      expect(night.permits(DateTime(2030, 1, 1, 8)), isFalse);
    },
  );
  test('send → consent → restart → quiet/work window → one local bubble with no model or IM', () async {
    final dir = await Directory.systemTemp.createTemp('df-care-test-');
    final p = '${dir.path}${Platform.pathSeparator}care.db';
    final h = Harness(p);
    await h.open();
    addTearDown(() async {
      await h.close();
      await databaseFactory.deleteDatabase(p);
      await dir.delete();
    });
    await h.state.sendMessage(message);
    expect((await h.state.careDashboard(h.id)).events, isEmpty);
    await h.enable(from: 13, until: 19);
    final e = await h.propose();
    expect(e.approved, isFalse);
    expect(h.state.careNoticeFor(h.id), isTrue);
    h.now = e.dueAt;
    expect(await h.state.runProactiveCheckCycle(), 0);
    await h.state.allowCare(h.id, e.sourceId);
    await h.close();
    await h.open();
    expect((await h.state.careDashboard(h.id)).events.single.approved, isTrue);
    expect(
      await h.state.runProactiveCheckCycle(),
      0,
    ); // Noon is outside the friend's window.
    h.now = DateTime(2030, 2, 19, 13);
    await h.state.setProactiveSettings(
      quietHoursEnabled: true,
      quietHoursStart: 12,
      quietHoursEnd: 14,
    );
    expect(await h.state.runProactiveCheckCycle(), 0);
    h.now = DateTime(2030, 2, 19, 14);
    final counts = await Future.wait([
      h.state.runProactiveCheckCycle(),
      h.state.runProactiveCheckCycle(),
    ]);
    expect(counts.reduce((a, b) => a + b), 1);
    expect(
      (await h.store.getMessages(h.id)).where((m) => m.isProactive).length,
      1,
    );
    expect((await h.state.careDashboard(h.id)).events, isEmpty);
    await h.close();
    await h.open();
    h.now = h.now.add(const Duration(minutes: 15));
    expect(await h.state.runProactiveCheckCycle(), 0);
    expect(h.requests, 0);
  });
  test('unchanged sync and backup keep approved local care; edited, deleted, hidden sources revoke it', () async {
    final h = Harness(inMemoryDatabasePath);
    await h.open();
    addTearDown(h.close);
    await h.enable();
    final event = await h.propose();
    await h.state.allowCare(h.id, event.sourceId);
    final stored = await h.store.exportSyncSnapshot(deviceId: 'local', now: h.now);
    await h.store.applySyncSnapshot(stored);
    expect((await h.store.upcomingCare(h.id, h.now)).single.approved, isTrue);
    final backup = await h.store.exportBackup();
    await h.store.importBackup(BackupBundle.fromJsonString(backup.toPrettyJson()));
    expect((await h.store.upcomingCare(h.id, h.now)).single.approved, isTrue);

    for (final mode in ['edit', 'hide', 'delete']) {
      final original = stored.messages.singleWhere((m) => m.id == event.sourceId);
      await h.store.applySyncSnapshot(stored);
      await h.store.proposeCareEvent(original);
      await h.store.approveCare(h.id, original.id, h.now);
      expect((await h.store.upcomingCare(h.id, h.now)).single.approved, isTrue);
      final changed = CloudSyncSnapshotPayload(
        exportedAt: stored.exportedAt, deviceId: stored.deviceId, personas: stored.personas,
        memories: stored.memories, contextSummaries: stored.contextSummaries,
        messages: [
          for (final m in stored.messages)
            if (m.id != event.sourceId) m
            else if (mode == 'edit') m.copyWith(content: '安排取消了')
            else if (mode == 'hide') m.copyWith(excludedFromContext: true),
        ],
      );
      await h.store.applySyncSnapshot(changed);
      expect(await h.store.upcomingCare(h.id, h.now), isEmpty, reason: mode);
    }
  });

  test('delivered local care stays out of model prompts after hiding its source', () async {
    final h = Harness(inMemoryDatabasePath);
    await h.open();
    addTearDown(h.close);
    await h.enable();
    final event = await h.propose();
    await h.state.allowCare(h.id, event.sourceId);
    h.now = event.dueAt;
    expect(await h.state.runProactiveCheckCycle(), 1);
    final local = (await h.store.getMessages(h.id)).singleWhere((m) => m.isLocalCare);
    expect(local.isProactive, isTrue);
    expect(local.isModelContextAllowed, isFalse);
    await h.store.updateChatMessageManagement(h.id, event.sourceId, excludedFromContext: true);
    final persona = (await h.store.getPersona(h.id))!;
    final payload = PromptBuilder.buildRequestMessages(
      persona: persona, memories: const [], history: await h.store.getMessages(h.id),
      contextLimit: 30,
    );
    expect(payload.toString(), isNot(contains('面试')));
    expect(payload.toString(), isNot(contains(local.content)));
  });

  test(
    'v10 migration revokes consent on exclusion even after re-including source',
    () async {
      final dir = await Directory.systemTemp.createTemp('df-care-v10-');
      final path = '${dir.path}${Platform.pathSeparator}v10.db';
      final old = await databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 10,
          onCreate: (db, _) async {
            await db.execute('CREATE TABLE personas (id TEXT PRIMARY KEY)');
            await db.execute(
              'CREATE TABLE messages (id TEXT PRIMARY KEY,persona_id TEXT,role TEXT,content TEXT,context_excluded INTEGER NOT NULL DEFAULT 0)',
            );
            await db.insert('personas', {'id': 'p'});
            await db.insert('messages', {
              'id': 'source',
              'persona_id': 'p',
              'role': 'user',
              'content': message,
            });
          },
        ),
      );
      await old.close();
      final helper = DatabaseHelper(customPath: path);
      addTearDown(() async {
        await helper.close();
        await databaseFactory.deleteDatabase(path);
        await dir.delete();
      });
      final db = await helper.database;
      final store = LocalStore(helper, secretStore: InMemorySecretStore());
      await store.saveCarePreferences(
        'p',
        const CarePreferences(detectEvents: true),
      );
      expect(
        await store.proposeCareEvent(
          ChatMessage(
            id: 'source',
            personaId: 'p',
            role: MessageRole.user,
            content: message,
            createdAt: start,
          ),
        ),
        isTrue,
      );
      await store.approveCare('p', 'source', start);
      expect(await store.hasScheduledCare('p', start), isTrue);
      await db.update(
        'messages',
        {'context_excluded': 1},
        where: 'id=?',
        whereArgs: ['source'],
      );
      await db.update(
        'messages',
        {'context_excluded': 0},
        where: 'id=?',
        whereArgs: ['source'],
      );
      expect(await store.hasScheduledCare('p', start), isFalse);
      expect(await store.upcomingCare('p', start), isEmpty);
    },
  );
  for (final mode in [
    'cancel',
    'edit',
    'delete',
    'opt out',
    'expired',
    'no reply',
    'reschedule',
  ]) {
    test('approved event suppressed: $mode', () async {
      final h = Harness(inMemoryDatabasePath);
      await h.open();
      addTearDown(h.close);
      await h.enable();
      final e = await h.propose();
      await h.state.allowCare(h.id, e.sourceId);
      h.now = e.dueAt;
      switch (mode) {
        case 'cancel':
          await h.state.dismissCare(h.id, e.sourceId);
        case 'edit':
          await h.store.updateMessageContent(e.sourceId, '面试已取消');
        case 'delete':
          await h.store.deleteMessage(e.sourceId);
        case 'opt out':
          await h.state.updateCarePreferences(h.id, const CarePreferences());
        case 'expired':
          h.now = e.dueAt.add(const Duration(days: 1));
        case 'no reply':
          final last = start.add(const Duration(minutes: 1));
          await h.store.insertMessage(
            ChatMessage(
              id: 'old-care',
              personaId: h.id,
              role: MessageRole.assistant,
              content: 'Earlier greeting',
              createdAt: last,
              source: ChatMessage.proactiveSource,
            ),
          );
          await h.store.upsertPersona(
            h.state.activePersona!.copyWith(lastProactiveAt: last),
          );
        case 'reschedule':
          await h.state.changeCareTime(
            h.id,
            e.sourceId,
            e.dueAt.add(const Duration(days: 1)),
          );
          expect(
            (await h.state.careDashboard(h.id)).events.single.approved,
            isFalse,
          );
      }
      expect(await h.state.runProactiveCheckCycle(), 0);
      expect(
        (await h.store.getMessages(h.id))
            .where((m) => m.isProactive && m.id != 'old-care'),
        isEmpty,
      );
      expect(h.requests, 0);
    });
  }
  testWidgets('chat suggestion → open review → approve → cancel through UI', (
    tester,
  ) async {
    final h = Harness(inMemoryDatabasePath);
    await tester.runAsync(() async {
      await h.open();
      await h.enable();
    });
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: h.state,
        child: AppL10nScope(
          l10n: AppL10n.zhHans,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: const HomeScreen(),
          ),
        ),
      ),
    );
    Future<void> waitFor(Finder f) async {
      for (var i = 0; i < 80 && f.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 35));
      }
      expect(f, findsWidgets);
    }

    final l = AppL10n.zhHans;
    await tester.enterText(find.byType(EditableText).last, message);
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded).last);
    await tester.pump();
    final review = find.text(l.careReview);
    await waitFor(review);
    await tester.tap(review);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final allow = find.text(l.careAllow);
    await waitFor(allow);
    expect(find.byType(CladeDetailHeader), findsOneWidget);
    expect(find.byType(CladeHourDropdown), findsNWidgets(2));
    expect(find.byType(CladeSwitch), findsOneWidget);
    tester.view.physicalSize = const Size(360, 740);
    await tester.pump(CladeMotion.page);
    await tester.ensureVisible(allow);
    await tester.tap(allow);
    await tester.pump();
    await waitFor(find.textContaining(l.careApproved));
    await tester.ensureVisible(find.text(l.cancel));
    await tester.tap(find.text(l.cancel));
    await tester.pump();
    await waitFor(find.text(l.careNone));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(h.close);
  });
}
