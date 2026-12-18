import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app/app_l10n.dart';
import 'app/app_state.dart';
import 'app/theme.dart';
import 'data/db/database_helper.dart';
import 'data/repositories/local_store.dart';
import 'services/chat_image_store.dart';
import 'services/openai_chat_service.dart';
import 'ui/screens/database_startup_page.dart';
import 'ui/screens/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();

  runApp(DatabaseStartup(dbHelper: DatabaseHelper()));
}

class DatabaseStartup extends StatefulWidget {
  const DatabaseStartup({super.key, required this.dbHelper});

  final DatabaseHelper dbHelper;

  @override
  State<DatabaseStartup> createState() => _DatabaseStartupState();
}

class _DatabaseStartupState extends State<DatabaseStartup> {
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
        return DatabaseStartupPage(
          failure: snapshot.connectionState == ConnectionState.done
              ? snapshot.error
              : null,
          onArchive: widget.dbHelper.archiveUnsafePreview,
          onRetry: () => setState(() {
            _opening = _openDatabase();
          }),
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
