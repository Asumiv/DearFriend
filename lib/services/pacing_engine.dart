import 'dart:math';

/// Original content plus the authored separator before this bubble.
class PacingReplyPart {
  const PacingReplyPart(
    this.text, {
    this.separatorBefore = '',
    this.preserveLineBreaks = false,
  });

  final String text;
  final String separatorBefore;

  /// The leading indentation can disappear during legacy outer trimming.
  /// Keep its internal line breaks when the original could be a code block.
  final bool preserveLineBreaks;
}

/// Splits a model reply into natural short chat bubbles and computes
/// human-like typing pauses between them.
class PacingEngine {
  static const maxBubbles = 4;
  static final _random = Random();

  /// Draw once per reply so retries and delivery use the same bubble count.
  static int pickTarget() => 1 + _random.nextInt(maxBubbles);

  static final RegExp _explicitSplitPattern = RegExp(r'\s*(?:\|\|\||｜{3})\s*');
  static final _explicitMarker = RegExp(r'\|\|\||｜{3}');
  static final _initialIndent = RegExp(r'^(?: {4}| {0,3}\t)');
  static final _blankLinePrefix = RegExp(r'^(?:[ \t]*(?:\r\n|\r|\n))*');

  static bool _startsIndented(String source) {
    final first = _blankLinePrefix.firstMatch(source)!.end;
    return _initialIndent.hasMatch(source.substring(first));
  }

  /// Splits [rawReply] into ordered message segments.
  ///
  /// - Never splits content containing fenced code blocks (` ``` `).
  /// - Respects explicit `|||` delimiters first.
  /// - Falls back to gentle paragraph splitting only when the reply looks like
  ///   casual multi-paragraph chat (no lists/headings/code) and stays concise.
  static List<String> splitReply(String rawReply, {bool enabled = true}) =>
      groupParts(
        splitReplyParts(rawReply, enabled: enabled),
        maxBubbles: maxBubbles,
      ).map(joinForHistory).toList(growable: false);

  /// The same split rules before any last-bubble overflow join. Keeping the
  /// pieces separate lets delivery distinguish added boundaries from prose.
  static List<PacingReplyPart> splitReplyParts(
    String rawReply, {
    bool enabled = true,
  }) {
    final trimmed = rawReply.trim();
    if (trimmed.isEmpty) return const [];
    if (!enabled) {
      return [
        PacingReplyPart(trimmed, preserveLineBreaks: _startsIndented(rawReply)),
      ];
    }

    // Protect fenced code blocks from ever being broken apart.
    if (trimmed.contains('```')) {
      return [
        PacingReplyPart(
          trimmed.replaceAll(_explicitSplitPattern, '\n\n').trim(),
          preserveLineBreaks: _startsIndented(rawReply),
        ),
      ];
    }

    if (_explicitSplitPattern.hasMatch(trimmed)) {
      final parts = <PacingReplyPart>[];
      for (final piece in rawReply.split(_explicitMarker)) {
        final text = piece.trim();
        if (text.isEmpty) continue;
        parts.add(
          PacingReplyPart(
            text,
            separatorBefore: parts.isEmpty ? '' : '\n',
            preserveLineBreaks: _startsIndented(piece),
          ),
        );
      }
      if (parts.isNotEmpty) return parts;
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
      if (paragraphs.length >= 2 && paragraphs.length <= maxBubbles) {
        var previousEnd = 0;
        final parts = <PacingReplyPart>[];
        for (final paragraph in paragraphs) {
          final start = trimmed.indexOf(paragraph, previousEnd);
          final separator = trimmed.substring(previousEnd, start);
          parts.add(
            PacingReplyPart(
              paragraph,
              separatorBefore: separator,
              preserveLineBreaks: _startsIndented(
                parts.isEmpty ? rawReply : separator + paragraph,
              ),
            ),
          );
          previousEnd = start + paragraph.length;
        }
        return parts;
      }
    }

    return [
      PacingReplyPart(trimmed, preserveLineBreaks: _startsIndented(rawReply)),
    ];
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

  /// Last groups include every overflow piece, without losing their identity.
  static List<List<PacingReplyPart>> groupParts(
    List<PacingReplyPart> parts, {
    required int maxBubbles,
  }) {
    assert(maxBubbles > 0);
    final separate = parts.length <= maxBubbles ? parts.length : maxBubbles - 1;
    return [
      for (var i = 0; i < separate; i++) [parts[i]],
      if (separate < parts.length) parts.sublist(separate),
    ];
  }

  /// Retains the legacy join for raw, unformatted splits. Newly generated
  /// assistant output preserves explicit source boundaries after formatting.
  static String joinForHistory(List<PacingReplyPart> parts) =>
      parts.map((part) => part.text).join('\n');
}
