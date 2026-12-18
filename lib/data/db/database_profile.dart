import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as native_sqlite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../services/chat_media_profile.dart';

/// This file predates QQ member isolation and must not be used with old apps.
class UnsafeLegacyProfileException implements Exception {
  const UnsafeLegacyProfileException(
    this.path, {
    this.recoveryConflict = false,
    this.protectedProfileExists = false,
    this.archivePending = false,
  });

  final String path;
  final bool recoveryConflict;
  final bool protectedProfileExists;
  final bool archivePending;

  bool get canArchive => !recoveryConflict && !protectedProfileExists;

  String get recoveryPath => _previewRecoveryPath(path);

  @override
  String toString() => recoveryConflict
      ? 'Both legacy and preview recovery databases are present: $path'
      : 'An early preview stored scoped data in the older database: $path';
}

const _legacyDatabase = 'dear_friend.db';
const _isolatedDatabase = 'dear_friend_v17.db';
const _previewRecoveryDirectory = 'dear_friend_preview_recovery';

String _previewRecoveryPath(String legacyPath) =>
    p.join(p.dirname(legacyPath), _previewRecoveryDirectory, _legacyDatabase);
const _archiveIntent = '.df-archive-v1';
const _copySchema = 'df_profile_copy';
const _latestLegacySchema = 17;
final _resolving = <String, Future<String>>{};

/// Selects the production SQLite file. Older DearFriend binaries know only
/// [_legacyDatabase]; never persist new group content to that filename.
Future<String> resolveDatabaseProfile(
  String directory, {
  Future<void> Function(String stage)? finishSnapshot,
  Directory? legacyMediaRoot,
}) async {
  final dir = Directory(p.normalize(p.absolute(directory)));
  await dir.create(recursive: true);
  final canonical = await dir.resolveSymbolicLinks();
  final pending = _resolving[canonical];
  if (pending != null) return pending;
  final run = _prepareProfile(
    canonical,
    finishSnapshot: finishSnapshot,
    legacyMediaRoot: legacyMediaRoot,
  );
  _resolving[canonical] = run;
  try {
    return await run;
  } finally {
    _resolving.remove(canonical);
  }
}

Future<String> _prepareProfile(
  String directory, {
  Future<void> Function(String stage)? finishSnapshot,
  Directory? legacyMediaRoot,
}) async {
  final legacyPath = p.join(directory, _legacyDatabase);
  final target = p.join(directory, _isolatedDatabase);
  final stage = '$target.migrating';
  // An OS-managed lock serializes initialization across processes. Keep the
  // lock file instead of unlinking while another process might be waiting.
  final lockPath = '$target.lock';
  await _requirePlainFile(lockPath);
  final lock = await File(lockPath).open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.blockingExclusive);
    await _requirePlainFile(lockPath);
    for (final path in [legacyPath, target, stage]) {
      await _requireDatabaseFiles(path);
    }
    final ready = await File(target).exists();
    final legacyExists = await File(legacyPath).exists();
    final recoveryPath = _previewRecoveryPath(legacyPath);
    await _requireRecoveryDirectory(recoveryPath);
    final marker = p.join(p.dirname(recoveryPath), _archiveIntent);
    await _requirePlainFile(marker);
    if (await File(marker).exists()) {
      // A native file-group transaction was interrupted. Never import half
      // the group or create an empty profile while a resume is pending.
      throw UnsafeLegacyProfileException(
        legacyPath,
        archivePending: true,
        protectedProfileExists: ready,
      );
    }

    // A completed isolated profile is never replaced/re-imported. Check the
    // old path for known active preview data even when our profile exists.
    if (ready) {
      if (!legacyExists) return target;
      if (await FileSystemEntity.identical(legacyPath, target)) {
        throw UnsafeLegacyProfileException(legacyPath, protectedProfileExists: true);
      }
      final legacy = await openDatabase(
        legacyPath,
        singleInstance: false,
        readOnly: true,
      );
      try {
        await _rejectUnsafeLegacy(legacy, legacyPath);
        return target;
      } on UnsafeLegacyProfileException {
        throw UnsafeLegacyProfileException(legacyPath, protectedProfileExists: true);
      } finally {
        await legacy.close();
      }
    }

    await _requireDatabaseFiles(recoveryPath);
    final recovering = await File(recoveryPath).exists();
    if (legacyExists && recovering) {
      // Never pick between two possible first-run sources automatically.
      throw UnsafeLegacyProfileException(legacyPath, recoveryConflict: true);
    }
    if ((!legacyExists && await _hasSidecar(legacyPath)) ||
        (!recovering && await _hasSidecar(recoveryPath))) {
      throw FileSystemException(
        'A database file is missing its matching WAL/SHM group',
        legacyPath,
      );
    }
    if (!legacyExists && !recovering && finishSnapshot == null) return target;
    if (await _hasSidecar(target) || await File('$target-journal').exists()) {
      throw FileSystemException(
        'Protected database has an incomplete file group',
        target,
      );
    }

    await deleteDatabase(stage);
    try {
      if (legacyExists || recovering) {
        final sourcePath = recovering ? recoveryPath : legacyPath;
        // No application or schema writes go to the legacy file.
        if (recovering && Platform.isWindows) {
          await _snapshotWindowsArchive(sourcePath, stage, legacyMediaRoot);
        } else {
          final source = await openDatabase(sourcePath, singleInstance: false);
          try {
            await _copyLegacyProfile(
              source,
              sourcePath: sourcePath,
              stage: stage,
              recoveringPreview: recovering,
              legacyMediaRoot: legacyMediaRoot,
            );
          } finally {
            await source.close();
          }
        }
      }
      // Apply current migration callbacks before publication. No other
      // instance sees either a partly copied or partly initialized profile.
      await finishSnapshot?.call(stage);
      await _requireDatabaseFiles(stage);
      if (await _hasSidecar(stage) || await File('$stage-journal').exists()) {
        throw FileSystemException(
          'Protected snapshot has unexpected SQLite sidecars',
          stage,
        );
      }
      await File(stage).rename(target);
    } catch (_) {
      await _requireDatabaseFiles(stage);
      await deleteDatabase(stage);
      rethrow;
    }
    return target;
  } finally {
    await lock.close();
  }
}

