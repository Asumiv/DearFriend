import 'package:dear_friend/services/im/im_soft_line_breaks.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('folds prose LF and CRLF to one space without altering a mention', () {
    expect(
      normalizeImSoftLineBreaks('@示例用户 第一行 \n  第二行\r\n第三行'),
      '@示例用户 第一行 第二行 第三行',
    );
    expect(
      normalizeImSoftLineBreaks('one\t\r\n two\u3000\n\u00a0three'),
      'one two three',
    );
    expect(normalizeImSoftLineBreaks('one  two'), 'one  two');
    expect(normalizeImSoftLineBreaks('one\n'), 'one\n');
    expect(normalizeImSoftLineBreaks(''), '');
  });

  test('preserves paragraph whitespace, original endings and outer bytes', () {
    const raw = '\n first\nline  \r\n \t\r\nnext\nparagraph\r\nlast\r';
    const expected = '\n first line  \r\n \t\r\nnext paragraph last\r';
    expect(normalizeImSoftLineBreaks(raw), expected);
    expect(normalizeImSoftLineBreaks('a\rb\nc'), 'a\rb c');
    expect(normalizeImSoftLineBreaks('a\n\u3000\nb\nc'), 'a\n\u3000\nb c');
  });

  test('folds backslash breaks but preserves two-space and HTML breaks', () {
    const raw =
        'one  \r\ntwo\\\nthree<BR class="note>here" />\nfour\n'
        'five\t  \r\nsix\nseven<br>\r\neight\nnine';
    const expected =
        'one  \r\ntwo three<BR class="note>here" />\nfour five\t  \r\n'
        'six seven<br>\r\neight nine';
    expect(normalizeImSoftLineBreaks(raw), expected);
    expect(
      normalizeImSoftLineBreaks('before\n<br/> after\ncontinuation'),
      'before\n<br/> after continuation',
    );
  });

  test('preserves headings, list items, and lazy or nested continuations', () {
    const raw =
        'top\nprose\n# ATX\nnext\nline\n\n'
        'Setext\nheading\n===\r\n'
        'after\nheading\n\n'
        '- first\n  continuation\n  - nested\n    nested line\n'
        '  - [x] task\n- second\nlazy continuation\n\n'
        '1. item\n   continuation\n2. item\nlazy continuation\n\n'
        'before\nlist\n3) unusual numbering\nlazy continuation\n\n'
        'end\nprose';
    const expected =
        'top prose\n# ATX\nnext line\n\n'
        'Setext\nheading\n===\r\n'
        'after heading\n\n'
        '- first\n  continuation\n  - nested\n    nested line\n'
        '  - [x] task\n- second\nlazy continuation\n\n'
        '1. item\n   continuation\n2. item\nlazy continuation\n\n'
        'before list\n3) unusual numbering\nlazy continuation\n\n'
        'end prose';
    expect(normalizeImSoftLineBreaks(raw), expected);
  });

  test('preserves blockquotes, tables, and blank-line boundaries', () {
    const raw =
        'intro\nprose\n> quote line\n> another\nlazy continuation\n\n'
        '| name | value |\r\n|:-----|------:|\r\n| a | b |\n'
        '| c | d |\n\n'
        'outro\nprose';
    const expected =
        'intro prose\n> quote line\n> another\nlazy continuation\n\n'
        '| name | value |\r\n|:-----|------:|\r\n| a | b |\n'
        '| c | d |\n\n'
        'outro prose';
    expect(normalizeImSoftLineBreaks(raw), expected);
  });

  test('preserves closed, nested, unterminated and indented code blocks', () {
    const raw =
        'before\nfence\n'
        '~~~lang\r\nline 1\nline 2\r\n~~~\n'
        'after\nfence\n\n'
        '    indented\n    code\n\n'
        '> \x60\x60\x60text\n> quote code\n> still code\n> \x60\x60\x60\n\n'
        'before\nunterminated\n'
        '\x60\x60\x60text\nfirst code\r\nsecond code\n'
        '  \x60\x60\nnot a closing fence\nlast line';
    const expected =
        'before fence\n'
        '~~~lang\r\nline 1\nline 2\r\n~~~\n'
        'after fence\n\n'
        '    indented\n    code\n\n'
        '> \x60\x60\x60text\n> quote code\n> still code\n> \x60\x60\x60\n\n'
        'before unterminated\n'
        '\x60\x60\x60text\nfirst code\r\nsecond code\n'
        '  \x60\x60\nnot a closing fence\nlast line';
    expect(normalizeImSoftLineBreaks(raw), expected);
    expect(
      normalizeImSoftLineBreaks('a\n    code\n    rows\nb\nc'),
      'a\n    code\n    rows\nb c',
    );
  });

  test('keeps line endings inside inline code, HTML and link titles', () {
    const raw =
        'plain\nprose \x60code\nspan\x60\nanother line\n'
        '<!-- comment\ncontinues --> and [label](https://example.invalid '
        '"multi\r\nline")\nend';
    const expected =
        'plain prose \x60code\nspan\x60 another line\n'
        '<!-- comment\ncontinues --> and [label](https://example.invalid '
        '"multi\r\nline") end';
    expect(normalizeImSoftLineBreaks(raw), expected);
  });

  test('keeps deliberate pacing boundaries without disabling nearby prose', () {
    const raw =
        '段落\n继续\n ||| \r\n新段\n继续\n\n'
        'ordinary\nlines\nsplit|||intentionally\nlast\npart';
    const expected =
        '段落 继续\n ||| \r\n新段 继续\n\n'
        'ordinary lines\nsplit|||intentionally\nlast part';
    expect(normalizeImSoftLineBreaks(raw), expected);
    expect(normalizeImSoftLineBreaks(expected), expected);
  });
}
