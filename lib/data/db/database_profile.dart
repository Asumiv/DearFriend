import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../services/chat_media_profile.dart';

/// This file predates QQ member isolation and must not be used with old apps.
class UnsafeLegacyProfileException implements Exception {
  const UnsafeLegacyProfileException(
    this.path, {
    this.recoveryConflict = false,
  });

  final String path;
  final bool recoveryConflict;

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

    // A completed isolated profile is never replaced/re-imported. Check the
    // old path for known active preview data even when our profile exists.
    if (ready) {
      if (!legacyExists) return target;
      if (await FileSystemEntity.identical(legacyPath, target)) {
        throw UnsafeLegacyProfileException(legacyPath);
      }
      final legacy = await openDatabase(
        legacyPath,
        singleInstance: false,
        readOnly: true,
      );
      try {
        await _rejectUnsafeLegacy(legacy, legacyPath);
        return target;
      } finally {
        await legacy.close();
      }
    }

    final recoveryPath = _previewRecoveryPath(legacyPath);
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
