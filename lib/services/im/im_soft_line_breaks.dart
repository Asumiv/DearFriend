import 'package:markdown/markdown.dart' as md;

/// Folds ordinary prose wraps for a plain-text IM route without reserializing
/// Markdown. Only the whitespace around confirmed soft breaks changes.
String normalizeImSoftLineBreaks(String raw) {
  if (!raw.contains('\n')) return raw;

  final lines = <_SourceLine>[];
  var start = 0;
  for (final match in _lineEnding.allMatches(raw)) {
    lines.add(
      _SourceLine(
        raw.substring(start, match.start),
        index: lines.length,
        contentEnd: match.start,
        breakEnd: match.end,
        hasLf: raw.codeUnitAt(match.end - 1) == 0x0a,
      ),
    );
    start = match.end;
  }
  if (start < raw.length) {
    lines.add(
      _SourceLine(
        raw.substring(start),
        index: lines.length,
        contentEnd: raw.length,
        breakEnd: raw.length,
        hasLf: false,
      ),
    );
  }
  if (lines.length < 2) return raw;

  final prose = _TopLevelProse();
  final softBreaks = _SoftBreaks();
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    inlineSyntaxes: [softBreaks],
    encodeHtml: false,
  );
  final parser = md.BlockParser(lines, document);
  // Keep the normal syntax precedence. In particular, a paragraph candidate
  // can instead become a Setext heading. Nested list and quote parsers keep
  // their own normal paragraph handlers and are never edited.
  final paragraphIndex = parser.blockSyntaxes.indexWhere(
    (syntax) => syntax is md.ParagraphSyntax,
  );
  if (paragraphIndex < 0) return raw;
  parser.blockSyntaxes[paragraphIndex] = prose;

  final output = StringBuffer();
  var copiedTo = 0;
  try {
    parser.parseLines();
    for (final (from, to, paragraph) in prose.ranges) {
      softBreaks.offsets.clear();
      document.parseInline(paragraph);
      var inlineOffset = -1;
      var insidePossibleList = false;
      for (var i = from; i < to - 1; i++) {
        final left = lines[i];
        final right = lines[i + 1];
        inlineOffset += left.content.length + 1;

        // An ordered list starting above 1 does not interrupt a Markdown
        // paragraph. Keep those possible lists and lazy continuations anyway.
        insidePossibleList |= _listMarker.hasMatch(left.content);
        if (!left.hasLf ||
            !softBreaks.offsets.contains(inlineOffset) ||
            insidePossibleList ||
            _listMarker.hasMatch(right.content) ||
            _indent.hasMatch(left.content) ||
            _indent.hasMatch(right.content) ||
            left.content.contains('|||') ||
            right.content.contains('|||')) {
          continue;
        }

        var beforeEnd = left.content.length;
        var hardSpace = false;
        while (beforeEnd > 0 &&
            _isHorizontal(left.content.codeUnitAt(beforeEnd - 1))) {
          beforeEnd--;
          if (left.content.codeUnitAt(beforeEnd) == 0x20 &&
              beforeEnd > 0 &&
              left.content.codeUnitAt(beforeEnd - 1) == 0x20) {
            hardSpace = true;
          }
        }
        var afterStart = 0;
        while (afterStart < right.content.length &&
            _isHorizontal(right.content.codeUnitAt(afterStart))) {
          afterStart++;
        }
        final before = left.content.substring(0, beforeEnd);
        final after = right.content.substring(afterStart);
        if (before.isEmpty ||
            after.isEmpty ||
            hardSpace ||
            before.endsWith(r'\') ||
            _htmlBreakAtEnd.hasMatch(before) ||
            _htmlBreakAtStart.hasMatch(after)) {
          continue;
        }
        final editStart = left.contentEnd - (left.content.length - beforeEnd);
        output
          ..write(raw.substring(copiedTo, editStart))
          ..write(' ');
        copiedTo = left.breakEnd + afterStart;
      }
    }
  } catch (_) {
    // Unusual input or a parser failure must not block delivery, or send a
    // partially rewritten message.
    return raw;
  }
  if (copiedTo == 0) return raw;
  output.write(raw.substring(copiedTo));
  return output.toString();
}

final _lineEnding = RegExp(r'\r\n|\r|\n');
bool _isHorizontal(int char) =>
    char == 0x0009 ||
    char == 0x0020 ||
    char == 0x00a0 ||
    char == 0x1680 ||
    (char >= 0x2000 && char <= 0x200a) ||
    char == 0x202f ||
    char == 0x205f ||
    char == 0x3000;

final _listMarker = RegExp(r'^[ \t]*(?:[-+*]|\d{1,9}[.)])(?:[ \t]|$)');
final _indent = RegExp(r'^(?: {4}| {0,3}\t)');
const _htmlBreak = r'''<br(?=[ \t/>])(?:[^<>"']|"[^"]*"|'[^']*')*>''';
final _htmlBreakAtStart = RegExp('^$_htmlBreak', caseSensitive: false);
final _htmlBreakAtEnd = RegExp('$_htmlBreak\$', caseSensitive: false);

class _SourceLine extends md.Line {
  _SourceLine(
    super.content, {
    required this.index,
    required this.contentEnd,
    required this.breakEnd,
    required this.hasLf,
  });

  final int index;
  final int contentEnd;
  final int breakEnd;
  final bool hasLf;
}

class _TopLevelProse extends md.ParagraphSyntax {
  final ranges = <(int, int, String)>[];

  @override
  md.Node? parse(md.BlockParser parser) {
    final start = (parser.current as _SourceLine).index;
    final node = super.parse(parser);
    final end = parser.isDone
        ? parser.lines.length
        : (parser.current as _SourceLine).index;
    if (node is md.Element && node.tag == 'p' && end - start > 1) {
      ranges.add((start, end, node.children!.single.textContent));
    }
    return node;
  }
}

class _SoftBreaks extends md.InlineSyntax {
  _SoftBreaks() : super(r'\n', startCharacter: 0x0a);

  final offsets = <int>{};

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    // Hard breaks, inline code, and multiline HTML or link destinations
    // consume their own LF before the parser can match it here.
    offsets.add(match.start);
    parser.addNode(md.Text('\n'));
    return true;
  }
}
