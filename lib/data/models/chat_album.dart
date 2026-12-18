/// One local image attachment and the exact message that displays it.
class ChatAlbumEntry {
  const ChatAlbumEntry({
    required this.messageId,
    required this.path,
    required this.createdAt,
    required this.attachmentIndex,
  });

  final String messageId;
  final String path;
  final DateTime createdAt;

  /// Zero-based position in the source message's displayed attachments.
  final int attachmentIndex;
}

/// An opaque continuation from a single friend's album. Pass it back unchanged.
class ChatAlbumCursor {
  const ChatAlbumCursor({
    required this.personaId,
    required this.messageId,
    required this.createdAtMillis,
    required this.rowId,
    this.nextAttachmentIndex,
  });

  final String personaId;
  final String messageId;
  final int createdAtMillis;
  final int rowId;
  final int? nextAttachmentIndex;
}

class ChatAlbumPage {
  const ChatAlbumPage({required this.entries, this.nextCursor});

  final List<ChatAlbumEntry> entries;

  /// Null at the end. Severely malformed old records can yield a short page
  /// with a continuation so any one read still only examines a bounded range.
  final ChatAlbumCursor? nextCursor;
}