/// Called only after explicit consent. A fresh independent inspection under
/// the same lock as startup prevents a stale error from selecting a database.
/// The platform backend must enforce exclusive, recoverable, no-replace moves.
Future<void> archiveUnsafePreviewProfile(
  String directory,
  UnsafeLegacyProfileException observed, {
  required Future<void> Function(String canonicalDirectory) archiveFiles,
}) async {
  final root = await Directory(directory).resolveSymbolicLinks();
  final source = p.join(root, _legacyDatabase);
  final target = p.join(root, _isolatedDatabase);
  final recovery = _previewRecoveryPath(source);
  final marker = p.join(p.dirname(recovery), _archiveIntent);
  if (!observed.canArchive || !p.equals(source, observed.path)) {
    throw StateError('The profile is not eligible for automatic recovery');
  }
  final lockPath = '$target.lock';
  await _requirePlainFile(lockPath);
  final lock = await File(lockPath).open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.exclusive);
    await _requirePlainFile(lockPath);
    await _requireRecoveryDirectory(recovery);
    await _requirePlainFile(marker);
    for (final path in [source, target, recovery]) {
      await _requireDatabaseFiles(path);
    }
    if (await File(target).exists() || await _hasSidecar(target) ||
        await File('$target-journal').exists()) {
      throw UnsafeLegacyProfileException(source, protectedProfileExists: true);
    }
    if (!await File(marker).exists()) {
      if (await File(recovery).exists() || await _hasSidecar(recovery) ||
          await File('$recovery-journal').exists()) {
        throw UnsafeLegacyProfileException(source, recoveryConflict: true);
      }
      if (!await File(source).exists() || await File('$source-journal').exists()) {
        throw StateError('The original database group changed or needs recovery');
      }
      final db = await openDatabase(source, readOnly: true, singleInstance: false);
      var scoped = false;
      try {
        final version = await db.getVersion();
        if (version != 16 && version != _latestLegacySchema) {
          throw StateError('This database is not a recognized preview version');
        }
        final check = await db.rawQuery('PRAGMA quick_check');
        if (check.length != 1 || check.single.values.single != 'ok') {
          throw StateError('The original database failed validation');
        }
        try {
          await _rejectUnsafeLegacy(db, source);
        } on UnsafeLegacyProfileException {
          scoped = true;
        }
      } finally {
        await db.close();
      }
      if (!scoped) throw StateError('The original database no longer needs archiving');
    }
    // An existing intent is untrusted: only the OS backend can verify file
    // identities and safely resume. Never open a partly moved group in SQLite.
    await archiveFiles(root);
    if (await File(marker).exists() || !await File(recovery).exists() ||
        await File(source).exists() || await _hasSidecar(source) ||
        await File('$source-journal').exists()) {
      throw StateError('Preview database archiving did not complete');
    }
  } finally {
    await lock.close();
  }
}

