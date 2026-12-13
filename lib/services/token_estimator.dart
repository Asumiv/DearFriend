/// Lightweight, zero-dependency token estimator tuned for mixed Chinese,
/// English, punctuation, and code payloads sent to OpenAI-compatible APIs.
class TokenEstimator {
  const TokenEstimator._();

  /// Estimates tokens for a single text string.
  ///
  /// Uses slightly conservative multipliers (~0.68 tokens per CJK/fullwidth
  /// rune, ~0.27 tokens per ASCII/Latin rune) so context budgeting errs on the
  /// safe side of model window limits.
  static int estimateText(String text) {
    if (text.isEmpty) return 0;
    var units = 0.0;
    for (final rune in text.runes) {
      if (rune >= 0x2E80) {
        units += 0.68;
      } else if (rune <= 0x20) {
        units += 0.15;
      } else {
        units += 0.27;
      }
    }
    return units.ceil();
  }

  /// Estimates tokens for a single OpenAI chat message object.
  static int estimateMessage(Map<String, String> message) {
    final content = message['content'] ?? '';
    return 4 + estimateText(content);
  }

  /// Estimates total prompt tokens for an OpenAI `messages` payload.
  static int estimateMessages(List<Map<String, String>> messages) {
    if (messages.isEmpty) return 0;
    var total = 3; // assistant reply priming overhead
    for (final msg in messages) {
      total += estimateMessage(msg);
    }
    return total;
  }

  /// Formats a token count cleanly for compact UI pills (e.g. `850`, `12.4k`, `128k`).
  static String formatCompact(int tokens) {
    if (tokens < 1000) return '$tokens';
    if (tokens < 100000) {
      final k = tokens / 1000.0;
      final str = k.toStringAsFixed(1);
      return str.endsWith('.0') ? '${str.substring(0, str.length - 2)}k' : '${str}k';
    }
    return '${(tokens / 1000).round()}k';
  }
}
