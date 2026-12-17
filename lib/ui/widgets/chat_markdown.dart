import 'dart:convert';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';
import 'chat_reading_body.dart';

/// Let the same Markdown parser that lays out tables, quotes, and lists decide
/// what is really a fenced block. Do not split/reparse the prose around fences:
/// reference links, nested blocks and inline backticks must retain their scope.
class ChatMarkdown extends StatelessWidget {
  const ChatMarkdown({
    super.key,
    required this.data,
    required this.styleSheet,
    this.literalUserStyle,
  });

  final String data;
  final MarkdownStyleSheet styleSheet;
  final TextStyle? literalUserStyle;

  static bool mayContainFence(String source) =>
      source.contains('```') || source.contains('~~~');

  @override
  Widget build(BuildContext context) {
    final hasFence = mayContainFence(data);
    // A user's own prose has always been literal. Recognizing one code block
    // must not reinterpret the rest of their message as headings, links, etc.
    if (literalUserStyle case final userStyle?) {
      final spans = <({int start, int end, md.Element node})>[];
      if (hasFence) {
        final syntax = _ChatFenceSyntax(
          data,
          onBlock: (start, end, node) {
            spans.add((start: start, end: end, node: node));
          },
        );
        md.Document(
          blockSyntaxes: [syntax],
          extensionSet: md.ExtensionSet.gitHubFlavored,
          encodeHtml: false,
        ).parseLines(const LineSplitter().convert(data));
      }
      if (spans.isEmpty) return SelectableText(data, style: userStyle);
      final parts = <Widget>[];
      var cursor = 0;
      final blocks = _CodeBuilder(styleSheet);
      for (final span in spans) {
        if (cursor < span.start) {
          parts.add(Text(data.substring(cursor, span.start), style: userStyle));
        }
        parts.add(blocks.codeBlock(context, span.node)!);
        cursor = span.end;
      }
      if (cursor < data.length) {
        parts.add(Text(data.substring(cursor), style: userStyle));
      }
      return SelectionArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: parts,
        ),
      );
    }
    return SelectionArea(
      child: MarkdownBody(
        data: data,
        selectable: false, // material_ui owns the selection toolbar.
        styleSheet: styleSheet,
        blockSyntaxes: hasFence ? [_ChatFenceSyntax(data)] : null,
        builders: hasFence
            ? {_ChatFenceSyntax.tag: _CodeBuilder(styleSheet)}
            : const {},
      ),
    );
  }
}

class _ChatFenceSyntax extends md.FencedCodeBlockSyntax {
  _ChatFenceSyntax(this.source, {this.onBlock});

  final void Function(int start, int end, md.Element node)? onBlock;

  static const tag = 'dearfriend-code';
  final String source;
  // The Markdown package removes line endings before block parsing. Most
  // documents are uniform; only mixed-EOL input needs original line positions.
  late final _lineBreaks = RegExp(r'\r\n|\r|\n').allMatches(source).toList();
  late final _eol = _uniformEol();
  final _positions = Expando<Map<md.Line, int>>();
  int _sourceCursor = 0;
  md.Document? _lastDocument;
  static final _containerPrefix = RegExp(r'^[\s0-9.)>+*\-]*$');

  String? _uniformEol() {
    if (!source.contains('\r')) return '\n';
    final first = _lineBreaks.first[0]!;
    return _lineBreaks.every((m) => m[0] == first) ? first : null;
  }

  int _sourceStart(md.BlockParser parser, int start, int end) {
    if (parser.parentSyntax == null) return start;
    // Container parsers remove their own prefixes (e.g. "> " from a quote).
    // Locate the complete fence, not just a coincidental line of code.
    final lines = parser.lines;
    for (
      var pos = _sourceCursor;
      pos + end - start <= _lineBreaks.length + 1;
      pos++
    ) {
      var match = true;
      for (var j = start; j < end; j++) {
        final i = pos + j - start;
        final a = i == 0 ? 0 : _lineBreaks[i - 1].end;
        final b = i == _lineBreaks.length
            ? source.length
            : _lineBreaks[i].start;
        final original = source.substring(a, b);
        final stripped = lines[j].content;
        if (!original.endsWith(stripped) ||
            !_containerPrefix.hasMatch(
              original.substring(0, original.length - stripped.length),
            )) {
          match = false;
          break;
        }
      }
      if (match) return pos;
    }
    return -1;
  }

  @override
  md.Node parse(md.BlockParser parser) {
    if (!identical(_lastDocument, parser.document)) {
      _sourceCursor = 0;
      _lastDocument = parser.document;
    }
    final positions = _positions[parser] ??= {
      for (var i = 0; i < parser.lines.length; i++) parser.lines[i]: i,
    };
    final start = positions[parser.current]!;
    final opening = pattern.firstMatch(parser.current.content)!;
    final marker =
        opening.namedGroup('backtick') ?? opening.namedGroup('tilde')!;
    final pre = super.parse(parser) as md.Element;
    final end = parser.isDone
        ? parser.lines.length
        : positions[parser.current]!;
    // CommonMark accepts unterminated fences, including a partial streaming
    // reply. Render it normally but don't offer to copy an unfinished block.
    final last = pattern.firstMatch(parser.lines[end - 1].content);
    final close = last?.namedGroup('backtick') ?? last?.namedGroup('tilde');
    final info =
        last?.namedGroup('backtickInfo') ?? last?.namedGroup('tildeInfo');
    if (end <= start + 1 ||
        close == null ||
        !close.startsWith(marker) ||
        info == null ||
        info.trim().isNotEmpty) {
      return pre;
    }

    final eol = _eol;
    final pos = eol != null && onBlock == null
        ? -1
        : _sourceStart(parser, start, end);
    if (pos >= 0) _sourceCursor = pos + end - start;
    final raw = StringBuffer();
    for (var i = start + 1; i < end - 1; i++) {
      raw.write(parser.lines[i].content);
      raw.write(eol ?? (pos < 0 ? '\n' : _lineBreaks[pos + i - start][0]!));
    }
    final code = pre.children!.single as md.Element;
    final result = md.Element.empty(tag)
      ..attributes['source'] = raw.toString()
      ..attributes['display'] = code.textContent
      ..attributes['language'] =
          code.attributes['class']?.replaceFirst('language-', '') ?? '';
    if (onBlock != null && pos >= 0) {
      final closing = pos + end - start - 1;
      onBlock!(
        pos == 0 ? 0 : _lineBreaks[pos - 1].end,
        closing < _lineBreaks.length ? _lineBreaks[closing].end : source.length,
        result,
      );
    }
    return result;
  }
}

class _CodeBuilder extends MarkdownElementBuilder {
  _CodeBuilder(this.style);
  final MarkdownStyleSheet style;

  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) => codeBlock(context, element);

  Widget? codeBlock(BuildContext context, md.Element element) {
    final raw = element.attributes['source'];
    if (raw == null) return null;
    final language = element.attributes['language'] ?? '';
    final display = element.attributes['display']!;
    return DecoratedBox(
      decoration: style.codeblockDecoration!,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 2, 6, 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    language,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: CladeFonts.mono(
                      context,
                      size: 11,
                      color: context.warm.muted,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: context.l10n.copyCodeBlock,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.copy_rounded,
                    size: 15,
                    color: context.warm.muted,
                  ),
                  onPressed: () => copyChatText(context, raw),
                ),
              ],
            ),
            SingleChildScrollView(
              primary: false,
              scrollDirection: Axis.horizontal,
              child: Text(
                display.endsWith('\n')
                    ? display.substring(0, display.length - 1)
                    : display,
                style: style.code,
                softWrap: false,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
