import 'package:dear_friend/services/assistant_reply_text.dart';
import 'package:dear_friend/services/pacing_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('fresh answer renders both lines with exactly one ASCII space', () {
    const raw = '你骂人连名字都打不对\n智商低的是你';
    const expected = '你骂人连名字都打不对 智商低的是你';
    expect(AssistantReplyText.preview(raw), expected);
    expect(AssistantReplyText.complete(raw), expected);
    expect(AssistantReplyText.prepareParts(raw).single.text, expected);
    expect(
      AssistantReplyText.prepareParts(raw, enabled: false).single.text,
      expected,
    );
    expect(AssistantReplyText.complete(' \t\r\n$raw\r\n  '), expected);
  });

  test('preview reevaluates Markdown as a later chunk completes its block', () {
    const prose = 'first\nsecond';
    expect(AssistantReplyText.preview(prose), 'first second');
    expect(AssistantReplyText.preview('$prose\n==='), '$prose\n===');
    expect(AssistantReplyText.preview('  prose\n'), '  prose\n');
    expect(AssistantReplyText.complete('  prose\n'), 'prose');
    expect(AssistantReplyText.prepareParts(' \r\n\t'), isEmpty);
    expect(AssistantReplyText.joinParts(const []), isEmpty);
  });

  test('a single chat bubble uses spaces for wrapped and merged sentences', () {
    const lines = ['你是复读机吗', '一天天只会这一句', '滚远点 别碍眼'];
    const expected = '你是复读机吗 一天天只会这一句 滚远点 别碍眼';
    for (final separator in ['\n', '\r\n', '\\\n', '\\\r\n', ' \\\n  ']) {
      final raw = lines.join(separator);
      expect(AssistantReplyText.preview(raw), expected);
      expect(AssistantReplyText.complete(raw), expected);
      expect(AssistantReplyText.prepareParts(raw).single.text, expected);
    }
    for (final separator in [' ||| ', ' ｜｜｜ ', '\n\n']) {
      final parts = AssistantReplyText.prepareParts(lines.join(separator));
      expect(parts.map((part) => part.text), lines);
      expect(AssistantReplyText.joinParts(parts), expected);
    }
    const code = 'inline \x60a\\\nb\x60\nnext';
    expect(AssistantReplyText.complete(code), 'inline \x60a\\\nb\x60 next');
  });

  test('merged chat fragments use spaces only inside the overflow bubble', () {
    const raw =
        'One\nline\n|||\r\nTwo\r\nline ||| Three ｜｜｜ Four ||| Five\nline ||| Six';
    final parts = AssistantReplyText.prepareParts(raw);
    expect(parts.map((p) => p.text), [
      'One line',
      'Two line',
      'Three',
      'Four',
      'Five line',
      'Six',
    ]);
    final groups = PacingEngine.groupParts(parts, maxBubbles: 4);
    expect(groups.map(AssistantReplyText.joinParts), [
      'One line',
      'Two line',
      'Three',
      'Four Five line Six',
    ]);
    expect(AssistantReplyText.complete('Start ||| end'), 'Start ||| end');
  });

  test(
    'authored paragraph separators survive joining without normalization',
    () {
      const second = 'second\r\nline';
      const separator = '\r\n \t\r\n';
      const raw = 'first\nline$separator$second';
      final parts = AssistantReplyText.prepareParts(raw);
      expect(parts.map((p) => p.text), ['first line', 'second line']);
      expect(parts.last.separatorBefore, separator);
      expect(
        AssistantReplyText.joinParts(parts, preserveParagraphs: true),
        'first line'
        '$separator'
        'second line',
      );
    },
  );

  test('keeps an explicitly paced list together alongside prose bubbles', () {
    const raw =
        'Good morning\nDrink some water ||| - First thing\n- Second thing ||| '
        'Rest a bit\r\nthen head out';
    final parts = AssistantReplyText.prepareParts(raw);
    expect(parts.map((p) => p.text), [
      'Good morning Drink some water',
      '- First thing\n- Second thing',
      'Rest a bit then head out',
    ]);
    expect(
      AssistantReplyText.joinParts(
        PacingEngine.groupParts(parts, maxBubbles: 2).last,
      ),
      '- First thing\n- Second thing\nRest a bit then head out',
    );
  });

  test('paces a real explicit marker outside inline code and a link', () {
    const first = 'Tap \x60save\x60 or [open](https://example.invalid)';
    const second = 'Everything is ready';
    final parts = AssistantReplyText.prepareParts('$first ||| $second');
    expect(parts.map((p) => p.text), [first, second]);
  });

  test(
    'does not pace across fenced, indented, escaped or inline code syntax',
    () {
      const fence = '\x60\x60\x60';
      const fencedBody = '\r\nif a ||| b:\r\n    result()\r\n';
      for (final delimiter in [fence, '~~~']) {
        final body = '$delimiter$fencedBody$delimiter';
        final single = AssistantReplyText.prepareParts(
          'before\nfence\n\n$body\n\nremains\nhere  \n',
        ).single;
        expect(single.text, 'before fence\n\n$body\n\nremains here');
      }
      const indented = '    alpha ||| beta\r\n    next-line  \r\n';
      expect(AssistantReplyText.complete('\r\n$indented'), indented);
      expect(AssistantReplyText.prepareParts(indented).single.text, indented);
      const mixed = 'description \x60a ||| b\x60\ncontinued';
      // The shared normalizer leaves line endings adjacent to a delimiter
      // candidate untouched even when pacing determines the marker is literal.
      expect(AssistantReplyText.prepareParts(mixed).single.text, mixed);
      const unfinished = '$fence\nabc ||| def  \n';
      expect(AssistantReplyText.complete(unfinished), unfinished);
      for (final literal in [
        r'literal \||| remains',
        'quoted "|||" stays',
        'raw a |||| b',
        'click [a ||| b](https://example.invalid)',
        'click [a](https://example.invalid "b ||| c") now',
      ]) {
        expect(AssistantReplyText.prepareParts(literal).single.text, literal);
      }
    },
  );

  test('lists, tables, blockquotes, and hard breaks stay intact', () {
    const example =
        'before\nprose  \nkeep hard\n\n'
        '> quote ||| literal\n> stays here\n\n'
        'name | value\n--- | ---\na | b\n\n'
        '01) item\n    continuation\n\n'
        'down\nhere';
    const expected =
        'before prose  \nkeep hard\n\n'
        '> quote ||| literal\n> stays here\n\n'
        'name | value\n--- | ---\na | b\n\n'
        '01) item\n    continuation\n\n'
        'down here';
    expect(AssistantReplyText.prepareParts(example).single.text, expected);
  });
}
