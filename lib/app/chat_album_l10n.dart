part of 'app_l10n.dart';

final _chatAlbumEnMonth = DateFormat.yMMMM('en_US');

extension ChatAlbumL10n on AppL10n {
  String get chatAlbumTitle => _pick('聊天相册', '聊天相簿', 'Chat Album');
  String chatAlbumMonth(DateTime timestamp) {
    final local = timestamp.toLocal();
    return language == AppLanguage.en
        ? _chatAlbumEnMonth.format(local)
        : '${local.year}年${local.month}月';
  }

  String get chatAlbumEmpty => _pick('还没有聊天图片', '還沒有聊天圖片', 'No chat images yet');
  String get chatAlbumLoadFailed => _pick('无法读取相册', '無法讀取相簿', 'Could not load the album');
  String get chatAlbumRetry => _pick('重试', '重試', 'Retry');
  String get chatAlbumMore => _pick('加载更早的图片', '載入更早的圖片', 'Load older images');
  String get chatAlbumLoading => _pick('正在加载相册', '正在載入相簿', 'Loading album');
  String get chatAlbumMissing => _pick('原图不可用', '原圖無法使用', 'Original unavailable');
  String chatAlbumThumbnail(String date, int attachment) => _pick(
    '$date 的第 $attachment 张图片',
    '$date 的第 $attachment 張圖片',
    'Image $attachment from $date',
  );
  String get chatAlbumSelect => _pick('选择', '選取', 'Select');
  String get chatAlbumDone => _pick('结束选择', '結束選取', 'Done selecting');
  String chatAlbumSelected(int count) => _pick('已选 $count 张', '已選 $count 張', '$count selected');
  String get chatAlbumExport => _pick('导出原图', '匯出原圖', 'Export originals');
  String chatAlbumExportResult(int saved, int failed) => _pick(
    '已保存 $saved 张原图，$failed 张未保存。',
    '已儲存 $saved 張原圖，$failed 張未儲存。',
    'Saved $saved original(s); $failed not saved.',
  );
  String get chatAlbumExportFailed => _pick('无法导出所选原图', '無法匯出所選原圖', 'Could not export the selected originals');
  String get chatAlbumStorage => _pick('查看图片用量', '查看圖片用量', 'Check image storage');
  String get chatAlbumStorageHint => _pick(
    '统计此相册可读取的原图文件。相册内共享文件只计一次，不同朋友的用量不能直接相加。',
    '統計此相簿可讀取的原圖檔案。相簿內共用檔案只計一次，不同朋友的用量不能直接相加。',
    'Measures readable originals in this album. Shared files count once here, but totals across friends may overlap.',
  );
  String get chatAlbumStorageUnknown => _pick('暂无法统计', '暫時無法統計', 'Storage size unavailable');
  String get chatAlbumInspect => _pick('检查文件（只读）', '檢查檔案（唯讀）', 'Inspect files (read-only)');
  String get chatAlbumInspectFailed => _pick('无法检查文件', '無法檢查檔案', 'Could not inspect files');
  String get chatAlbumViewer => _pick('查看原图', '檢視原圖', 'Image viewer');
  String get chatAlbumPrevious => _pick('上一张', '上一張', 'Previous image');
  String get chatAlbumNext => _pick('下一张', '下一張', 'Next image');
  String get chatAlbumSave => _pick('保存原图', '儲存原圖', 'Save original');
  String get chatAlbumNotSaved => _pick('未保存原图', '未儲存原圖', 'Original not saved');
  String get chatAlbumSaved => _pick('已保存原图', '已儲存原圖', 'Original saved');
  String get chatAlbumCopy => _pick('复制图片', '複製圖片', 'Copy image');
  String get chatAlbumCopied => _pick('已复制图片', '已複製圖片', 'Image copied');
  String get chatAlbumCopyFailed => _pick('未能复制图片', '未能複製圖片', 'Could not copy the image');
  String get chatAlbumSource => _pick('跳到原消息', '跳到原訊息', 'Go to message');
  String get chatAlbumSourceMissing => _pick('原消息已不可用', '原訊息已無法使用', 'The original message is no longer available');
}
