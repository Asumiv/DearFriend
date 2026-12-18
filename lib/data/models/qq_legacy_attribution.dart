import 'chat_message.dart';
import 'context_summary_chunk.dart';
import 'memory_item.dart';
import 'persona.dart';

/// Old QQ source tags identify the transport, not whether it was a group or
/// direct message. Preserve bodies, but don't reuse old derived records as
/// private model context. Only call with one snapshot before merging it with
/// newer data, so unrelated/new derivations don't get marked by association.
({List<Persona> personas, List<MemoryItem> memories})
protectLegacyQqAttribution({
  required List<Persona> personas,
  required List<ChatMessage> messages,
  required List<MemoryItem> memories,
  required List<ContextSummaryChunk> summaries,
  bool legacyFormat = true,
  Set<String> previouslyGuarded = const {},
}) {
  final affected = <String>{
    ...previouslyGuarded,
    for (final persona in personas)
      if (persona.qqLegacyGuarded) persona.id,
    for (final message in messages)
      if (message.isUnattributedQq) message.personaId,
    for (final memory in memories)
      if (memory.qqLegacyUnsafe) memory.personaId,
  };
  if (!legacyFormat) {
    // A protected snapshot's authors already rederived its safe records.
    // The guard still applies when a programmatic payload omits that marker.
    affected.removeAll(
      personas.where((p) => p.qqLegacyGuarded).map((p) => p.id),
    );
  }
  if (affected.isEmpty) return (personas: personas, memories: memories);

  final largestSummaryBarrier = <String, int>{};
  for (final chunk in summaries) {
    if (!affected.contains(chunk.personaId)) continue;
    final barrier = chunk.modelContextBarrier?.millisecondsSinceEpoch ?? 0;
    if (barrier > (largestSummaryBarrier[chunk.personaId] ?? 0)) {
      largestSummaryBarrier[chunk.personaId] = barrier;
    }
  }
  Persona protect(Persona persona) {
    if (!affected.contains(persona.id)) return persona;
    // Advance past every carried summary stamp. No wall clock assumption and
    // no loss of old text: existing model policies ignore mismatched stamps.
    final oldBarrier = [
      0,
      persona.modelContextBarrier?.millisecondsSinceEpoch ?? 0,
      persona.rollingSummaryBarrier?.millisecondsSinceEpoch ?? 0,
      largestSummaryBarrier[persona.id] ?? 0,
    ].reduce((a, b) => a > b ? a : b);
    return persona.copyWith(
      qqLegacyGuarded: true,
      modelContextBarrier: DateTime.fromMillisecondsSinceEpoch(oldBarrier + 1),
    );
  }

  return (
    personas: personas.map(protect).toList(growable: false),
    memories: [
      for (final item in memories)
        if (item.qqMember == null && affected.contains(item.personaId))
          item.copyWith(qqLegacyUnsafe: true)
        else
          item,
    ],
  );
}
