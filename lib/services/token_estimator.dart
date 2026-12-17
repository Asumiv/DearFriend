/// Lightweight, zero-dependency token estimator tuned for mixed Chinese,
/// English, punctuation, and code payloads sent to OpenAI-compatible APIs.
class TokenEstimator {
  const TokenEstimator._();

  /// Estimates tokens for a single text string.
  ///
  /// Uses slightly conservative multipliers (~0.68 tokens per CJK/fullwidth
  /// rune, ~0.27 tokens per ASCII/Latin rune) so context budgeting errs on the
  /// safe side of model window limits.
  static int estimateText(String text) => estimateTextUnits(text).ceil();

  /// Additive form for streaming text; only round once at the end.
  static double estimateTextUnits(String text) {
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
    return units;
  }

  /// Conservative token estimate for a single image attachment sent via Vision API.
  static const int estimatedTokensPerImage = 765;

  /// Estimates tokens for a single OpenAI chat message object (plain text or
  /// multimodal content parts).
  static int estimateMessage(Map<String, dynamic> message) {
    final content = message['content'];
    if (content is String) {
      return 4 + estimateText(content);
    }
    if (content is List) {
      var total = 4;
      for (final part in content) {
        if (part is Map) {
          final type = part['type']?.toString();
          if (type == 'image_url') {
            total += estimatedTokensPerImage;
          } else if (part['text'] is String) {
            total += estimateText(part['text'] as String);
          }
        }
      }
      return total;
    }
    return 4;
  }

  /// Estimates total prompt tokens for an OpenAI `messages` payload.
  static int estimateMessages(List<Map<String, dynamic>> messages) {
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
