part of 'app_l10n.dart';

final _englishChatDate = DateFormat.yMMMd('en_US');

extension ChatTimeL10n on AppL10n {
  String get messageTimeTitle => _pick('消息时间', '訊息時間', 'Message times');
  String get messageTimeHint => _pick(
    '选择何时显示时间。日期始终保留。',
    '選擇何時顯示時間。日期一律保留。',
    'Choose when to show the time. Dates are always shown.',
  );

  String messageTimeOption(MessageTimeMode mode) => switch (mode) {
    MessageTimeMode.interval => _pick(
      '间隔 5 分钟时',
      '間隔 5 分鐘時',
      'After a 5-minute gap',
    ),
    MessageTimeMode.everyMessage => _pick('每条消息', '每則訊息', 'Every message'),
    MessageTimeMode.hidden => _pick('隐藏时间', '隱藏時間', 'Hide times'),
  };

  String chatDateLabel(DateTime timestamp) {
    final date = timestamp.toLocal();
    if (language == AppLanguage.en) return _englishChatDate.format(date);
    return '${date.year}年${date.month}月${date.day}日';
  }

  String chatTimeLabel(DateTime timestamp) {
    final time = timestamp.toLocal();
    return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  }
}
