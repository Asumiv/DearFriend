import 'app_l10n.dart';
import '../data/models/local_storage_report.dart';

extension LocalStorageL10n on AppL10n {
  String _localStorageText(String hans, String hant, String en) =>
      switch (language) {
        AppLanguage.zhHans => hans,
        AppLanguage.zhHant => hant,
        AppLanguage.en => en,
      };

  String get localStorageTitle =>
      _localStorageText('本地存储', '本機儲存空間', 'Local Storage');

  String get localStorageSubtitle => _localStorageText(
    '查看 DearFriend 在此设备上的空间占用。扫描只在本机进行，不会更改文件。',
    '查看 DearFriend 在此裝置上的空間用量。掃描僅在本機進行，不會變更檔案。',
    'See how much space DearFriend uses on this device. Scans stay on-device and do not change files.',
  );

  String get localStorageScan =>
      _localStorageText('扫描存储', '掃描儲存空間', 'Scan storage');
  String get localStorageRefresh => _localStorageText('刷新扫描', '重新掃描', 'Rescan');
  String get localStorageScanning =>
      _localStorageText('正在扫描…', '正在掃描…', 'Scanning…');
  String get localStorageScanFailed => _localStorageText(
    '本地存储扫描失败，可以重试。',
    '本機儲存掃描失敗，可以重試。',
    'Could not scan local storage. Try again.',
  );
  String get localStorageScanPrompt => _localStorageText(
    '扫描后可查看总占用、分类明细和每位朋友的用量。',
    '掃描後可查看總用量、分類明細與每位朋友的用量。',
    'Scan to see the total, breakdown, and each friend’s usage.',
  );
  String get localStorageOnDisk =>
      _localStorageText('磁盘用量', '磁碟用量', 'Used on disk');
  String get localStorageInventoryHint => _localStorageText(
    '数据库类别为估算值，不含系统和其他应用。磁盘文件仅供查看。',
    '資料庫分類為估算值，不含系統與其他應用程式。磁碟檔案僅供查看。',
    'Database categories are estimates. System storage and other apps are excluded. Disk files are read-only here.',
  );
  String get localStorageIncomplete => _localStorageText(
    '部分数据无法读取。以下为已扫描的用量，可能低于实际占用。',
    '部分資料無法讀取。以下為已掃描的用量，可能低於實際用量。',
    'Some data could not be read. The measured usage may be lower than the actual total.',
  );

  String localStorageCategory(LocalStorageKind kind) => switch (kind) {
    LocalStorageKind.chatImages => _localStorageText(
      '聊天图片',
      '聊天圖片',
      'Chat images',
    ),
    LocalStorageKind.chatRecords => _localStorageText(
      '聊天记录和草稿',
      '聊天記錄與草稿',
      'Chat records & drafts',
    ),
    LocalStorageKind.avatars => _localStorageText('头像', '頭像', 'Avatars'),
    LocalStorageKind.cache => _localStorageText('磁盘缓存', '磁碟快取', 'Disk cache'),
    LocalStorageKind.memories => _localStorageText('记忆', '記憶', 'Memories'),
    LocalStorageKind.other => _localStorageText('其他', '其他', 'Other'),
  };

  String get localStorageFriends =>
      _localStorageText('按朋友查看用量', '依朋友查看用量', 'Usage by friend');
  String get localStorageFriendsHint => _localStorageText(
    '共享文件的用量按朋友分摊，未归属的数据和数据库额外占用只计入总用量。',
    '共用檔案的用量依朋友分攤，未歸屬的資料與資料庫額外用量只計入總用量。',
    'Shared files are split among friends. Unassigned data and database overhead appear only in the total.',
  );
  String get localStorageNoFriends => _localStorageText(
    '没有朋友用量可显示',
    '沒有朋友用量可顯示',
    'No per-friend usage to show',
  );

