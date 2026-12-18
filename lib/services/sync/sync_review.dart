part of 'cloud_sync_engine.dart';

enum SyncSide { local, cloud }

enum SyncValueState { missing, deleted, present }

enum SyncIssue {
  summaryChain,
  published,
  encryptionMode,
  conflicts,
  stale,
  busy,
  dependencies,
  authentication,
  passphrase,
  snapshot,
  version,
  network,
  requestRejected,
  storage,
  quota,
  unknown,
}

enum SyncRequestPhase { readManifest, readSnapshot, listHistory, stageSnapshot, publishManifest }

/// Keeps an HTTP 400's fixed engine phase without retaining its response or
/// filename. Other exceptions flow through unchanged, including conflicts.
class _RequestRejectedAtPhase extends CloudSyncTransportException {
  _RequestRejectedAtPhase(this.phase, CloudSyncTransportException source)
      : super('Cloud request rejected', statusCode: 400,
          step: source.step, graphError: source.graphError);

  final SyncRequestPhase phase;
}

// Diagnostics are codes rather than exception strings: HTTP bodies, URLs,
// database values and credentials can never enter the timeline or toast.
class SyncReviewException extends CloudSyncTransportException {
  const SyncReviewException(this.issue, [String message = 'Cloud sync needs attention'])
    : super(message);
  final SyncIssue issue;
}

class SyncPublishedException extends SyncReviewException {
  const SyncPublishedException(this.outcome) : super(SyncIssue.published);
  final CloudSyncOutcome outcome;
}

class SyncDiagnostic {
  const SyncDiagnostic(this.issue, [this.status, this.phase, this.step, this.graphError]);
  final SyncIssue issue;
  final int? status;
  final SyncRequestPhase? phase;
  final CloudSyncRequestStep? step;
  final SafeGraphError? graphError;
  static SyncDiagnostic from(Object e) {
    if (e is SyncReviewException) return SyncDiagnostic(e.issue);
    if (e is SyncCryptoException) {
      return SyncDiagnostic(e.isWrongPassphrase ? SyncIssue.passphrase : SyncIssue.snapshot);
    }
    if (e is FormatException || e is TypeError) return const SyncDiagnostic(SyncIssue.snapshot);
    if (e is CloudSyncTransportException) {
      final status = e.statusCode;
      return SyncDiagnostic(
        e.isConflict
            ? SyncIssue.stale
            : e.isAuthError
            ? SyncIssue.authentication
            : status == 507 || status == 413
            ? SyncIssue.quota
            : status == 404
            ? SyncIssue.snapshot
            : status == 400
            ? SyncIssue.requestRejected
            : SyncIssue.network,
        status,
        e is _RequestRejectedAtPhase ? e.phase : null,
        status == 400 ? e.step : null,
        status == 400 ? e.graphError : null,
      );
    }
    if (e is FileSystemException) return const SyncDiagnostic(SyncIssue.storage);
    return const SyncDiagnostic(SyncIssue.unknown);
  }
}

class SyncLogEntry {
  const SyncLogEntry(this.at, this.backend, this.operation, this.revision, this.diagnostic);
  final DateTime at;
  final CloudSyncBackend backend;
  final String operation; // allowlisted outcome names, auto/manual/restore
  final int revision;
  final SyncDiagnostic? diagnostic;
  String encode() => jsonEncode([
    at.millisecondsSinceEpoch,
    backend.name,
    operation,
    revision,
    diagnostic?.issue.name,
    diagnostic?.status,
    diagnostic?.phase?.name,
    diagnostic?.step?.name,
    diagnostic?.graphError?.name,
  ]);
  static SyncLogEntry? decode(String raw) {
    try {
      final row = jsonDecode(raw) as List;
      final op = row[2] as String;
      if (!{'auto', 'manual', 'restore', ...CloudSyncAction.values.map((v) => v.name)}.contains(op)) {
        return null;
      }
      T? safeEnum<T extends Enum>(List<T> values, int index) {
        if (row.length <= index || row[index] is! String) return null;
        return values.where((value) => value.name == row[index]).firstOrNull;
      }
      final status = row[5] as int?;
      final issue = row[4] == null ? null : SyncIssue.values.byName(row[4]);
      return SyncLogEntry(
        DateTime.fromMillisecondsSinceEpoch(row[0]),
        CloudSyncBackend.values.byName(row[1]),
        op,
        row[3],
        issue == null ? null : SyncDiagnostic(
          issue == SyncIssue.network && status == 400 ? SyncIssue.requestRejected : issue,
          status,
          safeEnum(SyncRequestPhase.values, 6),
          safeEnum(CloudSyncRequestStep.values, 7),
          safeEnum(SafeGraphError.values, 8),
        ),
      );
    } catch (_) {
      return null;
    }
  }
}

