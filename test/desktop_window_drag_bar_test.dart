import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/desktop_window_service.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/screens/memory_screen.dart';
import 'package:dear_friend/ui/screens/persona_editor_screen.dart';
import 'package:dear_friend/ui/screens/settings_screen.dart';
import 'package:dear_friend/ui/widgets/clade_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const MethodChannel _windowChannel = MethodChannel('dear_friend/window');

Future<({DatabaseHelper dbHelper, AppState state})> _createInitializedState(
  WidgetTester tester,
) async {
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
    await state.setThemeMode(ThemeMode.light);
  });

  return (dbHelper: dbHelper, state: state);
}

Widget _wrapDesktopScreen(AppState state, Widget home) {
  return ChangeNotifierProvider.value(
    value: state,
    child: AppL10nScope(
      l10n: AppL10n.of(state.language),
      child: MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: home,
      ),
    ),
  );
}

void main() {
  group('DesktopWindowDragBar', () {
    final recordedMethods = <String>[];

    setUp(() {
      recordedMethods.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_windowChannel, (call) async {
        recordedMethods.add(call.method);
        if (call.method == 'isMaximized') return false;
        if (call.method == 'toggleMaximize') return true;
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_windowChannel, null);
    });

    testWidgets(
      'HomeScreen masthead drags and double-clicks on empty space without delaying nav taps',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        final env = await _createInitializedState(tester);
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_wrapDesktopScreen(env.state, const HomeScreen()));
        await tester.pump(const Duration(milliseconds: 300));
        recordedMethods.clear();

        final dragBarFinder = find.byType(DesktopWindowDragBar);
        expect(dragBarFinder, findsOneWidget);
        final barRect = tester.getRect(dragBarFinder);
        expect(barRect.height, closeTo(52, 0.5));

        final settingsTabFinder =
            find.descendant(of: dragBarFinder, matching: find.text('设置'));
        final settingsTabRect = tester.getRect(settingsTabFinder);
        // Controls must remain vertically centered inside the 52px masthead.
        expect(settingsTabRect.center.dy, closeTo(barRect.center.dy, 2.0));

        // Empty Spacer region in the middle of the masthead (between nav tabs
        // and the right-hand search/theme/window controls).
        final emptyDragPoint = Offset(barRect.center.dx + 80, barRect.center.dy);

        await tester.dragFrom(
          emptyDragPoint,
          const Offset(40, 12),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        expect(recordedMethods, contains('startDrag'));

        recordedMethods.clear();

        // Double-click empty space toggles maximize/restore.
        await tester.tapAt(emptyDragPoint, kind: PointerDeviceKind.mouse);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(emptyDragPoint, kind: PointerDeviceKind.mouse);
        await tester.pump(const Duration(milliseconds: 60));
        expect(recordedMethods, contains('toggleMaximize'));

        recordedMethods.clear();

        // Clicking a nav tab must still fire immediately (< 40ms) and must NOT
        // invoke startDrag or toggleMaximize.
        final pillFinder =
            find.byKey(const ValueKey<String>('mast-nav-active-pill'));
        final initialPillLeft = tester.getRect(pillFinder).left;
        await tester.tap(settingsTabFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));

        expect(tester.getRect(pillFinder).left, greaterThan(initialPillLeft));
        expect(recordedMethods, isNot(contains('startDrag')));
        expect(recordedMethods, isNot(contains('toggleMaximize')));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        env.state.dispose();
        await tester.runAsync(() => env.dbHelper.close());
      },
    );

    testWidgets(
      'standalone desktop screens allow dragging on empty header space and title text',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        final env = await _createInitializedState(tester);
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final screens = <Widget>[
          const MemoryScreen(),
          const SettingsScreen(),
          const PersonaEditorScreen(),
        ];

        for (final screen in screens) {
          recordedMethods.clear();
          await tester.pumpWidget(_wrapDesktopScreen(env.state, screen));
          await tester.pump(const Duration(milliseconds: 200));
          recordedMethods.clear();

          final dragBarFinder = find.byType(DesktopWindowDragBar);
          expect(dragBarFinder, findsOneWidget);
          final barRect = tester.getRect(dragBarFinder);
          expect(barRect.height, closeTo(52, 0.5));

          // Drag on empty Spacer area in header
          await tester.dragFrom(
            Offset(barRect.center.dx, barRect.center.dy),
            const Offset(36, 10),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          expect(recordedMethods, contains('startDrag'));

          // Drag on non-interactive header title area on the left (after back btn)
          recordedMethods.clear();
          await tester.dragFrom(
            Offset(barRect.left + 90, barRect.center.dy),
            const Offset(36, 10),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump(kDoubleTapTimeout);
          expect(recordedMethods, contains('startDrag'));
        }

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(kDoubleTapTimeout);
        env.state.dispose();
        await tester.runAsync(() => env.dbHelper.close());
      },
    );
  });

  group('Minimize to tray on close setting', () {
    final recordedCalls = <MethodCall>[];

    setUp(() {
      recordedCalls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_windowChannel, (call) async {
        recordedCalls.add(call);
        if (call.method == 'isMaximized') return false;
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_windowChannel, null);
    });

    testWidgets(
      'defaults to enabled on desktop, toggles in Settings, persists, and syncs l10n to native tray',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        final env = await _createInitializedState(tester);
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        expect(env.state.minimizeToTrayOnClose, isTrue);

        final initTrayCalls =
            recordedCalls.where((c) => c.method == 'configureTray').toList();
        expect(initTrayCalls, isNotEmpty);
        final initArgs =
            Map<String, Object?>.from(initTrayCalls.last.arguments as Map);
        expect(initArgs['minimizeToTrayOnClose'], isTrue);
        expect(initArgs['showLabel'], '显示主窗口');
        expect(initArgs['quitLabel'], '退出 DearFriend');

        await tester.pumpWidget(
          _wrapDesktopScreen(env.state, const SettingsScreen()),
        );
        await tester.pump(const Duration(milliseconds: 250));

        final titleFinder = find.text('关闭时最小化到托盘');
        await tester.ensureVisible(titleFinder);
        await tester.pump();
        expect(titleFinder, findsOneWidget);

        final rowFinder = find.ancestor(
          of: titleFinder,
          matching: find.byType(CladeSetRow),
        );
        final switchFinder = find.descendant(
          of: rowFinder,
          matching: find.byType(CladeSwitch),
        );
        expect(tester.widget<CladeSwitch>(switchFinder).value, isTrue);

        recordedCalls.clear();
        await tester.tap(switchFinder);
        await tester.pump(const Duration(milliseconds: 250));

        expect(env.state.minimizeToTrayOnClose, isFalse);
        expect(tester.widget<CladeSwitch>(switchFinder).value, isFalse);

        final toggleCalls =
            recordedCalls.where((c) => c.method == 'configureTray').toList();
        expect(toggleCalls, isNotEmpty);
        final toggleArgs =
            Map<String, Object?>.from(toggleCalls.last.arguments as Map);
        expect(toggleArgs['minimizeToTrayOnClose'], isFalse);

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('minimize_to_tray_on_close'), isFalse);

        // Switching language updates native tray labels while preserving toggle state.
        recordedCalls.clear();
        await tester.runAsync(() => env.state.setLanguage(AppLanguage.en));
        await tester.pump();
        final langCalls =
            recordedCalls.where((c) => c.method == 'configureTray').toList();
        expect(langCalls, isNotEmpty);
        final langArgs =
            Map<String, Object?>.from(langCalls.last.arguments as Map);
        expect(langArgs['minimizeToTrayOnClose'], isFalse);
        expect(langArgs['showLabel'], 'Show DearFriend');
        expect(langArgs['quitLabel'], 'Quit DearFriend');

        // Re-initializing reads persisted false preference instead of default true.
        recordedCalls.clear();
        late AppState reloadedState;
        await tester.runAsync(() async {
          final store = LocalStore(
            env.dbHelper,
            secretStore: InMemorySecretStore(),
          );
          reloadedState = AppState(
            store: store,
            chatService: OpenAiChatService(),
          );
          await reloadedState.initialize();
        });
        expect(reloadedState.minimizeToTrayOnClose, isFalse);
        final reloadCalls =
            recordedCalls.where((c) => c.method == 'configureTray').toList();
        expect(reloadCalls, isNotEmpty);
        final reloadArgs =
            Map<String, Object?>.from(reloadCalls.last.arguments as Map);
        expect(reloadArgs['minimizeToTrayOnClose'], isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        reloadedState.dispose();
        env.state.dispose();
        await tester.runAsync(() => env.dbHelper.close());
      },
    );

    testWidgets(
      'hides desktop window tray setting on mobile platforms',
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      (tester) async {
        final env = await _createInitializedState(tester);
        tester.view.physicalSize = const Size(420, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        expect(
          recordedCalls.where((c) => c.method == 'configureTray'),
          isEmpty,
        );

        await tester.pumpWidget(
          _wrapDesktopScreen(env.state, const SettingsScreen()),
        );
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('关闭时最小化到托盘'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        env.state.dispose();
        await tester.runAsync(() => env.dbHelper.close());
      },
    );
  });
}
