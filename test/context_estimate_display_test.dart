import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/app_state.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/db/database_helper.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/ui/screens/home/chat_context_actions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _UsageState extends AppState {
  _UsageState(this.usage)
    : super(
        store: LocalStore(
          DatabaseHelper(customPath: inMemoryDatabasePath),
          secretStore: InMemorySecretStore(),
        ),
        chatService: OpenAiChatService(),
      );

  final ContextUsageSnapshot usage;

  @override
  Future<ContextUsageSnapshot?> inspectActiveContextUsage() async => usage;
}

void main() {
  const fallback = ContextUsageSnapshot(
    estimatedTokens: 200,
    tokenLimit: 2400,
    inputBudget: 1900,
    rawTurnCount: 5,
    includedTurnCount: 4,
    droppedTurnCount: 1,
    summaryChunkCount: 1,
    summaryTokens: 28,
    totalValidMessages: 5,
    compressedMessageCount: 0,
  );
  const usage = ContextUsageSnapshot(
    estimatedTokens: 300,
    tokenLimit: 3600,
    inputBudget: 2900,
    rawTurnCount: 5,
    includedTurnCount: 5,
    droppedTurnCount: 0,
    summaryChunkCount: 1,
    summaryTokens: 28,
    totalValidMessages: 5,
    compressedMessageCount: 0,
    model: 'main-model',
    pendingVisionCaption: true,
    independentVision: ContextVisionEstimate(
      model: 'vision-model',
      estimatedTokens: 600,
      inputBudget: 4500,
      imageCount: 2,
    ),
    fallbackModel: 'fallback-model',
    fallback: fallback,
  );

  testWidgets(
    'context details show separate estimates, without summing a fallback',
    (tester) async {
      final state = _UsageState(usage);
      addTearDown(state.dispose);
      tester.view.physicalSize = const Size(400, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final t = AppL10n.en;
      await tester.pumpWidget(
        AppL10nScope(
          l10n: t,
          child: MaterialApp(
            theme: AppTheme.build(Brightness.dark),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () =>
                      showChatContextStatus(context, state, onManage: () {}),
                  child: const Text('Show details'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Show details'));
      await tester.pumpAndSettle();
      expect(find.text(t.contextPrimaryEstimate), findsOneWidget);
      expect(find.text(t.contextVisionEstimate), findsOneWidget);
      expect(find.text(t.contextFallbackEstimate), findsOneWidget);
      expect(find.text('300 / 2.9k tokens'), findsOneWidget);
      expect(find.text('600 / 4.5k tokens'), findsOneWidget);
      expect(find.text('200 / 1.9k tokens'), findsOneWidget);
      expect(find.textContaining('main-model'), findsOneWidget);
      expect(find.textContaining('vision-model · 2 images'), findsOneWidget);
      expect(find.textContaining('fallback-model'), findsOneWidget);
      expect(find.text(t.contextVisionCaptionPending), findsOneWidget);
      expect(find.text(t.contextFallbackConditional), findsOneWidget);
      expect(find.text(t.contextEstimateBasis), findsOneWidget);
      final error = tester.takeException();
      expect(
        error,
        isNull,
        reason: error is FlutterError ? error.toStringDeep() : null,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