typedef _Key = (String, String);

class SyncReviewValue {
  SyncReviewValue._(this.state, this._record, this._wire, this.updated);
  static final absent = SyncReviewValue._(
    SyncValueState.missing,
    null,
    const {},
    DateTime.fromMillisecondsSinceEpoch(0),
  );
  final SyncValueState state;
  final Object? _record;
  final Map<String, dynamic> _wire;
  final DateTime updated;
  String get detail =>
      state == SyncValueState.present ? const JsonEncoder.withIndent('  ').convert(_wire) : '';
  String get summary => switch (_record) {
    ChatMessage m => m.content,
    Persona p => p.name,
    MemoryItem m => m.content,
    ContextSummaryChunk c => c.summary,
    _ => '',
  };
  String? get _parent => switch (_record) {
    ChatMessage m => m.personaId,
    MemoryItem m => m.personaId,
    ContextSummaryChunk c => c.personaId,
    _ => null,
  };
  bool _same(SyncReviewValue b) =>
      identical(this, b) || state == b.state && jsonEncode(_wire) == jsonEncode(b._wire);
}

class SyncDifference {
  SyncDifference._(this.key, this.local, this.cloud, this.automatic);
  final (String, String) key;
  final SyncReviewValue local, cloud;
  final SyncSide? automatic; // null requires explicit choice
  bool get conflict => automatic == null;
}

class SyncReview {
  SyncReview._(
    this._local,
    this._manifest,
    this._etag,
    this._manifestHash,
    this._wireHash,
    this._localHash,
    this._remoteHash,
    this._remoteNeedsScopedWire,
    this._identity,
    this._rows,
    this._values,
    this._epoch,
    this._overlap,
  );
  final CloudSyncSnapshotPayload _local;
  final CloudSyncManifest? _manifest;
  final String? _etag, _manifestHash, _wireHash, _remoteHash;
  final bool _remoteNeedsScopedWire;
  final String _localHash, _identity;
  final int? _epoch;
  final Set<String> _overlap;
  final List<SyncDifference> _rows;
  final Map<_Key, SyncReviewValue> _values;
  List<SyncDifference> get differences => List.unmodifiable(_rows);
  int get conflicts => _rows.where((r) => r.conflict).length;
  bool get changesEncryption => _manifest != null && _manifest.encrypted != _encrypt;
  bool get encrypting => _encrypt;
  late final bool _encrypt;
  int get revision => _manifest?.revision ?? 0;
  static String _destination(CloudSyncConfig c) => jsonEncode([
    c.backend.name,
    c.deviceId,
    c.webDavUrl,
    c.normalizedWebDavRemoteDir,
    c.webDavUsername,
    c.oneDriveAccountId,
    c.oneDriveCustomClientId,
    c.e2eeEnabled,
    c.syncImages,
    c.lastSyncedRevision,
    c.lastSnapshotHash,
  ]);

