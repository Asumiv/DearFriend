import 'package:markdown/markdown.dart' as md;

import 'im/im_soft_line_breaks.dart';
import 'pacing_engine.dart';

/// Formats fresh assistant-generated text, never user messages or old history.
abstract final class AssistantReplyText {
  /// Each preview is computed from the accumulated raw provider response. A
  /// later chunk can complete a hard break or change a Markdown block's kind.
  static String preview(String raw) => normalizeImSoftLineBreaks(raw);

  /// Keeps the usual outer trim for prose without unindenting a code block.
  static String complete(String raw) => _trimPadding(preview(raw));

  /// Split raw prose first. Folding a joined reply would erase the distinction
  /// between a prose wrap and a deliberately authored bubble boundary.
  static List<PacingReplyPart> prepareParts(String raw, {bool enabled = true}) {
    if (raw.trim().isEmpty) return const [];
    if (!enabled || _needsSinglePart(raw)) {
      return [PacingReplyPart(complete(raw))];
    }
    return [
      for (final part in PacingEngine.splitReplyParts(raw))
        PacingReplyPart(
          complete(part.text),
          separatorBefore: part.separatorBefore,
        ),
    ];
  }

  /// Merge short chat fragments into one bubble without inserting line breaks.
  /// Keep Markdown blocks on their own lines and preserve authored paragraphs
  /// when a channel sends the complete reply as one message.
  static String joinParts(
    List<PacingReplyPart> prepared, {
    bool preserveParagraphs = false,
  }) {
    if (prepared.length == 1) return prepared.single.text;
    final output = StringBuffer();
    var previousBlock = false;
    for (var i = 0; i < prepared.length; i++) {
      final part = prepared[i];
      final block = _fallbackWouldSplitBlock.hasMatch(part.text) ||
          _blockMayContainLiteralDelimiters.hasMatch(part.text);
      if (i > 0) {
        final keepBreak = previousBlock || block ||
            (preserveParagraphs && part.separatorBefore != '\n');
        output.write(keepBreak ? part.separatorBefore : ' ');
      }
      output.write(part.text);
      previousBlock = block;
    }
    return output.toString();
  }

  // The legacy pacer cannot distinguish a marker in Markdown syntax from an
  // authored pacing marker. For block structures or a mixture of literal and
  // pacing markers, favor preserving the entire source over splitting it.
  static bool _needsSinglePart(String raw) {
    if (_blockMayContainLiteralDelimiters.hasMatch(raw)) return true;
    if (!_delimiter.hasMatch(raw)) return _fallbackWouldSplitBlock.hasMatch(raw);
    if (_quotedOrOverlongDelimiter.hasMatch(raw)) return true;
    if (!_potentialInlineSyntax.hasMatch(raw)) return false;

    final expected = _delimiter.allMatches(raw).length;
    try {
      final nodes = md.Document(
        extensionSet: md.ExtensionSet.gitHubFlavored,
        inlineSyntaxes: [_PacingDelimiter()],
        encodeHtml: false,
      ).parseInline(raw);
      // Delimiters consumed by escapes, code spans or URL syntax are not
      // matched at all. Markers nested in link text or emphasis must also
      // stay put so a split does not break their enclosing syntax.
      return nodes.whereType<_PacingMarker>().length != expected;
    } catch (_) {
      return true;
    }
  }

  static final _delimiter = RegExp(r'[|]{3}|｜{3}');
  static final _quotedOrOverlongDelimiter = RegExp(
    r'[|]{4,}|｜{4,}|["\x27“‘](?:[|]{3}|｜{3})["\x27”’]',
  );
  static final _potentialInlineSyntax = RegExp(r'[\x60<\[*_~\\]');
  static final _blockMayContainLiteralDelimiters = RegExp(
    r'\x60{3,}|~~~'
    r'|(?:^|[\r\n])(?:(?: {4}| {0,3}\t)[ \t]*[^ \t\r\n]| {0,3}(?:'
    r'>|\|(?!\|\|)|<(?:/?[a-zA-Z]|!|\?)|:?-+:?[ \t]*\|))',
  );

  // A standalone list/heading isn't a reason to ignore explicit markers:
  // the author can deliberately place an intact list between two bubbles.
  // It is a reason to avoid heuristic splitting on paragraph whitespace.
  static final _fallbackWouldSplitBlock = RegExp(
    r'(?:^|[\r\n]) {0,3}(?:'
    r'#|[-+*][ \t\r\n]|\d{1,9}[.)][ \t\r\n]|[-=]+[ \t]*(?=[\r\n]|$))',
  );

  static final _blankLinePrefix = RegExp(r'^(?:[ \t]*(?:\r\n?|\n))*');
  static final _indentOrFence = RegExp(
    r'^(?: {4}| {0,3}\t| {0,3}(?:\x60{3,}|~{3,}))',
  );
  static final _lineEnd = RegExp(r'[\r\n]');
  static final _fence = RegExp(r'^ {0,3}(\x60{3,}|~{3,})([^\r\n]*)');

  static String _trimPadding(String source) {
    final withoutBlankPrefix = source.substring(
      _blankLinePrefix.firstMatch(source)!.end,
    );
    final left = _indentOrFence.hasMatch(withoutBlankPrefix)
        ? withoutBlankPrefix
        : withoutBlankPrefix.trimLeft();
    final right = left.trimRight();
    if (right.isEmpty || right.length == left.length) return right;

    // Aside from ordinary outer padding, keep trailing characters on an
    // indented code line or in an unfinished top-level fence. Also leave the
    // rest of an unfinished fence untouched for stopped streamed replies.
    final lastLine = right.substring(_lastLineStart(right));
    if (_indentOrFence.hasMatch(lastLine) && !_fence.hasMatch(lastLine)) {
      return left;
    }
    if (left.contains('\x60\x60\x60') || left.contains('~~~')) {
      String? open;
      for (final line in right.split(_lineEnd)) {
        final fence = _fence.firstMatch(line);
        if (fence == null) continue;
        final marker = fence.group(1)!;
        final suffix = fence.group(2)!;
        if (open == null) {
          // A backtick fence info string cannot itself contain a backtick.
          if (!marker.startsWith('\x60') || !suffix.contains('\x60')) {
            open = marker;
          }
        } else if (marker.startsWith(open) && suffix.trim().isEmpty) {
          open = null;
        }
      }
      if (open != null) return left;
    }
    return right;
  }

  static int _lastLineStart(String text) {
    final lf = text.lastIndexOf('\n');
    final cr = text.lastIndexOf('\r');
    return (lf > cr ? lf : cr) + 1;
  }
}

class _PacingMarker extends md.Element {
  _PacingMarker() : super.empty('pacing-marker');
}

class _PacingDelimiter extends md.InlineSyntax {
  _PacingDelimiter() : super(r'[|]{3}|｜{3}');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(_PacingMarker());
    return true;
  }
}
