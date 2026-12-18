import 'dart:convert';

import 'package:dear_friend/app/app_info.dart';
import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/local_storage_l10n.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/app_update_service.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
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

    test(
      'falls back to GitHub web redirect and Atom notes on 403 rate limit',
      () async {
        final requestedUrls = <String>[];
        final client = MockClient((req) async {
          requestedUrls.add(req.url.toString());
          if (req.url.toString() == AppInfo.latestReleaseApiUrl) {
            return http.Response(
              '{"message":"API rate limit exceeded"}',
              403,
              headers: {'x-ratelimit-remaining': '0'},
            );
          }
          if (req.url.toString() == AppInfo.latestReleaseWebUrl) {
            expect(req.followRedirects, isFalse);
            return http.Response(
              '',
              302,
              headers: {
                'Location':
                    'https://github.com/Asumiv/DearFriend/releases/tag/v1.4.0',
              },
            );
          }
          if (req.url.toString() == AppInfo.releasesAtomUrl) {
            return http.Response(
              '''
<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <id>tag:github.com,2008:Repository/1/v1.4.0</id>
    <link rel="alternate" type="text/html" href="https://github.com/Asumiv/DearFriend/releases/tag/v1.4.0"/>
    <content type="html">&lt;h3&gt;更新日志&lt;/h3&gt;
&lt;ul&gt;
&lt;li&gt;&lt;strong&gt;限流降级&lt;/strong&gt;：支持 &quot;Web&quot; &amp;amp; Atom 通道&lt;/li&gt;
&lt;li&gt;修复 user&#39;s 检查更新失败&lt;/li&gt;
&lt;/ul&gt;</content>
  </entry>
</feed>
''',
              200,
              headers: {'content-type': 'application/atom+xml; charset=utf-8'},
            );
          }
          return http.Response('unexpected', 500);
        });
        final service = AppUpdateService(client: client);

        final result = await service.checkForUpdate(currentVersion: '1.3.5');
        expect(result.hasUpdate, isTrue);
        expect(result.displayLatestVersion, 'v1.4.0');
        expect(
          result.releaseUrl,
          'https://github.com/Asumiv/DearFriend/releases/tag/v1.4.0',
        );
        expect(
          result.releaseNotes,
          '更新日志\n\n- 限流降级：支持 "Web" & Atom 通道\n- 修复 user\'s 检查更新失败',
        );
        expect(requestedUrls, [
          AppInfo.latestReleaseApiUrl,
          AppInfo.latestReleaseWebUrl,
          AppInfo.releasesAtomUrl,
        ]);
      },
    );

    test(
      'falls back to GitHub web redirect on 429 and skips Atom when already latest',
      () async {
        final requestedUrls = <String>[];
        final client = MockClient((req) async {
          requestedUrls.add(req.url.toString());
          if (req.url.toString() == AppInfo.latestReleaseApiUrl) {
            return http.Response('Too Many Requests', 429);
          }
          if (req.url.toString() == AppInfo.latestReleaseWebUrl) {
            return http.Response(
              '',
              302,
              headers: {
                'location':
                    'https://github.com/Asumiv/DearFriend/releases/tag/v1.3.5',
              },
            );
          }
          return http.Response('unexpected', 500);
        });
        final service = AppUpdateService(client: client);

        final result = await service.checkForUpdate(currentVersion: '1.3.5');
        expect(result.hasUpdate, isFalse);
        expect(result.displayLatestVersion, 'v1.3.5');
        expect(requestedUrls, [
          AppInfo.latestReleaseApiUrl,
          AppInfo.latestReleaseWebUrl,
        ]);
      },
    );

    test(
      'supports web JSON fallback and succeeds even if Atom fetch fails',
      () async {
        final client = MockClient((req) async {
          if (req.url.toString() == AppInfo.latestReleaseApiUrl) {
            return http.Response('rate limited', 403);
          }
          if (req.url.toString() == AppInfo.latestReleaseWebUrl) {
            return http.Response(
              jsonEncode({
                'tag_name': 'v1.4.0',
                'update_url': '/Asumiv/DearFriend/releases/tag/v1.4.0',
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.toString() == AppInfo.releasesAtomUrl) {
            return http.Response('server error', 500);
          }
          return http.Response('unexpected', 500);
        });
        final service = AppUpdateService(client: client);

        final result = await service.checkForUpdate(currentVersion: '1.3.5');
        expect(result.hasUpdate, isTrue);
        expect(result.displayLatestVersion, 'v1.4.0');
        expect(
          result.releaseUrl,
          'https://github.com/Asumiv/DearFriend/releases/tag/v1.4.0',
        );
        expect(result.releaseNotes, isNull);
      },
    );

    test(
      'treats web fallback redirect to releases index as no published releases',
      () async {
        final client = MockClient((req) async {
          if (req.url.toString() == AppInfo.latestReleaseApiUrl) {
            return http.Response('rate limited', 403);
          }
          if (req.url.toString() == AppInfo.latestReleaseWebUrl) {
            return http.Response(
              '',
              302,
              headers: {'location': AppInfo.releasesUrl},
            );
          }
          return http.Response('unexpected', 500);
        });
        final service = AppUpdateService(client: client);

        final result = await service.checkForUpdate(currentVersion: '1.3.5');
        expect(result.hasUpdate, isFalse);
        expect(result.releaseUrl, AppInfo.releasesUrl);
      },
    );

    test('rejects untrusted redirect host during web fallback', () async {
      final client = MockClient((req) async {
        if (req.url.toString() == AppInfo.latestReleaseApiUrl) {
          return http.Response('rate limited', 403);
        }
        if (req.url.toString() == AppInfo.latestReleaseWebUrl) {
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://evil.example.com/Asumiv/DearFriend/releases/tag/v9.9.9',
            },
          );
        }
        return http.Response('unexpected', 500);
      });
      final service = AppUpdateService(client: client);

      await expectLater(
        () => service.checkForUpdate(currentVersion: '1.3.5'),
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
    testWidgets(
      'jumps reliably between About, Chat & Memory, General, and API Providers',
      (tester) async {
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

      final scrollFinder = find.byKey(const ValueKey('settings-content-scroll'));
      double currentOffset() =>
          tester.widget<SingleChildScrollView>(scrollFinder).controller!.offset;

      expect(currentOffset(), 0.0);

      // Jump from top directly to About at the bottom.
      await tester.tap(find.text('关于').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final aboutOffset = currentOffset();
      expect(aboutOffset, greaterThan(200));

      // The new directory entry opens the actual on-demand storage panel.
      await tester.tap(find.text(AppL10n.zhHans.localStorageTitle).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final storageOffset = currentOffset();
      expect(storageOffset, lessThan(aboutOffset));
      expect(find.byKey(const ValueKey('local-storage-scan')).hitTestable(), findsOneWidget);

      // Jump back up to Chat & Memory from Storage.
      await tester.tap(find.text('对话与记忆').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final chatMemoryOffset = currentOffset();
      expect(chatMemoryOffset, lessThan(aboutOffset));
      expect(chatMemoryOffset, greaterThan(0));

      // Jump further up to General (Appearance + Language + Desktop Window).
      await tester.tap(find.text('通用设置').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final generalOffset = currentOffset();
      expect(generalOffset, lessThan(chatMemoryOffset));
      expect(generalOffset, greaterThan(0));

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

  group('Automatic startup & periodic update checks', () {
    test(
      'checks on startup, re-checks periodically, deduplicates same version, '
      'and re-prompts on newer version until disposed',
      () async {
        SharedPreferences.setMockInitialValues({});
        DatabaseHelper.ensurePlatformInitialized();
        final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
        final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());

        var requestCount = 0;
        var publishedTag = 'v1.3.5';
        final updateService = AppUpdateService(
          client: MockClient((_) async {
            requestCount++;
            return http.Response(
              jsonEncode({
                'tag_name': publishedTag,
                'html_url':
                    'https://github.com/Asumiv/DearFriend/releases/tag/$publishedTag',
                'body': 'Release $publishedTag',
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );

        final state = AppState(
          store: store,
          chatService: OpenAiChatService(),
          updateService: updateService,
          versionLoader: () async =>
              const AppVersionInfo(version: '1.3.1', buildNumber: '7'),
          autoUpdateCheckEnabled: true,
          updateCheckInterval: const Duration(milliseconds: 60),
        );

        try {
          await state.initialize();
          // Wait for startup check to settle.
          await Future<void>.delayed(const Duration(milliseconds: 25));

          expect(requestCount, greaterThanOrEqualTo(1));
          expect(state.hasAvailableUpdate, isTrue);
          expect(state.pendingAutoUpdatePrompt?.displayLatestVersion, 'v1.3.5');

          // Mark v1.3.5 as prompted and let at least one periodic tick run.
          state.markUpdatePrompted(state.pendingAutoUpdatePrompt!);
          expect(state.pendingAutoUpdatePrompt, isNull);

          final countBeforePeriodic = requestCount;
          await Future<void>.delayed(const Duration(milliseconds: 95));
          expect(requestCount, greaterThan(countBeforePeriodic));
          // Same version should not re-trigger auto prompt.
          expect(state.pendingAutoUpdatePrompt, isNull);

          // Simulate a newer release appearing during a periodic tick.
          publishedTag = 'v1.4.0';
          await Future<void>.delayed(const Duration(milliseconds: 95));
          expect(state.latestUpdate?.displayLatestVersion, 'v1.4.0');
          expect(state.pendingAutoUpdatePrompt?.displayLatestVersion, 'v1.4.0');
        } finally {
          state.dispose();
          updateService.dispose();
          await dbHelper.close();
        }

        // After dispose, periodic timer must no longer trigger checks.
        final countAfterDispose = requestCount;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(requestCount, countAfterDispose);
      },
    );

    test('silent background check absorbs errors without crashing', () async {
      SharedPreferences.setMockInitialValues({});
      DatabaseHelper.ensurePlatformInitialized();
      final dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
      final store = LocalStore(dbHelper, secretStore: InMemorySecretStore());

      final updateService = AppUpdateService(
        client: MockClient((_) async => http.Response('error', 503)),
      );
      final state = AppState(
        store: store,
        chatService: OpenAiChatService(),
        updateService: updateService,
        versionLoader: () async =>
            const AppVersionInfo(version: '1.3.1', buildNumber: '7'),
        autoUpdateCheckEnabled: true,
        updateCheckInterval: const Duration(hours: 6),
      );

      try {
        await state.initialize();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(state.hasAvailableUpdate, isFalse);
        expect(state.pendingAutoUpdatePrompt, isNull);
        expect(state.isCheckingUpdate, isFalse);
      } finally {
        state.dispose();
        updateService.dispose();
        await dbHelper.close();
      }
    });

    testWidgets(
      'HomeScreen auto-prompts once on startup update and keeps masthead badge',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        DatabaseHelper.ensurePlatformInitialized();
        late DatabaseHelper dbHelper;
        late AppState state;
        late AppUpdateService updateService;
        final launchedUrls = <String>[];

        await tester.runAsync(() async {
          dbHelper = DatabaseHelper(customPath: inMemoryDatabasePath);
          final store = LocalStore(
            dbHelper,
            secretStore: InMemorySecretStore(),
          );
          updateService = AppUpdateService(
            client: MockClient((_) async {
              return http.Response(
                jsonEncode({
                  'tag_name': 'v1.3.5',
                  'html_url':
                      'https://github.com/Asumiv/DearFriend/releases/tag/v1.3.5',
                  'body': '- 启动自动检查更新测试',
                }),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }),
          );
          state = AppState(
            store: store,
            chatService: OpenAiChatService(),
            updateService: updateService,
            versionLoader: () async =>
                const AppVersionInfo(version: '1.3.1', buildNumber: '7'),
            autoUpdateCheckEnabled: true,
            updateCheckInterval: const Duration(hours: 6),
          );
          await state.initialize();
          await Future<void>.delayed(const Duration(milliseconds: 30));
        });

        tester.view.physicalSize = const Size(1200, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: state,
            child: AppL10nScope(
              l10n: AppL10n.zhHans,
              child: MaterialApp(
                theme: AppTheme.build(Brightness.light),
                home: HomeScreen(
                  urlLauncher: (url) async {
                    launchedUrls.add(url);
                    return true;
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Startup update modal should appear automatically.
        expect(find.text('发现新版本 v1.3.5'), findsOneWidget);
        expect(find.text('- 启动自动检查更新测试'), findsOneWidget);

        // Dismissing modal leaves masthead badge clickable for later.
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect(find.text('发现新版本 v1.3.5'), findsNothing);
        expect(find.text('新版本 v1.3.5'), findsOneWidget);

        // Tapping masthead badge reopens update modal and launches download URL.
        await tester.tap(find.text('新版本 v1.3.5'));
        await tester.pumpAndSettle();
        expect(find.text('发现新版本 v1.3.5'), findsOneWidget);

        await tester.tap(find.text('前往下载'));
        await tester.pumpAndSettle();
        expect(
          launchedUrls,
          ['https://github.com/Asumiv/DearFriend/releases/tag/v1.3.5'],
        );

        await tester.runAsync(() async {
          state.dispose();
          updateService.dispose();
          await dbHelper.close();
        });
      },
    );
  });
}
