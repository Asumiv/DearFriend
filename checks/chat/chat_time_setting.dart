import 'package:dear_friend/app/app_info.dart';
import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/settings_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

AppState _newState(DatabaseHelper db) => AppState(
  store: LocalStore(db, secretStore: InMemorySecretStore()),
  chatService: OpenAiChatService(),
  versionLoader: () async =>
      const AppVersionInfo(version: '1.0', buildNumber: '1'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();

  test(
    'missing, unknown and malformed stored preferences use interval mode',
    () {
      for (final value in [null, true, 17, 'future-mode', 'interval']) {
        expect(MessageTimeMode.fromPreference(value), MessageTimeMode.interval);
      }
    },
  );

  test('changing time display persists across fresh app states', () async {
    SharedPreferences.setMockInitialValues({'chat_message_time_mode': 42});
    final db = DatabaseHelper(customPath: inMemoryDatabasePath);
    addTearDown(db.close);
    final first = _newState(db);
    await first.initialize();
    expect(first.messageTimeMode, MessageTimeMode.interval);
    await first.setMessageTimeMode(MessageTimeMode.everyMessage);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('chat_message_time_mode'), 'everyMessage');
    first.dispose();

    final second = _newState(db);
    addTearDown(second.dispose);
    await second.initialize();
    expect(second.messageTimeMode, MessageTimeMode.everyMessage);
    await second.setMessageTimeMode(MessageTimeMode.hidden);
    expect(prefs.getString('chat_message_time_mode'), 'hidden');
  });

  test('date and clock describe local midnight rather than the UTC day', () {
    final localMidnight = DateTime(2026, 12, 18, 0, 3);
    final utc = localMidnight.toUtc();
    expect(AppL10n.zhHans.chatDateLabel(utc), '2026年12月18日');
    expect(AppL10n.zhHant.chatDateLabel(utc), '2026年12月18日');
    expect(AppL10n.en.chatDateLabel(utc), 'Dec 18, 2026');
    expect(AppL10n.en.chatTimeLabel(utc), '00:03');
    final previousDay = localMidnight.subtract(const Duration(minutes: 4));
    expect(AppL10n.en.chatDateLabel(previousDay.toUtc()), 'Dec 17, 2026');
    expect(AppL10n.zhHans.chatTimeLabel(previousDay), '23:59');
  });

  testWidgets(
    'compact Settings picker changes message time and exposes its label',
    (tester) async {
      SharedPreferences.setMockInitialValues({'app_language': 'en'});
      late DatabaseHelper db;
      late AppState state;
      await tester.runAsync(() async {
        db = DatabaseHelper(customPath: inMemoryDatabasePath);
        state = _newState(db);
        await state.initialize();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();

      try {
        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: state,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.2)),
                child: child!,
              ),
              home: const SettingsScreen(),
            ),
          ),
        );
        final field = find.byKey(const ValueKey('chat-message-time-setting'));
        await tester.ensureVisible(field);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.bySemanticsLabel(RegExp('Message times')), findsWidgets);
        await tester.tap(field);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(find.text('Hide times').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(state.messageTimeMode, MessageTimeMode.hidden);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
        // The SQLite worker runs outside the widget test's fake clock.
        await tester.pumpWidget(const SizedBox.shrink());
        state.dispose();
        await tester.runAsync(db.close);
      }
    },
  );
}
