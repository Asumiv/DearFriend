import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../data/models/memory_item.dart';

/// Shared LLM response cleaning, tolerant JSON extraction, and memory
/// deduplication helpers used by [MemoryExtractor] and [ContextCompressor].
class LlmResponseUtils {
  const LlmResponseUtils._();

  static const int maxPromptMemories = 80;

  static final RegExp _thinkBlockPattern = RegExp(
    r'<think>[\s\S]*?</think>',
    caseSensitive: false,
  );
  static final RegExp _codeFencePattern = RegExp(
    r'```(?:json)?\s*([\s\S]*?)\s*```',
  );
  static final RegExp _dedupPunctPattern = RegExp(
    r'[\s，。！？、,.!?；;：:"“”‘’]+',
  );

  static String stripThinkBlocks(String raw) {
    return raw.replaceAll(_thinkBlockPattern, '').trim();
  }

  static String stripCodeFences(String raw) {
    final trimmed = raw.trim();
    final fenceMatch = _codeFencePattern.firstMatch(trimmed);
    if (fenceMatch != null) {
      return fenceMatch.group(1)!.trim();
    }
    return trimmed;
  }

  static Map<String, dynamic>? tryExtractJsonObject(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      final start = text.indexOf('{');
      final end = text.lastIndexOf('}');
      if (start >= 0 && end > start) {
        try {
          final decoded = jsonDecode(text.substring(start, end + 1));
          if (decoded is Map<String, dynamic>) return decoded;
        } catch (_) {
          return null;
        }
      }
    }
    return null;
  }

  static String normalizeForDedup(String s) {
    return s.toLowerCase().replaceAll(_dedupPunctPattern, '');
  }

  static String formatExistingMemoriesForPrompt(
    List<MemoryItem> existingMemories, {
    int limit = maxPromptMemories,
  }) {
    if (existingMemories.isEmpty) return '（暂无）';
    return existingMemories
        .take(limit)
        .map((e) => '- [${e.category}] ${e.content}')
        .join('\n');
  }

  static List<MemoryItem> parseNewMemories({
    required dynamic rawList,
    required String personaId,
    required List<MemoryItem> existingMemories,
    required Uuid uuid,
    DateTime? now,
  }) {
    if (rawList is! List) return const <MemoryItem>[];

    final existingNormalized = existingMemories
        .map((m) => normalizeForDedup(m.content))
        .toSet();
    final timestamp = now ?? DateTime.now();
    final extracted = <MemoryItem>[];

    for (final item in rawList) {
      if (item is! Map) continue;
      final content = (item['content'] ?? '').toString().trim();
      if (content.length < 2) continue;

      final norm = normalizeForDedup(content);
      if (existingNormalized.contains(norm)) continue;
      existingNormalized.add(norm);

      final rawCat = (item['category'] ?? '其他').toString().trim();
      final category = MemoryItem.categories.contains(rawCat) ? rawCat : '其他';

      extracted.add(
        MemoryItem(
          id: uuid.v4(),
          personaId: personaId,
          content: content,
          category: category,
          enabled: true,
          createdAt: timestamp,
        ),
      );
    }

    return extracted;
  }
}
