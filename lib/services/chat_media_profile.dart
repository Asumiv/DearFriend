import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _profileMediaDir = 'chat_media_v17';
const _chatFolder = 'chat_images';
const _avatarFolder = 'avatars';
final _portableName = RegExp(r'^[A-Za-z0-9_-]+$');
final _fileName = RegExp(r'^([A-Za-z0-9_-]+)\.(?:png|jpe?g|webp|gif)$',
    caseSensitive: false);
final _windowsDevice = RegExp(r'^(?:CON|AUX|PRN|NUL|COM[0-9]|LPT[0-9])$',
    caseSensitive: false);

String _pathKey(String path) {
  final normalized = p.normalize(path);
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

/// Flat chat paths are supported for older profiles. Asset names and
/// arbitrary absolute references are never opened as local filesystem paths.
List<String>? managedChatMediaSegments(String storedPath) {
  final names = storedPath.trim().replaceAll('\\', '/').split('/');
  final inChat = names.first == _chatFolder && (names.length == 2 || names.length == 3);
  final inAvatar = names.first == _avatarFolder && names.length == 2;
  if (!inChat && !inAvatar) return null;
  final match = _fileName.matchAsPrefix(names.last);
  if (match == null || match.end != names.last.length ||
      _windowsDevice.hasMatch(match.group(1)!)) {
    return null;
  }
  if (names.length == 3 &&
      (_portableName.matchAsPrefix(names[1])?.end != names[1].length ||
          _windowsDevice.hasMatch(names[1]))) {
    return null;
  }
  return names;
}

bool _entryExists(String path, FileSystemEntityType expected) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    // Do not confuse an inaccessible file with a genuinely missing attachment.
    try {
      File(path).resolveSymbolicLinksSync();
    } on FileSystemException catch (error) {
      final code = error.osError?.errorCode;
      if (code == 2 || (Platform.isWindows && code == 3)) return false;
      rethrow;
    }
    throw FileSystemException('Cannot determine the managed media entry type', path);
  }
  final canonical = File(path).resolveSymbolicLinksSync();
  // A Windows junction can be reported as a directory by typeSync.
  if (type != expected || _pathKey(canonical) != _pathKey(path)) {
    throw FileSystemException('Unsafe managed media file or directory', path);
  }
  return true;
}

/// Checks even intermediate directories and returns an expected file path.
/// Missing files are permitted so normal cloud download remains possible.
/// The path's components must come from [managedChatMediaSegments].
File checkedChatMediaPath(Directory root, List<String> segments) {
  final target = File(p.joinAll([root.path, ...segments]));
  if (!_entryExists(root.path, FileSystemEntityType.directory)) {
    throw FileSystemException('Managed media root is missing', root.path);
  }
  var current = root.path;
  for (final segment in segments.take(segments.length - 1)) {
    current = p.join(current, segment);
    if (!_entryExists(current, FileSystemEntityType.directory)) return target;
  }
  _entryExists(target.path, FileSystemEntityType.file);
  return target;
}

Future<Directory> isolatedChatMediaRoot(Directory legacySupportRoot) async {
  await legacySupportRoot.create(recursive: true);
  final root = await legacySupportRoot.resolveSymbolicLinks();
  final isolated = Directory(p.join(root, _profileMediaDir));
  if (!_entryExists(isolated.path, FileSystemEntityType.directory)) {
    await isolated.create();
  }
  if (!_entryExists(isolated.path, FileSystemEntityType.directory)) {
    throw FileSystemException('Cannot initialize managed media root', isolated.path);
  }
  return isolated;
}

