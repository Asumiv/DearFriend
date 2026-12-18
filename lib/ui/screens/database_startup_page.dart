import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../app/app_l10n.dart';
import '../../app/theme.dart';
import '../../data/db/database_profile.dart';

/// Shown before preferences, sync, or IM have been initialized.
class DatabaseStartupPage extends StatefulWidget {
  const DatabaseStartupPage({
    super.key,
    required this.failure,
    required this.onRetry,
    required this.onArchive,
    this.supportsArchive,
  });

  final Object? failure;
  final VoidCallback onRetry;
  final Future<void> Function(UnsafeLegacyProfileException) onArchive;
  final bool? supportsArchive;

  @override
  State<DatabaseStartupPage> createState() => _DatabaseStartupPageState();
}

class _DatabaseStartupPageState extends State<DatabaseStartupPage> {
  bool _busy = false;
  bool _archiving = false;
  bool _failed = false;

  @override
  void didUpdateWidget(DatabaseStartupPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.failure, oldWidget.failure)) _failed = false;
  }

  Future<void> _confirmArchive(
    BuildContext context,
    UnsafeLegacyProfileException error,
    AppL10n l10n,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.archiveLabel(error.archivePending)),
          scrollable: true,
          content: Text(l10n.confirmation),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.confirmArchive),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true || !identical(error, widget.failure)) {
        return;
      }
      setState(() {
        _archiving = true;
        _failed = false;
      });
      await widget.onArchive(error);
      if (mounted && identical(error, widget.failure)) widget.onRetry();
    } catch (_) {
      // Do not expose native exception text (or contents of the user's DB).
      if (mounted && identical(error, widget.failure)) {
        setState(() => _failed = true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _archiving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = WidgetsBinding.instance.platformDispatcher.locale;
    final hant = locale.scriptCode == 'Hant' ||
        const ['TW', 'HK', 'MO'].contains(locale.countryCode);
    final l10n = locale.languageCode != 'zh'
        ? AppL10n.en
        : (hant ? AppL10n.zhHant : AppL10n.zhHans);
    final error = widget.failure;
    final preview = error is UnsafeLegacyProfileException ? error : null;
    final offerArchive = (widget.supportsArchive ?? Platform.isWindows) &&
        preview != null && preview.canArchive;
    return MaterialApp(
      title: 'DearFriend',
      debugShowCheckedModeBanner: false,
      locale: l10n.language.locale,
      supportedLocales: AppLanguage.values.map((lang) => lang.locale),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: AppTheme.build(Brightness.light),
      darkTheme: AppTheme.build(Brightness.dark),
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  crossAxisAlignment: error == null
                      ? CrossAxisAlignment.center
                      : CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (error == null) ...[
                      const CircularProgressIndicator(),
                      const SizedBox(height: 16),
                      Text(l10n.opening),
                    ] else ...[
                      Text(l10n.blocked,
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 12),
                      if (preview != null) ...[
                        Text(preview.protectedProfileExists ? l10n.alreadyProtected
                            : preview.recoveryConflict ? l10n.conflict
                            : preview.archivePending ? l10n.pending : l10n.unsafe),
                        const SizedBox(height: 8),
                        SelectableText(preview.path),
                        if (offerArchive && !preview.archivePending && !_failed && !_archiving)
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            title: Text(l10n.manualLabel),
                            children: [_ManualRecovery(preview: preview, l10n: l10n)],
                          )
                        else if (!preview.protectedProfileExists && !_archiving &&
                            (!offerArchive || preview.archivePending)) ...[
                          const SizedBox(height: 8),
                          _ManualRecovery(preview: preview, l10n: l10n),
                        ],
                      ] else
                        Text(l10n.generic),
                      if (_failed || _archiving) ...[
                        const SizedBox(height: 12),
                        Semantics(liveRegion: true,
                          child: Text(_archiving ? l10n.working : l10n.archiveError)),
                      ],
                      const SizedBox(height: 16),
                      if (offerArchive)
                        Wrap(spacing: 8, runSpacing: 8, children: [
                          Builder(builder: (context) => FilledButton(
                            onPressed: _busy || _failed ? null : () => _confirmArchive(context, preview, l10n),
                            child: Text(l10n.archiveLabel(preview.archivePending)),
                          )),
                          OutlinedButton(
                            onPressed: _busy ? null : widget.onRetry,
                            child: Text(l10n.retryLabel),
                          ),
                        ])
                      else
                        FilledButton(onPressed: _busy ? null : widget.onRetry,
                          child: Text(l10n.retryLabel)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ManualRecovery extends StatelessWidget {
  const _ManualRecovery({required this.preview, required this.l10n});
  final UnsafeLegacyProfileException preview;
  final AppL10n l10n;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(preview.recoveryConflict ? l10n.conflictManual
          : preview.archivePending ? l10n.pendingManual : l10n.manual),
      const SizedBox(height: 8),
      SelectableText(preview.recoveryPath),
    ],
  );
}

// Unlike the rest of the app, the startup screen has no database-backed
// language preference or AppL10nScope yet. Use the platform locale.
extension _StartupCopy on AppL10n {
  String pick(String hans, String hant, String en) => switch (language) {
    AppLanguage.zhHans => hans, AppLanguage.zhHant => hant, AppLanguage.en => en,
  };
  String get opening => pick('正在安全打开本地数据…', '正在安全開啟本機資料…', 'Opening local data safely…');
  String get blocked => pick('暂时无法打开本地数据', '暫時無法開啟本機資料', 'Local data could not be opened safely');
  String get retryLabel => pick('重试', '重試', 'Retry');
  String get manualLabel => pick('查看手动恢复步骤', '查看手動復原步驟', 'Show manual recovery steps');
  String archiveLabel(bool pending) => pending
      ? pick('继续安全归档', '繼續安全封存', 'Resume safe archive')
      : pick('一键归档并迁移', '一鍵封存並移轉', 'Archive and migrate');
  String get confirmArchive => pick('已关闭其他版本，继续', '已關閉其他版本，繼續', 'Other versions are closed. Continue');
  String get unsafe => pick(
    '这个早期预览版把 QQ 群成员数据写入了旧数据库。旧版可能混用不同成员的内容，请不要用旧版打开这个文件。',
    '這個早期預覽版把 QQ 群成員資料寫入了舊資料庫。舊版可能混用不同成員的內容，請勿用舊版開啟這個檔案。',
    'This early preview saved QQ group member data in the old database. Do not open this file with an older version: it may mix data from different members.');
  String get confirmation => pick(
    '先退出其他所有版本的 DearFriend，包括托盘里的窗口，保留当前窗口。程序会把旧数据库及配套文件移入恢复文件夹，不覆盖已有文件，再建立隔离副本。原文件会保留在恢复文件夹中，旧版将无法从原位置读取这段历史。迁移成功后将自动打开应用，已启用的云同步和外部 IM 可能恢复运行。',
    '請先退出其他所有版本的 DearFriend，包括系統匣裡的視窗，保留目前視窗。程式會將舊資料庫及配套檔案移入復原資料夾，不覆寫現有檔案，再建立隔離副本。原始檔案會保留在復原資料夾中，舊版將無法從原位置讀取這段歷史。移轉成功後將自動開啟應用程式，已啟用的雲端同步和外部 IM 可能恢復運作。',
    'Quit all other versions of DearFriend, including tray instances. Leave this window open. The old database and its companion files will be moved to the recovery folder without overwriting other files. A protected copy will be created. The originals stay in the recovery folder; older versions will no longer find this history at its old location. After migration the app opens, and any enabled cloud sync or external IM may resume.');
  String get pending => pick(
    '上次安全归档中断了。请关闭其他版本，再继续归档。不要手动拼接两处文件。',
    '上次安全封存中斷了。請關閉其他版本，再繼續封存。不要手動拼接兩處檔案。',
    'The previous archive was interrupted. Close other versions before resuming. Do not manually combine the two file sets.');
  String get pendingManual => pick(
    '恢复目录如下。请保留两个位置的所有文件；如果无法继续归档，请先核对两组文件，不要删除或覆盖。',
    '復原目錄如下。請保留兩個位置的所有檔案；若無法繼續封存，請先核對兩組檔案，不要刪除或覆寫。',
    'The recovery folder is shown below. Keep all files in both locations. If the archive cannot resume, have the two sets checked before moving or replacing anything.');
  String get alreadyProtected => pick(
    '已有隔离数据库，但旧位置也有预览数据。不会自动合并或替换已有数据库。请退出所有版本，保留两组文件，先核对要恢复的是哪一份。',
    '已有隔離資料庫，但舊位置也有預覽資料。不會自動合併或取代現有資料庫。請退出所有版本，保留兩組檔案，先核對要復原的是哪一份。',
    'A protected database already exists alongside preview data in the old location. Nothing will be merged or replaced automatically. Quit all versions and keep both sets while you check which one you need.');
  String get conflict => pick(
    '同时找到了旧数据库和恢复数据库。为避免选错，未自动迁移。',
    '同時找到了舊資料庫和復原資料庫。為避免選錯，未自動移轉。',
    'Both the old database and a recovery database exist. Neither was chosen for automatic migration.');
  String get conflictManual => pick(
    '退出所有版本，保留两组文件。若已确认要恢复下方的预览备份，请先把旧位置的数据库及配套文件移到另一处单独备份，不要覆盖，再重试。',
    '退出所有版本，保留兩組檔案。若已確認要復原下方的預覽備份，請先把舊位置的資料庫及配套檔案移至另一處單獨備份，不要覆寫，再重試。',
    'Quit all versions and retain both file sets. If the recovery database below is the one you want, first move the old database and its companion files to a separate backup without overwriting anything, then retry.');
  String get manual => pick(
    '退出所有版本，将上方数据库和同名的 -wal、-shm、-journal 文件（如有）一起移到下方位置。保留原文件名，不删除或覆盖。重新打开此版本并重试，会建立隔离副本并保留恢复文件。',
    '退出所有版本，將上方資料庫和同名的 -wal、-shm、-journal 檔案（如有）一起移到下方位置。保留原檔名，不要刪除或覆寫。重新開啟此版本並重試，會建立隔離副本並保留復原檔案。',
    'Quit all versions. Move the database above and its matching -wal, -shm and -journal files, if present, to the location below. Keep the filenames; do not delete or overwrite anything. Reopen this version and retry to create a protected copy and retain the archive.');
  String get generic => pick(
    '请确认没有其他版本正在使用数据库，且应用的数据目录可写。不要删除原数据库。',
    '請確認沒有其他版本正在使用資料庫，且應用程式的資料目錄可寫入。不要刪除原始資料庫。',
    'Close other versions and check that the app can write to its data folder. Leave the original database in place.');
  String get working => pick('正在安全归档，请保持窗口打开…', '正在安全封存，請保持視窗開啟…', 'Archiving safely. Keep this window open…');
  String get archiveError => pick(
    '无法确认归档安全，未继续迁移。请保留两个位置的文件，退出其他版本并检查目录权限，然后点「重试」重新检查。',
    '無法確認封存安全，未繼續移轉。請保留兩個位置的檔案，退出其他版本並檢查目錄權限，再按「重試」重新檢查。',
    'The archive could not finish safely. Keep all files in both locations. Close other versions, check folder permissions, and select Retry to check again.');
}
