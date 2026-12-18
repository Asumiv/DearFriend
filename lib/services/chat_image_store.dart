import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'chat_media_profile.dart';

/// In-memory staged image attachment picked by the user before sending.
class PendingChatImage {
  const PendingChatImage({
    required this.bytes,
    this.fileName,
  });

  final Uint8List bytes;
  final String? fileName;
}

/// Manages local chat image files under `<appSupportDir>/chat_images/` and
/// encodes them into OpenAI-compatible `data:image/...;base64,...` URLs.
class ChatImageStore {
  ChatImageStore({this.customRootDir, this.restrictToManagedPaths = false});

  static const String folderName = 'chat_images';
  static const String avatarFolderName = 'avatars';
  static const int maxImagesPerMessage = 4;
  static const int maxRawFileBytes = 15 * 1024 * 1024;
  static const int resizeThresholdBytes = 1500 * 1024;
  static const int maxTargetDimension = 1600;

  final Directory? customRootDir;
  final bool restrictToManagedPaths;
  final _uuid = const Uuid();
  Directory? _cachedRootDir;

  Future<Directory> ensureRootDir() async {
    if (_cachedRootDir != null) return _cachedRootDir!;
    final dir = customRootDir ?? await getApplicationSupportDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedRootDir = dir;
    return dir;
  }

  Directory? get cachedRootDir => _cachedRootDir ?? customRootDir;