Future<void> _requireRecoveryDirectory(String recoveryPath) async {
  final recoveryDirectoryType = await FileSystemEntity.type(
    p.dirname(recoveryPath),
    followLinks: false,
  );
  if (recoveryDirectoryType != FileSystemEntityType.notFound &&
      (recoveryDirectoryType != FileSystemEntityType.directory ||
          !p.equals(
            await Directory(p.dirname(recoveryPath)).resolveSymbolicLinks(),
            p.dirname(recoveryPath),
          ))) {
    throw FileSystemException(
      'The preview recovery folder cannot be a link',
      recoveryPath,
    );
  }
}

Future<void> _requireDatabaseFiles(String path) async {
  for (final suffix in ['', '-wal', '-shm', '-journal']) {
    await _requirePlainFile('$path$suffix');
  }
}

Future<void> _requirePlainFile(String path) async {
  final kind = await FileSystemEntity.type(path, followLinks: false);
  if (kind == FileSystemEntityType.notFound) return;
  if (kind != FileSystemEntityType.file ||
      !p.equals(await File(path).resolveSymbolicLinks(), path)) {
    throw FileSystemException('The database path must be a regular file', path);
  }
}

Future<bool> _hasSidecar(String path) async =>
    await File('$path-wal').exists() || await File('$path-shm').exists();

Future<void> _rejectUnsafeLegacy(DatabaseExecutor db, String path) async {
  for (final table in ['messages', 'memories']) {
    final columns = (await db.rawQuery('PRAGMA main.table_info($table)'))
        .map((r) => r['name'])
        .toSet();
    final present = [
      if (columns.contains('qq_member')) 'qq_member IS NOT NULL',
      if (columns.contains('qq_turn_pending')) 'qq_turn_pending != 0',
    ];
    if (present.isEmpty) continue;
    final conditions = present.join(' OR ');
    if ((await db.rawQuery(
      'SELECT 1 FROM main.$table WHERE $conditions LIMIT 1',
    )).isNotEmpty) {
      throw UnsafeLegacyProfileException(path);
    }
  }
}

/// A writable connection to the only recovery archive could checkpoint its
/// WAL and unlink sidecars when closed. SQLite backup reads a consistent
/// committed snapshot, preserving even implicit rowids, without writing the
/// source main/WAL files. Only the unpublished staging file is writable.
Future<void> _snapshotWindowsArchive(
  String sourcePath,
  String stage,
  Directory? legacyMediaRoot,
) async {
  final original = native_sqlite.sqlite3.open(sourcePath, mode: native_sqlite.OpenMode.readOnly);
  try {
    final copy = native_sqlite.sqlite3.open(stage);
    try {
      await original.backup(copy, nPage: 256).drain<void>();
    } finally {
      copy.close();
    }
  } finally {
    original.close();
  }
  final snapshot = await openDatabase(stage, singleInstance: false);
  try {
    await snapshot.rawQuery('PRAGMA journal_mode = DELETE');
    final integrity = await snapshot.rawQuery('PRAGMA quick_check');
    if (integrity.length != 1 || integrity.single.values.single != 'ok' ||
        (await snapshot.rawQuery('PRAGMA foreign_key_check')).isNotEmpty) {
      throw FileSystemException('Preview snapshot failed validation', stage);
    }
    final version = await snapshot.getVersion();
    final tables = await snapshot.rawQuery(
      "SELECT sql FROM sqlite_master WHERE type='table' AND sql IS NOT NULL",
    );
    if (version < 0 || version > _latestLegacySchema ||
        (version == 0 && tables.isNotEmpty) ||
        tables.any((r) => _unsupportedTable.hasMatch(r['sql'] as String))) {
      throw FileSystemException('Unrecognized preview database schema', stage);
    }
    if (legacyMediaRoot != null) {
      await copyLegacyChatMedia(snapshot: snapshot, legacySupportRoot: legacyMediaRoot, schema:'main');
    }
  } finally {
    await snapshot.close();
  }
}

