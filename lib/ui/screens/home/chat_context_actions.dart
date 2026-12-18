import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../app/app_l10n.dart';
import '../../../app/app_state.dart';
import '../../../app/theme.dart';
import '../../../data/models/persona.dart';
import '../../../services/prompt_builder.dart';
import '../../../services/token_estimator.dart';
import '../../widgets/clade_ui.dart';

Future<void> triggerChatCheckin(BuildContext context, AppState state, Persona persona) async {
  final l10n = context.l10n;
  if (state.isSendingProactiveFor(persona.id)) return;
  try {
    final outcome = await state.triggerProactiveCheckin(
      persona.id,
      manual: true,
    );
    if (!context.mounted) return;
    if (outcome.sent) {
      if (outcome.imDeliveredCount > 0) {
        showCladeToast(
          context,
          l10n.proactiveSentWithImToast(
            persona.name,
            outcome.imDeliveredCount,
          ),
        );
      } else if (outcome.imErrors.isNotEmpty) {
        showCladeToast(
          context,
          l10n.proactiveSentImWarnToast(
            persona.name,
            outcome.imErrors.first,
          ),
          isError: true,
          duration: const Duration(seconds: 5),
        );
      } else {
        showCladeToast(context, l10n.proactiveSentToast(persona.name));
      }
    }
  } catch (e) {
    if (!context.mounted) return;
    showCladeToast(context, l10n.proactiveFailedToast(e), isError: true);
  }
}

Future<void> compressChatContext(BuildContext context) async {
  final state = context.read<AppState>();
  final l10n = context.l10n;
  if (state.isCompressingContext) return;
  try {
    final outcome = await state.compressContextNow(silent: false);
    if (!context.mounted) return;
    if (outcome.didCompress) {
      showCladeToast(
        context,
        l10n.compressSuccessToast(
          outcome.compressedTurns,
          outcome.newMemoriesCount,
          outcome.archivedOldChunks,
        ),
      );
    } else {
      showCladeToast(context, l10n.compressNothingToast);
    }
  } catch (e) {
    if (!context.mounted) return;
    showCladeToast(context, l10n.compressFailToast(e), isError: true);
  }
}

String _promptTokenText(AppL10n t, int estimate, int budget, {
  required bool limited,
}) {
  final tokenText = TokenEstimator.formatCompact(estimate);
  return limited
      ? '$tokenText / ${TokenEstimator.formatCompact(budget)} tokens'
      : '$tokenText tokens (${t.contextUnlimited})';
}

/// Reuses the context modal's compact monospace usage tag. The model is
/// intentionally a separate line so it does not crowd the numeric budget.
Widget _usageRow(
  BuildContext context, {
  required String label,
  String? detail,
  required String value,
  bool highlight = false,
}) {
  final warm = context.warm;
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(color: warm.muted, fontSize: 13)),
            if (detail != null) ...[
              const SizedBox(height: 2),
              SelectableText(
                detail,
                style: CladeFonts.mono(context, size: 11, color: warm.muted),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(width: 8),
      Flexible(child: CladeMonoTag(label: value, highlight: highlight)),
    ],
  );
}

Widget _estimateNote(BuildContext context, String text) => Text(
  text,
  style: TextStyle(color: context.warm.muted, fontSize: 12, height: 1.4),
);

