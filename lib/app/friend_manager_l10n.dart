part of 'app_l10n.dart';

extension FriendManagerL10n on AppL10n {
  String get friendsManage => _pick('管理朋友', '管理朋友', 'Manage friends');
  String get friendsActive => _pick('使用中', '使用中', 'Active');
  String get friendsArchive => _pick('归档', '封存', 'Archive');
  String get friendsArchived => _pick('已归档', '已封存', 'Archived');
  String get friendsRestore => _pick('恢复到列表', '還原到清單', 'Restore to list');
  String get friendsPin => _pick('置顶', '置頂', 'Pin');
  String get friendsUnpin => _pick('取消置顶', '取消置頂', 'Unpin');
  String get friendsMute => _pick('免打扰', '勿擾', 'Do not disturb');
  String get friendsUnmute => _pick('关闭免打扰', '關閉勿擾', 'Turn off do not disturb');
  String get friendsDetails => _pick('分组、备注与标签', '群組、備註與標籤', 'Group, notes and tags');
  String get friendsGroup => _pick('分组', '群組', 'Group');
  String get friendsNoGroup => _pick('未分组', '未分組', 'Ungrouped');
  String get friendsAllGroups => _pick('全部分组', '全部群組', 'All groups');
  String get friendsNote => _pick('备注', '備註', 'Notes');
  String get friendsTags => _pick('标签（用逗号分隔）', '標籤（以逗號分隔）', 'Tags (comma-separated)');
  String get friendsSearch => _pick('搜索姓名、分组、备注或标签', '搜尋姓名、群組、備註或標籤', 'Search name, group, notes or tags');
  String get friendsManual => _pick('手动排序', '手動排序', 'Manual order');
  String get friendsRecent => _pick('最近聊天优先', '最近聊天優先', 'Recent chats first');
  String get friendsSortHint => _pick('置顶优先；手动模式可拖动同一区段。', '置頂優先；手動模式可拖曳同一區段。', 'Pinned friends come first. In manual order, drag within a section.');
  String get friendsArchiveHint => _pick('归档不会删除聊天、记忆或草稿。恢复后可继续聊天。', '封存不會刪除聊天、記憶或草稿。還原後可繼續聊天。', 'Archiving keeps chats, memories and drafts. Restore a friend to continue chatting.');
  String get friendsFileHint => _pick('这些资料不会发送给模型。资料随朋友备份；开启云同步时也会同步。', '這些資料不會傳給模型。資料隨朋友備份；開啟雲端同步時也會同步。', 'These details are never sent to the model. They are included in backups and in cloud sync when enabled.');
  String get friendsMuteHint => _pick('免打扰只暂停主动问候、通知和外部推送，不影响你发起的聊天。', '勿擾只暫停主動問候、通知和外部推播，不影響你發起的聊天。', 'Do not disturb silences check-ins, notifications and outgoing nudges, not conversations you start.');
  String get friendsEmpty => _pick('没有符合条件的朋友', '沒有符合條件的朋友', 'No matching friends');
  String get friendsMove => _pick('拖动排序', '拖曳排序', 'Drag to reorder');
  String get friendsWriteError => _pick('未能保存，请重试。', '未能儲存，請重試。', 'Could not save. Please try again.');
}
