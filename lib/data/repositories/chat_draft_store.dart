import 'dart:typed_data';

import '../../services/chat_image_store.dart';
import '../db/database_helper.dart';

class ChatDraft {
  const ChatDraft({this.text = '', this.images = const []});
  final String text;
  final List<PendingChatImage> images;
  bool get hasContent => text.isNotEmpty || images.isNotEmpty;
}

/// Ordered writes span composer disposal and persona switches. The volatile
/// copy also keeps failed saves editable during the current application run.
class ChatDraftStore {
  ChatDraftStore(this._helper);
  final DatabaseHelper _helper;
  Future<void> _tail = Future.value();
  final _volatile = <String, ChatDraft>{};
  final _imagesDirty = <String>{};
  static const _chunkBytes = 256 * 1024; // fits Android's SQLite cursor window

  Future<void> get settled => _tail;

  Future<Set<String>> listIds() async {
    await settled;
    final rows = await (await _helper.database).query(
      'chat_drafts',
      columns: ['persona_id'],
    );
    final ids = rows.map((r) => r['persona_id'] as String).toSet();
    for (final entry in _volatile.entries) {
      if (entry.value.hasContent) {
        ids.add(entry.key);
      } else {
        ids.remove(entry.key);
      }
    }
    return ids;
  }

  Future<ChatDraft> read(String id) async {
    await settled;
    final recent = _volatile[id];
    if (recent != null) return recent;
    return (await _helper.database).transaction((tx) async {
      final row = await tx.query(
        'chat_drafts',
        where: 'persona_id=?',
        whereArgs: [id],
      );
      if (row.isEmpty) return const ChatDraft();
      final chunks = await tx.query(
        'draft_image_chunks',
        where: 'persona_id=?',
        whereArgs: [id],
        orderBy: 'image_no,chunk_no',
      );
      final parts = <int, BytesBuilder>{};
      final names = <int, String?>{};
      for (final c in chunks) {
        final i = c['image_no'] as int;
        (parts[i] ??= BytesBuilder(copy: false)).add(c['bytes'] as Uint8List);
        names[i] = c['file_name'] as String?;
      }
      return ChatDraft(
        text: row.first['text'] as String,
        images: [
          for (final p in parts.entries)
            PendingChatImage(
              bytes: p.value.takeBytes(),
              fileName: names[p.key],
            ),
        ],
      );
    });
  }

  Future<void> save(
    String id,
    ChatDraft snapshot, {
    required bool imagesChanged,
  }) {
    _volatile[id] = snapshot;
    if (imagesChanged) _imagesDirty.add(id);
    final op = _tail.then((_) async {
      // Coalesce queued keystrokes; don't rewrite photo data when only the text changed.
      if (!identical(_volatile[id], snapshot)) return;
      final writeImages = _imagesDirty.remove(id);
      try {
        final db = await _helper.database;
        await db.transaction((tx) async {
          if (!snapshot.hasContent) {
            await tx.delete(
              'chat_drafts',
              where: 'persona_id=?',
              whereArgs: [id],
            );
            return;
          }
          // UPDATE, not REPLACE: attachments cascade when the parent is deleted.
          if (await tx.update(
                'chat_drafts',
                {'text': snapshot.text},
                where: 'persona_id=?',
                whereArgs: [id],
              ) ==
              0) {
            await tx.insert('chat_drafts', {
              'persona_id': id,
              'text': snapshot.text,
            });
          }
          if (!writeImages) return;
          await tx.delete(
            'draft_image_chunks',
            where: 'persona_id=?',
            whereArgs: [id],
          );
          if (snapshot.images.length > ChatImageStore.maxImagesPerMessage) {
            throw const FormatException('Too many images');
          }
          for (var i = 0; i < snapshot.images.length; i++) {
            final img = snapshot.images[i];
            if (img.bytes.isEmpty ||
                img.bytes.length > ChatImageStore.maxRawFileBytes) {
              throw const FormatException('Invalid image size');
            }
            for (var off = 0; off < img.bytes.length; off += _chunkBytes) {
              final end = (off + _chunkBytes).clamp(0, img.bytes.length);
              await tx.insert('draft_image_chunks', {
                'persona_id': id,
                'image_no': i,
                'chunk_no': off ~/ _chunkBytes,
                'file_name': img.fileName,
                'bytes': Uint8List.sublistView(img.bytes, off, end),
              });
            }
          }
        });
        if (identical(_volatile[id], snapshot)) _volatile.remove(id);
      } catch (_) {
        if (writeImages) _imagesDirty.add(id);
        rethrow;
      }
    });
    _tail = op.catchError((Object _) {});
    return op;
  }

  // Called only after the user turn + draft deletion (or persona deletion) committed.
  void forget(String id) {
    _volatile.remove(id);
    _imagesDirty.remove(id);
  }
}