  static Map<_Key, SyncReviewValue> _index(CloudSyncSnapshotPayload p) {
    final m = <_Key, SyncReviewValue>{};
    void add(String type, String id, Object record, Map<String, dynamic> fields, DateTime updated) {
      if (id.isEmpty || m.containsKey((type, id))) throw const SyncReviewException(SyncIssue.snapshot);
      m[(type, id)] = SyncReviewValue._(SyncValueState.present, record, fields, updated);
    }

    for (final v in p.personas) {
      add(SyncEntityType.persona, v.id, v, CloudSyncSnapshotPayload.personaWire(v), v.updatedAt);
    }
    for (final v in p.messages) {
      add(SyncEntityType.message, v.id, v, v.toJson(), v.effectiveUpdatedAt);
    }
    for (final v in p.memories) {
      add(SyncEntityType.memory, v.id, v, v.toJson(), v.effectiveUpdatedAt);
    }
    for (final v in p.contextSummaries) {
      add(SyncEntityType.contextSummary, v.id, v, v.toJson(), v.effectiveUpdatedAt);
    }
    for (final t in p.tombstones) {
      final key = (t.entityType, t.entityId);
      if (m[key]?.updated.isAfter(t.deletedAt) != true) {
        m[key] = SyncReviewValue._(SyncValueState.deleted, t, t.toJson(), t.deletedAt);
      }
    }
    return m;
  }