Future<void> showChatContextStatus(
  BuildContext context, AppState state, {
  required VoidCallback onManage,
}) async {
  final l10n = context.l10n;
  final personaId = state.activePersonaId;
  final ContextUsageSnapshot? inspected;
  try {
    inspected = await state.inspectActiveContextUsage();
  } catch (_) {
    if (context.mounted && personaId == state.activePersonaId) {
      showCladeToast(context, l10n.contextEstimateUnavailable, isError: true);
    }
    return;
  }
  final usage = inspected;
  if (!context.mounted || usage == null || personaId != state.activePersonaId) {
    return;
  }
  final now = DateTime.now();
  final activeMemCount = state.memories.where((m) => m.qqMember == null && m.isUsableAt(now)).length;

  final action = await showCladeModal<String>(
    context: context,
    title: l10n.contextStatusModalTitle,
    subtitle: l10n.contextStatusModalSub,
    maxWidth: 480,
    bodyBuilder: (ctx) {
      final warm = ctx.warm;
      final t = ctx.l10n;
      final ratio = usage.tokenLimit > 0
          ? usage.usageRatio.clamp(0.0, 1.0)
          : 0.0;
      final isWarn = usage.isHighUsage;
      final tokenText = _promptTokenText(t, usage.estimatedTokens,
          usage.inputBudget, limited: usage.tokenLimit > 0);
      final vision = usage.independentVision;
      final fallback = usage.fallback;
      final fallbackModel = usage.fallbackModel;

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _usageRow(
            ctx,
            label: usage.model == null ? t.contextEstimateLabel : t.contextPrimaryEstimate,
            detail: usage.model,
            value: tokenText,
            highlight: isWarn,
          ),
          if (usage.tokenLimit > 0) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 7,
                backgroundColor: warm.surfaceSoft,
                valueColor: AlwaysStoppedAnimation<Color>(
                  ratio >= 0.85 ? warm.danger : warm.primary,
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              CladeMonoTag(
                label:
                    '${t.contextRawTurnsLabel}: ${t.turnsCountTag(usage.rawTurnCount)}',
              ),
              CladeMonoTag(
                label:
                    '${t.contextCompressedChunksLabel}: ${t.chunksCountTag(usage.summaryChunkCount)}',
                highlight: usage.summaryChunkCount > 0,
              ),
              CladeMonoTag(
                label:
                    '${t.contextLongTermMemoriesLabel}: $activeMemCount',
              ),
            ],
          ),
          if (usage.droppedTurnCount > 0) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: warm.primaryWash,
                borderRadius: BorderRadius.circular(CladeRadius.tooltip),
                border: Border.all(
                  color: warm.primary.withValues(alpha: 0.35),
                ),
              ),
              child: Text(
                t.contextDroppedWarning(usage.droppedTurnCount),
                style: TextStyle(
                  color: warm.primary,
                  fontSize: 12.5,
                  height: 1.45,
                ),
              ),
            ),
          ],
          if (usage.pendingVisionCaption) ...[
            const SizedBox(height: 8),
            _estimateNote(ctx, t.contextVisionCaptionPending),
          ],
          if (vision != null && vision.imageCount != 0) ...[
            const SizedBox(height: 12),
            Divider(height: 1, color: warm.hairlineSoft),
            const SizedBox(height: 12),
            _usageRow(
              ctx,
              label: t.contextVisionEstimate,
              detail: [
                vision.model,
                if (vision.imageCount case final count?) t.contextVisionImageCount(count),
              ].join(' · '),
              value: vision.estimatedTokens == null
                  ? t.contextEstimateUnavailable
                  : _promptTokenText(t, vision.estimatedTokens!, vision.inputBudget,
                      limited: vision.inputBudget > 0),
            ),
          ],
          if (fallbackModel != null) ...[
            const SizedBox(height: 12),
            Divider(height: 1, color: warm.hairlineSoft),
            const SizedBox(height: 12),
            _usageRow(
              ctx,
              label: t.contextFallbackEstimate,
              detail: fallbackModel,
              value: fallback == null
                  ? t.contextEstimateUnavailable
                  : _promptTokenText(t, fallback.estimatedTokens, fallback.inputBudget,
                      limited: fallback.tokenLimit > 0),
              highlight: fallback?.isHighUsage ?? false,
            ),
            const SizedBox(height: 6),
            _estimateNote(ctx, t.contextFallbackConditional),
          ],
          const SizedBox(height: 12),
          _estimateNote(ctx, t.contextEstimateBasis),
        ],
      );
    },
    actionsBuilder: (ctx) => [
      Flexible(
        child: Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'manage'),
              child: Text(ctx.l10n.manageCompressedHistory),
            ),
            FilledButton.icon(
              onPressed: state.isCompressingContext
                  ? null
                  : () => Navigator.pop(ctx, 'compress'),
              icon: const Icon(Icons.compress_rounded, size: 16),
              label: Text(
                state.isCompressingContext
                    ? ctx.l10n.compressingContext
                    : ctx.l10n.compressNowButton,
              ),
            ),
          ],
        ),
      ),
    ],
  );

  if (!context.mounted || personaId != state.activePersonaId) return;
  if (action == 'compress') {
    await compressChatContext(context);
  } else if (action == 'manage') {
    onManage();
  }
}

Future<void> confirmClearChat(BuildContext context, Persona persona) async {
  final l10n = context.l10n;
  final confirmed = await showCladeModal<bool>(
    context: context,
    title: l10n.clearChatTitle(persona.name),
    subtitle: l10n.clearChatSubtitle,
    maxWidth: 440,
    bodyBuilder: (ctx) => Text(
      ctx.l10n.clearChatBody,
      style: TextStyle(color: ctx.warm.body, fontSize: 14, height: 1.55),
    ),
    actionsBuilder: (ctx) => [
      TextButton(
        onPressed: () => Navigator.pop(ctx, false),
        child: Text(ctx.l10n.cancel),
      ),
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: ctx.warm.danger),
        onPressed: () => Navigator.pop(ctx, true),
        child: Text(ctx.l10n.confirmClear),
      ),
    ],
  );
  if (confirmed == true && context.mounted) {
    await context.read<AppState>().clearCurrentConversation();
    if (context.mounted) showCladeToast(context, l10n.chatClearedToast);
  }
}
