import '../data/models/chat_message.dart';
import '../data/models/context_summary_chunk.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import 'prompt_builder.dart';

/// Pure scheduling, quiet-hours, anti-spam evaluation, and prompt construction
/// for friend-initiated proactive check-ins and `'约定'` commitment reminders.
class ProactiveCheckinService {
  const ProactiveCheckinService._();

  static const int defaultQuietHoursStart = 23;
  static const int defaultQuietHoursEnd = 8;

  /// Returns `true` when [now]'s local hour falls inside `[startHour, endHour)`.
  ///
  /// Handles both overnight spans (e.g. `23 -> 8`) and same-day spans
  /// (e.g. `13 -> 15`). When `startHour == endHour`, quiet hours are inactive.
  static bool isInQuietHours({
    required DateTime now,
    required bool enabled,
    required int startHour,
    required int endHour,
  }) {
    if (!enabled) return false;
    final start = startHour % 24;
    final end = endHour % 24;
    if (start == end) return false;
    final hour = now.hour;
    if (start < end) {
      return hour >= start && hour < end;
    }
    return hour >= start || hour < end;
  }

  /// Evaluates whether [persona] is eligible for an automatic proactive
  /// check-in at [now] using pre-aggregated DB stats (avoids loading full
  /// chat history on every periodic check).
  static bool shouldTriggerAutoCheckinFromStats({
    required Persona persona,
    required bool hasUserMessage,
    required DateTime? lastValidMessageAt,
    required bool lastValidMessageIsProactive,
    required DateTime now,
  }) {
    if (!persona.proactiveEnabled) return false;
    if (!hasUserMessage || lastValidMessageAt == null) return false;

    // Never send a second unprompted check-in until the user responds.
    if (lastValidMessageIsProactive) return false;

    final idleThreshold =
        Duration(hours: persona.proactiveIdleHours.clamp(1, 168));
    if (now.difference(lastValidMessageAt) < idleThreshold) {
      return false;
    }

    final lastProactive = persona.lastProactiveAt;
    if (lastProactive != null && now.difference(lastProactive) < idleThreshold) {
      return false;
    }

    return true;
  }

  /// Evaluates whether [persona] is eligible for an automatic proactive
  /// check-in at [now].
  ///
  /// Anti-spam guarantees:
  /// - Requires [persona.proactiveEnabled] to be `true`.
  /// - Requires at least one prior real user message (never pings untouched
  ///   greeting-only personas).
  /// - Never double-texts: skips if the latest valid message is already a
  ///   proactive check-in that the user hasn't replied to yet.
  /// - Requires both silence duration and cooldown since `lastProactiveAt` to
  ///   meet `persona.proactiveIdleHours`.
  static bool shouldTriggerAutoCheckin({
    required Persona persona,
    required List<ChatMessage> history,
    required DateTime now,
  }) {
    if (!persona.proactiveEnabled) return false;

    var hasUserTurn = false;
    ChatMessage? lastValid;
    for (final m in history) {
      if (m.isError || !m.hasRenderableBody) continue;
      if (m.role == MessageRole.user) {
        hasUserTurn = true;
      }
      lastValid = m;
    }

    return shouldTriggerAutoCheckinFromStats(
      persona: persona,
      hasUserMessage: hasUserTurn,
      lastValidMessageAt: lastValid?.createdAt,
      lastValidMessageIsProactive: lastValid?.isProactive ?? false,
      now: now,
    );
  }

  /// Formats a human-friendly description of how long it has been since the
  /// last message (used as soft context for the LLM).
  static String describeSilence(Duration silence) {
    final hours = silence.inHours;
    if (hours < 1) return '刚才不久';
    if (hours < 24) return '大约 $hours 小时';
    final days = silence.inDays;
    return '大约 $days 天';
  }

  /// Builds an OpenAI-compatible payload asking [persona] to naturally initiate
  /// a warm, brief check-in or follow up on an active `'约定'` memory.
  static List<Map<String, dynamic>> buildProactivePayload({
    required Persona persona,
    required List<MemoryItem> memories,
    required List<ChatMessage> history,
    required int contextLimit,
    List<ContextSummaryChunk> contextSummaries = const [],
    int? contextTokenLimit,
    int? maxOutputTokens,
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final baseMessages = PromptBuilder.buildRequestMessages(
      persona: persona,
      memories: memories,
      history: history,
      contextLimit: contextLimit > 0 ? contextLimit.clamp(4, 20) : 16,
      contextSummaries: contextSummaries,
      contextTokenLimit: contextTokenLimit,
      maxOutputTokens: maxOutputTokens,
      now: current,
      maxVisionImages: 0,
    );

    DateTime? lastValidAt;
    for (var i = history.length - 1; i >= 0; i--) {
      final m = history[i];
      if (!m.isError && m.hasRenderableBody) {
        lastValidAt = m.createdAt;
        break;
      }
    }
    final silenceText = lastValidAt == null
        ? '有一阵子'
        : describeSilence(current.difference(lastValidAt));

    final commitments = memories
        .where((m) => m.enabled && m.category == '约定')
        .map((m) => m.content.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);

    final cue = StringBuffer();
    cue.writeln('（系统情境提示，用户看不见这句话：');
    cue.writeln('距离你们上次聊天已经过了$silenceText，现在你想主动给对方发一条轻柔、自然的消息。');
    if (commitments.isNotEmpty) {
      cue.writeln('你们之间有这些「约定」记忆，如果眼下时间或语境合适，可以顺口温柔地提一句或关心一下进展（不合适就聊日常，不要生硬报时）：');
      for (final c in commitments.take(4)) {
        cue.writeln('- $c');
      }
    }
    cue.writeln(
      '要求：保持你一贯的口吻和人设，像真朋友随手发的一两句短消息（总共不超过 80 字，若开启拟人分段最多用 `${PromptBuilder.splitDelimiter}` 拆成 2 条短气泡），不要说“我是定时提醒”或“根据记忆库”。）',
    );

    return <Map<String, dynamic>>[
      ...baseMessages,
      {'role': 'user', 'content': cue.toString().trim()},
    ];
  }
}
