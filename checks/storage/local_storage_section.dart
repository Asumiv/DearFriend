import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/local_storage_l10n.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/models/local_storage_report.dart';
import 'package:dear_friend/ui/widgets/local_storage_section.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _report = LocalStorageReport(
  bytesByKind: {
    LocalStorageKind.chatImages: 1024,
    LocalStorageKind.chatRecords: 512,
    LocalStorageKind.avatars: 128,
    LocalStorageKind.memories: 128,
    LocalStorageKind.other: 256,
  },
  friends: [
    FriendStorageUsage(
      id: 'friend-test',
      name: 'Test friend',
      bytesByKind: {LocalStorageKind.chatImages: 1024},
    ),
  ],
  cacheMemoryBytes: 8192,
  cacheEntries: 2,
  filesWithoutDbReferences: [
    StorageUnreferencedFile(
      relativePath: 'chat_images/test/unlinked.png',
      bytes: 304,
      kind: LocalStorageKind.chatImages,
    ),
  ],
  possibleUnreferencedCount: 3,
  inventoryComplete: false,
);

void main() {
  final t = AppL10n.en;
  final scan = find.byKey(const ValueKey('local-storage-scan'));
  final total = find.byKey(const ValueKey('local-storage-total'));
  final friends = find.byKey(const ValueKey('local-storage-friends'));
  final files = find.byKey(const ValueKey('local-storage-unreferenced'));
  final cache = find.byKey(const ValueKey('local-storage-cache'));
  final backup = find.byKey(const ValueKey('local-storage-backup'));
  final clear = find.byKey(const ValueKey('local-storage-confirm-clear'));

  Future<void> mount(
    WidgetTester tester, {
    required Future<LocalStorageReport> Function() inspect,
    required LocalCacheCleanupPreview Function() previewCache,
    required LocalCacheCleanupResult Function(LocalCacheCleanupPreview)
    clearCache,
    required VoidCallback export,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppL10nScope(
        l10n: t,
        child: MaterialApp(
          theme: AppTheme.build(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.15)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: LocalStorageSection(
                inspect: inspect,
                previewCache: previewCache,
                clearCache: clearCache,
                onExportBackup: export,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> dismiss(WidgetTester tester) async {
    await tester.tapAt(const Offset(6, 6));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'on-demand breakdown and per-friend and candidate details stay read-only',
    (tester) async {
      var scans = 0;
      var exports = 0;
      await mount(
        tester,
        inspect: () async {
          scans++;
          return _report;
        },
        previewCache: () => throw StateError('Cache preview not requested'),
        clearCache: (_) => throw StateError('Cleanup not requested'),
        export: () => exports++,
      );
      expect(scans, 0);
      expect(total, findsNothing);
      await tap(tester, scan);
      expect(scans, 1);
      expect(tester.widget<Text>(total).data, '2 KiB');
      expect(
        find.text(t.localStorageCategory(LocalStorageKind.chatRecords)),
        findsOneWidget,
      );
      expect(
        find.text(t.localStorageCategory(LocalStorageKind.cache)),
        findsOneWidget,
      );
      expect(find.text(t.localStorageIncomplete), findsOneWidget);

      await tap(tester, friends);
      expect(find.text('Test friend'), findsOneWidget);
      await dismiss(tester);
      await tap(tester, files);
      expect(find.text('chat_images/test/unlinked.png'), findsOneWidget);
      expect(find.text(t.localStorageCandidateSample(1, 3)), findsOneWidget);
      expect(find.text(t.localStorageKeepFiles), findsOneWidget);
      expect(clear, findsNothing);
      await dismiss(tester);

      await tap(tester, backup);
      expect(exports, 1);
      expect(find.text(t.localStorageBackupLimit), findsOneWidget);
      final error = tester.takeException();
      expect(
        error,
        isNull,
        reason: error is FlutterError ? error.toStringDeep() : null,
      );
    },
  );

  testWidgets(
    'memory-only cleanup requires explicit approval and rejects a stale preview',
    (tester) async {
      const preview = LocalCacheCleanupPreview(entries: 2, bytes: 8192);
      var current = preview;
      var calls = 0;
      await mount(
        tester,
        inspect: () async =>
            throw StateError('Cleanup should not scan the disk'),
        previewCache: () => current,
        clearCache: (approved) {
          expect(identical(approved, preview), isTrue);
          calls++;
          if (calls == 1) {
            return const LocalCacheCleanupResult(previewChanged: true);
          }
          current = const LocalCacheCleanupPreview(entries: 0, bytes: 0);
          return const LocalCacheCleanupResult(
            removedEntries: 2,
            releasedBytes: 8192,
          );
        },
        export: () {},
      );

      await tap(tester, cache);
      expect(find.text(t.localStorageRamAmount(2, '8 KiB')), findsOneWidget);
      expect(calls, 0);
      await tap(tester, find.text(t.cancel));
      expect(calls, 0);

      await tap(tester, cache);
      await tap(tester, clear);
      expect(calls, 1);
      expect(find.text(t.localStorageRamChanged), findsOneWidget);

      await tap(tester, cache);
      await tap(tester, clear);
      expect(calls, 2);
      expect(find.text(t.localStorageRamCleared(2, '8 KiB')), findsOneWidget);
      final error = tester.takeException();
      expect(
        error,
        isNull,
        reason: error is FlutterError ? error.toStringDeep() : null,
      );
    },
  );
}