/// Copies references from the staged SQL snapshot while holding the profile
/// lock, before publishing that DB. Never scan the old media folders or
/// remove originals. Draft images are already in SQLite as BLOBs.
Future<void> copyLegacyChatMedia({
  required DatabaseExecutor snapshot,
  required Directory legacySupportRoot,
  String schema = 'main',
}) async {
  if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(schema)) {
    throw ArgumentError.value(schema, 'schema');
  }
  final destinationRoot = await isolatedChatMediaRoot(legacySupportRoot);
  final sourceRoot = Directory(await legacySupportRoot.resolveSymbolicLinks());
  final seen = <String>{};
  Directory? scratch;

  Future<void> copy(String raw, String folder) async {
    final names = managedChatMediaSegments(raw);
    if (names == null || names.first != folder) return;
    if (!seen.add(_pathKey(p.joinAll(names)))) return;
    final source = checkedChatMediaPath(sourceRoot, names);
    if (!_entryExists(source.path, FileSystemEntityType.file)) return;
    final destination = checkedChatMediaPath(destinationRoot, names);
    if (_entryExists(destination.path, FileSystemEntityType.file)) {
      // Retry only when an independent complete copy is already present.
      if (await FileSystemEntity.identical(source.path, destination.path) ||
          !await _sameBytes(source, destination)) {
        throw FileSystemException('Conflicting managed media copy', destination.path);
      }
      return;
    }
    await destination.parent.create(recursive: true);
    checkedChatMediaPath(destinationRoot, names);
    scratch ??= await destinationRoot.createTemp('.media-copy-');
    final stage = File(p.join(scratch!.path, 'attachment'));
    await stage.create(exclusive: true);
    try {
      final before = await source.stat();
      final output = await stage.open(mode: FileMode.writeOnly);
      try {
        await for (final chunk in source.openRead()) {
          await output.writeFrom(chunk);
        }
        await output.flush();
      } finally {
        await output.close();
      }
      final after = await source.stat();
      if (before.type != FileSystemEntityType.file ||
          after.type != FileSystemEntityType.file ||
          before.size != await stage.length() ||
          before.size != after.size || before.modified != after.modified) {
        throw FileSystemException('Source media changed while copying', source.path);
      }
      checkedChatMediaPath(destinationRoot, names);
      if (_entryExists(destination.path, FileSystemEntityType.file)) {
        throw FileSystemException('Managed media appeared while copying', destination.path);
      }
      await stage.rename(destination.path);
    } finally {
      if (await stage.exists()) await stage.delete();
    }
  }

  Future<void> visit(
    String table,
    String column,
    Future<void> Function(Object?) consume,
  ) async {
    final fields = await snapshot.rawQuery('PRAGMA $schema.table_info($table)');
    if (!fields.any((row) => row['name'] == column)) return;
    int? lastRow;
    const limit = 256;
    while (true) {
      final lowerBound = lastRow == null ? '' : 'AND rowid > ? ';
      final rows = await snapshot.rawQuery(
        'SELECT rowid AS ref_id, $column AS media FROM $schema.$table NOT INDEXED '
        "WHERE $column IS NOT NULL AND $column != '' "
        '$lowerBound ORDER BY rowid LIMIT ?',
        [?lastRow, limit],
      );
      for (final row in rows) {
        await consume(row['media']);
      }
      if (rows.length < limit) return;
      lastRow = rows.last['ref_id'] as int;
    }
  }

  try {
    await visit('messages', 'image_paths', (raw) async {
      if (raw is! String) return;
      final Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        return;
      }
      if (decoded is! List) return;
      for (final item in decoded.whereType<String>()) {
        await copy(item, _chatFolder);
      }
    });
    await visit('personas', 'avatar_image_path', (raw) async {
      if (raw is String) await copy(raw, _avatarFolder);
    });
  } finally {
    // Clean only this exact empty folder, never recursively remove user data.
    if (scratch != null) await scratch!.delete();
  }
}

Future<bool> _sameBytes(File a, File b) async {
  final left = await a.open();
  try {
    final right = await b.open();
    try {
      if (await left.length() != await right.length()) return false;
      const chunkSize = 64 * 1024;
      while (true) {
        final x = await left.read(chunkSize);
        final y = await right.read(chunkSize);
        if (x.length != y.length) return false;
        if (x.isEmpty) return true;
        for (var i = 0; i < x.length; i++) {
          if (x[i] != y[i]) return false;
        }
      }
    } finally {
      await right.close();
    }
  } finally {
    await left.close();
  }
}
