import 'dart:async';
import 'dart:io';

import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/db/database_profile.dart';
import 'package:dear_friend/main.dart' show DatabaseStartup;
import 'package:dear_friend/ui/screens/database_startup_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;

const _preview = UnsafeLegacyProfileException('fixture/dear_friend.db');
const _confirm = 'Other versions are closed. Continue';
const _archive = 'Archive and migrate';

Future<void> showPage(
  WidgetTester tester, {
  Object? failure = _preview,
  bool windows = true,
  void Function()? retry,
  Future<void> Function(UnsafeLegacyProfileException)? archive,
}) async {
  await tester.pumpWidget(DatabaseStartupPage(
    failure: failure,
    supportsArchive: windows,
    onArchive: archive ?? (_) async => fail('unexpected archive'),
    onRetry: retry ?? () => fail('unexpected retry'),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('real bootstrap retries opening and clears its stale preview error', (tester) async {
    final helper = _IsolatedBootstrapFixture();
    await tester.pumpWidget(DatabaseStartup(dbHelper: helper));
    await tester.pumpAndSettle();
    expect(helper.opens, 1);
    expect(helper.archives, 0);
    if (Platform.isWindows) {
      await tester.tap(find.text(_archive));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_confirm));
    } else {
      await tester.tap(find.text('Retry'));
    }
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(helper.opens, 2);
    expect(helper.archives, Platform.isWindows ? 1 : 0);
    expect(find.text('Opening local data safely…'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    // Keep the production AppState (and any sync/IM) out of this test.
    helper.second.completeError(StateError('synthetic next startup result'));
    await tester.pumpAndSettle();
    expect(find.textContaining('app can write to its data folder'), findsOneWidget);
    expect(find.text(_archive), findsNothing);
  });

  testWidgets('arrival, manual steps and cancellation do not touch files', (tester) async {
    await showPage(tester);
    expect(find.text(_preview.path), findsOneWidget);
    await tester.tap(find.text('Show manual recovery steps'));
    await tester.pumpAndSettle();
    expect(find.text(_preview.recoveryPath), findsOneWidget);
    expect(find.textContaining('-wal'), findsOneWidget);
    await tester.ensureVisible(find.text(_archive));
    await tester.tap(find.text(_archive));
    await tester.pumpAndSettle();
    expect(find.textContaining('cloud sync or external IM'), findsOneWidget);
    expect(find.textContaining('without overwriting'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(_archive), findsOneWidget);
  });

  testWidgets('confirm calls archive once and retries startup only after success', (tester) async {
    final inProgress = Completer<void>();
    var archives = 0;
    var retries = 0;
    await showPage(tester, archive: (error) {
      expect(identical(error, _preview), isTrue);
      archives++;
      return inProgress.future;
    }, retry: () => retries++);
    await tester.tap(find.text(_archive));
    await tester.pumpAndSettle();
    expect(archives, 0);
    await tester.tap(find.text(_confirm));
    await tester.pumpAndSettle();
    expect(archives, 1);
    expect(retries, 0);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, _archive)).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Retry')).onPressed, isNull);
    inProgress.complete();
    await tester.pumpAndSettle();
    expect(archives, 1);
    expect(retries, 1);
  });

  testWidgets('failed safety check leaves retry and does not reveal raw diagnostics', (tester) async {
    var retries = 0;
    await showPage(tester, archive: (_) async => throw StateError('PRIVATE-FIXTURE'),
        retry: () => retries++);
    await tester.tap(find.text(_archive));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_confirm));
    await tester.pumpAndSettle();
    expect(retries, 0);
    expect(find.textContaining('could not finish safely'), findsOneWidget);
    expect(find.textContaining('PRIVATE-FIXTURE'), findsNothing);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, _archive)).onPressed, isNull);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(retries, 1);
  });

  testWidgets('conflicts, existing protected DB, unknown errors and other platforms have no automatic archive', (tester) async {
    for (final sample in [
      (const UnsafeLegacyProfileException('fixture/old.db', recoveryConflict: true), true),
      (const UnsafeLegacyProfileException('fixture/old.db', protectedProfileExists: true), true),
      (StateError('fixture'), true),
      (_preview, false),
    ]) {
      await showPage(tester, failure: sample.$1, windows: sample.$2);
      expect(find.text(_archive), findsNothing);
      expect(find.text('Resume safe archive'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
    }
  });

  testWidgets('interrupted archive has a localized resume button and requires consent again', (tester) async {
    tester.binding.platformDispatcher.localeTestValue =
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');
    addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);
    await showPage(tester, failure: const UnsafeLegacyProfileException(
      'fixture/old.db', archivePending: true));
    expect(find.text('繼續安全封存'), findsOneWidget);
    expect(find.textContaining('不要手動拼接'), findsOneWidget);
    await tester.tap(find.text('繼續安全封存'));
    await tester.pumpAndSettle();
    expect(find.text('已關閉其他版本，繼續'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
}

class _IsolatedBootstrapFixture extends DatabaseHelper {
  final second = Completer<Database>();
  int opens = 0;
  int archives = 0;

  @override
  Future<Database> get database =>
      ++opens == 1 ? Future<Database>.error(_preview) : second.future;

  @override
  Future<void> archiveUnsafePreview(UnsafeLegacyProfileException error) async {
    expect(identical(error, _preview), isTrue);
    archives++;
  }
}
