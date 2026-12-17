import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../../data/models/chat_message.dart';
import '../../data/models/cloud_sync_models.dart';
import '../../data/models/context_summary_chunk.dart';
import '../../data/models/memory_item.dart';
import '../../data/models/persona.dart';
import '../../data/repositories/local_store.dart';
import '../chat_image_store.dart';
import 'cloud_sync_transport.dart';
import 'sync_crypto.dart';

/// Core synchronization engine shared by both OneDrive and WebDAV backends.
///
/// Supports:
/// - Compressed snapshots (`snapshots/latest.json.gz`) or E2EE envelopes
///   (`snapshots/latest.dfenc`) via AES-256-GCM + PBKDF2
/// - Deterministic tombstone-aware merging across multiple devices
/// - Optimistic-concurrency (`If-Match` ETag) conflict retry
/// - Content-addressed incremental sync for chat images under `media/`
/// - Automatic cloud history checkpoints (`snapshots/history/`) for rollback
class CloudSyncEngine {
  CloudSyncEngine({
    required this.store,
    required this.imageStore,
    this.clock = DateTime.now,
    this.maxHistorySnapshots = defaultMaxHistorySnapshots,
    this.tombstoneRetention = defaultTombstoneRetention,
    this.e2eeIterations = SyncCrypto.defaultPbkdf2Iterations,
  });

  static const String manifestPath = 'manifest.json';
  static const String snapshotsDirPath = 'snapshots';
  static const String mediaRootPrefix = 'media';

  static const int defaultMaxHistorySnapshots = 5;
  static const Duration defaultTombstoneRetention = Duration(days: 90);

  final LocalStore store;
  final ChatImageStore imageStore;
  final DateTime Function() clock;
  final int maxHistorySnapshots;
  final Duration tombstoneRetention;
  final int e2eeIterations;

  LocalStore get _store => store;
  ChatImageStore get _imageStore => imageStore;

