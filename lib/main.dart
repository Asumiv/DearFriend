import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app/app_l10n.dart';
import 'app/app_state.dart';
import 'app/theme.dart';
import 'data/db/database_helper.dart';
import 'data/repositories/local_store.dart';
import 'services/openai_chat_service.dart';
import 'ui/screens/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  DatabaseHelper.ensurePlatformInitialized();

  final dbHelper = DatabaseHelper();
  final store = LocalStore(dbHelper);
  final chatService = OpenAiChatService();

  runApp(
    ChangeNotifierProvider(
      create: (_) => AppState(
        store: store,
        chatService: chatService,
        autoUpdateCheckEnabled: true,
        defaultMessageDebounceEnabled: true,
        proactiveSchedulerEnabled: true,
        cloudSyncSchedulerEnabled: true,
      )..initialize(),
      child: const DearFriendApp(),
    ),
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
