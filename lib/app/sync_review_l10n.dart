part of 'app_l10n.dart';

extension SyncReviewStrings on AppL10n {
  String get reviewSync => _pick('预览同步', '預覽同步', 'Preview sync');
  String get reviewHelp => _pick(
    '确认前不会修改本地或云端数据。',
    '確認前不會修改本機或雲端資料。',
    'Nothing changes locally or in the cloud until you confirm.',
  );
  String reviewCount(int n, int c, int r) => _pick(
    '云端 v$r · $n 项差异 · $c 项冲突',
    '雲端 v$r · $n 項差異 · $c 項衝突',
    'Cloud v$r · $n differences · $c conflicts',
  );
  String get localCopy => _pick('本地', '本機', 'Local');
  String get cloudCopy => _pick('云端', '雲端', 'Cloud');
  String get deletedCopy => _pick('已删除', '已刪除', 'Deleted');
  String get missingCopy => _pick('无此记录', '沒有這筆記錄', 'Not present');
  String encryptionChange(bool on) => on
      ? _pick('本次同步将开启云端快照加密。', '本次同步將開啟雲端快照加密。', 'Applying will encrypt the new cloud snapshot.')
      : _pick(
          '注意：本次同步将上传未加密的快照。',
          '注意：本次同步將上傳未加密的快照。',
          'Warning: applying will upload an unencrypted snapshot.',
        );
  String get onlyConflicts => _pick('仅看冲突', '僅顯示衝突', 'Conflicts only');
  String get syncUnchanged => _pick('本地和云端没有数据差异。', '本機和雲端沒有資料差異。', 'Local and cloud records match.');
  String get syncApply => _pick('确认同步', '確認同步', 'Apply sync');
  String chooseAll(String side) => _pick('冲突全部保留$side', '衝突全部保留$side', 'Keep $side for all conflicts');
  String keepSide(String side) => _pick('保留$side', '保留$side', 'Keep $side');
  String get syncFields => _pick('查看完整差异', '檢視完整差異', 'Compare full records');
  String get timelineTitle => _pick('同步时间线', '同步時間軸', 'Sync timeline');
  String get timelineNote => _pick(
    '只记录本机最近 80 次同步，不保存聊天内容和凭据。',
    '只記錄本機最近 80 次同步，不儲存聊天內容與憑證。',
    'The last 80 syncs on this device. No conversations or credentials are logged.',
  );
  String get timelineEmpty => _pick('尚无同步记录。', '尚無同步記錄。', 'No syncs recorded yet.');
  String reviewType(String t) => switch (t) {
    'message' => _pick('消息', '訊息', 'Message'),
    'persona' => _pick('朋友', '朋友', 'Friend'),
    'memory' => _pick('记忆', '記憶', 'Memory'),
    _ => _pick('上下文摘要', '上下文摘要', 'Context summary'),
  };
  String reviewOp(String op) => switch (op) {
    'upToDate' => cloudSyncActionUpToDate,
    'merged' => cloudSyncActionMerged,
    'pushed' => cloudSyncActionPushed,
    'pulled' => cloudSyncActionPulled,
    'restoredHistory' => cloudSyncActionRestored,
    'auto' => _pick('自动同步', '自動同步', 'Auto sync'),
    'restore' => cloudSyncActionRestored,
    _ => _pick('手动同步', '手動同步', 'Manual sync'),
  };
  String _requestPhase(SyncRequestPhase value) => switch (value) {
    SyncRequestPhase.readManifest => _pick('读取同步清单', '讀取同步清單', 'Read sync manifest'),
    SyncRequestPhase.readSnapshot => _pick('读取云端快照', '讀取雲端快照', 'Read cloud snapshot'),
    SyncRequestPhase.listHistory => _pick('读取版本历史', '讀取版本紀錄', 'List version history'),
    SyncRequestPhase.stageSnapshot => _pick('上传未发布的快照', '上傳尚未發布的快照', 'Stage snapshot'),
    SyncRequestPhase.publishManifest => _pick('发布同步清单', '發布同步清單', 'Publish sync manifest'),
  };

  String _requestStep(CloudSyncRequestStep value) => switch (value) {
    CloudSyncRequestStep.connect => _pick('访问应用文件夹', '存取應用程式資料夾', 'Open app folder'),
    CloudSyncRequestStep.folderRead => _pick('检查目录', '檢查目錄', 'Check folder'),
    CloudSyncRequestStep.folderCreate => _pick('创建目录', '建立目錄', 'Create folder'),
    CloudSyncRequestStep.metadata => _pick('读取文件信息', '讀取檔案資訊', 'Read file metadata'),
    CloudSyncRequestStep.download => _pick('下载文件', '下載檔案', 'Download file'),
    CloudSyncRequestStep.upload => _pick('上传文件', '上傳檔案', 'Upload file'),
    CloudSyncRequestStep.uploadSession => _pick('建立分片上传会话', '建立分段上傳工作階段', 'Open upload session'),
    CloudSyncRequestStep.uploadChunk => _pick('上传分片', '上傳分段', 'Upload chunk'),
    CloudSyncRequestStep.directoryList => _pick('读取目录', '讀取目錄', 'List folder'),
    CloudSyncRequestStep.remove => _pick('清理旧云端文件', '清理舊雲端檔案', 'Remove old cloud file'),
  };

