import 'dart:io';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/backup_bundle.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/history_search.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/ui/screens/home/friends_gallery.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/screens/persona_editor_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'care_followups.dart' show Harness;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DatabaseHelper.ensurePlatformInitialized();
  });

  test('v12 upgrade is additive and does not synthesize annotations', () async {
    final dir = await Directory.systemTemp.createTemp('df-roster-');
    final path = '${dir.path}${Platform.pathSeparator}roster.db';
    final old = await databaseFactory.openDatabase(path, options: OpenDatabaseOptions(version: 12,
      onCreate: (db, _) async {
        await db.execute('CREATE TABLE personas (id TEXT PRIMARY KEY, name TEXT)');
        await db.insert('personas', {'id': 'p', 'name': 'before'});
      }));
    await old.close();
    final helper = DatabaseHelper(customPath: path);
    addTearDown(() async { await helper.close(); await databaseFactory.deleteDatabase(path); await dir.delete(); });
    final db = await helper.database;
    final row = (await db.query('personas')).single;
    expect(row, {'id':'p', 'name':'before', 'roster_meta':null, 'qq_legacy_guarded':0});
    expect(await db.getVersion(), greaterThanOrEqualTo(13));
  });

  test('pin tiers, filtered reorder, persistent recent order uses actual messages and preserves selection', () async {
    final dir = await Directory.systemTemp.createTemp('df-friends-');
    final h = Harness('${dir.path}${Platform.pathSeparator}friends.db');
    await h.open();
    addTearDown(() async { await h.close(); await dir.delete(recursive:true); });
    final s = h.state;
    final a = s.personas[0], b = s.personas[1];
    final c = a.copyWith(id:'new', name:'New', greeting:'', createdAt:DateTime(1990));
    await s.savePersona(c,isNew:true);
    await s.editFriend(a.id, group:'A');
    await s.editFriend(c.id, group:'A');
    await s.reorderFriends([a.id,c.id],[c.id,a.id]);
    expect(s.personas.map((p) => p.id), [c.id,b.id,a.id]); // hidden group retains its slot
    await s.editFriend(a.id,pinned:true);
    expect(s.personas.first.id,a.id);
    await s.reorderFriends([a.id,c.id],[c.id,a.id]); // cannot cross pin boundary
    expect(s.personas.first.id,a.id);
    await h.store.insertMessage(ChatMessage(id:'newest', personaId:b.id, role:MessageRole.user,
      content:'hello',createdAt:DateTime(2100)));
    await s.editFriend(c.id,note:'not chat activity');
    await s.setSortFriendsByRecent(true);
    expect(s.personas.map((p)=>p.id), [a.id,b.id,c.id]);
    expect(s.activePersonaId,c.id);
    await h.close(); await h.open();
    expect(h.state.sortFriendsByRecent,isTrue);
    expect(h.state.personas.map((p)=>p.id), [a.id,b.id,c.id]);
    await h.state.setSortFriendsByRecent(false);
    expect(h.state.personas.map((p)=>p.id), [a.id,c.id,b.id]);
  });

  test('archiving all friends preserves history and active selection recovers; legacy backups cannot erase filing', () async {
    final h = Harness(inMemoryDatabasePath);
    await h.open(); addTearDown(h.close);
    final state = h.state;
    final first = state.activePersona!, second = state.personas.last;
    final original = await h.store.exportBackup();
    await state.editFriend(first.id,pinned:true, muted:true,group:'Class',note:'roster-private-note',
        tags:['roster-private-tag','roster-private-tag',' ']);
    await state.editFriend(second.id,archived:true);
    expect(state.activePersonaId,first.id);
    final future = DateTime(2101);
    for (final p in [first, second]) {
      await h.store.insertMessage(ChatMessage(id:'search-${p.id}', personaId:p.id,
        role:MessageRole.user,content:'shared term',
        createdAt:p.id==second.id ? future : DateTime(2100)));
    }
    expect((await state.searchHistory(const HistoryQuery(kind:HistoryKind.messages,
      keyword:'shared term',limit:1))).single.personaId,first.id);
    final stale = first.copyWith(tagline:'stale editor');
    await h.store.upsertPersona(stale);
    await h.store.importBackup(original);
    expect((await h.store.getPersona(first.id))!.roster.muted,isTrue);
    await state.editFriend(first.id,archived:true);
    expect(state.activePersonaId,isNull); expect(state.activePersona,isNull);
    expect(state.personas,isEmpty);
    final backup = BackupBundle.fromJsonString((await h.store.exportBackup()).toPrettyJson());
    final p = backup.personas.singleWhere((p)=>p.id==first.id);
    expect(p.roster.tags,['roster-private-tag']); expect(p.roster.archived,isTrue);
    expect(backup.messages.length,original.messages.length+2);
    expect(PromptBuilder.buildRequestMessages(persona:p,memories:[],history:[],contextLimit:20)
      .toString(),isNot(contains('roster-private')));
    await h.store.importBackup(backup,mode:ImportMode.replace);
    expect((await h.store.getPersona(first.id))!.roster.note,'roster-private-note');
    await state.editFriend(second.id,archived:false);
    expect(state.activePersonaId,second.id);
    await state.editFriend(first.id,archived:false);
    expect(state.activePersonaId,second.id);
  });

  test('muted friend cannot deliver due follow-up or model/IM nudge; normal chat still persists', () async {
    final h = Harness(inMemoryDatabasePath);
    await h.open(); addTearDown(h.close);
    await h.enable();
    final e = await h.propose(); final id=h.id;
    await h.state.allowCare(id,e.sourceId);
    await h.state.editFriend(id,muted:true);
    h.now=e.dueAt;
    expect(await h.state.runProactiveCheckCycle(),0);
    expect((await h.state.triggerProactiveCheckin(id)).sent,isFalse);
    final m=ChatMessage(id:'blocked',personaId:id,role:MessageRole.assistant,content:'nudge',
      createdAt:h.now,source:ChatMessage.proactiveSource);
    expect(await h.store.commitProactiveMessages(id,[m],h.now,manual:false),isFalse);
    await h.state.sendMessage('ordinary chat');
    expect((await h.store.getMessages(id)).any((m)=>m.content=='ordinary chat'),isTrue);
    expect(h.requests,0);
  });

  testWidgets('Friends hero keeps the actions together on desktop and compact layouts', (tester) async {
    final h = Harness(inMemoryDatabasePath);
    await tester.runAsync(h.open);
    tester.view.physicalSize = const Size(1320, 950);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final l = AppL10n.zhHans;
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: h.state,
      child: AppL10nScope(
        l10n: l,
        child: MaterialApp(theme: AppTheme.build(Brightness.light), home: const HomeScreen()),
      ),
    ));
    await tester.tap(find.text(l.navFriends).first);
    await tester.pumpAndSettle();

    final manage = find.byKey(const ValueKey('manage-friends'));
    final create = find.byKey(const ValueKey('create-friend-hero'));
    void expectGroup({required bool sameRow}) {
      final bounds = tester.getRect(find.byType(FriendsGallery));
      final left = tester.getRect(manage);
      final right = tester.getRect(create);
      final extra = bounds.width > 1120 ? (bounds.width - 1120) / 2 : 0.0;
      expect(right.right, closeTo(bounds.right - 28 - extra, 0.5));
      expect(left.left, greaterThanOrEqualTo(bounds.left));
      if (sameRow) {
        expect(right.left - left.right, closeTo(10, 0.5));
        expect(right.center.dy, closeTo(left.center.dy, 0.5));
        expect(right.height, closeTo(left.height, 0.5));
      } else if ((right.center.dy - left.center.dy).abs() > 0.5) {
        expect(right.top, greaterThanOrEqualTo(left.bottom));
        expect(right.right, closeTo(left.right, 0.5));
      } else {
        expect(right.left - left.right, closeTo(10, 0.5));
      }
      expect(tester.takeException(), isNull);
    }

    expectGroup(sameRow: true);
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    expectGroup(sameRow: false);

    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(find.byType(PersonaEditorScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(h.close);
  });

  testWidgets('Home → Friends → manage: drag, file, mute, pin, archive and restore', (tester) async {
    final h=Harness(inMemoryDatabasePath);
    await tester.runAsync(h.open);
    tester.view.physicalSize=const Size(1320,950); tester.view.devicePixelRatio=1;
    addTearDown(tester.view.reset);
    final firstId=h.id;
    final l=AppL10n.zhHans;
    await tester.pumpWidget(ChangeNotifierProvider.value(value:h.state,child:AppL10nScope(
      l10n:l,child:MaterialApp(theme:AppTheme.build(Brightness.light),home:const HomeScreen()))));
    Future<void> wait(bool Function() ready) async {
      for(var n=0;n<90 && !ready();n++){
        await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:12)));
        await tester.pump(const Duration(milliseconds:35));
      }
      expect(ready(),isTrue);
    }
    Future<void> tap(Finder f) async { await tester.tap(f); await tester.pumpAndSettle(); }
    Finder key(String s)=>find.byKey(ValueKey(s));
    Future<void> choose(String text) async {
      final menu = key('friend-menu-$firstId');
      await wait(() => menu.evaluate().isNotEmpty && (tester.widget(menu) as PopupMenuButton).enabled);
      await tap(menu);
      await tap(find.text(text).last);
    }
    await tap(find.text(l.navFriends).first);
    await tap(key('manage-friends'));
    final secondId=h.state.personas.last.id;
    final drag = await tester.startGesture(tester.getCenter(key('friend-drag-$firstId')));
    await tester.pump(const Duration(milliseconds:120));
    await drag.moveBy(const Offset(0,10)); await tester.pump();
    await drag.moveBy(const Offset(0,55)); await tester.pump(const Duration(milliseconds:100));
    await drag.moveBy(const Offset(0,150)); await tester.pump(const Duration(milliseconds:300));
    await drag.up();
    await tester.pumpAndSettle();
    await wait(()=>h.state.personas.first.id==secondId);
    await choose(l.friendsDetails);
    await tester.enterText(key('friend-group'),'Study');
    await tester.enterText(key('friend-note'),'Test note');
    await tester.enterText(key('friend-tags'),'JP, 英语，JP');
    await tap(find.text(l.save));
    await wait(()=>h.state.activePersona!.roster.tags.length==2);
    await choose(l.friendsMute);
    await wait(()=>h.state.activePersona!.roster.muted);
    await choose(l.friendsPin);
    await wait(()=>h.state.personas.first.id==firstId);
    await choose(l.friendsArchive);
    await wait(()=>h.state.archivedFriends.length==1);
    expect(h.state.activePersonaId,secondId);
    await tap(key('roster-archived'));
    await choose(l.friendsRestore);
    await wait(()=>h.state.archivedFriends.isEmpty);
    expect(h.state.activePersonaId,secondId);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(h.close);
  });
}