  /// Runs one complete sync cycle (pull, push, or merge) against [transport].
  Future<CloudSyncOutcome> sync({
    required CloudSyncTransport transport,
    required CloudSyncConfig config,
    String? e2eePassphrase,
    bool forcePush = false,
    int Function()? readLocalMutationEpoch,
  }) async {
    if (config.e2eeEnabled && (e2eePassphrase?.trim().isEmpty ?? true)) {
      throw const SyncCryptoException(
        '已启用端到端加密，请先设置加密口令',
        isWrongPassphrase: true,
      );
    }

    // Periodically prune very old tombstones locally before exporting.
    await _store.pruneTombstonesOlderThan(clock().subtract(tombstoneRetention));

    const maxAttempts = 3;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        return await _syncOnce(
          transport: transport,
          config: config,
          e2eePassphrase: e2eePassphrase,
          forcePush: forcePush,
          readLocalMutationEpoch: readLocalMutationEpoch,
        );
      } on CloudSyncTransportException catch (e) {
        if (e.isConflict && attempt < maxAttempts - 1) {
          continue;
        }
        rethrow;
      }
    }

    throw const CloudSyncTransportException('云端并发冲突次数过多，请稍后重试');
  }

  Future<CloudSyncOutcome> _syncOnce({
    required CloudSyncTransport transport,
    required CloudSyncConfig config,
    String? e2eePassphrase,
    required bool forcePush,
    int Function()? readLocalMutationEpoch,
  }) async {
    final now = clock();
    final startMutationEpoch = readLocalMutationEpoch?.call();
    final localPayload = await _store.exportSyncSnapshot(
      deviceId: config.deviceId,
      now: now,
    );
    final localHash = await computePayloadHash(localPayload);

    final remoteManifestObj = await transport.getFile(manifestPath);
    if (remoteManifestObj == null) {
      // First-time push to an empty cloud folder.
      return _pushPayload(
        transport: transport,
        config: config,
        payload: localPayload,
        payloadHash: localHash,
        nextRevision: 1,
        existingMediaFiles: const {},
        ifMatchManifestEtag: null,
        e2eePassphrase: e2eePassphrase,
        action: CloudSyncAction.pushed,
        dataChangedLocally: false,
        downloadedImages: 0,
      );
    }

    final remoteManifest = CloudSyncManifest.fromJsonString(
      utf8.decode(remoteManifestObj.bytes, allowMalformed: true),
    );
    final remoteMediaSet = remoteManifest.mediaFiles.toSet();
    final encryptionModeChanged = remoteManifest.encrypted != config.e2eeEnabled;

    // Fast path: remote has not moved since our last sync.
    if (!forcePush &&
        config.lastSyncedRevision > 0 &&
        remoteManifest.revision == config.lastSyncedRevision) {
      final locallyUnchanged = !config.hasLocalChanges &&
          config.lastSnapshotHash != null &&
          config.lastSnapshotHash == localHash;

      if (locallyUnchanged && !encryptionModeChanged) {
        // Still ensure any missing local images from the manifest are fetched.
        final downloaded = config.syncImages
            ? await _downloadMissingImages(
                transport: transport,
                imagePaths: _collectReferencedImages(localPayload),
                remoteMediaFiles: remoteMediaSet,
                encrypted: remoteManifest.encrypted,
                passphrase: e2eePassphrase,
              )
            : 0;
        return CloudSyncOutcome(
          action: CloudSyncAction.upToDate,
          revision: remoteManifest.revision,
          syncedAt: now,
          remoteEtag: remoteManifestObj.eTag,
          snapshotHash: localHash,
          personasCount: localPayload.personas.length,
          messagesCount: localPayload.messages.length,
          memoriesCount: localPayload.memories.length,
          downloadedImages: downloaded,
          dataChangedLocally: false,
        );
      }

      // Only local changed (or user toggled E2EE) -> push new revision.
      return _pushPayload(
        transport: transport,
        config: config,
        payload: localPayload,
        payloadHash: localHash,
        nextRevision: remoteManifest.revision + 1,
        existingMediaFiles: encryptionModeChanged ? const {} : remoteMediaSet,
        ifMatchManifestEtag: remoteManifestObj.eTag,
        e2eePassphrase: e2eePassphrase,
        action: CloudSyncAction.pushed,
        dataChangedLocally: false,
        downloadedImages: 0,
      );
    }

    // Remote has a newer revision (or this device has never synced before).
    final remoteSnapObj = await transport.getFile(remoteManifest.snapshotPath);
    if (remoteSnapObj == null) {
      // Manifest exists but snapshot file is missing -> recover by pushing local.
      return _pushPayload(
        transport: transport,
        config: config,
        payload: localPayload,
        payloadHash: localHash,
        nextRevision: remoteManifest.revision + 1,
        existingMediaFiles: remoteMediaSet,
        ifMatchManifestEtag: remoteManifestObj.eTag,
        e2eePassphrase: e2eePassphrase,
        action: CloudSyncAction.pushed,
        dataChangedLocally: false,
        downloadedImages: 0,
      );
    }

    final expectedSha = remoteManifest.snapshotSha256.trim().toLowerCase();
    if (expectedSha.isNotEmpty) {
      final actualSha = await SyncCrypto.sha256Hex(remoteSnapObj.bytes);
      if (actualSha.toLowerCase() != expectedSha) {
        throw const CloudSyncTransportException(
          '云端快照完整性校验失败（SHA-256 不匹配），已中止拉取',
        );
      }
    }

    final remotePlainBytes = await SyncCrypto.decodePayload(
      wireBytes: remoteSnapObj.bytes,
      passphrase: e2eePassphrase,
    );
    final remotePayload = CloudSyncSnapshotPayload.fromJsonString(
      utf8.decode(remotePlainBytes, allowMalformed: true),
    );

    final isPristineFreshDevice = config.lastSyncedRevision == 0 &&
        !forcePush &&
        _looksLikeFreshSeededDevice(localPayload) &&
        remotePayload.personas.isNotEmpty;

    final localHasUnsyncedChanges = forcePush ||
        config.hasLocalChanges ||
        (config.lastSnapshotHash != null &&
            config.lastSnapshotHash != localHash) ||
        (config.lastSyncedRevision == 0 && !isPristineFreshDevice);

    // Pull-only path: local has no unsynced changes (or fresh empty install).
    if (!localHasUnsyncedChanges && !encryptionModeChanged) {
      if (readLocalMutationEpoch != null &&
          readLocalMutationEpoch() != startMutationEpoch) {
        throw const CloudSyncTransportException(
          '同步期间本地数据发生变化，重新合并以防覆盖',
          isConflict: true,
        );
      }
      await _store.applySyncSnapshot(remotePayload);
      final downloaded = config.syncImages
          ? await _downloadMissingImages(
              transport: transport,
              imagePaths: _collectReferencedImages(remotePayload),
              remoteMediaFiles: remoteMediaSet,
              encrypted: remoteManifest.encrypted,
              passphrase: e2eePassphrase,
            )
          : 0;
      final appliedHash = await computePayloadHash(remotePayload);
      return CloudSyncOutcome(
        action: CloudSyncAction.pulled,
        revision: remoteManifest.revision,
        syncedAt: now,
        remoteEtag: remoteManifestObj.eTag,
        snapshotHash: appliedHash,
        personasCount: remotePayload.personas.length,
        messagesCount: remotePayload.messages.length,
        memoriesCount: remotePayload.memories.length,
        downloadedImages: downloaded,
        dataChangedLocally: true,
      );
    }

    // Both sides have changes -> deterministic merge, push first (so a 412 retry
    // never loses local pre-merge state), then apply merged payload locally.
    final merged = mergeSnapshots(
      local: localPayload,
      remote: remotePayload,
      deviceId: config.deviceId,
      now: now,
      tombstoneRetention: tombstoneRetention,
    );

    final mergedHash = await computePayloadHash(merged);
    final remoteHash = await computePayloadHash(remotePayload);

    // If merge produced the exact same state as remote (and E2EE unchanged),
    // skip redundant upload and just apply locally.
    if (!forcePush && !encryptionModeChanged && mergedHash == remoteHash) {
      if (readLocalMutationEpoch != null &&
          readLocalMutationEpoch() != startMutationEpoch) {
        throw const CloudSyncTransportException(
          '同步期间本地数据发生变化，重新合并以防覆盖',
          isConflict: true,
        );
      }
      await _store.applySyncSnapshot(merged);
      final downloaded = config.syncImages
          ? await _downloadMissingImages(
              transport: transport,
              imagePaths: _collectReferencedImages(merged),
              remoteMediaFiles: remoteMediaSet,
              encrypted: remoteManifest.encrypted,
              passphrase: e2eePassphrase,
            )
          : 0;
      return CloudSyncOutcome(
        action: CloudSyncAction.pulled,
        revision: remoteManifest.revision,
        syncedAt: now,
        remoteEtag: remoteManifestObj.eTag,
        snapshotHash: mergedHash,
        personasCount: merged.personas.length,
        messagesCount: merged.messages.length,
        memoriesCount: merged.memories.length,
        downloadedImages: downloaded,
        dataChangedLocally: mergedHash != localHash,
      );
    }

    // When switching encryption modes during a merge, fetch remote-only images
    // BEFORE pushing the new manifest so they can be re-uploaded under the new
    // encryption mode instead of disappearing from `manifest.mediaFiles`.
    var preDownloadedImages = 0;
    if (encryptionModeChanged && config.syncImages) {
      preDownloadedImages = await _downloadMissingImages(
        transport: transport,
        imagePaths: _collectReferencedImages(merged),
        remoteMediaFiles: remoteMediaSet,
        encrypted: remoteManifest.encrypted,
        passphrase: e2eePassphrase,
      );
    }

    final outcome = await _pushPayload(
      transport: transport,
      config: config,
      payload: merged,
      payloadHash: mergedHash,
      nextRevision: remoteManifest.revision + 1,
      existingMediaFiles: encryptionModeChanged ? const {} : remoteMediaSet,
      ifMatchManifestEtag: remoteManifestObj.eTag,
      e2eePassphrase: e2eePassphrase,
      action: CloudSyncAction.merged,
      dataChangedLocally: mergedHash != localHash,
      downloadedImages: preDownloadedImages,
    );

    // If local writes occurred while pushing to the cloud, re-export and merge
    // them with the pushed snapshot so local messages/memories are never lost.
    var payloadToApply = merged;
    if (readLocalMutationEpoch != null &&
        readLocalMutationEpoch() != startMutationEpoch) {
      final latestLocal = await _store.exportSyncSnapshot(
        deviceId: config.deviceId,
        now: clock(),
      );
      payloadToApply = mergeSnapshots(
        local: latestLocal,
        remote: merged,
        deviceId: config.deviceId,
        now: clock(),
        tombstoneRetention: tombstoneRetention,
      );
    }

    await _store.applySyncSnapshot(payloadToApply);
    final postDownloaded = config.syncImages
        ? await _downloadMissingImages(
            transport: transport,
            imagePaths: _collectReferencedImages(payloadToApply),
            remoteMediaFiles: remoteMediaSet,
            encrypted: remoteManifest.encrypted,
            passphrase: e2eePassphrase,
          )
        : 0;
    final downloaded = preDownloadedImages + postDownloaded;

    return CloudSyncOutcome(
      action: outcome.action,
      revision: outcome.revision,
      syncedAt: outcome.syncedAt,
      remoteEtag: outcome.remoteEtag,
      snapshotHash: outcome.snapshotHash,
      personasCount: outcome.personasCount,
      messagesCount: outcome.messagesCount,
      memoriesCount: outcome.memoriesCount,
      uploadedImages: outcome.uploadedImages,
      downloadedImages: downloaded,
      dataChangedLocally: outcome.dataChangedLocally,
    );
  }

  Future<CloudSyncOutcome> _pushPayload({
    required CloudSyncTransport transport,
    required CloudSyncConfig config,
    required CloudSyncSnapshotPayload payload,
    required String payloadHash,
    required int nextRevision,
    required Set<String> existingMediaFiles,
    required String? ifMatchManifestEtag,
    required String? e2eePassphrase,
    required CloudSyncAction action,
    required bool dataChangedLocally,
    required int downloadedImages,
  }) async {
    final now = clock();
    final referencedImages = _collectReferencedImages(payload);
    final updatedMediaSet = <String>{...existingMediaFiles};
    var uploadedImages = 0;

    if (config.syncImages) {
      final pendingUploads = <({String relPath, String remoteMediaPath})>[];
      for (final relPath in referencedImages) {
        final remoteMediaPath = _remoteMediaPath(
          relPath,
          encrypted: config.e2eeEnabled,
        );
        if (!updatedMediaSet.contains(remoteMediaPath)) {
          pendingUploads.add(
            (relPath: relPath, remoteMediaPath: remoteMediaPath),
          );
        }
      }

      const maxMediaConcurrency = 3;
      for (var i = 0; i < pendingUploads.length; i += maxMediaConcurrency) {
        final batch = pendingUploads.sublist(
          i,
          i + maxMediaConcurrency > pendingUploads.length
              ? pendingUploads.length
              : i + maxMediaConcurrency,
        );
        final results = await Future.wait(
          batch.map((item) async {
            final file = await _imageStore.resolveFile(item.relPath);
            if (file == null || !await file.exists()) return null;
            try {
              final rawBytes = await file.readAsBytes();
              if (rawBytes.isEmpty) return null;
              final wireBytes = config.e2eeEnabled
                  ? await SyncCrypto.encryptBytes(
                      plainBytes: rawBytes,
                      passphrase: e2eePassphrase ?? '',
                      gzipCompress: false,
                      iterations: e2eeIterations,
                    )
                  : rawBytes;
              await transport.putFile(
                item.remoteMediaPath,
                wireBytes,
                contentType: config.e2eeEnabled
                    ? 'application/octet-stream'
                    : (ChatImageStore.detectMimeType(
                          rawBytes,
                          fileName: item.relPath,
                        ) ??
                        'application/octet-stream'),
              );
              return item.remoteMediaPath;
            } catch (_) {
              // Keep syncing text and remaining images even if one media upload fails.
              return null;
            }
          }),
        );
        for (final uploadedPath in results) {
          if (uploadedPath != null) {
            updatedMediaSet.add(uploadedPath);
            uploadedImages++;
          }
        }
      }
    }

    final jsonBytes = utf8.encode(payload.toJsonString());
    final wireSnapshotBytes = await SyncCrypto.encodePayload(
      utf8Bytes: jsonBytes,
      encrypt: config.e2eeEnabled,
      passphrase: e2eePassphrase,
      iterations: e2eeIterations,
    );
    final wireSha256 = await SyncCrypto.sha256Hex(wireSnapshotBytes);

    // 1. Write an immutable versioned snapshot blob so concurrent readers or
    //    412 retries never observe torn writes, and each revision naturally
    //    serves as a rollback checkpoint.
    final stamp = DateFormat('yyyyMMdd_HHmmss').format(now.toUtc());
    final ext = config.e2eeEnabled ? 'dfenc' : 'json.gz';
    final shortHash = wireSha256.substring(0, 8);
    final snapshotPath =
        '$snapshotsDirPath/snap_${stamp}_r${nextRevision}_$shortHash.$ext';

    await transport.putFile(
      snapshotPath,
      wireSnapshotBytes,
      contentType: 'application/octet-stream',
    );

    // 2. Commit manifest.json with optimistic concurrency check (If-Match).
    final manifest = CloudSyncManifest(
      revision: nextRevision,
      updatedAt: now,
      deviceId: config.deviceId,
      deviceName: config.deviceName,
      encrypted: config.e2eeEnabled,
      snapshotPath: snapshotPath,
      snapshotSha256: wireSha256,
      personasCount: payload.personas.length,
      messagesCount: payload.messages.length,
      memoriesCount: payload.memories.length,
      summariesCount: payload.contextSummaries.length,
      mediaFiles: updatedMediaSet.toList()..sort(),
    );

    final newEtag = await transport.putFile(
      manifestPath,
      Uint8List.fromList(utf8.encode(manifest.toJsonString())),
      contentType: 'application/json; charset=utf-8',
      ifMatchETag: ifMatchManifestEtag,
    );

    // 3. Best-effort prune of old immutable snapshots beyond retention limit.
    if (maxHistorySnapshots > 0) {
      try {
        await _pruneHistory(transport, keepPath: snapshotPath);
      } catch (_) {}
    }

    return CloudSyncOutcome(
      action: action,
      revision: nextRevision,
      syncedAt: now,
      remoteEtag: newEtag,
      snapshotHash: payloadHash,
      personasCount: payload.personas.length,
      messagesCount: payload.messages.length,
      memoriesCount: payload.memories.length,
      uploadedImages: uploadedImages,
      downloadedImages: downloadedImages,
      dataChangedLocally: dataChangedLocally,
    );
  }

  /// Lists available cloud snapshots sorted newest-first.
  Future<List<CloudHistoryEntry>> listHistory(
    CloudSyncTransport transport,
  ) async {
    final items = await transport.listDirectory(snapshotsDirPath);
    final entries = items
        .where(
          (e) =>
              !e.isDirectory &&
              (e.name.toLowerCase().endsWith('.dfenc') ||
                  e.name.toLowerCase().endsWith('.json.gz')),
        )
        .map(
          (e) => CloudHistoryEntry(
            name: e.name,
            relativePath: e.relativePath,
            sizeBytes: e.sizeBytes,
            lastModified: e.lastModified,
            encrypted: e.name.toLowerCase().endsWith('.dfenc'),
          ),
        )
        .toList();

    entries.sort((a, b) {
      final revA = _extractRevisionFromName(a.name);
      final revB = _extractRevisionFromName(b.name);
      if (revA != revB) return revB.compareTo(revA);
      final cmpName = b.name.compareTo(a.name);
      if (cmpName != 0) return cmpName;
      final at = a.lastModified ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bt = b.lastModified ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bt.compareTo(at);
    });
    return entries;
  }

  static int _extractRevisionFromName(String name) {
    final m = RegExp(r'_r(\d+)_').firstMatch(name);
    if (m == null) return 0;
    return int.tryParse(m.group(1)!) ?? 0;
  }

  /// Restores a specific cloud history checkpoint locally and advances the
  /// cloud manifest revision so other devices converge to the restored state.
  Future<CloudSyncOutcome> restoreHistorySnapshot({
    required CloudSyncTransport transport,
    required CloudSyncConfig config,
    required String historyRelativePath,
    String? e2eePassphrase,
  }) async {
    final snapObj = await transport.getFile(historyRelativePath);
    if (snapObj == null) {
      throw const CloudSyncTransportException('所选云端历史快照不存在或已被清理');
    }

    final plainBytes = await SyncCrypto.decodePayload(
      wireBytes: snapObj.bytes,
      passphrase: e2eePassphrase,
    );
    final restoredPayload = CloudSyncSnapshotPayload.fromJsonString(
      utf8.decode(plainBytes, allowMalformed: true),
    );

    final restoredHash = await computePayloadHash(restoredPayload);
    final historyEncrypted = SyncCrypto.isEncryptedEnvelope(snapObj.bytes);

    const maxAttempts = 3;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      final remoteManifestObj = await transport.getFile(manifestPath);
      final currentManifest = remoteManifestObj != null
          ? CloudSyncManifest.fromJsonString(
              utf8.decode(remoteManifestObj.bytes, allowMalformed: true),
            )
          : null;
      final currentRev =
          currentManifest?.revision ?? config.lastSyncedRevision;
      final remoteMediaSet =
          currentManifest?.mediaFiles.toSet() ?? const <String>{};

      final downloaded = config.syncImages
          ? await _downloadMissingImages(
              transport: transport,
              imagePaths: _collectReferencedImages(restoredPayload),
              remoteMediaFiles: remoteMediaSet,
              encrypted: historyEncrypted,
              passphrase: e2eePassphrase,
            )
          : 0;

      try {
        final outcome = await _pushPayload(
          transport: transport,
          config: config,
          payload: restoredPayload,
          payloadHash: restoredHash,
          nextRevision: currentRev + 1,
          existingMediaFiles: remoteMediaSet,
          ifMatchManifestEtag: remoteManifestObj?.eTag,
          e2eePassphrase: e2eePassphrase,
          action: CloudSyncAction.restoredHistory,
          dataChangedLocally: true,
          downloadedImages: downloaded,
        );
        // Only overwrite the local database after the cloud push succeeds so a
        // network failure or conflict never leaves local/cloud state diverged.
        await _store.applySyncSnapshot(restoredPayload);
        return outcome;
      } on CloudSyncTransportException catch (e) {
        if (e.isConflict && attempt < maxAttempts - 1) {
          continue;
        }
        rethrow;
      }
    }

    throw const CloudSyncTransportException('恢复历史快照时云端并发冲突次数过多，请稍后重试');
  }

  Future<void> _pruneHistory(
    CloudSyncTransport transport, {
    required String keepPath,
  }) async {
    final entries = await listHistory(transport);
    if (entries.length <= maxHistorySnapshots) return;
    for (final stale in entries.skip(maxHistorySnapshots)) {
      if (stale.relativePath == keepPath) continue;
      try {
        await transport.deleteFile(stale.relativePath);
      } catch (_) {}
    }
  }

  Future<int> _downloadMissingImages({
    required CloudSyncTransport transport,
    required Set<String> imagePaths,
    required Set<String> remoteMediaFiles,
    required bool encrypted,
    String? passphrase,
  }) async {
    if (imagePaths.isEmpty) return 0;
    final rootDir = await _imageStore.ensureRootDir();
    var downloaded = 0;

    for (final relPath in imagePaths) {
      final localFile = _imageStore.resolveFileSync(relPath);
      if (localFile == null) continue;
      if (await localFile.exists()) continue;

      final encryptedRemote = _remoteMediaPath(relPath, encrypted: true);
      final plainRemote = _remoteMediaPath(relPath, encrypted: false);
      final candidatePaths = <String>[
        if (encrypted) encryptedRemote else plainRemote,
        if (encrypted) plainRemote else encryptedRemote,
      ];

      RemoteObject? remoteObj;
      for (final candidate in candidatePaths) {
        // When manifest lists media files explicitly, prefer listed paths first.
        if (remoteMediaFiles.isNotEmpty &&
            !remoteMediaFiles.contains(candidate) &&
            candidatePaths.any(remoteMediaFiles.contains)) {
          continue;
        }
        try {
          remoteObj = await transport.getFile(candidate);
          if (remoteObj != null) break;
        } catch (_) {}
      }
      if (remoteObj == null) continue;

      try {
        final rawBytes = SyncCrypto.isEncryptedEnvelope(remoteObj.bytes)
            ? await SyncCrypto.decryptBytes(
                encryptedBytes: remoteObj.bytes,
                passphrase: passphrase ?? '',
              )
            : remoteObj.bytes;
        if (rawBytes.isEmpty) continue;

        final targetPath = p.normalize(p.join(rootDir.path, relPath));
        if (!p.isWithin(p.normalize(rootDir.path), targetPath)) continue;
        final targetFile = File(targetPath);
        await targetFile.parent.create(recursive: true);
        await targetFile.writeAsBytes(rawBytes, flush: true);
        downloaded++;
      } catch (_) {
        // Skip broken individual media files rather than failing whole sync.
      }
    }

    return downloaded;
  }

  static String _remoteMediaPath(String localRelPath, {required bool encrypted}) {
    final clean = localRelPath.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
    return encrypted ? '$mediaRootPrefix/$clean.dfenc' : '$mediaRootPrefix/$clean';
  }

  static Set<String> _collectReferencedImages(CloudSyncSnapshotPayload payload) {
    final result = <String>{};
    for (final msg in payload.messages) {
      for (final rawPath in msg.imagePaths) {
        final trimmed = rawPath.replaceAll('\\', '/').trim();
        if (trimmed.startsWith('${ChatImageStore.folderName}/') &&
            !trimmed.contains('..')) {
          result.add(trimmed);
        }
      }
    }
    for (final persona in payload.personas) {
      final rawAvatar = (persona.avatarImagePath ?? '').replaceAll('\\', '/').trim();
      if (rawAvatar.startsWith('${ChatImageStore.avatarFolderName}/') &&
          !rawAvatar.contains('..')) {
        result.add(rawAvatar);
      }
    }
    return result;
  }

  /// Detects a freshly installed device that only has auto-seeded default
  /// personas/greetings and no user-authored messages, memories, or custom
  /// personas yet.
  static bool _looksLikeFreshSeededDevice(CloudSyncSnapshotPayload local) {
    if (local.personas.any((p) => p.roster.revision > 0) ||
        local.memories.isNotEmpty || local.contextSummaries.isNotEmpty) {
      return false;
    }
    if (local.tombstones.isNotEmpty) {
      return false;
    }
    final hasAnyUserMessage =
        local.messages.any((m) => m.role == MessageRole.user);
    if (hasAnyUserMessage) return false;
    // Never treat a device with user-created custom personas as a blank seed.
    const defaultSeedIds = {
      LocalStore.defaultDaFeiYuId,
      LocalStore.legacyDefaultLinId,
      'persona-su',
    };
    if (local.personas.any((p) => !defaultSeedIds.contains(p.id))) {
      return false;
    }
    return local.messages.length <= local.personas.length + 1;
  }

  /// Computes a canonical content hash of [payload] independent of `exportedAt`
  /// and `deviceId`, used to detect real content changes cleanly.
  static Future<String> computePayloadHash(
    CloudSyncSnapshotPayload payload,
  ) async {
    final personas = [...payload.personas]..sort((a, b) => a.id.compareTo(b.id));
    final messages = [...payload.messages]..sort((a, b) => a.id.compareTo(b.id));
    final memories = [...payload.memories]..sort((a, b) => a.id.compareTo(b.id));
    final summaries = [...payload.contextSummaries]
      ..sort((a, b) => a.id.compareTo(b.id));
    final tombstones = [...payload.tombstones]
      ..sort((a, b) => a.compositeKey.compareTo(b.compositeKey));

    final canonical = jsonEncode({
      'personas': personas.map((e) => e.toJson()).toList(),
      'messages': messages.map((e) => e.toJson()).toList(),
      'memories': memories.map((e) => e.toJson()).toList(),
      'contextSummaries': summaries.map((e) => e.toJson()).toList(),
      'tombstones': tombstones.map((e) => e.toJson()).toList(),
    });
    return SyncCrypto.sha256Hex(utf8.encode(canonical));
  }

  /// Deterministic, tombstone-aware merge between [local] and [remote].
  static CloudSyncSnapshotPayload mergeSnapshots({
    required CloudSyncSnapshotPayload local,
    required CloudSyncSnapshotPayload remote,
    required String deviceId,
    required DateTime now,
    Duration tombstoneRetention = defaultTombstoneRetention,
  }) {
    final cutoff = now.subtract(tombstoneRetention);

    // 1. Merge tombstones (keep newest deletion timestamp per entity).
    final tombstoneMap = <String, SyncTombstone>{};
    for (final t in [...remote.tombstones, ...local.tombstones]) {
      if (!SyncEntityType.all.contains(t.entityType) || t.entityId.isEmpty) {
        continue;
      }
      if (t.deletedAt.isBefore(cutoff)) continue;
      final existing = tombstoneMap[t.compositeKey];
      if (existing == null || t.deletedAt.isAfter(existing.deletedAt)) {
        tombstoneMap[t.compositeKey] = t;
      }
    }

    bool isDeleted(String type, String id, DateTime entityUpdatedAt) {
      final t = tombstoneMap['$type::$id'];
      if (t == null) return false;
      return !t.deletedAt.isBefore(entityUpdatedAt);
    }

    // 2. Merge personas (LWW by updatedAt, tombstone wins when >= updatedAt).
    final localPersonaById = {for (final p in local.personas) p.id: p};
    final remotePersonaById = {for (final p in remote.personas) p.id: p};
    final allPersonaIds = <String>{
      ...localPersonaById.keys,
      ...remotePersonaById.keys,
    };

    final mergedPersonas = <Persona>[];
    final winningSideByPersona = <String, bool>{}; // true = local won

    for (final id in allPersonaIds) {
      final lp = localPersonaById[id];
      final rp = remotePersonaById[id];
      Persona winner;
      bool localWon;

      if (lp != null && rp != null) {
        if (rp.updatedAt.isAfter(lp.updatedAt)) {
          winner = rp;
          localWon = false;
          // Preserve local non-asset custom avatar path if remote has none.
          if ((winner.avatarImagePath == null ||
                  winner.avatarImagePath!.isEmpty) &&
              lp.avatarImagePath != null &&
              lp.avatarImagePath!.isNotEmpty &&
              !lp.avatarImagePath!.startsWith('assets/')) {
            winner = winner.copyWith(avatarImagePath: lp.avatarImagePath);
          }
        } else {
          winner = lp;
          localWon = true;
        }
      } else if (lp != null) {
        winner = lp;
        localWon = true;
      } else {
        winner = rp!;
        localWon = false;
      }

      // Filing changes have their own clock; chat edits on a legacy client
      // must not silently unarchive or unmute a friend.
      for (final other in [lp, rp].nonNulls) {
        if (other.roster.revision > winner.roster.revision) {
          winner = winner.copyWith(roster: other.roster);
        }
      }
      final barriers = [lp?.modelContextBarrier, rp?.modelContextBarrier].nonNulls.toList()
        ..sort((a, b) => b.compareTo(a));
      if (barriers.isNotEmpty) winner = winner.copyWith(modelContextBarrier: barriers.first);
      if (isDeleted(SyncEntityType.persona, id, winner.updatedAt)) {
        continue;
      }
      mergedPersonas.add(winner);
      winningSideByPersona[id] = localWon;
    }

    mergedPersonas.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final alivePersonaIds = mergedPersonas.map((p) => p.id).toSet();

    // 3. Merge messages (union by ID, LWW by effectiveUpdatedAt, tombstone wins).
    final messageMap = <String, ChatMessage>{};
    for (final msg in remote.messages) {
      if (!alivePersonaIds.contains(msg.personaId)) continue;
      if (isDeleted(SyncEntityType.message, msg.id, msg.effectiveUpdatedAt)) {
        continue;
      }
      messageMap[msg.id] = msg;
    }
    for (final msg in local.messages) {
      if (!alivePersonaIds.contains(msg.personaId)) continue;
      if (isDeleted(SyncEntityType.message, msg.id, msg.effectiveUpdatedAt)) {
        continue;
      }
      final existing = messageMap[msg.id];
      if (existing == null) {
        messageMap[msg.id] = msg;
      } else if (msg.effectiveUpdatedAt.isBefore(existing.effectiveUpdatedAt)) {
        messageMap[msg.id] = ChatMessage.mergeVersions(existing, msg);
      } else {
        messageMap[msg.id] = ChatMessage.mergeVersions(msg, existing);
      }
    }
    final mergedMessages = messageMap.values.toList()
      ..sort((a, b) {
        final cmp = a.createdAt.compareTo(b.createdAt);
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });

    // 4. Merge memories (union by ID, LWW by effectiveUpdatedAt, tombstone wins).
    final memoryMap = <String, MemoryItem>{};
    for (final mem in remote.memories) {
      if (!alivePersonaIds.contains(mem.personaId)) continue;
      if (isDeleted(SyncEntityType.memory, mem.id, mem.effectiveUpdatedAt)) {
        continue;
      }
      memoryMap[mem.id] = mem;
    }
    for (final mem in local.memories) {
      if (!alivePersonaIds.contains(mem.personaId)) continue;
      if (isDeleted(SyncEntityType.memory, mem.id, mem.effectiveUpdatedAt)) {
        continue;
      }
      final existing = memoryMap[mem.id];
      if (existing == null) {
        memoryMap[mem.id] = mem;
      } else if (mem.effectiveUpdatedAt.isBefore(existing.effectiveUpdatedAt)) {
        memoryMap[mem.id] = MemoryItem.mergeVersions(existing, mem);
      } else {
        memoryMap[mem.id] = MemoryItem.mergeVersions(mem, existing);
      }
    }
    // Concurrent confirmations against the same previous fact must not make
    // both replacements live. Prefer the latest confirmation (stable ID tie
    // break), and queue the other fact for review against that live successor.
    final replacements = <(String, String), List<MemoryItem>>{};
    for (final memory in memoryMap.values) {
      final original = memory.resolvedFromId;
      if (original != null && memory.isUsableAt(now)) {
        (replacements[(memory.personaId, original)] ??= []).add(memory);
      }
    }
    for (final group in replacements.values.where((g) => g.length > 1)) {
      group.sort((a, b) {
        final time = b.effectiveUpdatedAt.compareTo(a.effectiveUpdatedAt);
        return time != 0 ? time : a.id.compareTo(b.id);
      });
      final latest = group.first;
      for (final older in group.skip(1)) {
        memoryMap[older.id] = older.copyWith(
          conflictWithId: latest.id,
          updatedAt: latest.effectiveUpdatedAt.add(const Duration(milliseconds: 1)),
        );
      }
    }
    final mergedMemories = memoryMap.values.toList()
      ..sort((a, b) {
        final cmp = b.createdAt.compareTo(a.createdAt);
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });

    // 5. Merge context summaries per persona so rolling compression chains stay
    //    internally consistent instead of overlapping two independent compressions.
    final localSummariesByPersona = <String, List<ContextSummaryChunk>>{};
    for (final c in local.contextSummaries) {
      if (!alivePersonaIds.contains(c.personaId)) continue;
      if (isDeleted(SyncEntityType.contextSummary, c.id, c.effectiveUpdatedAt)) {
        continue;
      }
      (localSummariesByPersona[c.personaId] ??= []).add(c);
    }
    final remoteSummariesByPersona = <String, List<ContextSummaryChunk>>{};
    for (final c in remote.contextSummaries) {
      if (!alivePersonaIds.contains(c.personaId)) continue;
      if (isDeleted(SyncEntityType.contextSummary, c.id, c.effectiveUpdatedAt)) {
        continue;
      }
      (remoteSummariesByPersona[c.personaId] ??= []).add(c);
    }

    final mergedSummaries = <ContextSummaryChunk>[];
    for (final personaId in alivePersonaIds) {
      final ls = localSummariesByPersona[personaId] ?? const [];
      final rs = remoteSummariesByPersona[personaId] ?? const [];
      if (ls.isEmpty) {
        mergedSummaries.addAll(rs);
      } else if (rs.isEmpty) {
        mergedSummaries.addAll(ls);
      } else {
        final localLatest = ls
            .map((e) => e.toCreatedAt)
            .reduce((a, b) => a.isAfter(b) ? a : b);
        final remoteLatest = rs
            .map((e) => e.toCreatedAt)
            .reduce((a, b) => a.isAfter(b) ? a : b);
        if (remoteLatest.isAfter(localLatest)) {
          mergedSummaries.addAll(rs);
        } else if (localLatest.isAfter(remoteLatest)) {
          mergedSummaries.addAll(ls);
        } else {
          final localWon = winningSideByPersona[personaId] ?? true;
          mergedSummaries.addAll(localWon ? ls : rs);
        }
      }
    }
    mergedSummaries.sort((a, b) {
      final cmp = a.toCreatedAt.compareTo(b.toCreatedAt);
      return cmp != 0 ? cmp : a.id.compareTo(b.id);
    });

    final mergedTombstones = tombstoneMap.values.toList()
      ..sort((a, b) => b.deletedAt.compareTo(a.deletedAt));

    return CloudSyncSnapshotPayload(
      exportedAt: now,
      deviceId: deviceId,
      personas: mergedPersonas,
      messages: mergedMessages,
      memories: mergedMemories,
      contextSummaries: mergedSummaries,
      tombstones: mergedTombstones,
    );
  }
}