  /// Sniffs MIME type from image magic bytes, falling back to [fileName]
  /// extension. Returns `null` if the payload is not a supported image.
  static String? detectMimeType(Uint8List bytes, {String? fileName}) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'image/png';
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }

    final ext = (fileName != null ? p.extension(fileName) : '').toLowerCase();
    return switch (ext) {
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.png' => 'image/png',
      '.webp' => 'image/webp',
      '.gif' => 'image/gif',
      _ => null,
    };
  }

  static String _extensionForMime(String mime) {
    return switch (mime) {
      'image/png' => '.png',
      'image/webp' => '.webp',
      'image/gif' => '.gif',
      _ => '.jpg',
    };
  }

  static String _sanitizeSegment(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    return cleaned.isEmpty ? 'default' : cleaned;
  }

  /// Persists image bytes under `chat_images/<personaId>/<uuid>.<ext>` and
  /// returns a portable forward-slash relative path.
  Future<String> saveImageBytes({
    required String personaId,
    required Uint8List bytes,
    String? originalFileName,
  }) async {
    if (bytes.isEmpty) {
      throw const FormatException('图片内容为空');
    }
    if (bytes.length > maxRawFileBytes) {
      throw const FormatException('图片体积过大（最大支持 15 MB）');
    }

    var mime = detectMimeType(bytes, fileName: originalFileName);
    if (mime == null) {
      throw const FormatException('不支持的图片格式，请使用 JPG、PNG、WebP 或 GIF');
    }

    var outputBytes = bytes;
    if (bytes.length > resizeThresholdBytes && mime != 'image/gif') {
      final resized = await _tryDownscaleToPng(bytes);
      if (resized != null && resized.length < bytes.length) {
        outputBytes = resized;
        mime = 'image/png';
      }
    }

    final root = await ensureRootDir();
    final safePersona = _sanitizeSegment(personaId);
    final fileName = '${_uuid.v4()}${_extensionForMime(mime)}';
    final relativePath = '$folderName/$safePersona/$fileName';
    await _writeManagedImage(root, relativePath, outputBytes);
    return relativePath;
  }

  /// Persists a custom persona avatar under `avatars/<uuid>.<ext>` and returns
  /// a portable forward-slash relative path so avatars survive iOS/Android
  /// temporary picker cleanup and sandbox container relocation.
  Future<String> saveAvatarBytes({
    required Uint8List bytes,
    String? originalFileName,
  }) async {
    if (bytes.isEmpty) {
      throw const FormatException('图片内容为空');
    }
    if (bytes.length > maxRawFileBytes) {
      throw const FormatException('图片体积过大（最大支持 15 MB）');
    }

    var mime = detectMimeType(bytes, fileName: originalFileName);
    if (mime == null) {
      throw const FormatException('不支持的图片格式，请使用 JPG、PNG、WebP 或 GIF');
    }

    var outputBytes = bytes;
    if (bytes.length > resizeThresholdBytes && mime != 'image/gif') {
      final resized = await _tryDownscaleToPng(bytes);
      if (resized != null && resized.length < bytes.length) {
        outputBytes = resized;
        mime = 'image/png';
      }
    }

    final root = await ensureRootDir();
    final fileName = '${_uuid.v4()}${_extensionForMime(mime)}';
    final relativePath = '$avatarFolderName/$fileName';
    await _writeManagedImage(root, relativePath, outputBytes);
    return relativePath;
  }

  Future<void> _writeManagedImage(
    Directory root,
    String relativePath,
    Uint8List bytes,
  ) async {
    final file = resolveFileSync(relativePath);
    if (file == null) {
      throw FileSystemException('Unsafe managed media destination', root.path);
    }
    await file.parent.create(recursive: true);
    if (restrictToManagedPaths) {
      if (resolveFileSync(relativePath) == null) {
        throw FileSystemException('Unsafe managed media destination', root.path);
      }
      await file.create(exclusive: true);
    }
    await file.writeAsBytes(bytes, flush: true);
  }

  /// Resolves a stored relative path (or existing absolute path) safely.
  File? resolveFileSync(String storedPath) {
    final trimmed = storedPath.trim();
    if (trimmed.isEmpty) return null;
    if (restrictToManagedPaths) {
      final root = cachedRootDir;
      final names = managedChatMediaSegments(trimmed);
      if (root == null || names == null) return null;
      try {
        return checkedChatMediaPath(root, names);
      } on FileSystemException {
        return null;
      }
    }

    if (p.isAbsolute(trimmed)) {
      return File(trimmed);
    }

    final root = cachedRootDir;
    if (root == null) return null;

    final normalized = p.normalize(trimmed);
    if (normalized.startsWith('..') || p.isAbsolute(normalized)) {
      return null;
    }
    final resolved = p.normalize(p.join(root.path, normalized));
    final rootPrefix = p.normalize(root.path);
    if (!p.isWithin(rootPrefix, resolved)) {
      return null;
    }
    return File(resolved);
  }

  Future<File?> resolveFile(String storedPath) async {
    await ensureRootDir();
    return resolveFileSync(storedPath);
  }

  static const int _isolateBase64ThresholdBytes = 32 * 1024;

  /// Encodes a stored image into an OpenAI-compatible `data:image/...;base64,...`
  /// URL. Returns `null` if the file is missing or unreadable.
  String? encodeAsDataUrlSync(String storedPath) {
    final file = resolveFileSync(storedPath);
    if (file == null || !file.existsSync()) return null;
    try {
      final bytes = file.readAsBytesSync();
      if (bytes.isEmpty) return null;
      final mime = detectMimeType(bytes, fileName: file.path) ?? 'image/jpeg';
      return 'data:$mime;base64,${base64Encode(bytes)}';
    } catch (_) {
      return null;
    }
  }

  /// Asynchronous, non-blocking counterpart to [encodeAsDataUrlSync].
  /// Offloads base64 encoding for larger images into a background isolate so
  /// the UI thread never stalls when sending high-resolution photos.
  Future<String?> encodeAsDataUrl(String storedPath) async {
    final file = await resolveFile(storedPath);
    if (file == null || !await file.exists()) return null;
    try {
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      final mime = detectMimeType(bytes, fileName: file.path) ?? 'image/jpeg';
      final encoded = bytes.length >= _isolateBase64ThresholdBytes
          ? await Isolate.run(() => base64Encode(bytes))
          : base64Encode(bytes);
      return 'data:$mime;base64,$encoded';
    } catch (_) {
      return null;
    }
  }

  /// Deletes a managed image file (never deletes files outside `chat_images/`).
  Future<void> deleteImage(String storedPath) async {
    final trimmed = storedPath.trim();
    if (trimmed.isEmpty || p.isAbsolute(trimmed)) return;
    if (!trimmed.startsWith('$folderName/')) return;
    final file = await resolveFile(trimmed);
    if (file != null && await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  Future<void> deleteImages(Iterable<String> storedPaths) async {
    for (final path in storedPaths) {
      await deleteImage(path);
    }
  }

  /// Deletes a managed avatar file (never deletes files outside `avatars/`).
  Future<void> deleteAvatar(String? storedPath) async {
    if (storedPath == null) return;
    final trimmed = storedPath.trim();
    if (trimmed.isEmpty || p.isAbsolute(trimmed)) return;
    if (!trimmed.startsWith('$avatarFolderName/')) return;
    final file = await resolveFile(trimmed);
    if (file != null && await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  /// Removes unreferenced files under `chat_images/` and `avatars/` that are
  /// older than [minAge] (default 10 minutes, avoiding races with freshly
  /// picked drafts that haven't been saved yet).
  Future<int> pruneOrphanFiles({
    required Set<String> referencedImagePaths,
    required Set<String> referencedAvatarPaths,
    Duration minAge = const Duration(minutes: 10),
  }) async {
    final root = await ensureRootDir();
    final cutoff = DateTime.now().subtract(minAge);
    var deleted = 0;

    Future<void> scanDir(
      String subFolder,
      Set<String> keepNormalized,
    ) async {
      final dir = Directory(p.join(root.path, subFolder));
      if (restrictToManagedPaths && resolveFileSync('$subFolder/_probe.png') == null) {
        return;
      }
      if (!await dir.exists()) return;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final rel = p
            .relative(entity.path, from: root.path)
            .replaceAll('\\', '/');
        if (keepNormalized.contains(rel)) continue;
        try {
          final stat = await entity.stat();
          if (stat.modified.isAfter(cutoff)) continue;
          await entity.delete();
          deleted++;
        } catch (_) {}
      }
    }

    final normalizedImages = referencedImagePaths
        .map((s) => s.trim().replaceAll('\\', '/'))
        .toSet();
    final normalizedAvatars = referencedAvatarPaths
        .map((s) => s.trim().replaceAll('\\', '/'))
        .toSet();

    await scanDir(folderName, normalizedImages);
    await scanDir(avatarFolderName, normalizedAvatars);
    return deleted;
  }

  Future<void> deletePersonaImages(String personaId) async {
    final root = await ensureRootDir();
    final safePersona = _sanitizeSegment(personaId);
    final dir = Directory(p.join(root.path, folderName, safePersona));
    if (restrictToManagedPaths &&
        resolveFileSync('$folderName/$safePersona/_probe.png') == null) {
      return;
    }
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Detects common provider errors when a text-only model rejects `image_url`.
  static bool isVisionUnsupportedError(Object error) {
    final lower = error.toString().toLowerCase();
    const markers = [
      'image_url',
      'does not support image',
      'does not support vision',
      'not a multimodal',
      'multimodal',
      'vision is not supported',
      'image input not supported',
      'invalid content type',
      'expected a string',
      'cannot read image',
      'unknown variant `image_url`',
      'inline_data',
      'inlinedata',
      'image blocks',
      '不支持图片',
      '不支持多模态',
      '不支持图像',
    ];
    return markers.any(lower.contains);
  }

  Future<Uint8List?> _tryDownscaleToPng(Uint8List bytes) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.FrameInfo? frame;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final srcW = descriptor.width;
      final srcH = descriptor.height;
      final longEdge = srcW > srcH ? srcW : srcH;
      // Never upscale images whose longest edge is already within bounds.
      if (longEdge <= maxTargetDimension || srcW <= 0 || srcH <= 0) {
        return null;
      }
      final targetW = srcW >= srcH ? maxTargetDimension : null;
      final targetH = srcH > srcW ? maxTargetDimension : null;
      codec = await descriptor.instantiateCodec(
        targetWidth: targetW,
        targetHeight: targetH,
      );
      frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (data == null) return null;
      return data.buffer.asUint8List();
    } catch (_) {
      return null;
    } finally {
      frame?.image.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}
