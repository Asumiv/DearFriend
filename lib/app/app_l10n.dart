import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../data/models/api_provider.dart';
import '../data/models/care_event.dart';
import '../data/models/memory_item.dart';
import '../services/openai_chat_service.dart' show MemoryReplyIssue;
import 'app_state.dart';

import '../services/sync/cloud_sync_engine.dart';
import '../services/sync/cloud_sync_transport.dart';

part 'care_l10n.dart';
part 'chat_time_l10n.dart';
part 'chat_album_l10n.dart';
part 'provider_routing_l10n.dart';
part 'friend_manager_l10n.dart';
part 'sync_review_l10n.dart';

enum AppLanguage {
  zhHans('zh_hans', '简体中文', Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans')),
  zhHant('zh_hant', '繁體中文', Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')),
  en('en', 'English', Locale('en'));

  const AppLanguage(this.code, this.nativeLabel, this.locale);

  final String code;
  final String nativeLabel;
  final Locale locale;

  static AppLanguage fromCode(String? code) {
    return switch (code) {
      'zh_hant' => AppLanguage.zhHant,
      'en' => AppLanguage.en,
      _ => AppLanguage.zhHans,
    };
  }
}

/// Lightweight, zero-codegen localization catalog for DearFriend (zh-Hans / zh-Hant / en).
class AppL10n {
  const AppL10n(this.language);

  final AppLanguage language;

  static const AppL10n zhHans = AppL10n(AppLanguage.zhHans);
  static const AppL10n zhHant = AppL10n(AppLanguage.zhHant);
  static const AppL10n en = AppL10n(AppLanguage.en);

  static AppL10n of(AppLanguage lang) => switch (lang) {
        AppLanguage.zhHans => zhHans,
        AppLanguage.zhHant => zhHant,
        AppLanguage.en => en,
      };

  String _pick(String hans, String hant, String english) => switch (language) {
        AppLanguage.zhHans => hans,
        AppLanguage.zhHant => hant,
        AppLanguage.en => english,
      };

  // ---------------------------------------------------------------------------
  // Common actions
  // ---------------------------------------------------------------------------
  String get cancel => _pick('取消', '取消', 'Cancel');
  String get save => _pick('保存', '儲存', 'Save');
  String get edit => _pick('编辑', '編輯', 'Edit');
  String get delete => _pick('删除', '刪除', 'Delete');
  String get close => _pick('关闭', '關閉', 'Close');
  String get back => _pick('返回', '返回', 'Back');
  String get copy => _pick('复制', '複製', 'Copy');
  String get copiedToClipboard =>
      _pick('已复制到剪贴板', '已複製到剪貼簿', 'Copied to clipboard');
  String get all => _pick('全部', '全部', 'All');
  String get current => _pick('当前', '目前', 'Active');
  String get defaultBadge => _pick('默认', '預設', 'Default');
  String get moreActions => _pick('更多操作', '更多操作', 'More actions');

  // ---------------------------------------------------------------------------
  // Navigation & Masthead
  // ---------------------------------------------------------------------------
  String get navChat => _pick('对话', '對話', 'Chat');
  String get navFriends => _pick('朋友', '朋友', 'Friends');
  String get navMemory => _pick('记忆', '記憶', 'Memory');
  String get navSettings => _pick('设置', '設定', 'Settings');

  String get quickJumpHint => _pick('快速跳转…', '快速跳轉…', 'Quick jump…');
  String get quickSearchTooltip => _pick('快速搜索', '快速搜尋', 'Quick search');
  String get friendsListTooltip => _pick('朋友列表', '朋友列表', 'Friends list');
  String get noApiWarningTooltip => _pick(
        '尚未配置 API 接口，点击前往设置',
        '尚未設定 API 介面，點擊前往設定',
        'No API provider configured. Open Settings',
      );
  String get switchToLightTooltip =>
      _pick('切换为暖纸浅色', '切換為暖紙淺色', 'Switch to light theme');
  String get switchToDarkTooltip =>
      _pick('切换为炭黑暗色', '切換為炭黑暗色', 'Switch to dark theme');
  String get collapseSidebarTooltip =>
      _pick('收起侧栏', '收合側欄', 'Collapse sidebar');
  String get expandSidebarTooltip =>
      _pick('展开侧栏', '展開側欄', 'Expand sidebar');

  // ---------------------------------------------------------------------------
  // Command Palette
  // ---------------------------------------------------------------------------
  String get palettePlaceholder => _pick(
        '搜索聊天记录、朋友、记忆和快捷操作…',
        '搜尋聊天紀錄、朋友、記憶和快捷操作…',
        'Search chats, friends, memories and actions…',
      );
  String get searchChats => _pick('聊天记录', '聊天紀錄', 'Messages');
  String get searchImages => _pick('图片', '圖片', 'Images');
  String get searchImageHint =>
      _pick('搜索图片配文…', '搜尋圖片說明…', 'Search image captions…');
  String get searchAllFriends => _pick('所有朋友', '所有朋友', 'All friends');
  String get searchDates => _pick('日期范围', '日期範圍', 'Date range');
  String get clearSearchDates =>
      _pick('清除日期范围', '清除日期範圍', 'Clear date range');
  String get searchMore => _pick('查看更多', '查看更多', 'Show more');
  String get searchFailed =>
      _pick('搜索失败，点击重试', '搜尋失敗，點擊重試', 'Search failed. Tap to retry');
  String get searchUnavailable =>
      _pick('这条记录已不可用', '這筆紀錄已無法使用', 'This entry is no longer available');
  String get backToLatest =>
      _pick('回到最新消息', '回到最新訊息', 'Back to latest');
  String get paletteEmpty =>
      _pick('没有找到匹配的结果', '沒有找到相符的結果', 'No matching results');
  String get paletteGroupFriends => _pick('朋友对话', '朋友對話', 'Friends');
  String get paletteGroupWorkspaces => _pick('工作区', '工作區', 'Workspaces');
  String get paletteGroupActions => _pick('快捷操作', '快捷操作', 'Quick Actions');
  String get paletteSwitchChatSub =>
      _pick('点击切换对话', '點擊切換對話', 'Switch to this conversation');
  String get paletteChatSub =>
      _pick('回到当前聊天画布', '回到目前聊天畫布', 'Return to active chat');
  String get paletteFriendsTitle => _pick('朋友画廊', '朋友畫廊', 'Friends Gallery');
  String get paletteFriendsSub => _pick(
        '浏览、编辑或新建朋友角色',
        '瀏覽、編輯或建立朋友角色',
        'Browse, edit, or create personas',
      );
  String get paletteMemoryTitle => _pick('长期记忆', '長期記憶', 'Long-Term Memory');
  String get paletteMemorySub => _pick(
        '查看前情摘要与透明记忆库',
        '檢視前情摘要與透明記憶庫',
        'Inspect conversation summary and memories',
      );
  String get paletteSettingsTitle => _pick('全局设置', '全域設定', 'Global Settings');
  String get paletteSettingsSub => _pick(
        '管理 API 接口、主题、语言与备份',
        '管理 API 介面、主題、語言與備份',
        'Configure APIs, theme, language & backups',
      );
  String get paletteNewFriendSub => _pick(
        '自定义人设、头像与节奏',
        '自訂人設、頭像與節奏',
        'Customize persona, avatar & pacing',
      );
  String get paletteSwitchLightTitle =>
      _pick('切换到暖纸浅色主题', '切換至暖紙淺色主題', 'Switch to Warm Paper Light');
  String get paletteSwitchDarkTitle =>
      _pick('切换到炭黑暗色主题', '切換至炭黑暗色主題', 'Switch to Warm Charcoal Dark');
  String get paletteThemeToggleSub =>
      _pick('即时切换全局视觉风格', '即時切換全域視覺風格', 'Toggle color scheme immediately');

  // ---------------------------------------------------------------------------
  // Chat Workspace & Sidebar
  // ---------------------------------------------------------------------------
  String get newFriendTooltip => _pick('新建朋友', '新增朋友', 'New friend');
  String get unconfiguredApi => _pick('未配置 API', '未設定 API', 'No API configured');
  String get unconfiguredApiLong =>
      _pick('未配置 API 接口', '未設定 API 介面', 'No API provider configured');
  String get tapToConfigureApi =>
      _pick('点击前往设置配置接口', '點擊前往設定介面', 'Open Settings to configure');
  String get typingNow => _pick('正在输入中…', '正在輸入中…', 'Typing…');
  String typingIndicatorText(String name) =>
      _pick('$name 正在输入…', '$name 正在輸入…', '$name is typing…');
  String get showImmediately => _pick('立即显示', '立即顯示', 'Show now');

  String memoryBadgeCount(int count) =>
      _pick('$count 条记忆', '$count 則記憶', '$count memories');
  String get editPersona => _pick('编辑人设', '編輯人設', 'Edit persona');
  String get manageLongTermMemory =>
      _pick('管理长期记忆', '管理長期記憶', 'Manage long-term memory');
  String get apiAndGlobalSettings =>
      _pick('API 与全局设置', 'API 與全域設定', 'API & global settings');
  String get clearChatHistory => _pick('清空聊天记录', '清空聊天紀錄', 'Clear chat history');
  String apiBannerMessage(String personaName) => _pick(
        '接入你自己的 OpenAI、Anthropic 或 Gemini API 后，就可以和 $personaName 开始聊天了。',
        '接入你自己的 OpenAI、Anthropic 或 Gemini API 後，就可以和 $personaName 開始聊天了。',
        'Add your OpenAI, Anthropic, or Gemini API key in Settings to start chatting with $personaName.',
      );
  String get goConfigure => _pick('去配置', '去設定', 'Configure');

  String get noPersonaTitle => _pick('还没有朋友角色', '還沒有朋友角色', 'No friends yet');
  String get noPersonaSubtitle => _pick(
        '创建你的第一位聊天伙伴，开启一段自然有温度的对话。',
        '建立你的第一位聊天夥伴，開啟一段自然有溫度的對話。',
        'Create your first chat companion to start a warm conversation.',
      );
  String get createFirstFriend =>
      _pick('创建第一位朋友', '建立第一位朋友', 'Create first friend');

  String clearChatTitle(String name) =>
      _pick('清空与「$name」的聊天记录？', '清空與「$name」的聊天紀錄？', 'Clear chat with "$name"?');
  String get clearChatSubtitle => _pick(
        '长期记忆库将被完整保留',
        '長期記憶庫將被完整保留',
        'Long-term memories will be preserved',
      );
  String get clearChatBody => _pick(
        '这会清除聊天记录和前情摘要。长期记忆仍会保留，但无法再打开原消息。',
        '這會清除聊天紀錄與前情摘要。長期記憶仍會保留，但無法再開啟原訊息。',
        'This clears messages and the conversation summary. Long-term memories remain, but their original messages can no longer be opened.',
      );
  String get confirmClear => _pick('确认清空', '確認清空', 'Clear chat');
  String get chatClearedToast => _pick('聊天记录已清空', '聊天紀錄已清空', 'Chat cleared');
  String get pressBackAgainToExit => _pick(
        '再按一次返回退出应用',
        '再按一次返回退出應用程式',
        'Press back again to exit',
      );
  String get windowMinimizeTooltip => _pick('最小化', '最小化', 'Minimize');
  String get windowMaximizeTooltip => _pick('最大化', '最大化', 'Maximize');
  String get windowRestoreTooltip => _pick('向下还原', '還原視窗', 'Restore');
  String get windowCloseTooltip => _pick('关闭', '關閉', 'Close');

  // ---------------------------------------------------------------------------
  // Composer & Message Bubble
  // ---------------------------------------------------------------------------
  String composerHint(String name) =>
      _pick('和 $name 聊点什么…', '和 $name 聊點什麼…', 'Write to $name…');
  String get pacingHumanized => _pick('拟人分段', '擬人分段', 'Humanized');
  String get pacingStream => _pick('流式单段', '串流單段', 'Streaming');
  String get pacingHumanizedTooltip => _pick(
        '拟人分段：日常聊天随机回复 1～4 句（点击切换）',
        '擬人分段：日常聊天隨機回覆 1～4 句（點擊切換）',
        'Humanized pacing randomly varies replies from 1 to 4 sentences (click to toggle)',
      );
  String get pacingStreamTooltip => _pick(
        '标准流式模式：单段实时流式输出（点击切换）',
        '標準串流模式：單段即時串流輸出（點擊切換）',
        'Standard streaming: single live-streamed reply (click to toggle)',
      );
  String get draftBadge => _pick('草稿', '草稿', 'Draft');
  String get draftSaveFailed => _pick('草稿未能保存到设备，请勿关闭应用。', '草稿未能儲存到裝置，請勿關閉應用程式。', 'Could not save this draft on the device. Keep the app open.');
  String get switchSendShortcut => _pick('切换发送快捷键', '切換傳送快速鍵', 'Change send shortcut');
  String get ctrlEnterHint => _pick('Ctrl+Enter 发送 · Enter 换行', 'Ctrl+Enter 發送 · Enter 換行', 'Ctrl+Enter to send · Enter for newline');
  String get retryLastReply => _pick('重试上次回复', '重試上次回覆', 'Retry last reply');
  String get providerVisionUnavailable => _pick(
    '图片识别暂不可用；没有交给聊天模型。',
    '圖片辨識暫不可用；沒有交給聊天模型。',
    'Image recognition was unavailable. The chat model did not receive the images.',
  );

  String get sendFailedLocal => _pick('发送失败，草稿已保留。', '傳送失敗，草稿已保留。', 'Could not send. Your draft was kept.');
  String get composerDesktopHint => _pick(
        'Enter 发送 · Shift+Enter 换行',
        'Enter 發送 · Shift+Enter 換行',
        'Enter to send · Shift+Enter for newline',
      );
  String get stopGenerating => _pick('停止生成', '停止生成', 'Stop generating');
  String get sendDesktopTooltip =>
      _pick('发送 (Enter)', '發送 (Enter)', 'Send (Enter)');
  String get sendMobileTooltip => _pick('发送', '發送', 'Send');

  String get copyContent => _pick('复制内容', '複製內容', 'Copy message');
  String get regenerateReply => _pick('重新生成回复', '重新生成回覆', 'Regenerate reply');
  String get regenerate => _pick('重新生成', '重新生成', 'Regenerate');
  String get chatQuoteReply => _pick('引用回复', '引用回覆', 'Quote reply');
  String get chatFavorite => _pick('收藏消息', '收藏訊息', 'Favorite message');
  String get chatUnfavorite => _pick('取消收藏', '取消收藏', 'Remove favorite');
  String get chatFavorites => _pick('收藏与置顶', '收藏與置頂', 'Favorites and pinned');
  String get chatNoFavorites => _pick('还没有收藏或置顶的消息。', '尚未收藏或置頂訊息。', 'No favorite or pinned messages yet.');
  String get chatPin => _pick('置顶消息', '置頂訊息', 'Pin message');
  String get chatUnpin => _pick('取消置顶', '取消置頂', 'Unpin message');
  String get chatSaveMemory => _pick('存为长期记忆', '存為長期記憶', 'Save as long-term memory');
  String get chatMemorySaved => _pick('已保存为长期记忆', '已儲存為長期記憶', 'Saved as long-term memory');
  String get chatExclude => _pick('从模型上下文排除', '從模型上下文排除', 'Exclude from model context');
  String get chatInclude => _pick('恢复模型上下文', '恢復模型上下文', 'Include in model context');
  String get chatLocalOnly => _pick('仅在本地显示', '僅本機顯示', 'Kept out of model context');
  String get chatExcludedHint => _pick(
    '消息仍保留在聊天记录中，不会用于后续模型请求。已发送过的请求无法撤回。',
    '訊息仍保留於聊天紀錄，不會用於後續模型請求。已傳送的請求無法撤回。',
    'The message stays in chat and is omitted from future model requests. Earlier requests cannot be recalled.',
  );
  String get chatQuoteUnavailable => _pick('引用原消息不可用', '引用原訊息無法查看', 'Quoted message unavailable');
  String get chatImageAttachment => _pick('图片消息', '圖片訊息', 'Image message');
  String get chatEditMessage => _pick('编辑消息', '編輯訊息', 'Edit message');
  String get chatAlternative => _pick('备选回复', '備選回覆', 'Alternative reply');
  String get chatAlternativeReady => _pick(
    '已创建备选回复，保留原回复。', '已建立備選回覆，保留原回覆。',
    'Alternative created. The original reply was kept.',
  );
  String get chatRegenerateNote => _pick(
    '使用这条回复之前的对话生成一个备选版本，保留原回复及后续消息。',
    '使用這則回覆之前的對話產生備選版本，保留原回覆及後續訊息。',
    'Generate an alternative from earlier messages without changing the original or later messages.',
  );
  String get chatBranch => _pick('从这里创建分支', '從這裡建立分支', 'Branch from here');
  String get chatBranchHint => _pick(
    '复制截止此处的消息到一个新的独立会话，原聊天不会更改。',
    '複製到這裡的訊息到新的獨立對話，原聊天不會變更。',
    'Copy messages up to this point into a new conversation without changing the original.',
  );
  String chatBranchName(String name) => _pick('$name · 分支', '$name · 分支', '$name · Branch');
  String get chatSelect => _pick('多选消息', '多選訊息', 'Select messages');
  String chatSelected(int count) => _pick('已选 $count 条', '已選 $count 則', '$count selected');
  String get chatSelectAll => _pick('全选', '全選', 'Select all');
  String get chatExportUser => _pick('我', '我', 'Me');
  String get chatExport => _pick('导出聊天', '匯出聊天', 'Export chat');
  String get chatExportText => _pick('导出为文本', '匯出為文字', 'Export as text');
  String get chatExportImage => _pick('导出聊天长图', '匯出聊天長圖', 'Export long image');
  String get chatExportTooLong => _pick(
    '长图超过尺寸限制，请选择较少的消息后再导出。',
    '長圖超過尺寸限制，請選較少的訊息再匯出。',
    'The image exceeds the size limit. Select fewer messages and try again.',
  );
  String get chatExportDone => _pick('聊天已导出', '聊天已匯出', 'Chat exported');
  String chatDeleteSelected(int count) => _pick('删除 $count 条消息？', '刪除 $count 則訊息？', 'Delete $count selected messages?');
  String get chatDeleteSelectedHint => _pick(
    '只删除所选消息。此操作无法撤消。',
    '只刪除所選訊息。此操作無法復原。',
    'Only the selected messages will be removed. This cannot be undone.',
  );
  String get chatManageFailed => _pick(
    '操作未完成，消息可能已变动。', '操作未完成，訊息可能已變動。',
    'Could not complete the action. The message may have changed.',
  );

  String get deleteMessage => _pick('删除此条消息', '刪除此則訊息', 'Delete message');

  String formatFriendlyTime(DateTime dt, {DateTime? now}) {
    final current = now ?? DateTime.now();
    final today = DateTime(current.year, current.month, current.day);
    final date = DateTime(dt.year, dt.month, dt.day);
    final diffDays = today.difference(date).inDays;
    final hm = DateFormat('HH:mm').format(dt);

    if (language == AppLanguage.en) {
      if (diffDays == 0) return 'Today $hm';
      if (diffDays == 1) return 'Yesterday $hm';
      if (dt.year == current.year) {
        return DateFormat('MMM d, HH:mm').format(dt);
      }
      return DateFormat('yyyy-MM-dd HH:mm').format(dt);
    }

    if (diffDays == 0) return _pick('今天 $hm', '今天 $hm', 'Today $hm');
    if (diffDays == 1) return _pick('昨天 $hm', '昨天 $hm', 'Yesterday $hm');
    if (dt.year == current.year) {
      return DateFormat('M月d日 HH:mm').format(dt);
    }
    return DateFormat('yyyy年M月d日 HH:mm').format(dt);
  }

  // ---------------------------------------------------------------------------
  // Friends Gallery
  // ---------------------------------------------------------------------------
  List<String> get heroPrompts => switch (language) {
        AppLanguage.zhHans => const [
            '今天想和谁聊聊？',
            '找一位老朋友，慢慢说会儿话。',
            '把今天的小事，留给懂你的人听。',
            '不必着急，这里随时有人在。',
            '挑一位合拍的伙伴，从一句问候开始。',
          ],
        AppLanguage.zhHant => const [
            '今天想和誰聊聊？',
            '找一位老朋友，慢慢說會兒話。',
            '把今天的小事，留給懂你的人聽。',
            '不必著急，這裡隨時有人在。',
            '挑一位合拍的夥伴，從一句問候開始。',
          ],
        AppLanguage.en => const [
            'Who would you like to talk to today?',
            'Catch up with an old friend, at your own pace.',
            'Share the little moments of your day.',
            'No rush — someone is always here to listen.',
            'Pick a companion and start with a simple hello.',
          ],
      };

  String get friendsGallerySubtitle => _pick(
        '每位朋友都有独立的人设、聊天节奏、绑定模型与隔离的长期记忆库。',
        '每位朋友都有獨立的人設、聊天節奏、綁定模型與隔離的長期記憶庫。',
        'Each friend has an independent persona, reply pacing, model binding, and isolated memory bank.',
      );
  String get createNewFriend => _pick('创建新朋友', '建立新朋友', 'New friend');
  String get newFriendCardTitle => _pick('新建一位朋友', '新增一位朋友', 'Create a friend');
  String get newFriendCardSubtitle => _pick(
        '自由设定性格、称呼与开场白',
        '自由設定性格、稱呼與開場白',
        'Customize personality, nickname & greeting',
      );
  String get unboundApiTag => _pick('未绑定接口', '未綁定介面', 'No API bound');
  String nicknameTag(String nick) =>
      _pick('称呼: $nick', '稱呼: $nick', 'Calls you: $nick');
  String get startChat => _pick('开始对话', '開始對話', 'Start chat');

  // ---------------------------------------------------------------------------
  // Memory Screen
  // ---------------------------------------------------------------------------
  String memoryScreenTitle(String name) =>
      _pick('$name 的长期记忆', '$name 的長期記憶', "$name's Memories");
  String get memorySubtitle => _pick(
        '每条记忆完全透明、按角色隔离，你可以随时编辑、关闭或让模型静默整理。',
        '每則記憶完全透明、按角色隔離，你可以隨時編輯、關閉或讓模型靜默整理。',
        'Every memory is transparent and isolated per persona. Edit, toggle, or distill anytime.',
      );
  String get extracting => _pick('整理中…', '整理中…', 'Distilling…');
  String get extractRecent => _pick('提炼最近对话', '提煉最近對話', 'Distill recent chat');
  String get qqDirectory => _pick('群聊成员', '群聊成員', 'Group members');
  String get qqSearch => _pick('搜索成员、群号或绑定名称', '搜尋成員、群號或綁定名稱', 'Search member, group or binding');
  String get qqAllGroups => _pick('全部群聊', '全部群聊', 'All groups');
  String get qqNoMatches => _pick('没有匹配的成员', '沒有符合的成員', 'No matching members');
  String get qqRecentFirst => _pick('最近互动优先', '最近互動優先', 'Most recent first');
  String qqStats(int messages, int memories) => _pick(
    '$messages 条消息 · $memories 条记忆', '$messages 則訊息 · $memories 條記憶',
    'Messages $messages · Memories $memories',
  );
  String qqLastInteraction(String? time) => time == null
      ? _pick('暂无聊天记录', '暫無聊天記錄', 'No chat history')
      : _pick('最后互动 $time', '最後互動 $time', 'Last interaction $time');
  String get qqClear => _pick('清除成员记忆', '清除成員記憶', 'Clear member memories');
  String qqConfirmClear(int count) => _pick(
    '将删除这位成员的全部 $count 条长期记忆，包括归档和待审核条目。聊天记录会保留，以后仍可能从中提炼记忆。此操作无法撤销。',
    '將刪除這位成員的全部 $count 條長期記憶，包括歸檔和待審核項目。聊天記錄會保留，以後仍可能從中提煉記憶。此操作無法復原。',
    'Delete all $count memories for this member, including archived and pending items? Chat history stays and may be used for future memory extraction. This cannot be undone.',
  );
  String get qqCleared => _pick('已清除该成员的长期记忆', '已清除該成員的長期記憶', 'Member memories cleared');
  String get qqClearFailed => _pick('未清除记忆，请重新确认后重试', '未清除記憶，請重新確認後重試', 'Memories not cleared. Review and try again.');
  String get qqReload => _pick('成员加载失败，点击重试', '成員載入失敗，點擊重試', 'Could not load members. Tap to retry.');
  String qqMemberLabel(String group, String sender) => _pick(
    'QQ群 $group · 成员 $sender', 'QQ 群 $group · 成員 $sender', 'QQ group $group · Member $sender',
  );
  String qqMemberShortLabel(String group, String sender) {
    String compact(String id) => id.length <= 12 ? id : '${id.substring(0, 4)}…${id.substring(id.length - 5)}';
    return qqMemberLabel(compact(group), compact(sender));
  }
  String get legacyQqExcluded => _pick(
    '旧 QQ 记录无法确认归属，不用于模型',
    '舊 QQ 記錄無法確認歸屬，不用於模型',
    'Saved locally. Not used by models because the old QQ scope is unknown.',
  );

  String get memoryAllChats => _pick(
    '全部对话（按成员分别提炼）', '全部對話（按成員分別提煉）', 'All chats (distill each member separately)',
  );
  String get memoryPrivate => _pick('私聊记忆', '私聊記憶', 'Private chat memories');
  String get addManually => _pick('手动添加', '手動新增', 'Add memory');
  String get noPersonaSelected => _pick('还没有选择朋友角色', '還沒有選擇朋友角色', 'No friend selected');
  String get noPersonaSelectedSub => _pick(
        '请先在「朋友」页创建或选择一位聊天伙伴。',
        '請先在「朋友」頁建立或選擇一位聊天夥伴。',
        'Create or choose a companion in the Friends tab first.',
      );
  String get conversationSummary => _pick('对话前情摘要', '對話前情摘要', 'Conversation Summary');
  String turnsTag(int turns) =>
      _pick('已聊 $turns 轮', '已聊 $turns 輪', '$turns turns');
  String get emptySummaryHint => _pick(
        '暂无摘要。聊天积累设定轮数后会在后台静默更新，也可以随时点击「提炼最近对话」。',
        '暫無摘要。聊天累積設定輪數後會在背景靜默更新，也可以隨時點擊「提煉最近對話」。',
        'No summary yet. It updates silently after the configured turns, or click "Distill recent chat" anytime.',
      );
  String get memoriesAboutYou => _pick('关于你的记忆', '關於你的記憶', 'Memories About You');
  String enabledRatioTag(int enabled, int total) =>
      _pick('$enabled / $total 启用', '$enabled / $total 啟用', '$enabled / $total active');
  String get noMemoriesTitle =>
      _pick('还没有记录下长期记忆', '還沒有記錄下長期記憶', 'No memories saved yet');
  String noMemoriesInCategory(String catLabel) => _pick(
        '「$catLabel」分类下暂无记忆',
        '「$catLabel」分類下暫無記憶',
        'No memories in "$catLabel"',
      );
  String get noMemoriesSubtitle => _pick(
        '每条记忆都完全透明可控，你可以随时手动添加、编辑或关闭。',
        '每則記憶都完全透明可控，你可以隨時手動新增、編輯或關閉。',
        'Every memory is transparent and controllable — add, edit, or disable any item at will.',
      );
  String get addFirstMemory => _pick('记下第一条', '記下第一則', 'Add first memory');
  String get disabledBadge => _pick('已停用', '已停用', 'Disabled');

  String memoryImportanceLabel(MemoryImportance importance) => switch (importance) {
    MemoryImportance.core => _pick('核心', '核心', 'Core'),
    MemoryImportance.important => _pick('重要', '重要', 'Important'),
    MemoryImportance.normal => _pick('普通', '普通', 'Normal'),
    MemoryImportance.temporary => _pick('临时', '臨時', 'Temporary'),
  };
  String get memoryImportanceField => _pick('重要程度', '重要程度', 'Importance');
  String get memoryExpiresOn => _pick(
    '到期日（YYYY-MM-DD，默认为 7 天）', '到期日（YYYY-MM-DD，預設 7 天）',
    'Expires on (YYYY-MM-DD; defaults to 7 days)',
  );
  String get memoryInvalidExpiry => _pick(
    '请输入有效的未来日期。', '請輸入有效的未來日期。', 'Enter a valid date that has not passed.',
  );
  String memoryExpiresDate(String date) => _pick('到期：$date', '到期：$date', 'Expires: $date');
  String get memoryEnabled => _pick('已启用', '已啟用', 'Enabled');
  String get memoryArchiveLabel => _pick('已归档', '已封存', 'Archived');
  String get memoryArchiveEmpty => _pick('暂无归档记忆', '尚無封存記憶', 'No archived memories');
  String get memoryPin => _pick('固定', '置頂', 'Pin');
  String get memoryUnpin => _pick('取消固定', '取消置頂', 'Unpin');
  String get memoryViewOriginal => _pick('查看原文', '查看原文', 'View original');
  String get memorySourceUnknown => _pick('未记录来源', '未記錄來源', 'Source not recorded');
  String get memoryEditedSinceSource => _pick(
    '条目已手动编辑，以下是编辑前的来源。',
    '條目已手動編輯，以下是編輯前的來源。',
    'This entry was edited. The source below is for the original memory.',
  );
  String get memorySourceUnavailable => _pick(
    '原消息已删除、编辑或不可用。', '原訊息已刪除、編輯或無法查看。',
    'The original message was deleted, edited, or is unavailable.',
  );
  String memorySourceDate(String date) => _pick('来源：$date 的对话', '來源：$date 的對話', 'Source: conversation on $date');
  String get memoryUseMeansSent => _pick(
    '最近一次随模型请求发送', '最近一次隨模型請求傳送', 'Last included in an accepted model request',
  );
  String get memoryNeverUsed => _pick('尚未引用', '尚未引用', 'Not used yet');
  String memoryLastUse(String date) => _pick('最近引用：$date', '最近引用：$date', 'Last used: $date');
  String memoryDaysAgo(int days) => days == 0
      ? _pick('今天', '今天', 'Today')
      : _pick('$days 天前', '$days 天前', days == 1 ? '1 day ago' : '$days days ago');
  String memoryPendingReviews(int count) => _pick(
    '待确认的记忆更新（$count）', '待確認的記憶更新（$count）', 'Memory updates to review ($count)',
  );
  String memoryReviewBadge(int count) => _pick(
    '$count 条待确认', '$count 條待確認', '$count to review',
  );
  String get memoryReviewConflict => _pick('查看变更', '查看變更', 'Review change');
  String get memoryOldFact => _pick('现有记忆', '現有記憶', 'Existing memory');
  String get memoryNewFact => _pick('建议记忆', '建議記憶', 'Suggested memory');
  String get memoryOldMissing => _pick('原记忆已不存在', '原記憶已不存在', 'The previous memory is no longer available');
  String get memoryKeepOld => _pick('不更新', '不更新', 'Decline update');
  String get memoryReplace => _pick('确认更新', '確認更新', 'Confirm update');
  String get memoryConflictHint => _pick(
    '确认后归档旧条目。确认前这条建议不会用于聊天。',
    '確認後封存舊條目。確認前這條建議不會用於聊天。',
    'Confirming archives the old entry. The suggestion is not used in chat until confirmed.',
  );
  String get memoryChanged => _pick(
    '记忆已变动，请重新查看。', '記憶已變動，請重新查看。', 'This memory changed. Review it again.',
  );

  String get addMemoryTitle => _pick('新增长期记忆', '新增長期記憶', 'New Memory');
  String get editMemoryTitle => _pick('编辑记忆', '編輯記憶', 'Edit Memory');
  String memoryModalSub(String name) => _pick(
        '仅对「$name」生效，可随时开关或修改',
        '僅對「$name」生效，可隨時開關或修改',
        'Applies only to "$name". Toggle or edit anytime.',
      );
  String get categoryLabel => _pick('分类标签', '分類標籤', 'Category');
  String get memoryContentLabel => _pick('记忆内容', '記憶內容', 'Memory content');
  String get memoryContentHint => _pick(
        '例如：喜欢喝冰美式、最近在准备考研…',
        '例如：喜歡喝冰美式、最近在準備研究所考試…',
        'e.g. Prefers iced americano, preparing for an exam…',
      );
  String get editSummaryTitle => _pick('编辑前情摘要', '編輯前情摘要', 'Edit Summary');
  String get editSummarySub => _pick(
        '轻量化概括你们更早聊过的背景，对话时自动注入上下文',
        '輕量化概括你們更早聊過的背景，對話時自動注入上下文',
        'A concise recap of earlier chats injected gently into context',
      );
  String get editSummaryHint => _pick(
        '写下你们的重要共同背景，留空则不注入…',
        '寫下你們的重要共同背景，留空則不注入…',
        'Write key shared context here, or leave blank…',
      );
  String get saveSummary => _pick('保存摘要', '儲存摘要', 'Save summary');
  String get summaryUpdatedToast => _pick('前情摘要已更新', '前情摘要已更新', 'Summary updated');
  String extractSuccessToast(int added) => added > 0
      ? _pick('整理完成，新增了 $added 条长期记忆', '整理完成，新增了 $added 則長期記憶', 'Done — added $added new memories')
      : _pick('整理完成，最近对话中暂无需要新增的记忆', '整理完成，最近對話中暫無需要新增的記憶', 'Done — no new memories to add');
  String _memoryError(Object error) => switch (error) {
    MemoryReplyIssue.truncated => _pick(
      '模型未输出完整结果。请提高输出上限，或选择非推理模型。',
      '模型未輸出完整結果。請提高輸出上限，或選擇非推理模型。',
      'The reply was incomplete. Increase the output limit or choose a non-reasoning model.',
    ),
    MemoryReplyIssue.empty => _pick(
      '模型没有返回正文，请重试或切换模型。', '模型沒有回傳正文，請重試或切換模型。',
      'The model returned no text. Retry or switch models.',
    ),
    MemoryReplyIssue.invalid => _pick(
      '无法解析模型结果，请检查接口协议或切换模型。', '無法解析模型結果，請檢查介面協定或切換模型。',
      'Could not parse the reply. Check the API protocol or switch models.',
    ),
    MemoryReplyIssue.blocked => _pick(
      '服务商拒绝了本次请求。', '服務商拒絕了本次請求。', 'The provider declined this request.',
    ),
    _ => error.toString(),
  };
  String extractFailToast(Object err) =>
      '${_pick('整理记忆失败：', '整理記憶失敗：', 'Memory extraction failed: ')}${_memoryError(err)}';

  /// Maps canonical stored category keys (`偏好`, `经历`, `关系`, `约定`, `其他`) to localized display text.
  String categoryDisplay(String canonical) {
    return switch (canonical) {
      '偏好' => _pick('偏好', '偏好', 'Preferences'),
      '经历' => _pick('经历', '經歷', 'Experiences'),
      '关系' => _pick('关系', '關係', 'Relationships'),
      '约定' => _pick('约定', '約定', 'Promises'),
      '其他' => _pick('其他', '其他', 'Other'),
      _ => canonical,
    };
  }

  // ---------------------------------------------------------------------------
  // Persona Editor Screen
  // ---------------------------------------------------------------------------
  String get editPersonaScreenTitle => _pick('编辑朋友人设', '編輯朋友人設', 'Edit Persona');
  String get createPersonaScreenTitle => _pick('创建新朋友', '建立新朋友', 'New Persona');
  String get deletePersonaTooltip => _pick('删除角色', '刪除角色', 'Delete persona');
  String get defaultGreeting => _pick(
        '嗨，我来了。今天想聊点什么？',
        '嗨，我來了。今天想聊點什麼？',
        "Hey, I'm here. What's on your mind today?",
      );
  String get namePlaceholderTitle =>
      _pick('给 TA 起个名字', '給 TA 起個名字', 'Give them a name');
  String get pickLocalImage => _pick('选择本地图片', '選擇本機圖片', 'Choose image');
  String get restoreSymbolAvatar => _pick('恢复符号头像', '恢復符號頭像', 'Use symbol avatar');
  String get avatarToneAndSymbol =>
      _pick('氛围底色与符号', '氛圍底色與符號', 'Accent color & symbol');
  String get personaSettingsSection => _pick('角色设定', '角色設定', 'Persona Identity');
  String get friendNameLabel => _pick('朋友名字 *', '朋友名字 *', 'Name *');
  String get friendNameHint =>
      _pick('例如：大肥鱼、小满、阿泽', '例如：大肥魚、小滿、阿澤', 'e.g. Da Fei Yu, Alex, Maya');
  String get friendNameRequired => _pick('请输入名字', '請輸入名字', 'Please enter a name');
  String get nicknameLabel =>
      _pick('TA 怎么称呼你（可选）', 'TA 怎麼稱呼你（選填）', 'Your nickname (optional)');
  String get nicknameHint =>
      _pick('留空则自然称呼“你”', '留空則自然稱呼「你」', 'Leave blank to use "you"');
  String get taglineLabel => _pick('一句话简介', '一句話簡介', 'Short tagline');
  String get taglineHint => _pick(
        '例如：温和靠谱的深夜倾听者',
        '例如：溫和可靠的深夜傾聽者',
        'e.g. A warm, thoughtful late-night listener',
      );
  String get systemPromptLabel => _pick(
        '人设与说话风格（System Prompt）',
        '人設與說話風格（System Prompt）',
        'Personality & Style (System Prompt)',
      );
  String get systemPromptHint => _pick(
        '描述 TA 的性格、背景、表达习惯、你们之间的关系等…',
        '描述 TA 的性格、背景、表達習慣、你們之間的關係等…',
        'Describe personality, background, speaking tone, and your relationship…',
      );
  String get greetingLabel => _pick('开场问候语', '開場問候語', 'Opening greeting');
  String get greetingHint => _pick(
        '首次对话或清空记录后 TA 会先说的话',
        '首次對話或清空紀錄後 TA 會先說的話',
        'First message sent when starting fresh or after clearing chat',
      );
  String get pacingAndRoutingSection =>
      _pick('节奏与接口路由', '節奏與介面路由', 'Pacing & API Routing');
  String get humanizedPacingTitle => _pick('拟人化分段回复', '擬人化分段回覆', 'Humanized bubble pacing');
  String get humanizedPacingSub => _pick(
        '日常聊天随机回复 1～4 句，逐句发送并模拟打字停顿。关闭后实时流式输出单条消息。',
        '日常聊天隨機回覆 1～4 句，逐句傳送並模擬打字停頓。關閉後即時串流輸出單則訊息。',
        'Casual replies randomly vary from 1 to 4 sentences, with typing pauses between bubbles. Turn off to stream a single message.',
      );
  String get boundApiLabel => _pick('绑定的 API 接口', '綁定的 API 介面', 'Bound API provider');
  String get followGlobalDefaultApi =>
      _pick('跟随全局默认 API', '跟隨全域預設 API', 'Follow global default API');
  String get personaSavedToast => _pick('人设已保存', '人設已儲存', 'Persona saved');
  String personaCreatedToast(String name) =>
      _pick('已创建新朋友「$name」', '已建立新朋友「$name」', 'Created "$name"');
  String deletePersonaTitle(String name) =>
      _pick('删除「$name」？', '刪除「$name」？', 'Delete "$name"?');
  String get cannotBeUndone => _pick('此操作无法撤销', '此操作無法復原', 'This action cannot be undone');
  String get deletePersonaBody => _pick(
        '这会一并删除该角色的聊天记录和长期记忆库。如需留存，建议先在「设置 → 备份与恢复」导出 JSON。',
        '這會一併刪除該角色的聊天紀錄與長期記憶庫。如需留存，建議先在「設定 → 備份與還原」匯出 JSON。',
        'This permanently deletes all messages and memories for this persona. Consider exporting a JSON backup first.',
      );
  String get confirmDelete => _pick('确认删除', '確認刪除', 'Delete');
  String personaDeletedToast(String name) =>
      _pick('已删除「$name」', '已刪除「$name」', 'Deleted "$name"');

  // ---------------------------------------------------------------------------
  // Settings Screen
  // ---------------------------------------------------------------------------
  String get settingsDirectory => _pick('设置目录', '設定目錄', 'SETTINGS');
  String get settingsNavProviders => _pick('API 接口', 'API 介面', 'API Providers');
  String get settingsNavGeneral => _pick('通用设置', '一般設定', 'General');
  String get settingsNavChatMemory => _pick('对话与记忆', '對話與記憶', 'Chat & Memory');
  String get settingsNavBackup => _pick('备份与恢复', '備份與還原', 'Backup & Restore');
  String get settingsNavAbout => _pick('关于', '關於', 'About');

  String get settingsHeadline => _pick('设置', '設定', 'Settings');
  String get settingsSubtitle => _pick(
        '配置自带 API 接口（OpenAI / Anthropic / Gemini）、视觉风格、界面语言、自动记忆整理与纯本地数据迁移。',
        '設定自帶 API 介面（OpenAI / Anthropic / Gemini）、視覺風格、介面語言、自動記憶整理與純本機資料遷移。',
        'Configure BYOK APIs (OpenAI, Anthropic, Gemini), theme, language, auto memory, and local backups.',
      );

  String get apiSectionTitle => _pick('API 接口配置', 'API 介面設定', 'API Providers');
  String get apiSectionSub => _pick(
        '支持 OpenAI 兼容、Anthropic 原生与 Gemini 原生协议，以及任意中转站',
        '支援 OpenAI 相容、Anthropic 原生與 Gemini 原生協議，以及任意中轉站',
        'Supports OpenAI-compatible, native Anthropic, native Gemini, and custom relay endpoints',
      );
  String get addProvider => _pick('添加接口', '新增介面', 'Add provider');
  String get noProvidersTitle => _pick('尚未添加任何 API 接口', '尚未新增任何 API 介面', 'No API providers yet');
  String get noProvidersSub => _pick(
        '填入你自己的 Base URL 与 API Key 即可开始对话，所有密钥仅保存在本机。',
        '填入你自己的 Base URL 與 API Key 即可開始對話，所有金鑰僅儲存在本機。',
        'Enter your own Base URL and API key to start chatting. Keys stay securely on this device.',
      );
  String get addFirstProvider => _pick('添加第一个接口', '新增第一個介面', 'Add first provider');
  String get addProviderCardTitle => _pick('新增接口', '新增介面', 'Add provider');
  String get addProviderCardSub => _pick(
        'OpenAI / Anthropic / Gemini',
        'OpenAI / Anthropic / Gemini',
        'OpenAI / Anthropic / Gemini',
      );

  String get generalSectionTitle => _pick('通用设置', '一般設定', 'General');
  String get generalSectionSub => _pick(
        '外观主题、界面语言与基础应用偏好',
        '外觀主題、介面語言與基礎應用偏好',
        'Theme, display language, and basic app preferences',
      );

  String get appearanceTitle => _pick('外观主题', '外觀主題', 'Appearance');
  String get appearanceSub => _pick(
        '暖米白羊皮纸浅色与温润炭黑深色，与顶栏一键切换同步',
        '暖米白羊皮紙淺色與溫潤炭黑深色，與頂欄一鍵切換同步',
        'Warm parchment light and calm charcoal dark modes, synced with the header toggle',
      );
  String get themeSystem => _pick('跟随系统', '跟隨系統', 'System');
  String get themeLight => _pick('暖纸浅色', '暖紙淺色', 'Light');
  String get themeDark => _pick('炭黑暗色', '炭黑暗色', 'Dark');

  String get languageTitle => _pick('界面语言', '介面語言', 'Language');
  String get languageSub => _pick(
        '切换界面显示语言（简体中文 / 繁體中文 / English），切换后立即生效',
        '切換介面顯示語言（简体中文 / 繁體中文 / English），切換後立即生效',
        'Switch display language (Simplified Chinese / Traditional Chinese / English) immediately',
      );

  String get minimizeToTrayTitle =>
      _pick('关闭时最小化到托盘', '關閉時最小化到系統匣', 'Minimize to tray on close');
  String get minimizeToTraySub => _pick(
        '点击关闭按钮时隐藏到系统托盘继续运行，点击托盘图标可恢复窗口或右键退出',
        '點擊關閉按鈕時隱藏到系統匣繼續執行，點擊系統匣圖示可還原視窗或右鍵結束',
        'Hide to the system tray instead of quitting when closing the window; restore or quit from the tray icon',
      );
  String get trayShowWindow => _pick('显示主窗口', '顯示主視窗', 'Show DearFriend');
  String get trayQuitApp => _pick('退出 DearFriend', '結束 DearFriend', 'Quit DearFriend');

  String get chatMemorySectionTitle =>
      _pick('对话与记忆', '對話與記憶', 'Chat & Memory');
  String get chatMemorySectionSub => _pick(
        '调节消息节奏、主动问候，以及长期记忆提炼与上下文压缩',
        '調節訊息節奏、主動問候，以及長期記憶提煉與上下文壓縮',
        'Adjust chat pacing, gentle check-ins, automatic memory distillation, and context compression',
      );
  String get autoMemoryToggleTitle =>
      _pick('定时静默提炼长期记忆', '定時靜默提煉長期記憶', 'Background silent distillation');
  String get autoMemoryToggleSub => _pick(
        '不打扰正常聊天，提炼结果可在「记忆」页随时审核与开关',
        '不打擾正常聊天，提煉結果可在「記憶」頁隨時審核與開關',
        'Runs quietly in the background; review or toggle items anytime in Memory',
      );
  String get triggerInterval => _pick('触发间隔', '觸發間隔', 'Interval');
  String everyNTurns(int n) => _pick('每 $n 轮', '每 $n 輪', 'Every $n turns');

  String get backupTitle => _pick('备份、恢复与云同步', '備份、還原與雲端同步', 'Backup, Restore & Sync');
  String get backupSub => _pick(
        '数据默认存于本机 SQLite，可选同步至自己的 OneDrive 或自建 WebDAV，也可随时导出本地 JSON 备份',
        '資料預設存於本機 SQLite，可選同步至自己的 OneDrive 或自建 WebDAV，也可隨時匯出本機 JSON 備份',
        'Stored locally in SQLite by default, with optional sync to your own OneDrive or WebDAV server and local JSON export',
      );
  String get exportBackupTitle => _pick('导出 JSON 备份', '匯出 JSON 備份', 'Export JSON backup');
  String get exportBackupSub => _pick(
        '打包所有人设、聊天记录和长期记忆（默认不含 API Key）',
        '打包所有人設、聊天紀錄與長期記憶（預設不含 API Key）',
        'Bundle personas, chats, and memories (API keys excluded by default)',
      );
  String get importBackupTitle => _pick('从 JSON 导入恢复', '從 JSON 匯入還原', 'Import JSON backup');
  String get importBackupSub => _pick(
        '支持与现有数据增量合并或整库覆盖恢复',
        '支援與現有資料增量合併或整庫覆蓋還原',
        'Merge incrementally with existing data or replace the full database',
      );

  // About section
  String get aboutTitle => _pick('关于', '關於', 'About');
  String get aboutSub => _pick(
        '应用版本信息、检查更新与开源项目仓库',
        '應用程式版本資訊、檢查更新與開源專案倉庫',
        'Version info, release updates, and open-source repository',
      );
  String aboutVersionLabel(String version) =>
      _pick('版本 $version', '版本 $version', 'Version $version');
  String get checkUpdates => _pick('检查更新', '檢查更新', 'Check updates');
  String get checkingUpdates => _pick('检查中…', '檢查中…', 'Checking…');
  String alreadyLatestToast(String version) => _pick(
        '当前已是最新版本 ($version)',
        '目前已是最新版本 ($version)',
        'Already up to date ($version)',
      );
  String updateAvailableBadge(String version) =>
      _pick('新版本 $version', '新版本 $version', 'New $version');
  String updateModalTitle(String version) =>
      _pick('发现新版本 $version', '發現新版本 $version', 'New Version $version');
  String updateModalSub(String current, String latest) => _pick(
        '当前版本 $current · 最新版本 $latest',
        '目前版本 $current · 最新版本 $latest',
        'Current $current · Latest $latest',
      );
  String get updateModalDefaultNotes => _pick(
        '前往 GitHub Releases 查看完整更新日志并下载对应平台安装包。',
        '前往 GitHub Releases 檢視完整更新日誌並下載對應平台安裝包。',
        'Visit GitHub Releases to view full release notes and download installers.',
      );
  String get goToDownload => _pick('前往下载', '前往下載', 'Download');
  String get checkUpdateFailToast => _pick(
        '检查更新失败，请检查网络或前往 Releases 查看',
        '檢查更新失敗，請檢查網路或前往 Releases 檢視',
        'Update check failed. Check your network or visit Releases',
      );
  String get githubStarPrompt => _pick(
        '如果 DearFriend 帮到了你，请在 GitHub 点个 Star，这对我们意义重大',
        '如果 DearFriend 幫到了你，請在 GitHub 點個 Star，這對我們意義重大',
        'If DearFriend has been helpful, please star us on GitHub — it means a lot',
      );
  String get goStarOnGithub => _pick('去点 Star', '去點 Star', 'Star on GitHub');
  String get dismissStarBannerTooltip => _pick('隐藏提示', '隱藏提示', 'Dismiss');
  String get aboutRepoTitle => _pick('开源仓库', '開源倉庫', 'GitHub Repository');
  String get aboutReleasesTitle =>
      _pick('发行版本与更新日志', '發行版本與更新日誌', 'Releases & Changelog');
  String get aboutReleasesSub => _pick(
        '前往 GitHub Releases 下载 Windows / macOS / Android / iOS 安装包',
        '前往 GitHub Releases 下載 Windows / macOS / Android / iOS 安裝包',
        'Download Windows, macOS, Android, and iOS builds from GitHub Releases',
      );
  String get copyRepoUrlTooltip => _pick('复制仓库地址', '複製倉庫位址', 'Copy repository URL');
  String get openLinkFailToast => _pick(
        '无法打开外部浏览器，已复制链接到剪贴板',
        '無法開啟外部瀏覽器，已複製連結到剪貼簿',
        'Could not open browser — link copied to clipboard',
      );

  // Backup dialogs
  String get exportModalTitle => _pick('导出本地数据备份', '匯出本機資料備份', 'Export Local Backup');
  String get exportModalSub => _pick(
        '方便在 Windows、macOS、Android 与 iOS 之间迁移',
        '方便在 Windows、macOS、Android 與 iOS 之間遷移',
        'Easily migrate between Windows, macOS, Android, and iOS',
      );
  String get exportModalDesc => _pick(
        '将所有朋友人设、聊天记录和长期记忆打包为一个 JSON 文件。',
        '將所有朋友人設、聊天紀錄與長期記憶打包為一個 JSON 檔案。',
        'Package all personas, chat history, and long-term memories into a single JSON file.',
      );
  String get includeProvidersTitle =>
      _pick('同时导出 API 配置与 Key', '同時匯出 API 設定與 Key', 'Include API configs & keys');
  String get includeProvidersSub => _pick(
        '默认关闭，避免误将密钥分享给他人',
        '預設關閉，避免誤將金鑰分享給他人',
        'Off by default to avoid accidentally sharing API keys',
      );
  String get chooseSaveLocation => _pick('选择保存位置', '選擇儲存位置', 'Choose location');
  String get exportDialogTitle =>
      _pick('导出 DearFriend 备份', '匯出 DearFriend 備份', 'Export DearFriend Backup');
  String exportSuccessToast(int personas, int msgs, int mems) => _pick(
        '导出成功（$personas 位朋友 · $msgs 条消息 · $mems 条记忆）',
        '匯出成功（$personas 位朋友 · $msgs 則訊息 · $mems 則記憶）',
        'Exported ($personas friends · $msgs messages · $mems memories)',
      );
  String exportFailToast(Object err) =>
      _pick('导出失败：$err', '匯出失敗：$err', 'Export failed: $err');

  String get importModalTitle => _pick('确认导入备份', '確認匯入備份', 'Confirm Backup Import');
  String importModalSummary(int personas, int msgs, int mems, int providers) {
    final provPart = providers > 0
        ? _pick(' · $providers 个 API', ' · $providers 個 API', ' · $providers APIs')
        : '';
    return _pick(
      '$personas 位朋友 · $msgs 条消息 · $mems 条记忆$provPart',
      '$personas 位朋友 · $msgs 則訊息 · $mems 則記憶$provPart',
      '$personas friends · $msgs messages · $mems memories$provPart',
    );
  }

  String get importMergeTitle => _pick('合并导入（推荐）', '合併匯入（推薦）', 'Merge import (Recommended)');
  String get importMergeSub => _pick(
        '保留当前已有记录，按 ID 增量合并备份数据',
        '保留目前已有紀錄，按 ID 增量合併備份資料',
        'Keep existing records and merge backup items by ID',
      );
  String get importReplaceTitle => _pick('覆盖恢复', '覆蓋還原', 'Replace all');
  String get importReplaceSub => _pick(
        '清空当前所有朋友与聊天记录，完全替换为备份内容',
        '清空目前所有朋友與聊天紀錄，完全替換為備份內容',
        'Wipe current personas and chats, replacing them with the backup',
      );
  String get importIncludeProviders =>
      _pick('同时导入备份里的 API 配置', '同時匯入備份裡的 API 設定', 'Also import API configs from backup');
  String get startImport => _pick('开始导入', '開始匯入', 'Import');
  String importSuccessToast(int personas, int msgs, int mems) => _pick(
        '导入完成：$personas 位朋友，$msgs 条消息，$mems 条记忆',
        '匯入完成：$personas 位朋友，$msgs 則訊息，$mems 則記憶',
        'Imported: $personas friends, $msgs messages, $mems memories',
      );
  String importFailToast(Object err) =>
      _pick('导入失败：$err', '匯入失敗：$err', 'Import failed: $err');

  // Provider Editor Dialog
  String get addProviderModalTitle =>
      _pick('添加 API 接口', '新增 API 介面', 'Add API Provider');
  String get editProviderModalTitle =>
      _pick('编辑 API 配置', '編輯 API 設定', 'Edit API Provider');
  String get providerModalSub => _pick(
        '所有密钥仅安全存储于本机系统凭证库',
        '所有金鑰僅安全儲存於本機系統憑證庫',
        'Keys are stored securely in your OS credential vault',
      );
  String get apiProtocolLabel => _pick('接口协议', '介面協議', 'API protocol');
  String get apiProtocolOpenAi =>
      _pick('OpenAI 兼容', 'OpenAI 相容', 'OpenAI');
  String get apiProtocolAnthropic =>
      _pick('Anthropic', 'Anthropic', 'Anthropic');
  String get apiProtocolGemini => _pick('Gemini', 'Gemini', 'Gemini');
  String get presetsHint =>
      _pick('常用预设（点击快速填充）', '常用預設（點擊快速填入）', 'Quick presets (tap to fill)');
  String get providerNameLabel => _pick('配置名称 *', '設定名稱 *', 'Provider name *');
  String get providerNameHint => _pick(
        '例如：Claude / Gemini / DeepSeek / 我的中转站',
        '例如：Claude / Gemini / DeepSeek / 我的中轉站',
        'e.g. Claude / Gemini / DeepSeek / My Relay',
      );
  String get providerNameRequired => _pick('请输入配置名称', '請輸入設定名稱', 'Enter a provider name');
  String get baseUrlRequired => _pick('请输入 Base URL', '請輸入 Base URL', 'Enter a Base URL');
  String get modelIdLabel => _pick('模型名称 (Model ID) *', '模型名稱 (Model ID) *', 'Model ID *');
  String get modelIdHint => _pick(
        '例如：deepseek-flash / gpt-4o-mini',
        '例如：deepseek-flash / gpt-4o-mini',
        'e.g. deepseek-flash / gpt-4o-mini',
      );
  String modelIdHintFor(ApiProtocol protocol) => switch (protocol) {
        ApiProtocol.openAi => modelIdHint,
        ApiProtocol.anthropic => _pick(
            '例如：claude-sonnet-4-5 / claude-haiku-4-5',
            '例如：claude-sonnet-4-5 / claude-haiku-4-5',
            'e.g. claude-sonnet-4-5 / claude-haiku-4-5',
          ),
        ApiProtocol.gemini => _pick(
            '例如：gemini-2.5-flash / gemini-2.5-pro',
            '例如：gemini-2.5-flash / gemini-2.5-pro',
            'e.g. gemini-2.5-flash / gemini-2.5-pro',
          ),
      };
  String get modelIdRequired => _pick('请输入模型名称', '請輸入模型名稱', 'Enter a model ID');
  String contextBudgetExceeded(int required, int available) => _pick(
        '本次消息未发送：必要上下文估计需 $required 个 token，可用 $available 个。请在 API 设置中调高上下文预算后重试。',
        '這次訊息未傳送：必要上下文估計需 $required 個 token，可用 $available 個。請在 API 設定中調高上下文預算後重試。',
        'Message not sent: required context needs about $required tokens, but only $available are available. Increase the context budget in API settings and retry.',
      );

  String apiEndpointError(ApiEndpointSecurity security) => switch (security) {
        ApiEndpointSecurity.lanHttp => _pick(
            '此局域网 HTTP 接口尚未确认。请在 API 设置中确认风险后重试。',
            '此區域網路 HTTP 端點尚未確認。請在 API 設定中確認風險後重試。',
            'This LAN HTTP endpoint needs confirmation in API settings.',
          ),
        ApiEndpointSecurity.blockedHttp => _pick(
            '只允许本机和受信任的局域网 IP 使用 HTTP。请改用 HTTPS。',
            '僅允許本機和受信任的區域網路 IP 使用 HTTP。請改用 HTTPS。',
            'HTTP is limited to loopback and trusted LAN IPs. Use HTTPS.',
          ),
        _ => _pick(
            '请输入有效的 API Base URL，优先使用 HTTPS。',
            '請輸入有效的 API Base URL，優先使用 HTTPS。',
            'Enter a valid API Base URL, preferably HTTPS.',
          ),
      };

  String get lanHttpTitle => _pick('确认使用局域网 HTTP', '確認使用區域網路 HTTP', 'Allow LAN HTTP?');

  String lanHttpWarning(String endpoint) => _pick(
        '向 $endpoint 发送的 API Key 和聊天内容不会加密。只在你信任的网络上使用。确认仅在此设备生效，且仅适用于此接口。',
        '傳送到 $endpoint 的 API Key 和聊天內容不會加密。請只在你信任的網路上使用。確認只在此裝置生效，且僅適用於此端點。',
        'API keys and chat content sent to $endpoint will not be encrypted. Continue only on a network you trust. Approval applies to this endpoint on this device.',
      );

  String get allowLanHttp => _pick('允许此接口', '允許此端點', 'Allow this endpoint');

  String get fetchModels => _pick('拉取模型', '拉取模型', 'Fetch');
  String fetchedModelsToast(int count) =>
      _pick('已获取 $count 个可用模型', '已取得 $count 個可用模型', 'Fetched $count available models');
  String get pickFetchedModel =>
      _pick('从拉取到的模型中选择', '從拉取到的模型中選擇', 'Pick from fetched models');
  String get contextLimitLabel => _pick('携带上下文条数', '攜帶上下文則數', 'Context messages');
  String contextLimitValue(int n) =>
      n <= 0 ? contextUnlimited : _pick('$n 条', '$n 則', '$n msgs');
  String get contextUnlimited => _pick('不限', '不限', 'Unlimited');
  String get contextTokenLimitLabel =>
      _pick('上下文 Token 预算', '上下文 Token 預算', 'Context token budget');
  String get contextTokenLimitHint => _pick(
        '按估算限制输入和输出总量；设为不限则不裁剪 Token',
        '依估算限制輸入和輸出總量；設為不限則不裁減 Token',
        'Estimated total window for prompt and reply; Unlimited disables token trimming',
      );
  String get autoCompressTitle =>
      _pick('自动滑动压缩上下文', '自動滑動壓縮上下文', 'Auto-compress older context');
  String get autoCompressSub => _pick(
        '对话变长时自动把早期原文压成剧情摘要，本地原始聊天记录始终完整保留',
        '對話變長時自動將早期原文壓成劇情摘要，本機原始聊天紀錄始終完整保留',
        'Silently compacts older turns into story chunks as chats grow; full local history is never deleted',
      );
  String get compressProviderTitle =>
      _pick('压缩与记忆专用模型', '壓縮與記憶專用模型', 'Model for compression & memory');
  String get compressProviderSub => _pick(
        '可选指定便宜快速的小模型执行后台压缩与记忆提炼，默认跟随当前好友模型',
        '可選指定便宜快速的小模型執行背景壓縮與記憶提煉，預設跟隨目前好友模型',
        'Optionally pick a cheaper/faster provider for background compression & memory extraction',
      );
  String get followPersonaModel =>
      _pick('跟随当前好友模型', '跟隨目前好友模型', 'Follow active friend');

  // Context compression status & management
  String get compressContextAction => _pick('压缩上下文', '壓縮上下文', 'Compress context');
  String get compressingContext => _pick('压缩中…', '壓縮中…', 'Compressing…');
  String get paletteCompressTitle => _pick('压缩当前上下文', '壓縮目前上下文', 'Compress active context');
  String get paletteCompressSub => _pick(
        '将较早的聊天记录压缩为剧情摘要以释放上下文窗口',
        '將較早的聊天紀錄壓縮為劇情摘要以釋放上下文視窗',
        'Compact older turns into summary chunks to free up context window',
      );
  String get contextStatusModalTitle =>
      _pick('上下文窗口与压缩', '上下文視窗與壓縮', 'Context Window & Compression');
  String get contextStatusModalSub => _pick(
        '压缩仅作用于发给大模型的上下文，不会删除本地原始聊天记录',
        '壓縮僅作用於傳給大模型的上下文，不會刪除本機原始聊天紀錄',
        'Compression only affects LLM request payloads; local chat history stays intact',
      );
  String get contextEstimateLabel => _pick('当前估算用量', '目前估算用量', 'Estimated prompt usage');
  String get contextPrimaryEstimate => _pick('主模型用量估算', '主模型用量估算', 'Main model estimate');
  String get contextVisionEstimate => _pick('独立视觉用量估算', '獨立視覺用量估算', 'Separate vision estimate');
  String get contextFallbackEstimate => _pick('故障转移用量估算', '故障轉移用量估算', 'Fallback estimate');
  String get contextEstimateUnavailable => _pick('暂无法估算', '暫無法估算', 'Estimate unavailable');
  String get contextVisionCaptionPending => _pick(
        '主模型的估算尚未计入视觉模型生成的图片描述。',
        '主模型的估算尚未計入視覺模型產生的圖片描述。',
        'The main estimate does not include image descriptions that have not been generated yet.',
      );
  String get contextFallbackConditional => _pick(
        '仅在主模型输出前发生符合条件的故障时尝试，不计入主模型用量。',
        '僅在主模型輸出前發生符合條件的故障時嘗試，不計入主模型用量。',
        'Tried only if the main model fails in an eligible way before replying. Not added to the main estimate.',
      );
  String get contextEstimateBasis => _pick(
        '估算基于已保存的消息，不含未发送的文字和附件。实际用量因模型的计数方式和图片分辨率而异。',
        '估算基於已儲存的訊息，不含未傳送的文字和附件。實際用量因模型的計數方式和圖片解析度而異。',
        'Estimates use saved messages only, not unsent text or attachments. Actual usage varies with model tokenization and image resolution.',
      );
  String contextVisionImageCount(int count) => _pick(
        '$count 张图片',
        '$count 張圖片',
        count == 1 ? '1 image' : '$count images',
      );
  String get contextRawTurnsLabel => _pick('近期原文窗口', '近期原文視窗', 'Hot raw turns');
  String get contextCompressedChunksLabel =>
      _pick('已压缩剧情段', '已壓縮劇情段', 'Compressed chunks');
  String get contextLongTermMemoriesLabel =>
      _pick('启用长期记忆', '啟用長期記憶', 'Active memories');
  String turnsCountTag(int n) => _pick('$n 轮', '$n 輪', '$n turns');
  String chunksCountTag(int n) => _pick('$n 段', '$n 段', '$n chunks');
  String contextDroppedWarning(int n) => _pick(
        '有 $n 轮较早原文已超出当前窗口，建议立即压缩以免遗漏前情细节',
        '有 $n 輪較早原文已超出目前視窗，建議立即壓縮以免遺漏前情細節',
        '$n older turns exceed the current window — compress now to preserve details',
      );
  String get compressNowButton => _pick('立即压缩旧对话', '立即壓縮舊對話', 'Compress older turns');
  String get manageCompressedHistory => _pick('管理压缩记录', '管理壓縮紀錄', 'Manage chunks');
  String compressSuccessToast(int turns, int newMems, bool archived) {
    final base = _pick(
      '已压缩 $turns 轮较早对话',
      '已壓縮 $turns 輪較早對話',
      'Compressed $turns older turns',
    );
    final memPart = newMems > 0
        ? _pick('，顺带记住 $newMems 条记忆', '，順帶記住 $newMems 則記憶', ', +$newMems memories')
        : '';
    final archPart = archived
        ? _pick('（已自动归档早期片段）', '（已自動歸檔早期片段）', ' (archived older chunks)')
        : '';
    return '$base$memPart$archPart';
  }
  String get compressNothingToast => _pick(
        '当前未压缩对话还不多，暂无需压缩',
        '目前未壓縮對話還不多，暫無需壓縮',
        'Not enough uncompressed turns yet to compact',
      );
  String compressFailToast(Object err) =>
      '${_pick('压缩失败：', '壓縮失敗：', 'Compression failed: ')}${_memoryError(err)}';
  String get compressedHistoryTitle =>
      _pick('上下文压缩记录', '上下文壓縮紀錄', 'Compressed Context');
  String get compressedHistorySub => _pick(
        '按时间段保存的剧情摘要，聊天时自动拼接在近期原文之前',
        '按時間段保存的劇情摘要，聊天時自動拼接在近期原文之前',
        'Chronological summaries prepended before recent raw turns',
      );
  String get emptyCompressedHistoryHint => _pick(
        '还没有压缩记录。聊到较长时会自动分段压缩，也可以随时点击“立即压缩”手动整理。',
        '還沒有壓縮紀錄。聊到較長時會自動分段壓縮，也可以隨時點擊「立即壓縮」手動整理。',
        'No compressed chunks yet. Older turns compact automatically as chats grow, or compress manually anytime.',
      );
  String get resetCompression => _pick('重置压缩', '重設壓縮', 'Reset');
  String get resetCompressionConfirmTitle =>
      _pick('重置上下文压缩？', '重設上下文壓縮？', 'Reset context compression?');
  String get resetCompressionConfirmBody => _pick(
        '将清除当前好友的所有压缩摘要并恢复为未压缩状态，不会删除任何原始聊天记录。',
        '將清除目前好友的所有壓縮摘要並恢復為未壓縮狀態，不會刪除任何原始聊天紀錄。',
        'Clears all summary chunks and resets the watermark. Original chat messages are not deleted.',
      );
  String get resetCompressionDoneToast => _pick(
        '已重置压缩记录，原始对话完整保留',
        '已重設壓縮紀錄，原始對話完整保留',
        'Compression reset; all original messages preserved',
      );
  String get archiveChunkBadge => _pick('归档', '歸檔', 'Archive');
  String segmentChunkBadge(int idx) => _pick('片段 $idx', '片段 $idx', 'Chunk $idx');
  String chunkMessagesTag(int count) => _pick('$count 条消息', '$count 則訊息', '$count msgs');
  String get editChunkTitle => _pick('编辑压缩摘要', '編輯壓縮摘要', 'Edit compressed summary');
  String get editChunkSub => _pick(
        '你可以自由修正细节，保存后立即生效于下次对话上下文',
        '你可以自由修正細節，儲存後立即生效於下次對話上下文',
        'Refine details freely; changes apply on the next reply',
      );
  String get chunkUpdatedToast => _pick('压缩摘要已更新', '壓縮摘要已更新', 'Summary chunk updated');
  String get chunkDeletedToast => _pick('已删除该段压缩记录', '已刪除該段壓縮紀錄', 'Summary chunk deleted');
  String get testingConnection => _pick('测试中…', '測試中…', 'Testing…');
  String get testConnection => _pick('测试连接', '測試連線', 'Test connection');
  String get saveConfig => _pick('保存配置', '儲存設定', 'Save provider');
  String get providerSavedToast => _pick('API 配置已保存', 'API 設定已儲存', 'API provider saved');

  // AppState runtime errors
  String get noApiRuntimeError => _pick(
        '还没有配置 API 接口，请先前往「设置」添加你的 API 配置。',
        '還沒有設定 API 介面，請先前往「設定」新增你的 API 設定。',
        'No API provider configured yet. Please add an API provider in Settings.',
      );
  String replyFailedPrefix(Object err) =>
      _pick('回复失败：$err', '回覆失敗：$err', 'Reply failed: $err');
  String get needApiForMemoryError => _pick(
        '请先在设置中配置一个可用的 API 接口',
        '請先在設定中設定一個可用的 API 介面',
        'Please configure a valid API provider in Settings first',
      );

  // External IM Channels (QQ Official Bot / OneBot v11)
  String get settingsNavImChannels =>
      _pick('外部通道', '外部通道', 'IM Channels');
  String get imChannelsSectionTitle =>
      _pick('外部消息通道', '外部訊息通道', 'External IM Channels');
  String get imChannelsSectionSub => _pick(
        '将角色接入 QQ 官方机器人、OneBot v11（如 NapCatQQ）或微信 ClawBot，私聊消息与软件内对话、记忆实时合流',
        '將角色接入 QQ 官方機器人、OneBot v11（如 NapCatQQ）或微信 ClawBot，私訊與軟體內對話、記憶即時合流',
        'Connect personas to QQ Official Bot, OneBot v11 (NapCatQQ), or WeChat ClawBot with unified chat & memory',
      );
  String get addImChannel => _pick('添加通道', '新增通道', 'Add channel');
  String get addImChannelCardTitle =>
      _pick('新增 IM 通道', '新增 IM 通道', 'Add IM channel');
  String get addImChannelCardSub => _pick(
        '支持 QQ 官方、OneBot v11 与微信 ClawBot',
        '支援 QQ 官方、OneBot v11 與微信 ClawBot',
        'QQ Official, OneBot v11, or WeChat ClawBot',
      );
  String get noImChannelsTitle =>
      _pick('尚未绑定外部消息通道', '尚未綁定外部訊息通道', 'No external IM channels yet');
  String get noImChannelsSub => _pick(
        '绑定 QQ 官方机器人、本机 NapCatQQ 或微信 ClawBot（扫码直连），出门也能在手机上随时找角色聊天。',
        '綁定 QQ 官方機器人、本機 NapCatQQ 或微信 ClawBot（掃碼直連），出門也能在手機上隨時找角色聊天。',
        'Bind QQ Official Bot, local NapCatQQ, or WeChat ClawBot (QR login) to chat with your friends anywhere.',
      );
  String get addFirstImChannel =>
      _pick('添加第一个通道', '新增第一個通道', 'Add first channel');
  String get addImChannelModalTitle =>
      _pick('添加外部消息通道', '新增外部訊息通道', 'Add IM Channel');
  String get editImChannelModalTitle =>
      _pick('编辑外部消息通道', '編輯外部訊息通道', 'Edit IM Channel');
  String get imChannelModalSub => _pick(
        '敏感密钥仅保存在系统安全密钥库中',
        '敏感金鑰僅保存在系統安全金鑰庫中',
        'Credentials stay isolated in OS secure storage',
      );
  String get imChannelTypeLabel => _pick('通道类型', '通道類型', 'Channel type');
  String get imChannelQqOfficial =>
      _pick('QQ 官方机器人', 'QQ 官方機器人', 'QQ Official Bot');
  String get imChannelOneBot =>
      _pick('OneBot v11 (NapCatQQ)', 'OneBot v11 (NapCatQQ)', 'OneBot v11 (NapCatQQ)');
  String get imChannelQqOfficialShort =>
      _pick('QQ 官方', 'QQ 官方', 'QQ Official');
  String get imChannelOneBotShort => 'OneBot v11';
  String get imChannelWechatClawBot =>
      _pick('微信 ClawBot', '微信 ClawBot', 'WeChat ClawBot');
  String get imChannelWechatClawBotShort =>
      _pick('微信 ClawBot', '微信 ClawBot', 'WeChat');
  String get imWechatQrSectionTitle =>
      _pick('手机微信扫码授权', '手機微信掃碼授權', 'WeChat QR Authorization');
  String get imWechatQrGenerateButton =>
      _pick('生成微信扫码二维码', '產生微信掃碼二維碼', 'Generate WeChat QR code');
  String get imWechatQrRefreshButton =>
      _pick('刷新二维码', '重新整理二維碼', 'Refresh QR code');
  String get imWechatQrRebindButton =>
      _pick('重新扫码授权', '重新掃碼授權', 'Re-scan QR code');
  String get imWechatQrLoading =>
      _pick('正在向微信 iLink 申请二维码…', '正在向微信 iLink 申請二維碼…', 'Requesting QR code from iLink…');
  String get imWechatQrWaitHint => _pick(
        '请使用手机微信（8.0.70+）扫一扫上方二维码，仅支持 1v1 私聊，零封号风险',
        '請使用手機微信（8.0.70+）掃一掃上方二維碼，僅支援 1v1 私訊，零封號風險',
        'Scan with WeChat (8.0.70+) to bind a private 1-on-1 AI bot directly in WeChat',
      );
  String get imWechatQrScannedHint => _pick(
        '已扫码，请在手机微信上点击「确认登录」…',
        '已掃碼，請在手機微信上點擊「確認登入」…',
        'QR scanned — please confirm login on your phone…',
      );
  String get imWechatQrExpiredHint => _pick(
        '二维码已过期，请点击下方按钮重新生成',
        '二維碼已過期，請點擊下方按鈕重新產生',
        'QR code expired — tap below to generate a new one',
      );
  String get imWechatQrBoundTitle =>
      _pick('已完成微信 ClawBot 授权', '已完成微信 ClawBot 授權', 'WeChat ClawBot authorized');
  String imWechatQrBoundSub(String botId) => _pick(
        'Bot ID：$botId（凭据已存入系统安全密钥库，支持原生“正在输入”状态）',
        'Bot ID：$botId（憑證已存入系統安全金鑰庫，支援原生「正在輸入」狀態）',
        'Bot ID: $botId (token secured in OS keychain, native typing indicator enabled)',
      );
  String get imWechatQrCopyUrlTooltip =>
      _pick('复制二维码链接', '複製二維碼連結', 'Copy QR link');
  String get imWechatQrUrlCopiedToast =>
      _pick('已复制二维码链接', '已複製二維碼連結', 'QR link copied');
  String get imWechatManualTokenToggle =>
      _pick('手动填写 / 修改 Bot Token', '手動填寫 / 修改 Bot Token', 'Enter / edit Bot Token manually');
  String get imWechatTokenLabel => 'Bot Token';
  String get imWechatTokenHint => _pick(
        '扫码后自动填入，也可粘贴已有 iLink Bot Token',
        '掃碼後自動填入，也可貼上已有 iLink Bot Token',
        'Auto-filled after QR scan, or paste an existing iLink Bot Token',
      );
  String get imWechatTokenRequired => _pick(
        '请先完成微信扫码授权或填写 Bot Token',
        '請先完成微信掃碼授權或填寫 Bot Token',
        'Please scan the WeChat QR code or enter a Bot Token first',
      );
  String get imWechatBaseUrlLabel =>
      _pick('iLink 服务地址（默认官方）', 'iLink 服務位址（預設官方）', 'iLink API Base URL');
  String get imWechatWhitelistHint => _pick(
        '选填微信 iLink User ID（扫码后通常自动填入；留空则允许当前扫码账号）',
        '選填微信 iLink User ID（掃碼後通常自動填入；留空則允許目前掃碼帳號）',
        'Optional iLink User ID (auto-filled after QR scan; blank allows bound user)',
      );
  String get imWechatSingleAccountNote => _pick(
        '提示：单个微信号同时仅支持 1 个活跃 ClawBot，且仅支持 1v1 私聊；对话时会自动向微信推送“对方正在输入…”状态。',
        '提示：單個微信號同時僅支援 1 個活躍 ClawBot，且僅支援 1v1 私訊；對話時會自動向微信推送「對方正在輸入…」狀態。',
        'Note: One active ClawBot per WeChat account (1-on-1 private chat only) with native typing indicator support.',
      );
  String get imChannelPersonaLabel =>
      _pick('绑定朋友角色', '綁定朋友角色', 'Bound friend');
  String get imChannelNameLabel =>
      _pick('备注名称（可选）', '備註名稱（選填）', 'Display label (optional)');
  String get imChannelNameHint => _pick(
        '例如：大肥鱼 · 官方 QQ',
        '例如：大肥魚 · 官方 QQ',
        'e.g. DaFeiYu · Official QQ',
      );
  String get imChannelAppIdLabel => 'AppID';
  String get imChannelAppIdHint => _pick(
        'QQ 开放平台机器人 AppID',
        'QQ 開放平台機器人 AppID',
        'QQ Open Platform Bot AppID',
      );
  String get imChannelAppIdRequired =>
      _pick('请填写 AppID', '請填寫 AppID', 'AppID is required');
  String get imChannelAppSecretLabel => 'AppSecret';
  String get imChannelAppSecretHint => _pick(
        'QQ 开放平台机器人 AppSecret（存密钥库）',
        'QQ 開放平台機器人 AppSecret（存金鑰庫）',
        'QQ Bot AppSecret (stored in OS keychain)',
      );
  String get imChannelAppSecretRequired =>
      _pick('请填写 AppSecret', '請填寫 AppSecret', 'AppSecret is required');
  String get imChannelEndpointLabel =>
      _pick('OneBot WebSocket 地址', 'OneBot WebSocket 位址', 'OneBot WebSocket URL');
  String get imChannelEndpointHint => 'ws://127.0.0.1:3001';
  String get imChannelEndpointInvalid => _pick(
        '请填写有效的 ws:// 或 wss:// 地址',
        '請填寫有效的 ws:// 或 wss:// 位址',
        'Enter a valid ws:// or wss:// URL',
      );
  String get imChannelAccessTokenLabel => _pick(
        'Access Token（可选）',
        'Access Token（選填）',
        'Access Token (optional)',
      );
  String get imChannelAccessTokenHint => _pick(
        '若 NapCatQQ 配置了鉴权 Token 请填在这里',
        '若 NapCatQQ 設定了驗證 Token 請填在這裡',
        'Bearer token if configured on NapCatQQ',
      );
  String get imChannelWhitelistLabel => _pick(
        '允许私聊的白名单 ID',
        '允許私訊的白名單 ID',
        'Allowed sender IDs whitelist',
      );
  String get imChannelWhitelistQqHint => _pick(
        '选填多个 OpenID（逗号分隔）；留空则允许你在 QQ 后台添加的体验用户',
        '選填多個 OpenID（逗號分隔）；留空則允許你在 QQ 後台新增的體驗用戶',
        'Optional OpenIDs (comma-separated); leave blank to allow console test users',
      );
  String get imChannelWhitelistOneBotHint => _pick(
        '填写你自己的 QQ 号（多个用逗号分隔），例如：123456789',
        '填寫你自己的 QQ 號（多個用逗號分隔），例如：123456789',
        'Your own QQ number(s), comma-separated (e.g. 123456789)',
      );
  String get imChannelOneBotWhitelistWarning => _pick(
        '安全保护：OneBot 个人号通道必须填写 QQ 号白名单才会回复，防止陌生人或好友消息触发自动回复导致风控。',
        '安全保護：OneBot 個人號通道必須填寫 QQ 號白名單才會回覆，防止陌生人或好友訊息觸發自動回覆導致風控。',
        'Safety guard: OneBot personal accounts ignore all incoming messages until you add at least one allowed QQ number.',
      );
  String get imChannelInsecureRemoteWsWarning => _pick(
        '提示：当前指向非本机的明文 ws:// 地址，远程部署建议改用 wss:// 以保护通信安全。',
        '提示：目前指向非本機的明文 ws:// 位址，遠端部署建議改用 wss:// 以保護通訊安全。',
        'Tip: Using unencrypted ws:// to a remote host. Prefer wss:// outside localhost.',
      );
  String get imChannelSandboxTitle =>
      _pick('使用 QQ 沙箱环境', '使用 QQ 沙盒環境', 'Use QQ sandbox gateway');
  String get imChannelSandboxSub => _pick(
        '仅在腾讯开发者后台开启沙箱调试时打开',
        '僅在騰訊開發者後台開啟沙盒除錯時打開',
        'Enable only when testing against Tencent sandbox gateway',
      );
  String get imChannelAllowGroupAtTitle =>
      _pick('允许群内 @ 触发', '允許群內 @ 觸發', 'Allow group @mentions');
  String get imChannelAllowGroupAtSub => _pick(
        '开启后按白名单响应群内 @。每个群的每位成员都有独立的对话上下文和记忆。',
        '開啟後依白名單回應群內 @。每個群的每位成員都有獨立的對話上下文和記憶。',
        'Reply to allowed group @mentions. Each member has separate chat history and memories in each group.',
      );
  String get imChannelPacingModeLabel =>
      _pick('外部 IM 回复节奏', '外部 IM 回覆節奏', 'External IM pacing');
  String get imChannelPacingFollowTitle =>
      _pick('拟人分段（防风控限速）', '擬人分段（防風控限速）', 'Humanized (rate-limited)');
  String get imChannelPacingFollowSub => _pick(
        '沿用角色拟人分段，拉长发送间隔；QQ 官方通道自动合并至 4 条以内',
        '沿用角色擬人分段，拉長發送間隔；QQ 官方通道自動合併至 4 則以內',
        'Follows persona split bubbles with anti-risk delays (capped at 4 for QQ Official)',
      );
  String get imChannelPacingSingleTitle =>
      _pick('合并为单条发送', '合併為單則發送', 'Merge into single reply');
  String get imChannelPacingSingleSub => _pick(
        '每次对话只发一条完整消息，最稳且最省被动回复额度',
        '每次對話只發一則完整訊息，最穩且最省被動回覆額度',
        'Always send one combined message per turn',
      );
  String get imChannelMinIntervalLabel =>
      _pick('最小发送间隔', '最小發送間隔', 'Minimum send interval');
  String imChannelMinIntervalValue(int ms) {
    final sec = (ms / 1000).toStringAsFixed(1);
    return _pick('$sec 秒', '$sec 秒', '${sec}s');
  }

  String get imChannelEnabledTitle =>
      _pick('保存后立即连接', '儲存後立即連線', 'Connect immediately');
  String get imChannelEnabledSub => _pick(
        '保持软件运行（可最小化到系统托盘）即可在后台自动收发消息',
        '保持軟體執行（可最小化到系統匣）即可在背景自動收發訊息',
        'Keep DearFriend running (or minimized to tray) to stay online',
      );
  String get imChannelSaveButton => _pick('保存通道', '儲存通道', 'Save channel');
  String get imChannelSavedToast =>
      _pick('外部消息通道已保存', '外部訊息通道已儲存', 'IM channel saved');
  String get imChannelDeletedToast =>
      _pick('已删除外部消息通道', '已刪除外部訊息通道', 'IM channel deleted');
  String get imChannelDeleteConfirmTitle =>
      _pick('删除这条外部通道？', '刪除這條外部通道？', 'Delete this IM channel?');
  String get imChannelDeleteConfirmBody => _pick(
        '将断开连接并清除系统密钥库中的通道凭据，但不会删除任何聊天记录或记忆。',
        '將斷開連線並清除系統金鑰庫中的通道憑證，但不會刪除任何聊天紀錄或記憶。',
        'Disconnects the bot and removes stored secrets. Chat history and memories are kept.',
      );
  String get imStatusConnected => _pick('在线', '線上', 'Online');
  String get imStatusConnecting => _pick('连接中…', '連線中…', 'Connecting…');
  String get imStatusReconnecting => _pick('重连中…', '重連中…', 'Reconnecting…');
  String get imStatusError => _pick('连接异常', '連線異常', 'Error');
  String get imStatusDisabled => _pick('已停用', '已停用', 'Paused');
  String get imStatusDisconnected => _pick('未连接', '未連線', 'Offline');
  String imLastSeenSender(String id) =>
      _pick('最近来信 ID：$id', '最近來信 ID：$id', 'Last sender ID: $id');
  String get imCopySenderTooltip =>
      _pick('复制该 ID', '複製該 ID', 'Copy sender ID');
  String get imSenderCopiedToast =>
      _pick('已复制发送者 ID，可粘贴到白名单', '已複製發送者 ID，可貼上到白名單', 'Sender ID copied');
  String get imWhitelistMissingHint => _pick(
        '未填白名单 · 暂不回复来信',
        '未填白名單 · 暫不回覆來信',
        'Whitelist empty · ignoring inbound',
      );
  String imTestSuccessWithLatency(String msg, int ms) =>
      '$msg (${ms}ms)';
  String imTestFailedPrefix(String msg) =>
      _pick('连接失败：$msg', '連線失敗：$msg', 'Connection failed: $msg');
  String get personaImChannelsSection =>
      _pick('外部消息通道', '外部訊息通道', 'External IM Channels');
  String get personaImChannelsEmpty => _pick(
        '还没有为这位朋友绑定外部 IM 通道',
        '還沒有為這位朋友綁定外部 IM 通道',
        'No QQ or WeChat channel bound to this friend yet',
      );
  String get personaBindImChannel =>
      _pick('绑定 QQ / 微信', '綁定 QQ / 微信', 'Bind QQ / WeChat');
  String get personaImSaveFirstHint => _pick(
        '先点击右上角「保存」创建这位朋友，之后即可在这里或设置页绑定 QQ / 微信通道。',
        '先點擊右上角「儲存」建立這位朋友，之後即可在這裡或設定頁綁定 QQ / 微信通道。',
        'Save this friend first, then bind QQ or WeChat ClawBot channels here or in Settings.',
      );
  String get imSourceBadgeQq => 'QQ';
  String get imSourceBadgeWechat => _pick('微信', '微信', 'WeChat');
  String get imChannelOnlineBadge => _pick('QQ 在线', 'QQ 線上', 'QQ Live');
  String get imChannelWechatOnlineBadge =>
      _pick('微信在线', '微信線上', 'WeChat Live');
  String get imChannelMultiOnlineBadge =>
      _pick('QQ · 微信', 'QQ · 微信', 'QQ · WeChat');

  // --- Consecutive message debounce merging ---
  String get debounceToggleTitle =>
      _pick('连发消息合并', '連發訊息合併', 'Merge burst messages');
  String get debounceToggleSub => _pick(
        '连续发送多条短消息时短暂等待停顿，再合并为一轮发给模型（软件内与外部 IM 均生效）',
        '連續發送多則短訊息時短暫等待停頓，再合併為一輪發給模型（軟體內與外部 IM 均生效）',
        'Wait briefly while you send multiple short messages in a row, then reply once (in-app & IM)',
      );
  String get debounceDelayLabel =>
      _pick('停顿等待时长', '停頓等待時長', 'Pause wait window');
  String debounceDelayValue(int ms) {
    final sec = (ms / 1000).toStringAsFixed(1);
    return _pick('$sec 秒', '$sec 秒', '${sec}s');
  }

  String get waitingUserContinueStatus =>
      _pick('等待你继续说…', '等待你繼續說…', 'Waiting for more…');
  String debounceWaitingHint(int count) => count > 1
      ? _pick(
          '已收到 $count 条连续消息，停顿片刻后一起回复…',
          '已收到 $count 則連續訊息，停頓片刻後一起回覆…',
          '$count messages queued — waiting briefly before replying…',
        )
      : _pick(
          '等待你继续补充，停顿片刻后回复…',
          '等待你繼續補充，停頓片刻後回覆…',
          'Waiting briefly in case you add more…',
        );
  String get replyNowButton => _pick('立即回复', '立即回覆', 'Reply now');

  // --- Image sharing / Multimodal vision ---
  String get attachImageTooltip => _pick(
        '添加图片（也可直接在输入框粘贴）',
        '加入圖片（也可直接在輸入框貼上）',
        'Attach images (or paste directly)',
      );
  String maxImagesReachedToast(int maxCount) => _pick(
        '单条消息最多发送 $maxCount 张图片',
        '單則訊息最多傳送 $maxCount 張圖片',
        'You can attach up to $maxCount images per message',
      );
  String imagePickFailedToast(Object err) => _pick(
        '无法添加图片：$err',
        '無法加入圖片：$err',
        'Could not attach image: $err',
      );
  String get removeImageTooltip => _pick('移除图片', '移除圖片', 'Remove image');
  String get imageUnavailableLabel =>
      _pick('图片已失效', '圖片已失效', 'Image unavailable');
  String get closeImagePreviewTooltip =>
      _pick('关闭预览', '關閉預覽', 'Close preview');
  String get visionModelUnsupportedHint => _pick(
        '当前模型可能不支持识图（多模态视觉），请切换到支持图片的模型（如 GPT-4o、Gemini、Claude 等）后再试。',
        '目前模型可能不支援識圖（多模態視覺），請切換到支援圖片的模型（如 GPT-4o、Gemini、Claude 等）後再試。',
        'This model may not support image inputs. Switch to a vision-capable model (e.g. GPT-4o, Gemini, Claude) and try again.',
      );

  // --- Proactive check-ins & commitment reminders ---
  String get proactiveMasterTitle =>
      _pick('主动关心与约定提醒', '主動關心與約定提醒', 'Proactive check-ins & reminders');
  String get proactiveMasterSub => _pick(
        '完全本地调度：开启后，已授权的朋友会在久未联系或有「约定」记忆时轻柔地发来问候（对方回复前不重复打扰）',
        '完全本機排程：開啟後，已授權的朋友會在久未聯繫或有「約定」記憶時輕柔地發來問候（對方回覆前不重複打擾）',
        '100% local schedule: opted-in friends gently check in after silence or follow up on commitments (never double-texts)',
      );
  String get quietHoursTitle => _pick('免打扰时段', '勿擾時段', 'Quiet hours');
  String get quietHoursSub => _pick(
        '在此时间段内暂停自动主动问候，避免深夜或休息时间打扰',
        '在此時間段內暫停自動主動問候，避免深夜或休息時間打擾',
        'Pause automatic check-ins during rest hours',
      );
  String get quietHoursStartLabel => _pick('开始', '開始', 'From');
  String get quietHoursEndLabel => _pick('结束', '結束', 'Until');
  String get proactiveDeliverImTitle => _pick(
        '同步推送至在线外部 IM',
        '同步推送至線上外部 IM',
        'Also push to online external IM',
      );
  String get proactiveDeliverImSub => _pick(
        '若该朋友已绑定并开启微信 ClawBot、OneBot 或 QQ 官方通道，主动问候也会同步发到你的聊天软件里',
        '若該朋友已綁定並開啟微信 ClawBot、OneBot 或 QQ 官方通道，主動問候也會同步發到你的聊天軟體裡',
        'When bound to an active WeChat ClawBot, OneBot, or QQ Official channel, also send the check-in there',
      );
  String get proactivePerPersonaHint => _pick(
        '具体允许哪位朋友主动找你，请在「朋友 → 编辑人设」中单独开启。',
        '具體允許哪位朋友主動找你，請在「朋友 → 編輯人設」中單獨開啟。',
        'Enable proactive check-ins per friend inside Friends → Edit Profile.',
      );
  String get personaProactiveSection =>
      _pick('主动关心与约定', '主動關心與約定', 'Proactive Check-in');
  String get personaProactiveToggleTitle =>
      _pick('允许这位朋友主动联系我', '允許這位朋友主動聯繫我', 'Allow proactive check-ins');
  String get personaProactiveToggleSub => _pick(
        '久未对话或有「约定」记忆时，在非免打扰时段主动发来一条轻柔问候',
        '久未對話或有「約定」記憶時，在非勿擾時段主動發來一條輕柔問候',
        'Gently reaches out outside quiet hours when idle or following up on commitments',
      );
  String get personaProactiveIdleLabel =>
      _pick('久未联系触发间隔', '久未聯繫觸發間隔', 'Silence threshold');
  String proactiveIdleHoursOption(int hours) => hours >= 24 && hours % 24 == 0
      ? _pick('${hours ~/ 24} 天', '${hours ~/ 24} 天', '${hours ~/ 24}d')
      : _pick('$hours 小时', '$hours 小時', '${hours}h');
  String get triggerProactiveNowButton =>
      _pick('立即试发一条主动问候', '立即試發一條主動問候', 'Send a check-in now');
  String get triggerProactiveMenuAction =>
      _pick('让 TA 主动发来问候', '讓 TA 主動發來問候', 'Trigger a proactive check-in');
  String get proactiveSendingStatus =>
      _pick('正在酝酿一条主动问候…', '正在醞釀一條主動問候…', 'Thinking of a check-in…');
  String proactiveSentToast(String name) => _pick(
        '$name 给你发来了一条主动问候',
        '$name 給你發來了一條主動問候',
        '$name just sent you a check-in',
      );
  String proactiveSentWithImToast(String name, int imCount) => _pick(
        '$name 给你发来了一条主动问候（已同步推送至 $imCount 个外部 IM）',
        '$name 給你發來了一條主動問候（已同步推送至 $imCount 個外部 IM）',
        '$name sent a check-in (synced to $imCount IM channel${imCount > 1 ? 's' : ''})',
      );
  String proactiveSentImWarnToast(String name, String reason) => _pick(
        '$name 已在软件内发来问候，但外部 IM 未送达：$reason',
        '$name 已在軟體內發來問候，但外部 IM 未送達：$reason',
        '$name checked in locally, but IM push failed: $reason',
      );
  String proactiveFailedToast(Object err) => _pick(
        '主动问候生成失败：$err',
        '主動問候產生失敗：$err',
        'Could not send check-in: $err',
      );
  String get proactiveBadgeLabel => _pick('主动问候', '主動問候', 'Check-in');

  // ---------------------------------------------------------------------------
  // Cloud Sync (OneDrive & WebDAV + E2EE)
  // ---------------------------------------------------------------------------
  String get cloudSyncCardTitle =>
      _pick('云端同步', '雲端同步', 'Cloud Sync');
  String get cloudSyncCardSub => _pick(
        '直连 OneDrive 或自建 WebDAV（NAS），跨设备同步角色、对话、记忆与聊天图片，支持端到端加密与历史回滚',
        '直連 OneDrive 或自建 WebDAV（NAS），跨裝置同步角色、對話、記憶與聊天圖片，支援端到端加密與歷史回滾',
        'Sync friends, chats, memories, and images across devices via OneDrive or WebDAV (NAS), with optional E2EE and rollback.',
      );
  String get cloudSyncBackendLabel =>
      _pick('同步服务', '同步服務', 'Sync backend');
  String get cloudSyncBackendNone => _pick('关闭', '關閉', 'Off');
  String get cloudSyncBackendOneDrive => 'OneDrive';
  String get cloudSyncBackendWebDav =>
      _pick('WebDAV / NAS', 'WebDAV / NAS', 'WebDAV / NAS');

  String get cloudSyncStatusIdle =>
      _pick('已同步', '已同步', 'Up to date');
  String get cloudSyncStatusPending =>
      _pick('有本地改动待同步', '有本地改動待同步', 'Local changes pending');
  String get cloudSyncStatusSyncing =>
      _pick('正在同步…', '正在同步…', 'Syncing…');
  String get cloudSyncStatusNotConfigured =>
      _pick('尚未完成登录或配置', '尚未完成登入或設定', 'Not signed in or configured');
  String cloudSyncLastSyncedText(String timeStr, int rev) => _pick(
        '上次同步：$timeStr（版本 r$rev）',
        '上次同步：$timeStr（版本 r$rev）',
        'Last synced: $timeStr (rev $rev)',
      );
  String get cloudSyncNeverSynced =>
      _pick('尚未执行过云端同步', '尚未執行過雲端同步', 'Never synced yet');

  String get cloudSyncNowButton =>
      _pick('立即同步', '立即同步', 'Sync now');
  String get cloudSyncHistoryButton =>
      _pick('云端历史快照', '雲端歷史快照', 'Cloud history');
  String get cloudSyncTestButton =>
      _pick('测试连接', '測試連線', 'Test connection');

  // OneDrive
  String get oneDriveAccountTitle =>
      _pick('Microsoft OneDrive 账号', 'Microsoft OneDrive 帳號', 'Microsoft OneDrive account');
  String get oneDriveNotSignedInSub => _pick(
        '仅请求应用专属文件夹权限（OneDrive/应用/DearFriend），不会读取你的其他网盘文件',
        '僅請求應用程式專屬資料夾權限（OneDrive/應用程式/DearFriend），不會讀取你的其他雲端硬碟檔案',
        'Requests isolated AppFolder access only (OneDrive/Apps/DearFriend) and cannot see your other files.',
      );
  String get oneDriveSignInBrowserButton =>
      _pick('浏览器登录 OneDrive', '瀏覽器登入 OneDrive', 'Sign in via browser');
  String get oneDriveSignInDeviceCodeButton =>
      _pick('设备码登录', '裝置碼登入', 'Device code sign-in');
  String get oneDriveSignOutButton =>
      _pick('退出登录', '登出', 'Sign out');
  String get oneDriveSigningInLabel =>
      _pick('正在等待微软授权…', '正在等待微軟授權…', 'Waiting for Microsoft sign-in…');
  String get oneDriveCancelSignInButton =>
      _pick('取消登录', '取消登入', 'Cancel');
  String get oneDriveClientIdTitle =>
      _pick('自定义 Client ID', '自訂 Client ID', 'Custom Client ID');
  String get oneDriveClientIdBuiltInHint => _pick(
        '留空则使用官方安装包内置的 Client ID',
        '留空則使用官方安裝包內建的 Client ID',
        'Leave blank to use the built-in release Client ID',
      );
  String get oneDriveClientIdHint => _pick(
        '粘贴 Microsoft Entra ID 公共客户端的 Application (client) ID',
        '貼上 Microsoft Entra ID 公共用戶端的 Application (client) ID',
        'Paste your Microsoft Entra ID public client Application (client) ID',
      );
  String get oneDriveClientIdGuide => _pick(
        '首次自建使用需在 Azure Portal（免费微软账号即可）注册一个公共客户端应用：重定向 URI 填 http://localhost，并开启「允许公共客户端流」。',
        '首次自建使用需在 Azure Portal（免費微軟帳號即可）註冊一個公共用戶端應用：重新導向 URI 填 http://localhost，並開啟「允許公共用戶端流程」。',
        'Register a free public-client app in Azure Portal: add http://localhost as a Mobile/Desktop redirect URI and enable "Allow public client flows".',
      );
  String get oneDriveSaveClientIdButton =>
      _pick('保存 Client ID', '儲存 Client ID', 'Save Client ID');
  String get oneDriveClientIdSavedToast =>
      _pick('已保存 Azure Client ID', '已儲存 Azure Client ID', 'Saved Azure Client ID');
  String get oneDriveSignedOutToast =>
      _pick('已退出 OneDrive 账号', '已登出 OneDrive 帳號', 'Signed out of OneDrive');
  String oneDriveSignedInToast(String name) => _pick(
        '已登录 OneDrive：$name',
        '已登入 OneDrive：$name',
        'Signed in to OneDrive as $name',
      );
  String get oneDriveDeviceCodeModalTitle =>
      _pick('OneDrive 设备码登录', 'OneDrive 裝置碼登入', 'OneDrive Device Code Sign-in');
  String get oneDriveDeviceCodeModalSub => _pick(
        '复制下方验证码，在微软验证页面输入并确认授权；手机端可扫码或直接点击打开。',
        '複製下方驗證碼，在微軟驗證頁面輸入並確認授權；手機端可掃碼或直接點擊開啟。',
        'Copy the code below, open the Microsoft verification page, and approve sign-in.',
      );
  String get oneDriveCopyCodeButton =>
      _pick('复制验证码', '複製驗證碼', 'Copy code');
  String get oneDriveOpenVerifyPageButton =>
      _pick('打开微软登录页', '開啟微軟登入頁', 'Open sign-in page');
  String get oneDriveCodeCopiedToast =>
      _pick('验证码已复制', '驗證碼已複製', 'Verification code copied');

  // WebDAV
  String get webDavConfigTitle =>
      _pick('WebDAV / 自建 NAS 配置', 'WebDAV / 自建 NAS 設定', 'WebDAV / NAS settings');
  String get webDavPresetLabel => _pick('服务器预设', '伺服器預設', 'Server preset');
  String get webDavPresetCustom => _pick('自定义', '自訂', 'Custom');
  String get webDavPresetJianguoyun => _pick('坚果云', '堅果雲', 'Jianguoyun');
  String get webDavPresetNextcloud => 'Nextcloud';
  String get webDavPresetSynology => _pick('群晖 NAS', '群暉 NAS', 'Synology NAS');
  String get webDavPresetAlist => 'Alist / OpenList';
  String get webDavUrlLabel => _pick('服务器地址', '伺服器位址', 'Server URL');
  String get webDavRemoteDirLabel =>
      _pick('远端同步目录', '遠端同步目錄', 'Remote directory');
  String get webDavUsernameLabel => _pick('用户名', '使用者名稱', 'Username');
  String get webDavPasswordLabel =>
      _pick('密码 / 应用专用密码', '密碼 / 應用程式專用密碼', 'Password / App password');
  String get webDavPasswordSavedHint =>
      _pick('已安全保存在系统密钥库（留空保持不变）', '已安全保存在系統金鑰庫（留空保持不變）', 'Saved in system keychain (leave blank to keep)');
  String get webDavHttpWarning => _pick(
        '当前为 http:// 非加密连接，仅建议在可信局域网内使用，并强烈建议开启下方端到端加密。',
        '目前為 http:// 非加密連線，僅建議在可信區域網路內使用，並強烈建議開啟下方端到端加密。',
        'Plain http:// is unencrypted. Use only on a trusted LAN and consider enabling E2EE below.',
      );
  String get webDavSaveConfigButton =>
      _pick('保存 WebDAV 配置', '儲存 WebDAV 設定', 'Save WebDAV settings');
  String get webDavSavedToast =>
      _pick('已保存 WebDAV 配置', '已儲存 WebDAV 設定', 'Saved WebDAV settings');

  // E2EE & Sync Options
  String get cloudSyncE2eeTitle =>
      _pick('端到端加密（AES-256-GCM）', '端到端加密（AES-256-GCM）', 'End-to-end encryption (AES-256-GCM)');
  String get cloudSyncE2eeSub => _pick(
        '上传前在本机用你的专属口令加密快照与图片；口令只存系统密钥库，忘记将无法解密云端数据',
        '上傳前在本機用你的專屬口令加密快照與圖片；口令只存系統金鑰庫，忘記將無法解密雲端資料',
        'Encrypt snapshots and images locally before upload. Passphrase stays in your OS keychain; if lost, cloud data cannot be recovered.',
      );
  String get cloudSyncE2eeSetPassphraseButton =>
      _pick('设置 / 修改加密口令', '設定 / 修改加密口令', 'Set / change passphrase');
  String get cloudSyncE2eePassphraseSetBadge =>
      _pick('已设口令', '已設口令', 'Passphrase set');
  String get cloudSyncE2eeModalTitle =>
      _pick('端到端加密口令', '端到端加密口令', 'Encryption Passphrase');
  String get cloudSyncE2eeModalSub => _pick(
        '所有同步设备必须填写相同口令。修改后下次同步会使用新口令重新加密上传。',
        '所有同步裝置必須填寫相同口令。修改後下次同步會使用新口令重新加密上傳。',
        'All synced devices must use the same passphrase. Next sync will re-encrypt with the updated passphrase.',
      );
  String get cloudSyncE2eePassphraseLabel =>
      _pick('加密口令', '加密口令', 'Passphrase');
  String get cloudSyncE2eeConfirmLabel =>
      _pick('确认口令', '確認口令', 'Confirm passphrase');
  String get cloudSyncE2eeMismatchError =>
      _pick('两次输入的口令不一致', '兩次輸入的口令不一致', 'Passphrases do not match');
  String get cloudSyncE2eeEmptyError =>
      _pick('口令不能为空（建议至少 6 位）', '口令不可為空（建議至少 6 位）', 'Passphrase cannot be empty');
  String get cloudSyncE2eeSavedToast =>
      _pick('端到端加密口令已保存到密钥库', '端到端加密口令已儲存到金鑰庫', 'Encryption passphrase saved securely');
  String get cloudSyncE2eeDisabledToast =>
      _pick('已关闭端到端加密（下次同步将按明文压缩包上传）', '已關閉端到端加密（下次同步將按明文壓縮包上傳）', 'End-to-end encryption disabled');

  String get cloudSyncAutoStartupTitle =>
      _pick('启动时自动检查拉取', '啟動時自動檢查拉取', 'Auto-sync on startup');
  String get cloudSyncAutoStartupSub => _pick(
        '打开软件后在后台静默检查云端是否有更新并合并',
        '開啟軟體後在背景靜默檢查雲端是否有更新並合併',
        'Silently pull and merge remote updates when the app launches.',
      );
  String get cloudSyncAutoAfterReplyTitle =>
      _pick('对话结束后自动同步', '對話結束後自動同步', 'Auto-sync after replies');
  String get cloudSyncAutoAfterReplySub => _pick(
        '每轮对话结束且空闲 25 秒后静默推送，不打断连续聊天',
        '每輪對話結束且閒置 25 秒後靜默推送，不打斷連續聊天',
        'Quietly push changes 25 seconds after a reply finishes without interrupting chat.',
      );
  String get cloudSyncImagesTitle =>
      _pick('增量同步聊天图片', '增量同步聊天圖片', 'Sync chat images incrementally');
  String get cloudSyncImagesSub => _pick(
        '只上传/下载缺失的图片文件，绝不重复传输（不包含 API Key 与 IM 密钥）',
        '只上傳/下載缺失的圖片檔案，絕不重複傳輸（不包含 API Key 與 IM 金鑰）',
        'Transfer only missing image files (API keys and IM secrets are never synced).',
      );

  // Results & History Modal
  String cloudSyncTestSuccessToast(String account) => _pick(
        '连接成功：$account',
        '連線成功：$account',
        'Connected: $account',
      );
  String cloudSyncFailedToast(Object err) => _pick(
        '云同步失败：$err',
        '雲同步失敗：$err',
        'Cloud sync failed: $err',
      );
  String cloudSyncSuccessToast(
    String actionLabel,
    int rev,
    int uploadedImgs,
    int downloadedImgs,
  ) {
    final imgNote = (uploadedImgs > 0 || downloadedImgs > 0)
        ? _pick(
            '，图片 ↑$uploadedImgs ↓$downloadedImgs',
            '，圖片 ↑$uploadedImgs ↓$downloadedImgs',
            ', images ↑$uploadedImgs ↓$downloadedImgs',
          )
        : '';
    return _pick(
      '$actionLabel（版本 r$rev$imgNote）',
      '$actionLabel（版本 r$rev$imgNote）',
      '$actionLabel (rev $rev$imgNote)',
    );
  }

  String get cloudSyncActionUpToDate =>
      _pick('云端已是最新', '雲端已是最新', 'Already up to date');
  String get cloudSyncActionPushed =>
      _pick('已推送到云端', '已推送到雲端', 'Pushed to cloud');
  String get cloudSyncActionPulled =>
      _pick('已从云端拉取更新', '已從雲端拉取更新', 'Pulled updates from cloud');
  String get cloudSyncActionMerged =>
      _pick('已完成多端合并并同步', '已完成多端合併並同步', 'Merged and synced');
  String get cloudSyncActionRestored =>
      _pick('已恢复历史快照并同步', '已還原歷史快照並同步', 'Restored history snapshot');

  String get cloudHistoryModalTitle =>
      _pick('云端历史快照', '雲端歷史快照', 'Cloud History Snapshots');
  String get cloudHistoryModalSub => _pick(
        '每次同步都会保留最近 5 个版本，可随时一键回滚（恢复后会推送为最新云端版本）',
        '每次同步都會保留最近 5 個版本，可隨時一鍵回滾（還原後會推送為最新雲端版本）',
        'The 5 most recent snapshots are retained for one-click rollback.',
      );
  String get cloudHistoryEmpty =>
      _pick('云端暂无历史快照', '雲端暫無歷史快照', 'No cloud snapshots found yet');
  String get cloudHistoryRestoreButton =>
      _pick('恢复此版本', '還原此版本', 'Restore');
  String get cloudHistoryEncryptedBadge =>
      _pick('已加密', '已加密', 'Encrypted');
  String get cloudHistoryConfirmTitle =>
      _pick('确认回滚到此快照？', '確認回滾到此快照？', 'Restore this snapshot?');
  String cloudHistoryConfirmBody(String name) => _pick(
        '本地对话、角色、记忆与摘要将被替换为快照「$name」中的内容，并同步更新云端最新版本。',
        '本地對話、角色、記憶與摘要將被替換為快照「$name」中的內容，並同步更新雲端最新版本。',
        'Local friends, messages, memories, and summaries will be replaced with "$name" and pushed as the new cloud revision.',
      );
}

/// InheritedWidget providing [AppL10n] down the widget tree.
class AppL10nScope extends InheritedWidget {
  const AppL10nScope({
    super.key,
    required this.l10n,
    required super.child,
  });

  final AppL10n l10n;

  static AppL10n? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<AppL10nScope>()?.l10n;
  }

  @override
  bool updateShouldNotify(covariant AppL10nScope oldWidget) {
    return oldWidget.l10n.language != l10n.language;
  }
}

extension AppL10nContext on BuildContext {
  AppL10n get l10n {
    final scoped = AppL10nScope.maybeOf(this);
    if (scoped != null) return scoped;
    try {
      final lang = select<AppState, AppLanguage>((s) => s.language);
      return AppL10n.of(lang);
    } catch (_) {
      return AppL10n.zhHans;
    }
  }
}
