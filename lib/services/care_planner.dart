import '../data/models/care_event.dart';

/// Intentionally small local recognizer. Ambiguous dates, cancellations and
/// questions aren't appointments. Never scans history or calls a model.
class CarePlanner {
  static final _kinds = <CareKind, RegExp>{
    CareKind.interview: RegExp(r'面[试試]|\binterview\b', caseSensitive: false),
    CareKind.exam: RegExp(r'考[试試]|\bexam\b', caseSensitive: false),
    CareKind.presentation: RegExp(
      r'演[讲講]|答[辩辯]|\bpresentation\b',
      caseSensitive: false,
    ),
    CareKind.appointment: RegExp(
      r'就[诊診]|看[医醫]生|\bappointment\b',
      caseSensitive: false,
    ),
    CareKind.meeting: RegExp(
      r'[开開][会會]|[会會][议議]|\bmeeting\b',
      caseSensitive: false,
    ),
  };
  static final _reject = RegExp(
    r"[?？]|取消|不去|不用|不参|不參|没有|沒有|如果|假如|可能|改期|延期|推迟|推遲|朋友|同事|他|她|\b(cancel\w*|not|if|might|maybe|friend|he|she)\b|n't",
    caseSensitive: false,
  );

  static CareEvent? recognize(String id, String text, DateTime writtenAt) {
    if (text.length > 600 || _reject.hasMatch(text)) return null;
    final kinds = _kinds.entries.where((e) => e.value.hasMatch(text));
    if (kinds.length != 1) return null;
    final date = RegExp(
      r'今天|明天|后天|後天|\btoday\b|\btomorrow\b',
      caseSensitive: false,
    ).allMatches(text);
    if (date.length != 1) return null;
    final day = date.single.group(0)!.toLowerCase();
    final offset = switch (day) {
      '今天' || 'today' => 0,
      '后天' || '後天' => 2,
      _ => 1,
    };
    final time = writtenAt.toLocal();
    final cn = RegExp(
      r'(凌晨|早上|早晨|上午|中午|下午|傍晚|晚上)?\s*([0-9]{1,2}|[零一二两兩三四五六七八九十]{1,3})\s*[点點时時](半|[0-9]{1,2}分)?',
    ).allMatches(text);
    final en = RegExp(
      r'\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b',
      caseSensitive: false,
    ).allMatches(text);
    final clock24 = RegExp(r'\b([01]?\d|2[0-3]):([0-5]\d)\b').allMatches(text);
    int h;
    int m;
    if (cn.length == 1 && en.isEmpty && clock24.isEmpty) {
      final match = cn.single;
      h = _number(match.group(2)!);
      final min = match.group(3);
      m = min == '半' ? 30 : int.tryParse(min?.replaceAll('分', '') ?? '') ?? 0;
      final part = match.group(1);
      if (h > 23 || (part != null && (h < 1 || h > 12))) return null;
      // Unqualified 1–11 o'clock has two plausible interpretations.
      if (part == null && h > 0 && h < 12) return null;
      if (['下午', '傍晚', '晚上'].contains(part) && h < 12) h += 12;
      if (part == '中午' && h < 8) h += 12;
      if (part == '凌晨' && h == 12) h = 0;
    } else if (en.length == 1 && cn.isEmpty && clock24.length <= 1) {
      final match = en.single;
      if (clock24.isNotEmpty && clock24.single.start != match.start) {
        return null;
      }
      h = int.parse(match.group(1)!);
      if (h < 1 || h > 12) return null;
      h = h % 12 + (match.group(3)!.toLowerCase() == 'pm' ? 12 : 0);
      m = int.tryParse(match.group(2) ?? '') ?? 0;
    } else if (clock24.length == 1 && cn.isEmpty && en.isEmpty) {
      h = int.parse(clock24.single.group(1)!);
      m = int.parse(clock24.single.group(2)!);
    } else {
      return null;
    }
    if (h < 0 || m > 59) return null;
    final event = DateTime(time.year, time.month, time.day + offset, h, m);
    if (!event.isAfter(time)) return null;
    final after = event.add(const Duration(hours: 2));
    final noon = DateTime(event.year, event.month, event.day, 12);
    return CareEvent(
      sourceId: id,
      kind: kinds.single.key,
      eventAt: event,
      dueAt: after.isBefore(noon) ? noon : after,
    );
  }

  static int _number(String s) {
    final digit = int.tryParse(s);
    if (digit != null) return digit;
    const digits = '零一二三四五六七八九';
    final z = s.replaceAll('两', '二').replaceAll('兩', '二');
    if (z.length == 1 && z != '十') return digits.indexOf(z);
    final p = z.split('十');
    if (p.length != 2 || p.any((v) => v.length > 1)) return -1;
    final a = p.first.isEmpty ? 1 : digits.indexOf(p.first);
    final b = p.last.isEmpty ? 0 : digits.indexOf(p.last);
    return a < 0 || b < 0 ? -1 : a * 10 + b;
  }
}
