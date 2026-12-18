/// Storage is scoped to the app's managed media and active SQLite files.
/// The separately reported decoded image cache is RAM, not extra disk usage.
enum LocalStorageKind {
  chatImages,
  chatRecords,
  avatars,
  cache,
  memories,
  other,
}

class StorageDbFriend {
  const StorageDbFriend({
    required this.id,
    required this.name,
    required this.chatBytes,
    required this.memoryBytes,
  });

  final String id;
  final String name;

  /// Logical payload weights, not SQLite page sizes.
  final int chatBytes;
  final int memoryBytes;
}

class StorageDbSnapshot {
  const StorageDbSnapshot({
    required this.databasePath,
    required this.friends,
    required this.mediaOwners,
    required this.referencesComplete,
  });

  final String? databasePath;
  final List<StorageDbFriend> friends;

  /// Raw references from persisted messages and persona records, keyed by path.
  final Map<String, Set<String>> mediaOwners;
  final bool referencesComplete;
}

class FriendStorageUsage {
  const FriendStorageUsage({
    required this.id,
    required this.name,
    required this.bytesByKind,
  });

  final String id;
  final String name;
  final Map<LocalStorageKind, int> bytesByKind;
  int get totalBytes => bytesByKind.values.fold(0, (a, b) => a + b);
}

/// Not a deletion candidate: absence from the current DB is not proof of
/// orphanhood. Historical exports, pending operations and sync may still need it.
class StorageUnreferencedFile {
  const StorageUnreferencedFile({
    required this.relativePath,
    required this.bytes,
    required this.kind,
  });

  final String relativePath;
  final int bytes;
  final LocalStorageKind kind;
}

class LocalStorageReport {
  const LocalStorageReport({
    required this.bytesByKind,
    required this.friends,
    required this.cacheMemoryBytes,
    required this.cacheEntries,
    required this.filesWithoutDbReferences,
    required this.possibleUnreferencedCount,
    required this.inventoryComplete,
  });

  final Map<LocalStorageKind, int> bytesByKind;
  final List<FriendStorageUsage> friends;
  final int cacheMemoryBytes;
  final int cacheEntries;
  final List<StorageUnreferencedFile> filesWithoutDbReferences;
  final int possibleUnreferencedCount;
  final bool inventoryComplete;
  int get totalBytes => bytesByKind.values.fold(0, (a, b) => a + b);
}

class LocalCacheCleanupPreview {
  const LocalCacheCleanupPreview({required this.entries, required this.bytes});
  final int entries;
  final int bytes;
}

class LocalCacheCleanupResult {
  const LocalCacheCleanupResult({
    this.removedEntries = 0,
    this.releasedBytes = 0,
    this.previewChanged = false,
  });

  final int removedEntries;

  /// Reduction in cache accounting, not measured process RSS.
  final int releasedBytes;
  final bool previewChanged;
}
