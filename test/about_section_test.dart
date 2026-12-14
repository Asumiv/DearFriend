import 'dart:convert';

import 'package:dear_friend/app/app_info.dart';
import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/app_update_service.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/settings_screen.dart';
import 'package:dear_friend/ui/widgets/about_section.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Widget _wrapAbout({
  required Widget child,
  AppLanguage language = AppLanguage.zhHans,
  Brightness brightness = Brightness.dark,
  double width = 760,
}) {
  return MaterialApp(
    theme: AppTheme.build(brightness),
    home: AppL10nScope(
      l10n: AppL10n.of(language),
      child: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  );
}

void main() {
  group('AppUpdateService.compareVersions', () {
    test('compares semver strings with optional v prefix and build metadata', () {
      expect(AppUpdateService.compareVersions('v1.3.0', '1.2.1'), greaterThan(0));
      expect(AppUpdateService.compareVersions('1.2.2', 'v1.2.1+5'), greaterThan(0));
      expect(AppUpdateService.compareVersions('v1.2.1', '1.2.1+5'), 0);
      expect(AppUpdateService.compareVersions('1.2.0', '1.2.1'), lessThan(0));
      expect(AppUpdateService.compareVersions('1.2.1-beta.1', '1.2.1'), lessThan(0));
      expect(
        AppUpdateService.compareVersions('1.2.1-beta.2', '1.2.1-beta.1'),
        greaterThan(0),
      );
      expect(
        AppUpdateService.compareVersions('build-20261214-1200', '1.2.1'),
        0,
      );
    });
  });

  group('AppUpdateService.checkForUpdate', () {
    test('detects newer GitHub release and preserves https release URL', () async {
      final client = MockClient((req) async {
        expect(req.url.toString(), AppInfo.latestReleaseApiUrl);
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.3.0',
            'html_url': 'https://github.com/Asumiv/DearFriend/releases/tag/v1.3.0',
            'body': '新增设置关于页与更新检查',
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final service = AppUpdateService(client: client);

      final result = await service.checkForUpdate(currentVersion: '1.2.1');
      expect(result.hasUpdate, isTrue);
      expect(result.displayLatestVersion, 'v1.3.0');
      expect(
        result.releaseUrl,
        'https://github.com/Asumiv/DearFriend/releases/tag/v1.3.0',
      );
      expect(result.releaseNotes, '新增设置关于页与更新检查');
    });

    test('falls back to default releasesUrl when html_url is non-https', () async {
      final client = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.4.0',
            'html_url': 'http://insecure.example.com/release',
          }),
          200,
        );
      });
      final service = AppUpdateService(client: client);

      final result = await service.checkForUpdate(currentVersion: '1.2.1');
      expect(result.hasUpdate, isTrue);
      expect(result.releaseUrl, AppInfo.releasesUrl);
    });

    test('treats 404 (no published releases yet) as already up to date', () async {
      final client = MockClient((_) async => http.Response('Not Found', 404));
      final service = AppUpdateService(client: client);

      final result = await service.checkForUpdate(currentVersion: '1.2.1');
      expect(result.hasUpdate, isFalse);
      expect(result.releaseUrl, AppInfo.releasesUrl);
    });

    test('throws UpdateCheckException on non-2xx server error', () async {
      final client = MockClient((_) async => http.Response('error', 503));
      final service = AppUpdateService(client: client);

      await expectLater(
        () => service.checkForUpdate(currentVersion: '1.2.1'),
        throwsA(isA<UpdateCheckException>()),
      );
    });
  });

  group('AboutSection widget', () {
    testWidgets('renders version card, GitHub star banner, and repo URL', (tester) async {
      final launchedUrls = <String>[];
      final service = AppUpdateService(
        client: MockClient((_) async {
          return http.Response(
            jsonEncode({'tag_name': 'v1.2.1'}),
            200,
          );
        }),
      );

      await tester.pumpWidget(
        _wrapAbout(
          child: AboutSection(
            updateService: service,
            versionLoader: () async =>
                const AppVersionInfo(version: '1.2.1', buildNumber: '5'),
            urlLauncher: (url) async {
              launchedUrls.add(url);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('DearFriend'), findsOneWidget);
      expect(find.text('版本 v1.2.1'), findsOneWidget);
      expect(find.text('检查更新'), findsOneWidget);
      expect(find.text('去点 Star'), findsOneWidget);
      expect(find.text(AppInfo.repoUrl), findsOneWidget);

      // Tap "去点 Star" launches the GitHub repo URL.
      await tester.tap(find.text('去点 Star'));
      await tester.pumpAndSettle();
      expect(launchedUrls, [AppInfo.repoUrl]);

      // Tap "检查更新" when already up to date shows toast.
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(find.text('当前已是最新版本 (v1.2.1)'), findsOneWidget);

      // Dismissing the Star banner hides it cleanly.
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      expect(find.text('去点 Star'), findsNothing);
      expect(find.text(AppInfo.repoUrl), findsOneWidget);
    });

    testWidgets('shows update modal when a newer release is found', (tester) async {
      final launchedUrls = <String>[];
      final service = AppUpdateService(
        client: MockClient((_) async {
          return http.Response(
            jsonEncode({
              'tag_name': 'v1.3.0',
              'html_url': 'https://github.com/Asumiv/DearFriend/releases/tag/v1.3.0',
              'body': '- 全新关于页体验',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      await tester.pumpWidget(
        _wrapAbout(
          child: AboutSection(
            updateService: service,
            versionLoader: () async =>
                const AppVersionInfo(version: '1.2.1', buildNumber: '5'),
            urlLauncher: (url) async {
              launchedUrls.add(url);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();

      expect(find.text('发现新版本 v1.3.0'), findsOneWidget);
      expect(find.text('- 全新关于页体验'), findsOneWidget);

      await tester.tap(find.text('前往下载'));
      await tester.pumpAndSettle();
      expect(
        launchedUrls,
        ['https://github.com/Asumiv/DearFriend/releases/tag/v1.3.0'],
      );
    });

    testWidgets('renders cleanly in compact width and English light mode', (tester) async {
      await tester.pumpWidget(
        _wrapAbout(
          language: AppLanguage.en,
          brightness: Brightness.light,
          width: 340,
          child: AboutSection(
            isCompact: true,
            versionLoader: () async =>
                const AppVersionInfo(version: '1.2.1', buildNumber: '5'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('DearFriend'), findsOneWidget);
      expect(find.text('Version v1.2.1'), findsOneWidget);
      expect(find.text('Check updates'), findsOneWidget);
      expect(find.text('Star on GitHub'), findsOneWidget);
      expect(find.text('GitHub Repository'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('SettingsView directory navigation', () {
    testWidgets('jumps reliably between About, Language, and API Providers', (tester) async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      late DatabaseHelper dbHelper;
      late AppState state;

      await tester.runAsync(() async {
        dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
        final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());
        state = AppState(
          store: store,
          chatService: OpenAiChatService(),
        );
        await state.initialize();
      });

      tester.view.physicalSize = const Size(1160, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: state,
          child: AppL10nScope(
            l10n: AppL10n.zhHans,
            child: MaterialApp(
              theme: AppTheme.build(Brightness.light),
              home: const Scaffold(body: SettingsView()),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      final scrollFinder = find.byType(SingleChildScrollView).first;
      double currentOffset() =>
          tester.widget<SingleChildScrollView>(scrollFinder).controller!.offset;

      expect(currentOffset(), 0.0);

      // Jump from top directly to About at the bottom.
      await tester.tap(find.text('关于').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final aboutOffset = currentOffset();
      expect(aboutOffset, greaterThan(200));

      // Jump back up to Language from the bottom.
      await tester.tap(find.text('界面语言').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final languageOffset = currentOffset();
      expect(languageOffset, lessThan(aboutOffset));
      expect(languageOffset, greaterThan(0));

      // Jump back to top via API Providers.
      await tester.tap(find.text('API 接口').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(currentOffset(), 0.0);

      await tester.runAsync(() async {
        state.dispose();
        await dbHelper.close();
      });
    });
  });
}