  String get localStorageUnreferenced => _localStorageText(
    '查看未被引用的文件',
    '查看未被引用的檔案',
    'Files without database references',
  );
  String get localStorageKeepFiles => _localStorageText(
    '未找到引用并不表示可以删除。这里只供查看，所有文件都保留。',
    '未找到引用並不表示可以刪除。這裡僅供查看，所有檔案都會保留。',
    'A missing reference does not mean a file is safe to delete. This list is read-only; all files are kept.',
  );
  String localStorageCandidateCount(int count) => _localStorageText(
    '发现 $count 个可能未被引用的文件',
    '發現 $count 個可能未被引用的檔案',
    count == 1
        ? '1 possibly unreferenced file'
        : '$count possibly unreferenced files',
  );
  String localStorageCandidateSample(int shown, int total) => _localStorageText(
    '列出 $total 个候选文件中的 $shown 个。',
    '列出 $total 個候選檔案中的 $shown 個。',
    'Showing $shown of $total candidates.',
  );
  String get localStorageNoCandidates => _localStorageText(
    '已扫描的文件中没有发现候选文件',
    '已掃描的檔案中沒有發現候選檔案',
    'No candidates found in scanned files',
  );

  String get localStorageClearRam =>
      _localStorageText('清理图片内存缓存', '清除圖片記憶體快取', 'Clear in-memory image cache');
  String get localStorageRamScope => _localStorageText(
    '只移除内存中可重建的图片缓存。不清理磁盘文件，也不会释放磁盘空间。',
    '僅移除記憶體中可重建的圖片快取。不清理磁碟檔案，也不會釋放磁碟空間。',
    'Only removes rebuildable image entries in RAM. No files are deleted, and no disk space is freed.',
  );
  String localStorageRamAmount(int count, String bytes) => _localStorageText(
    '$count 个缓存项 · $bytes',
    '$count 個快取項目 · $bytes',
    count == 1 ? '1 cached entry · $bytes' : '$count cached entries · $bytes',
  );
  String get localStorageRamEmpty => _localStorageText(
    '没有可清理的图片内存缓存',
    '沒有可清除的圖片記憶體快取',
    'No in-memory image cache to clear',
  );
  String get localStorageRamChanged => _localStorageText(
    '缓存已变化或仍在加载，未清理。请重新预览。',
    '快取已變更或仍在載入，未清除。請重新預覽。',
    'The cache changed or is still loading. Nothing was cleared. Open a new preview to try again.',
  );
  String get localStorageRamError => _localStorageText(
    '无法读取或清理图片内存缓存。',
    '無法讀取或清除圖片記憶體快取。',
    'Could not inspect or clear the in-memory image cache.',
  );
  String localStorageRamCleared(int count, String bytes) => _localStorageText(
    '已清理 $count 个图片缓存项，移除了 $bytes 的内存缓存。',
    '已清除 $count 個圖片快取項目，移除了 $bytes 的記憶體快取。',
    count == 1
        ? 'Removed 1 image cache entry ($bytes).'
        : 'Removed $count image cache entries ($bytes).',
  );
  String get localStorageConfirmClear =>
      _localStorageText('清理缓存', '清除快取', 'Clear cache');

  String get chatAlbumStorageInspectTitle => _localStorageText(
    '检查未引用的聊天图片',
    '檢查未被引用的聊天圖片',
    'Review unreferenced chat images',
  );
  String get chatAlbumStorageInspectScope => _localStorageText(
    '检查覆盖本机所有朋友。当前记录未引用的图片仍可能被草稿、历史版本、备份或同步使用，因此不会删除任何磁盘文件。',
    '檢查涵蓋本機所有朋友。目前記錄未引用的圖片仍可能被草稿、歷史版本、備份或同步使用，因此不會刪除任何磁碟檔案。',
    'This check covers all friends on this device. Images not referenced in the current database may still be needed by drafts, history, backups, or sync. No disk files will be deleted.',
  );
  String chatAlbumStorageSample(int count) => _localStorageText(
    '以下为发现的 $count 张当前未找到引用的图片样例。',
    '以下為發現的 $count 張目前未找到引用的圖片範例。',
    'Showing $count chat images without a current database reference.',
  );
  String get chatAlbumStorageNoSample => _localStorageText(
    '扫描样例里没有未引用的聊天图片。',
    '掃描範例裡沒有未被引用的聊天圖片。',
    'No unreferenced chat images in the scan sample.',
  );

  String get localStorageBackupExclusions => _localStorageText(
    'JSON 不包含图片或头像文件，也不包含未发送的草稿。',
    'JSON 不包含圖片或頭像檔案，也不包含未傳送的草稿。',
    'The JSON excludes image and avatar files and unsent drafts.',
  );
  String get localStorageBackupLimit =>
      '${_localStorageText('导出聊天、记忆和朋友设定。', '匯出聊天、記憶與朋友設定。', 'Export chats, memories, and friend settings. ')}$localStorageBackupExclusions';
}
