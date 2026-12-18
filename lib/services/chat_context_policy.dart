import '../data/models/chat_message.dart';
import '../data/models/context_summary_chunk.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';

/// Keeps raw local history distinct from the model-facing view. Older derived
/// summaries are retained on disk, but no longer trusted after an edit/hide.
class ChatContextPolicy {
  static DateTime? barrier(Persona persona, Iterable<ChatMessage> history) {
    DateTime? inferred = persona.modelContextBarrier;
    for (final message in history) {
      if (message.personaId == persona.id && message.excludedFromContext &&
          message.alternativeToId == null && !message.isLocalCare &&
          (inferred == null || message.effectiveUpdatedAt.isAfter(inferred))) {
        inferred = message.effectiveUpdatedAt;
      }
    }
    return inferred;
  }

  static DateTime? newestBarrier(DateTime? a, DateTime? b) =>
      a == null ? b : (b == null || a.isAfter(b) ? a : b);

  static List<ContextSummaryChunk> summaries(
    List<ContextSummaryChunk> chunks, DateTime? barrier,
  ) => barrier == null ? chunks : chunks.where(
    (c) => c.modelContextBarrier?.millisecondsSinceEpoch == barrier.millisecondsSinceEpoch &&
        !c.createdAt.isBefore(barrier),
  ).toList();

  static Persona persona(
    Persona original, List<ContextSummaryChunk> safeChunks, DateTime? barrier, {QqGroupMember? qqMember}
  ) {
    // Persona summaries and compression watermarks belong to private chats.
    if (qqMember != null) {
      return original.copyWith(conversationSummary: '', clearCompressionWatermark: true,
          clearRollingSummaryAt: true, modelContextBarrier: barrier);
    }
    if (barrier == null) return original;
    final latest = safeChunks.lastOrNull;
    final allowRolling = original.mayUseRollingSummary(barrier);
    return original.copyWith(
      modelContextBarrier: barrier,
      conversationSummary: allowRolling ? original.conversationSummary : '',
      compressedUntilMessageId: latest?.toMessageId,
      compressedUntilTime: latest?.toCreatedAt,
      clearCompressionWatermark: latest == null,
    );
  }

  static List<MemoryItem> memories(
    List<MemoryItem> all, Iterable<ChatMessage> history, DateTime? barrier,
  ) {
    final sources = {for (final m in history) m.id: m};
    return all.where((memory) {
      final source = memory.source;
      if (source == null) return barrier == null || memory.hasMetadata;
      final message = sources[source.messageId];
      if (message == null) return barrier == null;
      return message.personaId == memory.personaId && message.qqMember == memory.qqMember &&
          !message.excludedFromContext && (barrier == null ||
            (source.text.isEmpty ? message.hasImages : message.content.contains(source.text)));
    }).toList();
  }

  static ChatMessage? quoteTarget(
    ChatMessage message, Map<String, ChatMessage> all,
  ) {
    final target = all[message.replyToMessageId];
    return target != null && target.id != message.id &&
        target.personaId == message.personaId && target.qqMember == message.qqMember &&
        !target.createdAt.isAfter(message.createdAt) &&
        target.isModelContextAllowed
        ? target : null;
  }
}