  static SyncReview _build(
    CloudSyncSnapshotPayload local,
    CloudSyncSnapshotPayload cloud,
    CloudSyncSnapshotPayload? base,
    CloudSyncManifest? manifest,
    String? etag,
    String? manifestHash,
    String? wireHash,
    String lh,
    String? rh,
    CloudSyncConfig config,
    int? epoch,
    bool fresh,
  ) {
    final l = _index(local),
        r = _index(cloud),
        b = base == null ? const <_Key, SyncReviewValue>{} : _index(base);
    final rows = <SyncDifference>[], equal = <_Key, SyncReviewValue>{};
    final keys = {...l.keys, ...r.keys}.toList()
      ..sort((a, b) {
        final byType = a.$1.compareTo(b.$1);
        return byType == 0 ? a.$2.compareTo(b.$2) : byType;
      });
    // A parent delete racing a new/edited child must never silently cascade.
    final parentConflicts = <String>{};
    for (final key in keys) {
      final left = l[key], right = r[key];
      if (key.$1 == SyncEntityType.persona &&
          left != null &&
          right != null &&
          left.state != right.state &&
          !left._same(b[key] ?? SyncReviewValue.absent) &&
          !right._same(b[key] ?? SyncReviewValue.absent)) {
        parentConflicts.add(key.$2);
      }
      for (final (child, other) in [(left, r), (right, l)]) {
        final id = child?._parent;
        if (id != null &&
            other[(SyncEntityType.persona, id)]?.state == SyncValueState.deleted &&
            !(child!._same(b[key] ?? SyncReviewValue.absent))) {
          parentConflicts.add(id);
        }
      }
    }
    // Independent rolling-summary chains can cover the same turns with
    // different chunk IDs. They must not be unioned as independent additions.
    final overlap = <String>{};
    Map<String, List<ContextSummaryChunk>> newChunks(
      Map<_Key, SyncReviewValue> ours,
      Map<_Key, SyncReviewValue> theirs,
    ) {
      final result = <String, List<ContextSummaryChunk>>{};
      for (final e in ours.entries) {
        final chunk = e.value._record;
        if (chunk is ContextSummaryChunk && theirs[e.key]?.state != SyncValueState.present) {
          (result[chunk.personaId] ??= []).add(chunk);
        }
      }
      for (final list in result.values) {
        list.sort((a, b) => a.fromCreatedAt.compareTo(b.fromCreatedAt));
      }
      return result;
    }

    final leftNew = newChunks(l, r), rightNew = newChunks(r, l);
    for (final id in leftNew.keys) {
      final ls = leftNew[id]!, rs = rightNew[id] ?? [];
      var i = 0, j = 0;
      while (i < ls.length && j < rs.length) {
        if (ls[i].toCreatedAt.isBefore(rs[j].fromCreatedAt)) {
          i++;
        } else if (rs[j].toCreatedAt.isBefore(ls[i].fromCreatedAt)) {
          j++;
        } else {
          overlap.add(id);
          break;
        }
      }
    }
    for (final k in keys) {
      final a = l[k] ?? SyncReviewValue.absent, z = r[k] ?? SyncReviewValue.absent;
      if (a._same(z)) {
        equal[k] = a;
        continue;
      }
      final old = b[k] ?? SyncReviewValue.absent;
      final parentConflict =
          (k.$1 == SyncEntityType.persona && parentConflicts.contains(k.$2)) ||
          (parentConflicts.contains(a._parent) || parentConflicts.contains(z._parent)) &&
              (a.state != SyncValueState.present || z.state != SyncValueState.present);
      final SyncSide? side;
      if (fresh) {
        side = SyncSide.cloud;
      } else if (parentConflict) {
        side = null;
      } else if (k.$1 == SyncEntityType.contextSummary &&
          (overlap.contains(a._parent) || overlap.contains(z._parent))) {
        side = null;
      } else if (a.state == SyncValueState.missing &&
          l[(SyncEntityType.persona, z._parent ?? '')]?.state == SyncValueState.deleted) {
        side = SyncSide.local;
      } else if (z.state == SyncValueState.missing &&
          r[(SyncEntityType.persona, a._parent ?? '')]?.state == SyncValueState.deleted) {
        side = SyncSide.cloud;
      }
      // A vanished previously shared record (e.g. an expired tombstone) is
      // ambiguous. Only the user can decide whether to restore or delete it.
      else if (old.state == SyncValueState.present &&
          (a.state == SyncValueState.missing || z.state == SyncValueState.missing) &&
          a.state != SyncValueState.deleted &&
          z.state != SyncValueState.deleted) {
        side = null;
      } else if (a.state == SyncValueState.missing) {
        side = SyncSide.cloud;
      } else if (z.state == SyncValueState.missing) {
        side = SyncSide.local;
      } else if (a.state == SyncValueState.deleted && z.state == SyncValueState.deleted) {
        side = a.updated.isAfter(z.updated) ? SyncSide.local : SyncSide.cloud;
      } else if (base != null && a._same(old)) {
        side = SyncSide.cloud;
      } else if (base != null && z._same(old)) {
        side = SyncSide.local;
      } else {
        side = null;
      }
      rows.add(SyncDifference._(k, a, z, side));
    }
    rows.sort(
      (a, b) => a.conflict == b.conflict
          ? 0
          : a.conflict
          ? -1
          : 1,
    );
    return SyncReview._(
      local,
      manifest,
      etag,
      manifestHash,
      wireHash,
      lh,
      rh,
      cloud.isProtectedQqFormat || cloud.hasProtectedQqData,
      _destination(config),
      rows,
      equal,
      epoch,
      overlap,
    ).._encrypt = config.e2eeEnabled;
  }