  String reviewIssue(SyncDiagnostic d) {
    final message = switch (d.issue) {
      SyncIssue.summaryChain => _pick(
        '两份上下文摘要覆盖相同的对话。请为这位朋友的摘要选择同一侧。',
        '兩份上下文摘要涵蓋相同的對話。請為這位朋友的摘要選擇同一側。',
        'The summary chains cover the same turns. Choose the same side for this friend’s summaries.',
      ),
      SyncIssue.published => _pick(
        '云端已提交，但本机尚未完成同步。已暂停自动同步以保留本地更改；请重新预览。',
        '雲端已提交，但本機尚未完成同步。已暫停自動同步以保留本機變更；請重新預覽。',
        'The cloud revision was saved but local sync did not finish. Auto-sync is paused to protect local edits; preview again.',
      ),
      SyncIssue.encryptionMode => _pick(
        '加密方式不同。请在同步预览中确认变更。',
        '加密方式不同。請在同步預覽中確認變更。',
        'Encryption settings differ. Confirm the change in the preview.',
      ),
      SyncIssue.conflicts => _pick(
        '有并行修改。打开预览并为各项冲突选择版本。',
        '有並行修改。開啟預覽並為各項衝突選擇版本。',
        'Concurrent edits need a decision. Open the preview and choose each version.',
      ),
      SyncIssue.stale => _pick(
        '数据或账号已变化，未套用旧选择。请重新预览。',
        '資料或帳號已變更，未套用舊選擇。請重新預覽。',
        'The data or account changed. Reopen the preview; your old choices were not replayed.',
      ),
      SyncIssue.busy => _pick(
        '请等待当前对话或同步完成，再打开预览。',
        '請等待目前對話或同步完成，再開啟預覽。',
        'Wait for the current reply or sync to finish, then reopen the preview.',
      ),
      SyncIssue.dependencies => _pick(
        '不能同时删除朋友并保留其消息或记忆。请为关联记录选择一致的版本。',
        '不能同時刪除朋友並保留其訊息或記憶。請為關聯記錄選擇一致的版本。',
        'A retained record needs its friend. Keep the friend or choose the deleted versions of their records.',
      ),
      SyncIssue.authentication => _pick(
        '请测试连接以更新登录，或重新授权账号并核对目录权限。',
        '請測試連線以更新登入，或重新授權帳號並核對目錄權限。',
        'Test the connection to renew sign-in, or sign in again and check folder permissions.',
      ),
      SyncIssue.passphrase => _pick(
        '无法解密。请确认此设备使用与云端相同的加密口令。',
        '無法解密。請確認此裝置使用與雲端相同的加密密碼。',
        'Decryption failed. Check that this device has the same encryption passphrase.',
      ),
      SyncIssue.snapshot => _pick(
        '云端快照缺失、损坏或版本不兼容。请检查历史版本，不要覆盖云端。',
        '雲端快照遺失、損毀或版本不相容。請檢查歷史版本，不要覆蓋雲端。',
        'Cloud snapshot is missing, damaged or incompatible. Check version history before replacing it.',
      ),
      SyncIssue.version => _pick(
        '服务未提供可安全写入的 ETag。请启用强 ETag 或改用支持版本检查的存储。',
        '服務未提供可安全寫入的 ETag。請啟用強 ETag 或改用支援版本檢查的儲存。',
        'No usable version tag. Enable strong ETags or choose storage with conditional write support.',
      ),
      SyncIssue.requestRejected => _pick(
        '云端拒绝了这次同步请求。',
        '雲端拒絕了這次同步請求。',
        'The cloud provider rejected this sync request.',
      ),
      SyncIssue.network => _pick(
        '无法访问云端。请检查网络、同步目录及服务状态后重试。',
        '無法存取雲端。請檢查網路、同步目錄及服務狀態後重試。',
        'Cloud request failed. Check connectivity, sync folder and service status, then retry.',
      ),
      SyncIssue.storage => _pick(
        '本地存储错误。请检查磁盘空间与写入权限。',
        '本機儲存錯誤。請檢查磁碟空間與寫入權限。',
        'Local storage failed. Check free space and write permissions.',
      ),
      SyncIssue.quota => _pick(
        '云端容量或上传大小受限。请释放空间或检查服务限制。',
        '雲端容量或上傳大小受限。請釋放空間或檢查服務限制。',
        'Cloud storage or upload size limit reached. Free space or check the provider limit.',
      ),
      SyncIssue.unknown => _pick(
        '同步未完成。请检查连接和可用空间，再重新预览。',
        '同步未完成。請檢查連線與可用空間，再重新預覽。',
        'Sync did not finish. Check the connection and free space, then preview again.',
      ),
    };
    final summary = d.status == null ? message : '$message (HTTP ${d.status})';
    final details = [
      if (d.phase case final phase?) _requestPhase(phase),
      if (d.step case final step?) _requestStep(step),
      if (d.graphError case final code?) code.name,
    ];
    return details.isEmpty ? summary : '$summary\n${details.join(' · ')}';
  }
}
