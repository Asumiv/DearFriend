part of 'app_l10n.dart';

extension CareL10n on AppL10n {
  String get careTitle => _pick('事件跟进', '事件跟進', 'Event follow-ups');
  String get careDetect =>
      _pick('识别这位朋友的新约定', '辨識這位朋友的新約定', 'Suggest follow-ups for this friend');
  String get careConsent => _pick(
    '只在本机识别新聊天中的明确事件。每件事都要单独允许，且只在应用内问候一次。关闭后会清除所有待跟进事项。',
    '只在本機辨識新聊天中的明確事件。每件事都要單獨允許，且只在應用程式內問候一次。關閉後會清除所有待跟進事項。',
    'Look for clearly dated events in new in-app messages, on this device only. Each needs your permission for one in-app check-in. Turning this off clears pending events.',
  );
  String get careReview =>
      _pick('查看跟进建议', '查看跟進建議', 'Review follow-up suggestion');
  String get careChangeTime =>
      _pick('更改跟进时间', '更改跟進時間', 'Change check-in time');
  String get careInvalidTime => _pick(
    '请选择事件之后的未来时间。',
    '請選擇事件之後的未來時間。',
    'Choose a future time after the event.',
  );
  String get careHours => _pick('可联系时段', '可聯絡時段', 'Contact window');
  String get careHoursHint => _pick(
    '使用设备本地时间。起止相同表示全天；全局休息时段仍然优先。',
    '使用裝置本地時間。起訖相同表示全天；全域休息時段仍然優先。',
    'Uses local device time. Matching hours mean all day. Global quiet hours still take priority.',
  );
  String get careFrom => _pick('从', '從', 'From');
  String get careUntil => _pick('至', '至', 'Until');
  String get careQueue => _pick('待跟进事项', '待跟進事項', 'Upcoming follow-ups');
  String get careNone =>
      _pick('没有待跟进事项。', '沒有待跟進事項。', 'No upcoming follow-ups.');
  String get careProposed => _pick('待允许', '待允許', 'Needs permission');
  String get careApproved => _pick('已允许', '已允許', 'Scheduled');
  String get careAllow => _pick('允许跟进一次', '允許跟進一次', 'Allow one check-in');
  String get careWhen => _pick('最早跟进', '最早跟進', 'Check in after');
  String get carePolicy => _pick(
    '仅在应用运行时处理。没有回复不会重复问候；错过一天的跟进会跳过。',
    '僅在應用程式執行時處理。沒有回覆不會重複問候；錯過一天的跟進會略過。',
    'Checked while the app is running. No repeat nudges without a reply; check-ins more than a day late are skipped.',
  );
  String get careError => _pick(
    '未能读取或保存设置，请重试。',
    '未能讀取或儲存設定，請重試。',
    'Could not load or save these settings. Please try again.',
  );
  String kindLabel(CareKind kind) => switch (kind) {
    CareKind.interview => _pick('面试', '面試', 'Interview'),
    CareKind.exam => _pick('考试', '考試', 'Exam'),
    CareKind.presentation => _pick('演讲', '演講', 'Presentation'),
    CareKind.appointment => _pick('就诊', '就診', 'Appointment'),
    CareKind.meeting => _pick('会议', '會議', 'Meeting'),
  };
  String careGreeting(CareKind kind) => switch (kind) {
    CareKind.interview => _pick(
      '之前提到的面试还顺利吗？希望你能歇一歇。',
      '之前提到的面試還順利嗎？希望你能歇一歇。',
      'How did your interview go? I hope you get a moment to unwind.',
    ),
    CareKind.exam => _pick(
      '考完试感觉怎么样？希望接下来能轻松一点。',
      '考完試感覺怎麼樣？希望接下來能輕鬆一點。',
      'How are you feeling after your exam? I hope you can take a breather.',
    ),
    CareKind.presentation => _pick(
      '之前说的演讲还顺利吗？',
      '之前說的演講還順利嗎？',
      'How did your presentation go?',
    ),
    CareKind.appointment => _pick(
      '之前说的预约还顺利吗？希望一切安好。',
      '之前說的預約還順利嗎？希望一切安好。',
      'How did your appointment go? I hope all is well.',
    ),
    CareKind.meeting => _pick(
      '之前提到的会议怎么样？',
      '之前提到的會議怎麼樣？',
      'How did that meeting you mentioned go?',
    ),
  };
}
