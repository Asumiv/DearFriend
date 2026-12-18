import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;

import '../data/models/local_storage_report.dart';
import 'chat_image_store.dart';

/// Read-only filesystem inventory. The only supported cleanup is for Flutter's
/// decoded image cache, which cannot delete a file, draft, or sync artifact.
class LocalStorageService {
  LocalStorageService({this._imageCache});

  final ImageCache? _imageCache;
  ImageCache get _cache => _imageCache ?? PaintingBinding.instance.imageCache;
  LocalCacheCleanupPreview? _confirmedTarget;
  static const _inspectionLimit = 100;

  LocalCacheCleanupPreview previewCacheCleanup() {
    final cache = _cache;
    return _confirmedTarget = LocalCacheCleanupPreview(
      entries: cache.currentSize,
      bytes: cache.currentSizeBytes,
    );
  }

  LocalCacheCleanupResult clearCache(LocalCacheCleanupPreview preview) {
    final cache = _cache;
    final valid = identical(preview, _confirmedTarget);
    if (valid) {
      _confirmedTarget = null; // Single use, even if the cache changed.
    }
    if (!valid ||
        cache.currentSize != preview.entries ||
        cache.currentSizeBytes != preview.bytes ||
        cache.pendingImageCount > 0) {
      return const LocalCacheCleanupResult(previewChanged: true);
    }
    if (preview.entries == 0) return const LocalCacheCleanupResult();
    // No asynchronous interleaving between validation and eviction. Flutter
    // retains live image listeners; do not call clearLiveImages().
    cache.clear();
    return LocalCacheCleanupResult(
      removedEntries: math.max(0, preview.entries - cache.currentSize),
      releasedBytes: math.max(0, preview.bytes - cache.currentSizeBytes),
    );
  }

  /// Uses logical file lengths and estimated DB allocation. There is no safe
  /// cross-platform way to attribute SQLite pages/WAL to a particular friend.
  Future<LocalStorageReport> inspect(
    StorageDbSnapshot database, {
    required Directory? mediaRoot,
  }) async {
    final disk = _StorageDiskInventory();
    final byKind = {for (final kind in LocalStorageKind.values) kind: 0};
    final friendBytes = {
      for (final f in database.friends) f.id: <LocalStorageKind, int>{},
    };
    void addFriend(String id, LocalStorageKind kind, int bytes) {
      if (bytes == 0 || !friendBytes.containsKey(id)) return;
      final map = friendBytes[id]!;
      map[kind] = (map[kind] ?? 0) + bytes;
    }

    final dbBytes = await disk.databaseBytes(database.databasePath);
    final logicalChat = database.friends.fold<int>(
      0,
      (n, f) => n + f.chatBytes,
    );
    final logicalMemory = database.friends.fold<int>(
      0,
      (n, f) => n + f.memoryBytes,
    );
    final payload = logicalChat + logicalMemory;
    final attributable = math.min(dbBytes, payload);
    var before = 0;
    final attributableBig = BigInt.from(attributable);
    final payloadBig = BigInt.from(payload);
    int boundary(int logical) =>
        (BigInt.from(logical) * attributableBig ~/ payloadBig).toInt();
    void allocateDb(int weight, String id, LocalStorageKind kind) {
      if (weight <= 0 || payload <= 0) return;
      // Cumulative rounding assigns every attributable byte exactly once.
      final share = boundary(before + weight) - boundary(before);
      before += weight;
      byKind[kind] = byKind[kind]! + share;
      addFriend(id, kind, share);
    }

    for (final friend in database.friends) {
      allocateDb(friend.chatBytes, friend.id, LocalStorageKind.chatRecords);
      allocateDb(friend.memoryBytes, friend.id, LocalStorageKind.memories);
    }
    byKind[LocalStorageKind.other] = dbBytes - attributable;

    final media = await disk.mediaFiles(mediaRoot);
    final lexicalRoot = mediaRoot == null
        ? null
        : _StorageDiskInventory.absolute(mediaRoot.path);
    final root = disk.resolvedMediaRoot;
    final owners = <String, Set<String>>{};
    var referencesComplete = database.referencesComplete;
    if (root != null && lexicalRoot != null) {
      for (final entry in database.mediaOwners.entries) {
        final raw = entry.key.trim();
        if (raw.isEmpty || raw.startsWith('assets/')) continue;
        if (raw.contains(String.fromCharCode(0)) || raw.startsWith('file:')) {
          referencesComplete = false;
          continue;
        }
        final native = raw
            .replaceAll('\\', p.separator)
            .replaceAll('/', p.separator);
        if (!p.isAbsolute(native) && p.windows.isAbsolute(raw)) {
          referencesComplete = false;
          continue;
        }
        var normalized = _StorageDiskInventory.absolute(
          p.isAbsolute(native) ? native : p.join(root, native),
        );
        if (!_StorageDiskInventory.within(root, normalized) &&
            _StorageDiskInventory.within(lexicalRoot, normalized)) {
          normalized = p.join(root, p.relative(normalized, from: lexicalRoot));
        }
        if (!_StorageDiskInventory.within(root, normalized)) {
          // A legacy external path could alias a managed file via a junction.
          // We don't open originals just to try to prove the negative.
          referencesComplete = false;
          continue;
        }
        owners
            .putIfAbsent(_StorageDiskInventory.key(normalized), () => {})
            .addAll(entry.value);
      }
    }
    final noDbReferences = <StorageUnreferencedFile>[];
    var count = 0;
    for (final file in media) {
      byKind[file.kind] = byKind[file.kind]! + file.bytes;
      final known =
          (owners[file.key] ?? const <String>{})
              .where(friendBytes.containsKey)
              .toList()
            ..sort();
      if (known.isNotEmpty) {
        final quotient = file.bytes ~/ known.length;
        final remainder = file.bytes % known.length;
        for (var i = 0; i < known.length; i++) {
          addFriend(known[i], file.kind, quotient + (i < remainder ? 1 : 0));
        }
      } else if (disk.complete &&
          referencesComplete &&
          !owners.containsKey(file.key)) {
        count++;
        if (noDbReferences.length < _inspectionLimit) {
          noDbReferences.add(
            StorageUnreferencedFile(
              relativePath: file.relative,
              bytes: file.bytes,
              kind: file.kind,
            ),
          );
        }
      }
    }
    noDbReferences.sort((a, b) => a.relativePath.compareTo(b.relativePath));
    final friends =
        [
          for (final f in database.friends)
            FriendStorageUsage(
              id: f.id,
              name: f.name,
              bytesByKind: Map.unmodifiable(friendBytes[f.id]!),
            ),
        ]..sort((a, b) {
          final bySize = b.totalBytes.compareTo(a.totalBytes);
          return bySize == 0 ? a.id.compareTo(b.id) : bySize;
        });
    final cache = _cache;
    return LocalStorageReport(
      bytesByKind: Map.unmodifiable(byKind),
      friends: List.unmodifiable(friends),
      cacheMemoryBytes: cache.currentSizeBytes,
      cacheEntries: cache.currentSize,
      filesWithoutDbReferences: List.unmodifiable(noDbReferences),
      possibleUnreferencedCount: count,
      inventoryComplete: disk.complete && referencesComplete,
    );
  }
}

