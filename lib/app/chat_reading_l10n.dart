import 'app_l10n.dart';

extension ChatReadingL10n on AppL10n {
  String get chatUnreadBoundary => switch (language) {
    AppLanguage.zhHans => '新消息',
    AppLanguage.zhHant => '新訊息',
    AppLanguage.en => 'New messages',
  };

  String chatUnreadJump(int count) => switch (language) {
    AppLanguage.zhHans => '$count 条新消息',
    AppLanguage.zhHant => '$count 則新訊息',
    AppLanguage.en => count == 1 ? '1 new message' : '$count new messages',
  };

  String get backToReading => switch (language) {
    AppLanguage.zhHans => '返回阅读位置',
    AppLanguage.zhHant => '返回閱讀位置',
    AppLanguage.en => 'Back to reading',
  };
}
