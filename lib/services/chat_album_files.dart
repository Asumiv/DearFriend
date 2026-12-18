import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'chat_image_store.dart';
import 'clipboard_image_service.dart';

typedef ChatAlbumSavePicker = Future<Uri?> Function(
  String fileName,
  Uint8List bytes,
  String mime,
);
typedef ChatAlbumDirectoryPicker = Future<Uri?> Function();

/// Local album file operations. Copies saved encodings byte for byte; no
/// original attachment or other app data is deleted, edited, or uploaded.
class ChatAlbumFiles {
  ChatAlbumFiles(ChatImageStore store)
    : this._(store, _pickSave, FilePicker.pickDirectory);

  const ChatAlbumFiles._(this._store, this._savePicker, this._directoryPicker);

  @visibleForTesting
  ChatAlbumFiles.withPickers(
    ChatImageStore store, {
    required ChatAlbumSavePicker savePicker,
    required ChatAlbumDirectoryPicker directoryPicker,
  }) : this._(store, savePicker, directoryPicker);

  final ChatImageStore _store;
  final ChatAlbumSavePicker _savePicker;
  final ChatAlbumDirectoryPicker _directoryPicker;

  /// The existing native desktop channel supports actual image data.
  bool get canCopyImage => ClipboardImageService.canWriteImage;

