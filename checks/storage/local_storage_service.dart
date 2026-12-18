import 'dart:io';

import 'package:dear_friend/data/models/local_storage_report.dart';
import 'package:dear_friend/services/local_storage_service.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _CacheFixture extends ImageCache {
  int entries = 4;
  int bytes = 24000;
  int pending = 0;
  int live = 2;
  int clears = 0;

  @override
  int get currentSize => entries;
  @override
  int get currentSizeBytes => bytes;
  @override
  int get pendingImageCount => pending;
  @override
  int get liveImageCount => live;

  @override
  void clear() {
    clears++;
    entries = 0;
    bytes = 0;
  }

  @override
  void clearLiveImages() => throw StateError('Live images must not be cleared');
}

void main() {
  late Directory workspace;
  late Directory media;
  late File db;
  late _CacheFixture cache;
  late LocalStorageService storage;

  Future<File> fixture(Directory parent, String rel, int bytes) async {
    final file = File(p.joinAll([parent.path, ...rel.split('/')]));
    await file.parent.create(recursive: true);
    return file.writeAsBytes(List.filled(bytes, 42));
  }

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('df_storage_fixture_');
    media = await Directory(p.join(workspace.path, 'media')).create();
    final sqlite = await Directory(p.join(workspace.path, 'db')).create();
    db = await fixture(sqlite, 'test.db', 400);
    await fixture(sqlite, 'test.db-wal', 60);
    await fixture(sqlite, 'test.db-shm', 40);
    cache = _CacheFixture();
    storage = LocalStorageService(imageCache: cache);
  });

  tearDown(() => workspace.delete(recursive: true));

  StorageDbSnapshot snapshot(
    Map<String, Set<String>> paths, {
    bool complete = true,
  }) => StorageDbSnapshot(
    databasePath: db.path,
    friends: const [
      StorageDbFriend(id: 'a', name: 'Alpha', chatBytes: 144, memoryBytes: 56),
      StorageDbFriend(
        id: 'b',
        name: 'Beta (archived)',
        chatBytes: 50,
        memoryBytes: 12,
      ),
    ],
    mediaOwners: paths,
    referencesComplete: complete,
  );

  test(' disk bytes count shared historical/branch media once; existing exports and cache dirs untouched', () async {
    final shared = await fixture(media, 'chat_images/old/shared.png', 101);
    final avatar = await fixture(media, 'avatars/avatar.jpg', 30);
    final staged = await fixture(media, 'chat_images/b/staged.png', 19);
    final original = await fixture(workspace, 'external/original.jpg', 190);
    final exported = await fixture(media, 'backup.json', 700);
    final pluginCopy = await fixture(media, 'file_picker/in_use.tmp', 230);
    final report = await storage.inspect(
      snapshot({
        'chat_images\\old\\shared.png': {'a'},
        shared.path: {'b'},
        'avatars/./avatar.jpg': {'a'},
        'assets/packaged_avatar.png': {'b'},
      }),
      mediaRoot: media,
    );

    expect(report.inventoryComplete, isTrue);
    expect(report.totalBytes, 650);
    expect(report.bytesByKind, {
      LocalStorageKind.chatImages: 120,
      LocalStorageKind.chatRecords: 194,
      LocalStorageKind.avatars: 30,
      LocalStorageKind.cache: 0,
      LocalStorageKind.memories: 68,
      LocalStorageKind.other: 238,
    });
    expect(report.friends.first.totalBytes, 281);
    expect(report.friends.last.totalBytes, 112);
    expect(report.cacheMemoryBytes, 24000);
    expect(report.possibleUnreferencedCount, 1);
    expect(
      report.filesWithoutDbReferences.single.relativePath,
      'chat_images/b/staged.png',
    );

    final before = storage.previewCacheCleanup();
    final outcome = storage.clearCache(before);
    expect(outcome.removedEntries, 4);
    expect(outcome.releasedBytes, 24000);
    expect(cache.live, 2);
    for (final file in [
      db,
      shared,
      avatar,
      staged,
      original,
      exported,
      pluginCopy,
    ]) {
      expect(await file.exists(), isTrue);
    }
  });

  test('incomplete stored references suppress the candidate report without deleting anything', () async {
    final staged = await fixture(media, 'chat_images/a/pending.png', 19);
    final external = await fixture(workspace, 'other/original.png', 500);
    final unreadable = await storage.inspect(
      snapshot({}, complete: false),
      mediaRoot: media,
    );
    final unresolved = await storage.inspect(
      snapshot({
        external.path: {'b'},
      }),
      mediaRoot: media,
    );
    for (final report in [unreadable, unresolved]) {
      expect(report.inventoryComplete, isFalse);
      expect(report.filesWithoutDbReferences, isEmpty);
      expect(report.totalBytes, 519); // Original is outside the managed root.
    }
    expect(await staged.exists(), isTrue);
    expect(await external.exists(), isTrue);
  });

  test('database allocation is bounded by measured bytes even for multi-GB payloads', () async {
    final report = await storage.inspect(
      StorageDbSnapshot(
        databasePath: db.path,
        friends: const [
          StorageDbFriend(
            id: 'a',
            name: 'a',
            chatBytes: 4000000000,
            memoryBytes: 4000000001,
          ),
          StorageDbFriend(
            id: 'b',
            name: 'b',
            chatBytes: 4000000002,
            memoryBytes: 4000000003,
          ),
        ],
        mediaOwners: {},
        referencesComplete: true,
      ),
      mediaRoot: media,
    );
    expect(report.totalBytes, 500);
    expect(report.bytesByKind[LocalStorageKind.other], 0);
    expect(
      report.friends.map((r) => r.totalBytes).reduce((a, b) => a + b),
      500,
    );
  });

  test(
    'skips linked managed directories rather than scanning their targets',
    () async {
      final external = await fixture(
        workspace,
        'external/not_app_owned.png',
        2400,
      );
      final images = await Directory(p.join(media.path, 'chat_images'))
          .create();
      final link = Link(p.join(images.path, 'linked'));
      try {
        await link.create(external.parent.path);
      } on FileSystemException catch (e) {
        markTestSkipped('Link creation is disabled on this Windows runner: $e');
        return;
      }
      final report = await storage.inspect(snapshot({}), mediaRoot: media);
      expect(report.inventoryComplete, isFalse);
      expect(report.bytesByKind[LocalStorageKind.chatImages], 0);
      expect(report.filesWithoutDbReferences, isEmpty);
      expect(await external.length(), 2400);
    },
  );

  test('only fresh preview can clear cache and in-progress decoding is never interrupted', () {
    final unrelatedStore = LocalStorageService(imageCache: cache);
    final otherPreview = unrelatedStore.previewCacheCleanup();
    expect(storage.clearCache(otherPreview).previewChanged, isTrue);
    final changed = storage.previewCacheCleanup();
    cache.bytes++;
    expect(storage.clearCache(changed).previewChanged, isTrue);
    final busy = storage.previewCacheCleanup();
    cache.pending = 1;
    expect(storage.clearCache(busy).previewChanged, isTrue);
    expect(cache.clears, 0);
    cache.pending = 0;
    final valid = storage.previewCacheCleanup();
    expect(storage.clearCache(valid).releasedBytes, 24001);
    expect(storage.clearCache(valid).previewChanged, isTrue);
    expect(cache.clears, 1);
    expect(cache.live, 2);
  });
}
