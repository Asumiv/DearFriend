import 'dart:math';

/// Splits a model reply into natural short chat bubbles and computes
/// human-like typing pauses between them.
class PacingEngine {
  static final RegExp _explicitSplitPattern = RegExp(
    r'\s*(?:\|\|\||｜{3})\s*',
  );

  /// Splits [rawReply] into ordered message segments.
  ///
  /// - Never splits content containing fenced code blocks (` ``` `).
  /// - Respects explicit `|||` delimiters first.
  /// - Falls back to gentle paragraph splitting only when the reply looks like
  ///   casual multi-paragraph chat (no lists/headings/code) and stays concise.
  static List<String> splitReply(String rawReply, {bool enabled = true}) {
    final trimmed = rawReply.trim();
    if (trimmed.isEmpty) return const [];
    if (!enabled) return [trimmed];

    // Protect fenced code blocks from ever being broken apart.
    if (trimmed.contains('```')) {
      return [trimmed.replaceAll(_explicitSplitPattern, '\n\n').trim()];
    }

    if (_explicitSplitPattern.hasMatch(trimmed)) {
      final parts = trimmed
          .split(_explicitSplitPattern)
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (parts.isNotEmpty) {
        return _capSegments(parts, maxBubbles: 5);
      }
    }

    // Gentle fallback: if the model used blank lines between short conversational
    // sentences (no markdown lists/headings), split into up to 4 bubbles.
    final looksStructured = RegExp(
      r'^(?:#{1,6}\s|[-*+]\s|\d+\.\s|>|\|)',
      multiLine: true,
    ).hasMatch(trimmed);

    if (!looksStructured && trimmed.length <= 260) {
      final paragraphs = trimmed
          .split(RegExp(r'\n\s*\n'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (paragraphs.length >= 2 && paragraphs.length <= 4) {
        return paragraphs;
      }
    }

    return [trimmed];
  }

  /// Calculates a natural typing delay before showing the [index]-th bubble.
  static Duration computeTypingDelay(String text, {required int index}) {
    final len = text.trim().length;
    if (index == 0) {
      // First bubble appears briskly so the app feels responsive.
      final ms = min(750, max(220, 180 + len * 12));
      return Duration(milliseconds: ms);
    }
    // Subsequent bubbles simulate typing speed (~35ms/char, clamped to 550ms..1900ms).
    final ms = min(1900, max(550, 380 + len * 32));
    return Duration(milliseconds: ms);
  }

  static List<String> _capSegments(List<String> parts, {required int maxBubbles}) {
    if (parts.length <= maxBubbles) return parts;
    final head = parts.sublist(0, maxBubbles - 1);
    final tail = parts.sublist(maxBubbles - 1).join('\n');
    return [...head, tail];
  }
}
