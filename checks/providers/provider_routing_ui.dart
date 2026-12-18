import 'dart:io';

import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/provider_routing.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/ui/screens/home_screen.dart';
import 'package:dear_friend/ui/screens/settings_screen.dart';
import 'package:dear_friend/ui/widgets/provider_routing_section.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const source = ApiProviderConfig(
    id: 'source', name: 'Source', baseUrl: 'https://source.example/v1',
    apiKey: 'source-secret', model: 'source-model',
  );
  const target = ApiProviderConfig(
    id: 'target', name: 'Target', baseUrl: 'https://target.example/v1',
    apiKey: 'target-secret', model: 'target-model',
  );

  testWidgets('provider picker does not authorize fallback; only review approval can send photos', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late AppState state;
    late DatabaseHelper db;
    late Directory root;
    var attempts = 0;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('df_provider_routing_ui_');
      db = DatabaseHelper(customPath: inMemoryDatabasePath);
      state = AppState(
        store: LocalStore(db, secretStore: InMemorySecretStore()),
        imageStore: ChatImageStore(customRootDir: root),
        chatService: OpenAiChatService(client: MockClient((_) async {
          attempts++;
          return http.Response('unexpected network request', 400);
        })),
      );
      await state.initialize();
      await state.saveProvider(source);
      await state.saveProvider(target);
      await state.setProviderModelOverride(target, const ProviderModelOverride(vision: true));
    });
    addTearDown(() async {
      state.dispose();
      await db.close();
      await root.delete(recursive: true);
    });
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> mount(Brightness brightness, {
      double scale = 1, AppL10n l10n = AppL10n.en, Widget home = const SettingsScreen(),
    }) =>
        tester.pumpWidget(ChangeNotifierProvider.value(
          value: state,
          child: AppL10nScope(
            l10n: l10n,
            child: MaterialApp(
              theme: AppTheme.build(brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: home,
            ),
          ),
        ));
    await mount(Brightness.light);
    Finder inRoutingSection(Finder matching) =>
        find.descendant(of: find.byType(ProviderRoutingSection), matching: matching);
    Future<void> completeTransition() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    final off = inRoutingSection(find.text('Off'));
    expect(off, findsNWidgets(2));
    expect(find.textContaining('No priced usage yet'), findsOneWidget);
    final configure = inRoutingSection(find.widgetWithText(OutlinedButton, 'Configure')).first;
    final routesPanel = find.byKey(const ValueKey('provider-routes-panel'));
    final usagePanel = find.byKey(const ValueKey('provider-usage-panel'));
    final routeTitle = inRoutingSection(find.text('Automatic fallback'));
    expect(inRoutingSection(find.text(AppL10n.en.apiRouteSource)), findsNothing);
    expect(routesPanel, findsOneWidget);
    expect(usagePanel, findsOneWidget);
    expect(tester.widget<Text>(find.text('Endpoint routing and usage')).style?.fontSize, 20);
    expect(inRoutingSection(find.byType(DropdownButton<String>)), findsNothing);
    expect(inRoutingSection(find.text('Current model capabilities')), findsNothing);
    expect(inRoutingSection(find.text('Discover model capabilities')), findsNothing);
    expect(inRoutingSection(find.text('Manual override')), findsNothing);
    expect(tester.getCenter(configure).dx, greaterThan(tester.getCenter(routeTitle).dx));
    expect(inRoutingSection(find.text('Provider-reported')), findsOneWidget);
    expect(inRoutingSection(find.text('Locally estimated')), findsOneWidget);
    final approve = find.widgetWithText(FilledButton, 'Approve transfer');

    Finder endpoint(String url) => find.byWidgetPredicate(
      (widget) => widget is SelectableText && widget.data == url,
    );

    Future<void> pickDestination() async {
      await tester.ensureVisible(configure);
      await completeTransition();
      await tester.tap(configure);
      await completeTransition();
      expect(tester.widget<FilledButton>(approve).onPressed, isNull);
      expect(endpoint(source.normalizedBaseUrl), findsOneWidget);
      await tester.tap(find.ancestor(
        of: find.text('Choose an endpoint'),
        matching: find.byType(DropdownButton<String>),
      ));
      await completeTransition();
      await tester.tap(find.text('Target · target-model').last);
      await completeTransition();
      expect(endpoint(target.normalizedBaseUrl), findsOneWidget);
      expect(find.textContaining('target-secret'), findsNothing);
      expect(state.providerRoute(source, ProviderRouteKind.fallback), isNull);
    }

    await pickDestination();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await completeTransition();
    expect(state.providerRoute(source, ProviderRouteKind.fallback), isNull);

    await pickDestination();
    await tester.runAsync(() => state.saveProvider(
      target.copyWith(baseUrl: 'https://different.example/v1'),
    ));
    await tester.pump();
    await tester.tap(approve);
    await completeTransition();
    expect(state.providerRoute(source, ProviderRouteKind.fallback), isNull);
    expect(find.textContaining('The endpoint or model changed'), findsOneWidget);
    await tester.runAsync(() => state.saveProvider(target));
    await tester.pump();

    await pickDestination();
    final photos = find.byType(CheckboxListTile);
    expect(tester.widget<CheckboxListTile>(photos).value, isFalse);
    await tester.tap(photos);
    await completeTransition();
    await tester.tap(approve);
    await completeTransition();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    final approved = state.providerRoute(source, ProviderRouteKind.fallback);
    expect(approved?.destinationId, target.id);
    expect(approved?.allowImages, isTrue);
    expect(state.providerRoute(source, ProviderRouteKind.vision), isNull);
    expect(attempts, 0);

    Future<void> selectCard(ApiProviderConfig provider) async {
      final card = find.text(provider.name);
      await tester.ensureVisible(card);
      await completeTransition();
      await tester.tap(card);
      await completeTransition();
      expect(state.defaultProviderId, provider.id);
    }

    await selectCard(target);
    expect(off, findsNWidgets(2));
    await selectCard(source);
    expect(inRoutingSection(endpoint(target.normalizedBaseUrl)), findsOneWidget);
    final revoke = inRoutingSection(find.widgetWithText(TextButton, 'Revoke'));
    await tester.ensureVisible(revoke);
    await completeTransition();
    await tester.tap(revoke);
    await completeTransition();
    expect(state.providerRoute(source, ProviderRouteKind.fallback), isNull);
    expect(attempts, 0);

    final visionGrant = state.setProviderRoute(
      source, target, kind: ProviderRouteKind.vision,
    );
    await completeTransition();
    await visionGrant;
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.physicalSize = const Size(360, 810);
    final narrow = AppL10n.zhHans;
    await mount(Brightness.dark, scale: 1.25, l10n: narrow, home: const HomeScreen());
    await completeTransition();
    await tester.tap(find.text(narrow.navSettings));
    await completeTransition();
    final visionTitle = inRoutingSection(find.text(narrow.apiRouteVision));
    await tester.ensureVisible(visionTitle);
    await completeTransition();
    expect(Theme.of(tester.element(routesPanel)).brightness, Brightness.dark);
    expect(inRoutingSection(find.text(narrow.apiRouteSource)), findsNothing);
    expect(inRoutingSection(find.text(narrow.apiRouteApproved)), findsOneWidget);
    expect(inRoutingSection(endpoint(target.normalizedBaseUrl)), findsOneWidget);
    final compactConfigure = inRoutingSection(find.widgetWithText(OutlinedButton, narrow.apiRouteConfigure)).last;
    expect(tester.getCenter(compactConfigure).dx, greaterThan(tester.getCenter(visionTitle).dx));
    await tester.ensureVisible(compactConfigure);
    await completeTransition();
    await tester.tap(compactConfigure);
    await completeTransition();
    expect(find.text(narrow.apiRouteVisionWarning), findsOneWidget);
    final cancel = find.widgetWithText(TextButton, narrow.cancel);
    await tester.ensureVisible(cancel);
    await completeTransition();
    await tester.tap(cancel);
    await completeTransition();
    expect(state.providerRoute(source, ProviderRouteKind.vision)?.destinationId, target.id);
    expect(tester.takeException(), isNull);
    expect(attempts, 0);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
