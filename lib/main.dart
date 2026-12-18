import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app/app_l10n.dart';
import 'app/app_state.dart';
import 'app/theme.dart';
import 'data/db/database_helper.dart';
import 'data/db/database_profile.dart';
import 'data/repositories/local_store.dart';
import 'services/chat_image_store.dart';
import 'services/openai_chat_service.dart';
import 'ui/screens/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();

  runApp(_DatabaseStartup(dbHelper: DatabaseHelper()));
}

class _DatabaseStartup extends StatefulWidget {
  const _DatabaseStartup({required this.dbHelper});

  final DatabaseHelper dbHelper;

  @override
  State<_DatabaseStartup> createState() => _DatabaseStartupState();
}

class _DatabaseStartupState extends State<_DatabaseStartup> {
  late Future<Directory> _opening = _openDatabase();

  Future<Directory> _openDatabase() async {
    await widget.dbHelper.database;
    return widget.dbHelper.protectedMediaRoot();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Directory>(
    future: _opening,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done ||
          snapshot.hasError) {
        return _DatabaseStartupPage(
          failure: snapshot.error,
          onRetry: () => setState(() => _opening = _openDatabase()),
        );
      }
      return ChangeNotifierProvider(
        create: (_) => AppState(
          store: LocalStore(widget.dbHelper),
          chatService: OpenAiChatService(),
          imageStore: ChatImageStore(
            customRootDir: snapshot.requireData,
            restrictToManagedPaths: true,
          ),
          autoUpdateCheckEnabled: true,
          defaultMessageDebounceEnabled: true,
          proactiveSchedulerEnabled: true,
          cloudSyncSchedulerEnabled: true,
        )..initialize(),
        child: const DearFriendApp(),
      );
    },
  );
}

class _DatabaseStartupPage extends StatelessWidget {
  const _DatabaseStartupPage({required this.failure, required this.onRetry});

  final Object? failure;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final locale = WidgetsBinding.instance.platformDispatcher.locale;
    final hant =
        locale.scriptCode == 'Hant' ||
        const ['TW', 'HK', 'MO'].contains(locale.countryCode);
    String text(String hans, String traditional, String english) =>
        locale.languageCode == 'zh' ? (hant ? traditional : hans) : english;
    final error = failure;
    return MaterialApp(
      title: 'DearFriend',
      debugShowCheckedModeBanner: false,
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
                      Text(
                        text(
                          '正在安全打开本地数据…',
                          '正在安全開啟本機資料…',
                          'Opening local data safely…',
                        ),
                      ),
                    ] else ...[
                      Text(
                        text(
                          '暂时无法打开本地数据',
                          '暫時無法開啟本機資料',
                          'Local data could not be opened safely',
                        ),
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (error is UnsafeLegacyProfileException) ...[
                        Text(
                          error.recoveryConflict
                              ? text(
                                  '同时找到旧数据库和预览恢复数据库。为避免选错，未迁移任何数据。',
                                  '同時找到舊資料庫和預覽復原資料庫。為避免選錯，未移轉任何資料。',
                                  'Both the old database and the preview recovery database exist. Neither was migrated.',
                                )
                              : text(
                                  '这个早期预览版数据库含有 QQ 群成员数据。旧版会混用这些内容，请不要用它打开此文件。原数据未变更。',
                                  '這個早期預覽版資料庫含有 QQ 群成員資料。舊版會混用這些內容，請勿用它開啟此檔案。原始資料未變更。',
                                  'This early preview database contains QQ group member data. Older versions can mix this data across chats. The original data has not been changed.',
                                ),
                        ),
                        const SizedBox(height: 8),
                        SelectableText(error.path),
                        const SizedBox(height: 8),
                        Text(
                          error.recoveryConflict
                              ? text(
                                  '退出所有版本。妥善保留两组文件，不要覆盖或删除。先将旧路径的数据库及其 -wal、-shm（如有）移到另一个备份文件夹，再重试以迁移下面的预览备份。',
                                  '關閉所有版本。妥善保留兩組檔案，不要覆寫或刪除。先將舊路徑的資料庫和其 -wal、-shm（如有）移到另一個備份資料夾，再重試以移轉下方的預覽備份。',
                                  'Quit all versions. Keep both file sets; do not overwrite or delete either. To recover the preview shown below, first move the old-path database and its matching -wal and -shm files, if present, to a different archive.',
                                )
                              : text(
                                  '退出所有版本。将上方数据库和它的 -wal、-shm 文件（如有）一起移到下方指定位置，保留原文件名，不要删除或覆盖。再点击重试。程序会迁移出隔离副本，并保留恢复文件。',
                                  '關閉所有版本。將上方資料庫和它的 -wal、-shm 檔案（如有）一起移到下方指定位置，保留原檔名，不要刪除或覆寫。再按重試。程式會移轉出隔離副本，並保留復原檔案。',
                                  'Quit all versions. Move the database and its matching -wal and -shm files, if present, to the location below. Keep the filenames. Do not delete or overwrite them. Retry to create a protected copy; the recovery files remain as an archive.',
                                ),
                        ),
                        const SizedBox(height: 8),
                        SelectableText(error.recoveryPath),
                      ] else
                        Text(
                          text(
                            '请确认没有其他版本正在使用数据库，且应用的数据目录可写。不要删除原数据库。',
                            '請確認沒有其他版本正在使用資料庫，且應用程式的資料目錄可寫入。不要刪除原始資料庫。',
                            'Close other versions and check that the app can write to its data folder. Leave the original database in place.',
                          ),
                        ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: onRetry,
                        child: Text(text('重试', '重試', 'Retry')),
                      ),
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

class DearFriendApp extends StatelessWidget {
  const DearFriendApp({super.key});

  @override
  Widget build(BuildContext context) {
    final themeMode = context.select<AppState, ThemeMode>((s) => s.themeMode);
    final language = context.select<AppState, AppLanguage>((s) => s.language);

    return AppL10nScope(
      l10n: AppL10n.of(language),
      child: MaterialApp(
        title: 'DearFriend',
        debugShowCheckedModeBanner: false,
        locale: language.locale,
        supportedLocales: AppLanguage.values.map((language) => language.locale),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        themeMode: themeMode,
        theme: AppTheme.build(Brightness.light),
        darkTheme: AppTheme.build(Brightness.dark),
        themeAnimationDuration: CladeMotion.themeSwitch,
        themeAnimationCurve: CladeMotion.editorial,
        home: const HomeScreen(),
      ),
    );
  }
}
