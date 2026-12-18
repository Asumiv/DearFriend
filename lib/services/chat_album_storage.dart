import 'dart:io';

import 'package:path/path.dart' as p;

import '../data/models/chat_album.dart';

/// Logical file lengths measured on request, not device-wide block usage.
/// Resolve and stat bounded attachment pages; no image bytes, chat content or
/// unrelated conversations need to be read for this album's figure.
class ChatAlbumStorage {
  const ChatAlbumStorage._();

  static Future<int?> measure({
    required Future<ChatAlbumPage> Function(ChatAlbumCursor?) load,
    required Future<int> Function() readRevision,
    required Future<File?> Function(String) resolve,
    required bool Function() stillOpen,
  }) async {
    // A sync or edit can replace attachments between pages. At most one
    // retry; do not present a mixed pre/post-edit count as a completed scan.
    for (var attempt = 0; attempt < 2 && stillOpen(); attempt++) {
      final revision = await readRevision();
      final rawPaths = <String>{};
      final resolvedPaths = <String>{};
      var bytes = 0;
      ChatAlbumCursor? cursor;
      do {
        if (!stillOpen()) return null;
        final page = await load(cursor);
        for (final entry in page.entries) {
          if (!stillOpen()) return null;
          if (!rawPaths.add(entry.path)) continue;
          try {
            final file = await resolve(entry.path);
            if (file == null) continue;
            var key = p.normalize(p.absolute(file.path));
            if (Platform.isWindows) key = key.toLowerCase();
            if (resolvedPaths.contains(key)) continue;
            final length = await file.length();
            if (resolvedPaths.add(key)) bytes += length;
          } on FileSystemException {
            // A missing or unreadable managed file adds no measured bytes.
            // It is not a candidate for removal.
          }
        }
        cursor = page.nextCursor;
      } while (cursor != null);
      if (!stillOpen()) return null;
      if (revision == await readRevision()) return stillOpen() ? bytes : null;
    }
    return null;
  }
}