Future<void> _copyLegacyProfile(
  Database source, {
  required String sourcePath,
  required String stage,
  required bool recoveringPreview,
  Directory? legacyMediaRoot,
}) async {
  // All reads use SQLite (including committed WAL pages). This works with
  // platform SQLite versions that do not support VACUUM INTO, and avoids
  // reassigning rowids used by unread cursors and tied history timestamps.
  await source.execute('ATTACH DATABASE ? AS $_copySchema', [stage]);
  try {
    await source.rawQuery('PRAGMA $_copySchema.journal_mode = DELETE');
    await source.execute('PRAGMA $_copySchema.synchronous = FULL');
    await source.execute('PRAGMA foreign_keys = OFF');
    await source.transaction((tx) async {
      if (!recoveringPreview) await _rejectUnsafeLegacy(tx, sourcePath);
      final version =
          (await tx.rawQuery('PRAGMA main.user_version')).single.values.single
              as int;
      final objects = await tx.rawQuery(
        "SELECT type, name, sql FROM main.sqlite_master WHERE sql IS NOT NULL "
        "AND substr(name,1,7)!='sqlite_' ORDER BY rowid",
      );
      if (version < 0 ||
          version > _latestLegacySchema ||
          (version == 0 && objects.isNotEmpty)) {
        throw FileSystemException(
          'Unrecognized legacy database schema $version',
          sourcePath,
        );
      }
      for (final row in objects.where((r) => r['type'] == 'table')) {
        final sql = row['sql'] as String;
        if (_unsupportedTable.hasMatch(sql)) {
          throw FileSystemException(
            'Unsupported legacy table type',
            sourcePath,
          );
        }
        await tx.execute(_destinationDefinition(row));
        final name = _quoteIdentifier(row['name'] as String);
        final columns = (await tx.rawQuery('PRAGMA main.table_info($name)'))
            .map((r) => _quoteIdentifier(r['name'] as String));
        final sqlColumns = ['rowid', ...columns].join(',');
        // Run entirely inside SQLite: draft image BLOBs and a large history
        // never cross the Flutter platform channel.
        await tx.execute(
          'INSERT INTO $_copySchema.$name ($sqlColumns) '
          'SELECT $sqlColumns FROM main.$name',
        );
      }
      // AUTOINCREMENT is not used by the released schema but preserve sequence
      // states if an older SQLite profile contains them.
      if ((await tx.rawQuery(
        "SELECT 1 FROM main.sqlite_master "
        "WHERE type='table' AND name='sqlite_sequence'",
      )).isNotEmpty) {
        await tx.execute('DELETE FROM $_copySchema.sqlite_sequence');
        await tx.execute(
          'INSERT INTO $_copySchema.sqlite_sequence '
          'SELECT * FROM main.sqlite_sequence',
        );
      }
      for (final type in ['index', 'view', 'trigger']) {
        for (final row in objects.where((r) => r['type'] == type)) {
          await tx.execute(_destinationDefinition(row));
        }
      }
      final integrity = await tx.rawQuery('PRAGMA $_copySchema.quick_check');
      final foreignKeys = await tx.rawQuery(
        'PRAGMA $_copySchema.foreign_key_check',
      );
      if (integrity.length != 1 ||
          integrity.single.values.single != 'ok' ||
          foreignKeys.isNotEmpty) {
        throw FileSystemException(
          'Legacy database snapshot failed validation',
          sourcePath,
        );
      }
      if (legacyMediaRoot != null) {
        await copyLegacyChatMedia(
          snapshot: tx,
          legacySupportRoot: legacyMediaRoot,
          schema: _copySchema,
        );
      }
      await tx.execute('PRAGMA $_copySchema.user_version = $version');
    });
  } finally {
    await source.execute('DETACH DATABASE $_copySchema');
  }
}

final _unsupportedTable = RegExp(
  r'^\s*CREATE\s+VIRTUAL\b|\bWITHOUT\s+ROWID\s*$',
  caseSensitive: false,
);
final _definitionName = RegExp(
  r'^(CREATE\s+(?:UNIQUE\s+)?(?:TABLE|INDEX|VIEW|TRIGGER)\s+)'
  r'(?:IF\s+NOT\s+EXISTS\s+)?'
  r'''(?:"(?:""|[^"])*"|'(?:''|[^'])*'|\[[^\]]*\]|[^\s(]+)''',
  caseSensitive: false,
);

String _destinationDefinition(Map<String, Object?> row) {
  final sql = row['sql'] as String;
  final prefix = _definitionName.firstMatch(sql);
  final originalName = row['name'] as String;
  if (prefix == null) {
    throw StateError('Unrecognized legacy schema definition: $originalName');
  }
  final name = _quoteIdentifier(originalName);
  final create = prefix.group(1)!;
  final rest = sql.substring(prefix.end);
  return '$create$_copySchema.$name$rest';
}

String _quoteIdentifier(String identifier) {
  final escaped = identifier.replaceAll('"', '""');
  return '"$escaped"';
}
