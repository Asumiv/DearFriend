import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../data/models/chat_message.dart';
import '../../data/models/cloud_sync_models.dart';
import '../../data/models/context_summary_chunk.dart';
import '../../data/models/memory_item.dart';
import '../../data/models/persona.dart';
import '../../data/models/qq_legacy_attribution.dart';
import '../../data/repositories/local_store.dart';
import '../chat_image_store.dart';
import 'cloud_sync_transport.dart';
import 'sync_crypto.dart';

part 'sync_review.dart';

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
  static const _blobDir = 'snapshots/snap_blobs';
  static final _snapshotPath = RegExp(r'^snapshots/(?:snap_blobs/)?[A-Za-z0-9_.-]+\.(dfenc|json\.gz)$');
  static final _checkpointDigest = RegExp(r'_([0-9a-f]{64})\.(?:dfenc|json\.gz)$', caseSensitive: false);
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

  static Future<T> _atRequestPhase<T>(
    SyncRequestPhase phase, Future<T> Function() request,
  ) async {
    try {
      return await request();
    } on CloudSyncTransportException catch (error, stack) {
      if (error.statusCode == 400 && !error.isAuthError &&
          !error.isConflict && !error.isNotFound && error is! _RequestRejectedAtPhase) {
        Error.throwWithStackTrace(_RequestRejectedAtPhase(phase, error), stack);
      }
      rethrow;
    }
  }

  static Future<RemoteObject?> _readManifest(CloudSyncTransport transport) =>
      _atRequestPhase(SyncRequestPhase.readManifest, () => transport.getFile(manifestPath));

  static Future<RemoteObject?> _readSnapshot(CloudSyncTransport transport, String path) =>
      _atRequestPhase(SyncRequestPhase.readSnapshot, () => transport.getFile(path));

  static CloudSyncManifest? _decodeManifest(RemoteObject? object) {
    if (object == null) return null;
    try {
      final manifest = CloudSyncManifest.fromJsonString(utf8.decode(object.bytes));
      if (manifest.revision < 1 || !_snapshotPath.hasMatch(manifest.snapshotPath)) {
        throw const FormatException('Invalid cloud manifest');
      }
      return manifest;
    } on FormatException {
      throw const SyncReviewException(SyncIssue.snapshot);
    } on TypeError {
      throw const SyncReviewException(SyncIssue.snapshot);
    }
  }

  static Future<CloudSyncSnapshotPayload> _decodeSnapshot(
    RemoteObject object, String? passphrase,
  ) async {
    final bytes = await SyncCrypto.decodePayload(
      wireBytes: object.bytes, passphrase: passphrase,
    );
    try {
      return CloudSyncSnapshotPayload.fromJsonString(utf8.decode(bytes));
    } on TypeError {
      throw const FormatException('Invalid cloud snapshot');
    }
  }

  static Set<String> _guardedPersonas(CloudSyncSnapshotPayload payload) => {
    for (final persona in payload.personas)
      if (persona.qqLegacyGuarded) persona.id,
  };

  static CloudSyncSnapshotPayload _protectLegacySnapshot(
    CloudSyncSnapshotPayload payload, Set<String> previouslyGuarded,
  ) {
    if (payload.isProtectedQqFormat) return payload;
    final guarded = protectLegacyQqAttribution(
      personas: payload.personas,
      messages: payload.messages,
      memories: payload.memories,
      summaries: payload.contextSummaries,
      previouslyGuarded: previouslyGuarded,
    );
    if (identical(guarded.personas, payload.personas) &&
        identical(guarded.memories, payload.memories)) {
      return payload;
    }
    return payload.copyWith(personas: guarded.personas, memories: guarded.memories);
  }

  static Future<List<RemoteFileEntry>> _listHistoryFolder(
    CloudSyncTransport transport, String path,
  ) =>
      _atRequestPhase(SyncRequestPhase.listHistory, () => transport.listDirectory(path));

  /// GET-only comparison. No pruning, media download, settings write, log,
  /// connection probe or database replacement occurs while preparing this plan.
  Future<SyncReview> preview({
    required CloudSyncTransport transport, required CloudSyncConfig config,
    String? e2eePassphrase, int Function()? readLocalMutationEpoch,
  }) async {
    final epoch = readLocalMutationEpoch?.call(), now = clock();
    if (config.e2eeEnabled && (e2eePassphrase?.trim().isEmpty ?? true)) throw const SyncReviewException(SyncIssue.passphrase);
    final local = await store.exportSyncSnapshot(deviceId:config.deviceId, now:now);
    final lh = await computePayloadHash(local);
    final obj = await _readManifest(transport);
    final manifestHash = obj == null ? null : await SyncCrypto.sha256Hex(obj.bytes);
    final manifest = _decodeManifest(obj);
    final empty = CloudSyncSnapshotPayload(deviceId:'',exportedAt:now,personas:const [],messages:const [],memories:const []);
    var remote = empty;
    final previouslyGuarded = _guardedPersonas(local);
    String? rh, wireHash, legacyRemoteHash;
    if (manifest != null) {
      final snap = await _readSnapshot(transport, manifest.snapshotPath);
      if (snap == null) throw const SyncReviewException(SyncIssue.snapshot);
      wireHash = await SyncCrypto.sha256Hex(snap.bytes);
      if (manifest.snapshotSha256.isNotEmpty && wireHash != manifest.snapshotSha256.toLowerCase()) {
        throw const SyncReviewException(SyncIssue.snapshot, 'SHA-256 mismatch');
      }
      try {
        remote = await _decodeSnapshot(snap, e2eePassphrase);
      } on FormatException {
        throw const SyncReviewException(SyncIssue.snapshot);
      }
      if (manifest.requiresScopedClient != remote.isProtectedQqFormat) {
        throw const SyncReviewException(SyncIssue.snapshot);
      }
      final screened = _protectLegacySnapshot(remote, previouslyGuarded);
      if (!identical(remote, screened)) legacyRemoteHash = await computePayloadHash(remote);
      remote = screened;
      rh = await computePayloadHash(remote);
    }
    // Use only a verified common ancestor. Revision alone isn't an identity:
    // another account, an old client or a rollback may reuse the same number.
    CloudSyncSnapshotPayload? base;
    final known = config.lastSnapshotHash;
    if (known != null && known == lh) { base = local; }
    else if (known != null && (known == rh || known == legacyRemoteHash)) { base = remote; }
    else if (known != null && manifest != null && config.lastSyncedRevision > 0) {
      for (final entry in await _listHistoryAt(transport, manifest)) {
        if (_extractRevisionFromName(entry.name) != config.lastSyncedRevision ||
            !_snapshotPath.hasMatch(entry.relativePath)) { continue; }
        final blob = await _readSnapshot(transport, entry.relativePath);
        if (blob == null) continue;
        try {
          final candidate = await _decodeSnapshot(blob, e2eePassphrase);
          final screened = _protectLegacySnapshot(candidate, previouslyGuarded);
          if (await computePayloadHash(screened) == known ||
              !identical(candidate, screened) && await computePayloadHash(candidate) == known) {
            base = screened;
            break;
          }
        } on SyncCryptoException { continue; } on FormatException { continue; }
      }
    }
    if (epoch != readLocalMutationEpoch?.call()) throw const SyncReviewException(SyncIssue.stale);
    final fresh = manifest != null && config.lastSyncedRevision == 0 && remote.personas.isNotEmpty && store.isUnmodifiedSeed(local);
    return SyncReview._build(local,remote,base,manifest,obj?.eTag,manifestHash,wireHash,lh,rh,config,epoch,fresh);
  }

  /// Apply only the two inputs actually reviewed. Never retry user choices on
  /// different records; final SQLite verification runs inside the write transaction.
  Future<CloudSyncOutcome> applyReview({
    required SyncReview plan, required Map<(String,String),SyncSide> choices,
    required CloudSyncTransport transport, required CloudSyncConfig config, String? e2eePassphrase,
    int Function()? readLocalMutationEpoch, bool Function()? stillCurrent, bool forcePush = false,
  }) async {
    void guard() {
      if (SyncReview._destination(config) != plan._identity || plan._epoch != readLocalMutationEpoch?.call() || stillCurrent?.call() == false) {
        throw const SyncReviewException(SyncIssue.stale);
      }
    }
    guard();
    final now = clock(), manifest = plan._manifest, media = manifest?.mediaFiles.toSet() ?? {};
    final resolved = plan._resolve(choices,now);
    final hash = await computePayloadHash(resolved);
    final changed = plan._localHash != hash;
    final newMode = manifest != null && config.e2eeEnabled != manifest.encrypted;
    Future<void> validateRemote() async {
      final head = await _readManifest(transport);
      final digest = head == null ? null : await SyncCrypto.sha256Hex(head.bytes);
      if (head?.eTag != plan._etag || digest != plan._manifestHash) throw const SyncReviewException(SyncIssue.stale);
    }
    await validateRemote();
    if (manifest != null) {
      final blob = await _readSnapshot(transport, manifest.snapshotPath);
      if (blob == null || await SyncCrypto.sha256Hex(blob.bytes) != plan._wireHash) throw const SyncReviewException(SyncIssue.stale);
    }
    Future<void> validateLocal(CloudSyncSnapshotPayload current) async {
      if (await computePayloadHash(current) != plan._localHash) throw const SyncReviewException(SyncIssue.stale);
      guard();
    }
    await validateLocal(await store.exportSyncSnapshot(deviceId:config.deviceId));
    // A prerelease v1 snapshot can already contain scoped rows. Upgrade the
    // wire even when the selected records have exactly the same semantics.
    final upgrade = manifest != null && !manifest.requiresScopedClient &&
        resolved.isProtectedQqFormat;
    final push = manifest == null || plan._remoteHash != hash || upgrade || newMode || forcePush;
    if (push && manifest != null && (plan._etag == null || plan._etag.isEmpty || plan._etag.startsWith('W/'))) {
      throw const SyncReviewException(SyncIssue.version);
    }
    int downloaded = 0;
    Future<int> download() => _downloadMissingImages(transport:transport,imagePaths:_collectReferencedImages(resolved),
      remoteMediaFiles:media,encrypted:manifest?.encrypted ?? false,passphrase:e2eePassphrase);
    if (newMode && config.syncImages) downloaded = await download();
    final CloudSyncOutcome result;
    if (push) {
      result = await _pushPayload(transport:transport, config:config,payload:resolved,payloadHash:hash,
        nextRevision:(manifest?.revision ?? 0)+1,existingMediaFiles:newMode ? {} : media,ifMatchManifestEtag:plan._etag,
        previousManifest:manifest,createOnly:manifest == null,beforeCommit:() async {
          await validateLocal(await store.exportSyncSnapshot(deviceId:config.deviceId)); guard();
        },e2eePassphrase:e2eePassphrase,action:changed ? CloudSyncAction.merged : CloudSyncAction.pushed,
        dataChangedLocally:changed,downloadedImages:downloaded);
    } else {
      result = CloudSyncOutcome(action:changed ? CloudSyncAction.pulled : CloudSyncAction.upToDate,revision:manifest.revision,
        syncedAt:now,remoteEtag:plan._etag,snapshotHash:hash,personasCount:resolved.personas.length,
        messagesCount:resolved.messages.length,memoriesCount:resolved.memories.length,dataChangedLocally:changed);
    }
    try {
      guard();
      if (changed) {
        if (!push) await validateRemote();
        await store.applySyncSnapshot(resolved, verifyBeforeApply:validateLocal);
      }
    } catch (_) {
      if (push) throw SyncPublishedException(result);
      rethrow;
    }
    if (config.syncImages && !newMode && manifest != null) downloaded += await download();
    return CloudSyncOutcome(action:result.action, revision:result.revision,syncedAt:result.syncedAt,remoteEtag:result.remoteEtag,
      snapshotHash:hash, personasCount:result.personasCount,messagesCount:result.messagesCount,memoriesCount:result.memoriesCount,
      dataChangedLocally:changed,uploadedImages:result.uploadedImages,downloadedImages:downloaded);
  }

  /// Automatic callers retry transport races, but never settle a content conflict.
  Future<CloudSyncOutcome> sync({
    required CloudSyncTransport transport, required CloudSyncConfig config,
    String? e2eePassphrase, bool forcePush = false, int Function()? readLocalMutationEpoch, bool Function()? stillCurrent,
  }) async {
    for (var attempt = 0; ; attempt++) {
      try {
        final plan = await preview(transport:transport,config:config,e2eePassphrase:e2eePassphrase,readLocalMutationEpoch:readLocalMutationEpoch);
        if (plan.changesEncryption) throw const SyncReviewException(SyncIssue.encryptionMode);
        if (plan.conflicts != 0) throw const SyncReviewException(SyncIssue.conflicts);
        return await applyReview(plan:plan,choices:const {},transport:transport,config:config,
          e2eePassphrase:e2eePassphrase,forcePush:forcePush,readLocalMutationEpoch:readLocalMutationEpoch,stillCurrent:stillCurrent);
      } on CloudSyncTransportException catch(e) {
        if (attempt >= 2 || !(e.isConflict || e is SyncReviewException && e.issue == SyncIssue.stale) || stillCurrent?.call() == false) rethrow;
      }
    }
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
    CloudSyncManifest? previousManifest, bool createOnly = false,
    Future<void> Function()? beforeCommit,
  }) async {
    await beforeCommit?.call();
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

    // Once a destination publishes protected data, restoring or deleting its
    // records must not reopen that destination to v2.1 writers or rollbacks.
    final scoped = previousManifest?.requiresScopedClient == true ||
        payload.isProtectedQqFormat || payload.hasProtectedQqData;
    final jsonBytes = utf8.encode(payload.toJsonString(requireScopedClient: scoped));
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
    final snapshotPath = '$_blobDir/snap_${stamp}_r${nextRevision}_${const Uuid().v4()}_$wireSha256.$ext';
    // Staged blobs are invisible to both legacy directory listing and the
    // committed history index. The manifest PUT is the sole publication point.
    final previous = <String>{
      if (previousManifest != null) previousManifest.snapshotPath,
      ...?previousManifest?.committedSnapshots,
    }.where(_snapshotPath.hasMatch).toList();
    final keep = [snapshotPath,...previous];
    final retained = maxHistorySnapshots > 0 ? keep.take(maxHistorySnapshots).toList() : keep;
    await beforeCommit?.call();
    await _atRequestPhase(
      SyncRequestPhase.stageSnapshot,
      () => transport.putFile(snapshotPath, wireSnapshotBytes,
          contentType: 'application/octet-stream'),
    );

    // 2. Commit manifest.json with optimistic concurrency check (If-Match).
    final manifest = CloudSyncManifest(
      formatVersion: scoped ? CloudSyncManifest.scopedFormatVersion
          : CloudSyncManifest.legacyFormatVersion,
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
      committedSnapshots:retained,
    );

    Future<void> discardUncommitted() async {
      try { await transport.deleteFile(snapshotPath); } catch (_) {}
    }
    try { await beforeCommit?.call(); }
    catch (_) { await discardUncommitted(); rethrow; }
    final String? newEtag;
    try {
      newEtag = await _atRequestPhase(
        SyncRequestPhase.publishManifest,
        () => transport.putFile(manifestPath,Uint8List.fromList(utf8.encode(manifest.toJsonString())),
            contentType:'application/json; charset=utf-8',ifMatchETag:ifMatchManifestEtag,ifAbsent:createOnly),
      );
    } on CloudSyncTransportException catch (e) {
      // A timeout is ambiguous: the server may have committed. Only clean up
      // when the precondition was definitively rejected.
      if (e.isConflict) await discardUncommitted();
      rethrow;
    }

    // Only prune blobs falling out of THIS accepted lineage. Never enumerate
    // and delete staging/unknown objects; a different writer may still own them.
    for (final path in previous.where((p)=>!retained.contains(p) && p.startsWith('$_blobDir/'))) {
      try {
        final head = await _readManifest(transport);
        if (head == null || newEtag == null || head.eTag != newEtag) break;
        final published = _decodeManifest(head);
        if (published == null || published.snapshotPath == path ||
            published.committedSnapshots.contains(path)) {
          continue;
        }
        await transport.deleteFile(path);
      } catch (_) { break; }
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
    final head = await _readManifest(transport);
    return _listHistoryAt(transport, _decodeManifest(head));
  }

  Future<List<CloudHistoryEntry>> _listHistoryAt(
    CloudSyncTransport transport, CloudSyncManifest? current,
  ) async {
    final accepted = <String>{...?current?.committedSnapshots,if(current!=null) current.snapshotPath};
    final items = [
      // Pre-index clients stored published checkpoints in this directory.
      ...(await _listHistoryFolder(transport, snapshotsDirPath)).where((v)=>!v.isDirectory && _snapshotPath.hasMatch(v.relativePath) && !v.relativePath.startsWith('$_blobDir/')),
      if (accepted.any((p)=>p.startsWith('$_blobDir/')))
        ...(await _listHistoryFolder(transport, _blobDir)).where((v)=>accepted.contains(v.relativePath)),
    ];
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
    final local = await store.exportSyncSnapshot(deviceId: config.deviceId);
    final localHash = await computePayloadHash(local);
    // Tie history membership and the conditional PUT to one observed head.
    // Re-reading the head later would adopt an unseen writer's newer ETag
    // and turn the rollback into an overwrite of that writer's edits.
    final remoteManifestObj = await _readManifest(transport);
    final currentManifest = _decodeManifest(remoteManifestObj);
    if (!(await _listHistoryAt(transport, currentManifest)).any(
        (v) => v.relativePath == historyRelativePath)) {
      throw const SyncReviewException(SyncIssue.stale);
    }
    final etag = remoteManifestObj?.eTag;
    if (remoteManifestObj != null && (etag == null || etag.isEmpty || etag.startsWith('W/'))) {
      throw const SyncReviewException(SyncIssue.version);
    }
    Future<void> validate(CloudSyncSnapshotPayload local) async {
      if (await computePayloadHash(local) != localHash) throw const SyncReviewException(SyncIssue.stale);
    }
    final snapObj = await _readSnapshot(transport, historyRelativePath);
    if (snapObj == null) {
      throw const CloudSyncTransportException('所选云端历史快照不存在或已被清理');
    }

    final filenameDigest = _checkpointDigest.firstMatch(historyRelativePath)?[1]?.toLowerCase();
    final manifestDigest = currentManifest?.snapshotPath == historyRelativePath
        ? currentManifest!.snapshotSha256.toLowerCase() : '';
    if (filenameDigest != null || manifestDigest.isNotEmpty) {
      final actual = await SyncCrypto.sha256Hex(snapObj.bytes);
      if (filenameDigest != null && actual != filenameDigest ||
          manifestDigest.isNotEmpty && actual != manifestDigest) {
        throw const SyncReviewException(SyncIssue.snapshot, 'SHA-256 mismatch');
      }
    }
    CloudSyncSnapshotPayload restoredPayload;
    try {
      restoredPayload = await _decodeSnapshot(snapObj, e2eePassphrase);
    } on FormatException {
      throw const SyncReviewException(SyncIssue.snapshot);
    }
    if (currentManifest?.snapshotPath == historyRelativePath &&
        currentManifest!.requiresScopedClient != restoredPayload.isProtectedQqFormat) {
      throw const SyncReviewException(SyncIssue.snapshot);
    }
    // History restore does not build a review. Apply the same identity and
    // parent checks before publishing to avoid committing an unreadable head.
    final records = SyncReview._index(restoredPayload);
    for (final value in records.values) {
      final parent = value._parent;
      if (parent != null &&
          records[(SyncEntityType.persona, parent)]?.state != SyncValueState.present) {
        throw const SyncReviewException(SyncIssue.dependencies);
      }
    }
    restoredPayload = _protectLegacySnapshot(restoredPayload, _guardedPersonas(local));
    if (currentManifest?.requiresScopedClient == true || restoredPayload.hasProtectedQqData) {
      restoredPayload = restoredPayload.copyWith(schemaVersion: CloudSyncSnapshotPayload.scopedSchemaVersion);
    }
    final restoredHash = await computePayloadHash(restoredPayload);
    final historyEncrypted = SyncCrypto.isEncryptedEnvelope(snapObj.bytes);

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

        final outcome = await _pushPayload(
          transport: transport,
          config: config,
          previousManifest:currentManifest,createOnly:currentManifest==null,
          beforeCommit:() async => validate(await store.exportSyncSnapshot(deviceId:config.deviceId)),
          payload: restoredPayload,
          payloadHash: restoredHash,
          nextRevision: currentRev + 1,
          existingMediaFiles: remoteMediaSet,
          ifMatchManifestEtag: etag,
          e2eePassphrase: e2eePassphrase,
          action: CloudSyncAction.restoredHistory,
          dataChangedLocally: true,
          downloadedImages: downloaded,
        );
        // Only overwrite the local database after the cloud push succeeds so a
        // network failure or conflict never leaves local/cloud state diverged.
        try {
          await _store.applySyncSnapshot(restoredPayload,verifyBeforeApply:validate);
        } catch (_) { throw SyncPublishedException(outcome); }
        return outcome;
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
      'personas': personas.map(CloudSyncSnapshotPayload.personaWire).toList(),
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
      if (lp?.qqLegacyGuarded == true || rp?.qqLegacyGuarded == true) {
        winner = winner.copyWith(qqLegacyGuarded: true);
      }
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
      schemaVersion: local.isProtectedQqFormat || remote.isProtectedQqFormat ||
              local.hasProtectedQqData || remote.hasProtectedQqData
          ? CloudSyncSnapshotPayload.scopedSchemaVersion
          : CloudSyncSnapshotPayload.legacySchemaVersion,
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