  CloudSyncSnapshotPayload _resolve(Map<_Key, SyncSide> choices, DateTime now) {
    final m = {..._values};
    final chains = <String, SyncSide>{};
    for (final row in _rows) {
      final side = row.automatic ?? choices[row.key];
      if (side == null) throw const SyncReviewException(SyncIssue.conflicts);
      if (row.key.$1 == SyncEntityType.contextSummary) {
        final parent = row.local._parent ?? row.cloud._parent;
        if (parent != null &&
            _overlap.contains(parent) &&
            chains.putIfAbsent(parent, () => side) != side) {
          throw const SyncReviewException(SyncIssue.summaryChain);
        }
      }
      final v = side == SyncSide.local ? row.local : row.cloud;
      final other = side == SyncSide.local ? row.cloud : row.local;
      final latest = [now, v.updated, other.updated].reduce((a, b) => a.isAfter(b) ? a : b);
      final stamp = DateTime.fromMillisecondsSinceEpoch(latest.millisecondsSinceEpoch + 1);
      if (row.conflict && v.state == SyncValueState.missing && other.state == SyncValueState.present) {
        final tomb = SyncTombstone(entityType: row.key.$1, entityId: row.key.$2, deletedAt: stamp);
        m[row.key] = SyncReviewValue._(SyncValueState.deleted, tomb, tomb.toJson(), now);
        continue;
      }
      var record = v._record;
      final older = other._record;
      // Never regress privacy/version metadata when an older client could not
      // represent it, even if its content was chosen.
      if (record is ChatMessage && older is ChatMessage) {
        record = ChatMessage.mergeVersions(record, older);
      }
      if (record is MemoryItem && older is MemoryItem) record = MemoryItem.mergeVersions(record, older);
      if (record is Persona && older is Persona) {
        if (older.qqLegacyGuarded) {
          record = record.copyWith(qqLegacyGuarded: true);
        }
        final barrier = older.modelContextBarrier;
        if (barrier != null &&
            (record.modelContextBarrier == null || barrier.isAfter(record.modelContextBarrier!))) {
          record = record.copyWith(modelContextBarrier: barrier);
        }
        if (record.avatarImagePath == null && older.avatarImagePath != null) {
          record = record.copyWith(avatarImagePath: older.avatarImagePath);
        }
        final roster = older.toJson()['roster'];
        if (roster != null && !record.toJson().containsKey('roster')) {
          record = Persona.fromJson({...record.toJson(), 'roster': roster})
              .copyWith(avatarImagePath: record.avatarImagePath);
        }
      }
      if (row.conflict) {
        record = switch (record) {
          ChatMessage r => r.copyWith(updatedAt: stamp),
          Persona r => r.copyWith(updatedAt: stamp),
          MemoryItem r => r.copyWith(updatedAt: stamp),
          ContextSummaryChunk r => r.copyWith(updatedAt: stamp),
          SyncTombstone r => SyncTombstone(
            entityType: r.entityType,
            entityId: r.entityId,
            deletedAt: stamp,
          ),
          _ => record,
        };
      }
      m[row.key] = SyncReviewValue._(v.state, record, v._wire, row.conflict ? stamp : v.updated);
    }
    // Selecting a deleted parent and a live child is inconsistent; keep both
    // stores untouched rather than silently overriding either human choice.
    for (final v in m.values) {
      if (v._parent != null &&
          m[(SyncEntityType.persona, v._parent!)]?.state != SyncValueState.present) {
        throw const SyncReviewException(SyncIssue.dependencies);
      }
    }
    final values = m.values.map((v) => v._record);
    final resolved = CloudSyncSnapshotPayload(
      schemaVersion: _manifest?.requiresScopedClient == true ||
              _remoteNeedsScopedWire || _local.hasProtectedQqData
          ? CloudSyncSnapshotPayload.scopedSchemaVersion
          : CloudSyncSnapshotPayload.legacySchemaVersion,
      deviceId: _local.deviceId,
      exportedAt: now,
      personas: values.whereType<Persona>().toList(),
      messages: values.whereType<ChatMessage>().toList(),
      memories: values.whereType<MemoryItem>().toList(),
      contextSummaries: values.whereType<ContextSummaryChunk>().toList(),
      tombstones: values.whereType<SyncTombstone>().toList(),
    );
    // Reapply domain invariants (not LWW choices): a single active successor
    // to a superseded memory, canonical ordering, and tombstone retention.
    return CloudSyncEngine.mergeSnapshots(
      local: resolved,
      remote: CloudSyncSnapshotPayload(
        deviceId: '',
        exportedAt: now,
        personas: const [],
        messages: const [],
        memories: const [],
      ),
      deviceId: _local.deviceId,
      now: now,
      tombstoneRetention: const Duration(days: 365000),
    );
  }
}