  /// Mobile file pickers do not supply a writable local folder path. Single
  /// Save As still works there through the system document picker.
  bool get canExportOriginals =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);

  static Future<Uri?> _pickSave(String name, Uint8List bytes, String mime) =>
      FilePicker.saveFile(fileName: name, bytes: bytes, mimeType: mime);

  static String _key(String path) =>
      Platform.isWindows ? p.normalize(path).toLowerCase() : p.normalize(path);

  static bool _contains(String parent, String child) =>
      p.isWithin(_key(parent), _key(child));

  // A dangling/escaping file, stale container path, asset, or external path is
  // unavailable. Legacy names/absolute paths are supported only where they
  // identify the very same local regular file in the app's chat_images folder.
  Future<({File file, String mime})?> _attachment(String path) async {
    final raw = path.trim();
    if (raw.isEmpty ||
        raw.contains(String.fromCharCode(0)) ||
        raw.startsWith('file:')) {
      return null;
    }
    try {
      final mediaRoot = _store.cachedRootDir ?? await _store.ensureRootDir();
      final root = p.normalize(p.absolute(mediaRoot.path));
      final realRoot = await mediaRoot.resolveSymbolicLinks();
      final proposed = raw
          .replaceAll('\\', p.separator)
          .replaceAll('/', p.separator);
      if (!p.isAbsolute(proposed) && p.windows.isAbsolute(raw)) return null;
      final candidate = p.normalize(
        p.isAbsolute(proposed) ? proposed : p.join(root, proposed),
      );
      final parent = _contains(root, candidate) ? root : realRoot;
      if (!_contains(parent, candidate)) return null;
      final relative = p.relative(candidate, from: parent);
      final names = p.split(relative);
      if (names.any(
            (segment) =>
                segment.contains(':') ||
                (Platform.isWindows &&
                    (segment.endsWith('.') || segment.endsWith(' '))),
          ) ||
          (Platform.isWindows ? names.first.toLowerCase() : names.first) !=
              ChatImageStore.folderName) {
        return null;
      }
      final expected = p.join(realRoot, relative);
      if (await FileSystemEntity.type(candidate, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }

      final resolved = await File(candidate).resolveSymbolicLinks();
      // Check all intermediate directories as well as the file itself;
      // Windows junctions can look like ordinary directories when enumerated.
      if (!_contains(realRoot, resolved) || _key(resolved) != _key(expected)) {
        return null;
      }
      final file = File(resolved);
      final handle = await file.open();
      try {
        final length = await handle.length();
        if (length <= 0 || length > ChatImageStore.maxRawFileBytes) return null;
        final mime = ChatImageStore.detectMimeType(await handle.read(12));
        return mime == null ? null : (file: file, mime: mime);
      } finally {
        await handle.close();
      }
    } on FileSystemException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  Future<File?> resolve(String path) async => (await _attachment(path))?.file;

  Future<({Uint8List bytes, String mime})?> _read(String path) async {
    final source = await _attachment(path);
    if (source == null) return null;
    try {
      final handle = await source.file.open();
      try {
        final expectedLength = await handle.length();
        if (expectedLength <= 0 ||
            expectedLength > ChatImageStore.maxRawFileBytes) {
          return null;
        }
        final bytes = await handle.read(expectedLength);
        final mime = ChatImageStore.detectMimeType(bytes);
        if (mime == null || bytes.length != expectedLength) return null;
        return (bytes: bytes, mime: mime);
      } finally {
        await handle.close();
      }
    } on FileSystemException {
      return null;
    }
  }

  static String _extension(String mime) => switch (mime) {
    'image/png' => 'png',
    'image/gif' => 'gif',
    'image/webp' => 'webp',
    _ => 'jpg',
  };

  /// True only when the system picker actually saved the source bytes.
  /// False is cancellation or an unavailable source; picker/write errors throw.
  /// A Save As replacement is governed by the system's confirmation UI.
  Future<bool> saveOriginal(String path) async {
    final source = await _read(path);
    if (source == null) return false;
    return await _savePicker(
          'DearFriend-image.${_extension(source.mime)}',
          source.bytes,
          source.mime,
        ) !=
        null;
  }

  /// Null means the chooser was cancelled. Each missing/failed image counts
  /// individually. The app only creates new files with generic names.
  Future<({int saved, int failed})?> exportOriginals(
    Iterable<String> paths,
  ) async {
    final requested = paths.toList(growable: false);
    if (requested.isEmpty) return (saved: 0, failed: 0);
    if (!canExportOriginals) return (saved: 0, failed: requested.length);
    final uri = await _directoryPicker();
    if (uri == null) return null;
    if (uri.scheme != 'file') return (saved: 0, failed: requested.length);

    final String folder;
    try {
      folder = await Directory.fromUri(uri).resolveSymbolicLinks();
      final sourceRoot =
          await (_store.cachedRootDir ?? await _store.ensureRootDir())
              .resolveSymbolicLinks();
      // Do not put user exports inside managed data folders.
      if (_key(sourceRoot) == _key(folder) || _contains(sourceRoot, folder)) {
        return (saved: 0, failed: requested.length);
      }
    } on FileSystemException {
      return (saved: 0, failed: requested.length);
    } on ArgumentError {
      return (saved: 0, failed: requested.length);
    }

    Directory? export;
    var saved = 0;
    var sequence = 0;
    for (final path in requested) {
      final source = await _read(path);
      if (source == null) continue;
      try {
        // Use a unique new subfolder inside the selected canonical folder,
        // never existing user filenames. No failed-write cleanup deletes
        // a path that could have changed owners.
        export ??= await Directory(folder).createTemp('DearFriend-images-');
        if (await FileSystemEntity.type(export.path, followLinks: false) !=
                FileSystemEntityType.directory ||
            _key(await export.resolveSymbolicLinks()) != _key(export.path) ||
            !_contains(folder, export.path)) {
          break;
        }
        final ext = _extension(source.mime);
        sequence++;
        final output = File(
          p.join(export.path, 'DearFriend-image-$sequence.$ext'),
        );
        // Even if something adds a filename to our new folder, skip rather
        // than overwrite it. This isn't a security boundary against other
        // programs modifying the selected folder simultaneously.
        await output.create(exclusive: true);
        await output.writeAsBytes(source.bytes, flush: true);
        saved++;
      } on FileSystemException {
        // Other selected images may still be saved; no file is removed on
        // failure, including any partially written new output.
      }
    }
    return (saved: saved, failed: requested.length - saved);
  }

  /// Copies decoded pixels through the native system clipboard. For animated
  /// files the first frame is copied; Save As retains the entire original.
  Future<bool> copyImage(String path) async {
    if (!canCopyImage) return false;
    final source = await _read(path);
    if (source == null) return false;
    return ClipboardImageService.writeClipboardImage(source.bytes);
  }
}