typedef _MediaFile = ({
  String key,
  String relative,
  int bytes,
  LocalStorageKind kind,
});

/// Only app-owned paths may be walked. No caller-supplied reference path is
/// touched, no contents are opened, no links/junctions are followed into a
/// different path, and no file operations are writable.
class _StorageDiskInventory {
  bool complete = true;
  String? resolvedMediaRoot;

  static String absolute(String value) => p.normalize(p.absolute(value));
  static String key(String path) {
    final normalized = absolute(path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  static bool within(String parent, String child) =>
      p.isWithin(key(parent), key(child));

  Future<int?> _length(String path, {required bool mayBeMissing}) async {
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound && mayBeMissing) return 0;
      final file = File(path);
      if (type != FileSystemEntityType.file ||
          key(await file.resolveSymbolicLinks()) != key(path)) {
        complete = false;
        return null;
      }
      return await file.length();
    } on FileSystemException {
      complete = false;
      return null;
    }
  }

  Future<int> databaseBytes(String? path) async {
    if (path == null || path.isEmpty || path == ':memory:') return 0;
    final String base;
    try {
      final lexical = absolute(path);
      final parent = await Directory(p.dirname(lexical)).resolveSymbolicLinks();
      base = p.join(parent, p.basename(lexical));
    } on FileSystemException {
      complete = false;
      return 0;
    }
    final main = await _length(base, mayBeMissing: false);
    if (main == null) return 0;
    var bytes = main;
    for (final suffix in ['-wal', '-shm', '-journal']) {
      bytes += await _length('$base$suffix', mayBeMissing: true) ?? 0;
    }
    return bytes;
  }

  Future<List<_MediaFile>> mediaFiles(Directory? root) async {
    if (root == null) {
      complete = false;
      return const [];
    }
    final lexical = absolute(root.path);
    final String base;
    try {
      final type = await FileSystemEntity.type(lexical, followLinks: false);
      final parent = await Directory(p.dirname(lexical)).resolveSymbolicLinks();
      base = p.join(parent, p.basename(lexical));
      if (type != FileSystemEntityType.directory ||
          key(await root.resolveSymbolicLinks()) != key(base)) {
        complete = false;
        return const [];
      }
      resolvedMediaRoot = base;
    } on FileSystemException {
      complete = false;
      return const [];
    }
    final result = <_MediaFile>[];
    final seen = <String>{};

    Future<void> walk(
      String path,
      LocalStorageKind kind,
      int depth, {
      bool mayBeMissing = false,
    }) async {
      try {
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.notFound && mayBeMissing) return;
        final dir = Directory(path);
        if (depth > 24 ||
            type != FileSystemEntityType.directory ||
            key(await dir.resolveSymbolicLinks()) != key(path)) {
          complete = false;
          return;
        }
        await for (final entry in dir.list(followLinks: false)) {
          final child = absolute(entry.path);
          if (!within(path, child) || !within(base, child)) {
            complete = false;
            continue;
          }
          if (entry is Directory) {
            await walk(child, kind, depth + 1);
          } else if (entry is File && seen.add(key(child))) {
            final length = await _length(child, mayBeMissing: false);
            if (length != null) {
              result.add((
                key: key(child),
                relative: p.relative(child, from: base).replaceAll('\\', '/'),
                bytes: length,
                kind: kind,
              ));
            }
          } else if (entry is Link) {
            complete = false;
          }
        }
      } on FileSystemException {
        complete = false;
      }
    }

    await walk(
      p.join(base, ChatImageStore.folderName),
      LocalStorageKind.chatImages,
      0,
      mayBeMissing: true,
    );
    await walk(
      p.join(base, ChatImageStore.avatarFolderName),
      LocalStorageKind.avatars,
      0,
      mayBeMissing: true,
    );
    return result;
  }
}
