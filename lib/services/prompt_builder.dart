import 'package:intl/intl.dart';

import '../data/models/chat_message.dart';
import '../data/models/context_summary_chunk.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import 'token_estimator.dart';

/// A logical conversation turn formed by merging consecutive bubbles from the
/// same speaker. Keeps source message references so compression watermarks
/// align cleanly with turn boundaries.
class LogicalTurn {
  const LogicalTurn({
    required this.role,
    required this.content,
    required this.messages,
  });

  final String role;
  final String content;
  final List<ChatMessage> messages;

  ChatMessage get firstMessage => messages.first;
  ChatMessage get lastMessage => messages.last;

  Map<String, String> toApiMessage() => {'role': role, 'content': content};
}

/// Real-time diagnostics for the prompt payload that will be sent to the LLM.
class ContextUsageSnapshot {
  const ContextUsageSnapshot({
    required this.estimatedTokens,
    required this.tokenLimit,
    required this.rawTurnCount,
    required this.includedTurnCount,
    required this.droppedTurnCount,
    required this.summaryChunkCount,
    required this.summaryTokens,
    required this.totalValidMessages,
    required this.compressedMessageCount,
  });

  final int estimatedTokens;

  /// Effective input token budget (`0` = unlimited).
  final int tokenLimit;

  /// Total uncompressed logical turns after the compression watermark.
  final int rawTurnCount;

  /// Uncompressed logical turns actually included in the next LLM payload.
  final int includedTurnCount;

  /// Uncompressed logical turns currently clipped by turn/token limits.
  final int droppedTurnCount;

  final int summaryChunkCount;
  final int summaryTokens;
  final int totalValidMessages;
  final int compressedMessageCount;

  double get usageRatio =>
      tokenLimit > 0 ? (estimatedTokens / tokenLimit).clamp(0.0, 2.0) : 0.0;

  bool get isHighUsage =>
      (tokenLimit > 0 && usageRatio >= 0.75) || droppedTurnCount > 0;
}

/// Builds pure-chat OpenAI message payloads from persona, long-term memories,
/// segmented compressed context chunks, rolling summary, and recent chat history.
class PromptBuilder {
  static const String splitDelimiter = '|||';

  static String _dayPeriodLabel(DateTime dt) {
    final h = dt.hour;
    if (h < 6) return '凌晨';
    if (h < 11) return '上午';
    if (h < 14) return '中午';
    if (h < 18) return '下午';
    if (h < 20) return '傍晚';
    if (h < 23) return '晚上';
    return '深夜';
  }

  static String buildSystemPrompt({
    required Persona persona,
    required List<MemoryItem> memories,
    List<ContextSummaryChunk> contextSummaries = const [],
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    // Use date + coarse period instead of exact minute so provider-side
    // prompt caching stays warm across multi-turn conversations.
    final timeStr =
        '${DateFormat('yyyy-MM-dd (EEEE)').format(current)} ${_dayPeriodLabel(current)}';
    final buffer = StringBuffer();

    buffer.writeln('【你的身份与人设】');
    buffer.writeln('你的名字是「${persona.name}」。');
    if (persona.systemPrompt.trim().isNotEmpty) {
      buffer.writeln(persona.systemPrompt.trim());
    } else {
      buffer.writeln('你是一位温和、真诚、有分寸感的朋友，用自然放松的口吻和用户聊天。');
    }

    if (persona.userNickname.trim().isNotEmpty) {
      buffer.writeln('\n你可以自然地称呼用户为「${persona.userNickname.trim()}」。');
    }

    buffer.writeln('\n【基础对话边界】');
    buffer.writeln(
      '这是一场纯粹的私人聊天，你没有也无需假装调用任何外部工具、插件或执行系统操作。请专注于真诚、自然地对话。',
    );
    buffer.writeln('当前本地时间：$timeStr。');

    final activeMemories = memories.where((m) => m.enabled).toList();
    if (activeMemories.isNotEmpty) {
      buffer.writeln('\n【你记住的关于用户的长期记忆】');
      buffer.writeln('请在对话中自然地记住并贴合这些信息，不要生硬背诵，也不要主动说“根据我的记忆库”：');
      for (final mem in activeMemories) {
        buffer.writeln('- [${mem.category}] ${mem.content}');
      }
    }

    if (contextSummaries.isNotEmpty) {
      final rangeFmt = DateFormat('MM-dd HH:mm');
      buffer.writeln('\n【更早聊过的历史压缩记录（按时间顺序）】');
      buffer.writeln('以下内容是之前较早对话的压缩摘要，请自然衔接其中的情节、情绪与约定：');
      for (var i = 0; i < contextSummaries.length; i++) {
        final chunk = contextSummaries[i];
        final text = chunk.summary.trim();
        if (text.isEmpty) continue;
        final span =
            '${rangeFmt.format(chunk.fromCreatedAt)} ~ ${rangeFmt.format(chunk.toCreatedAt)}';
        final tag = chunk.level > 0 ? '归档摘要' : '片段 ${i + 1}';
        buffer.writeln('[$tag · $span] $text');
      }
    }

    if (persona.conversationSummary.trim().isNotEmpty) {
      buffer.writeln('\n【更早聊过的前情摘要】');
      buffer.writeln(persona.conversationSummary.trim());
    }

    if (persona.humanizedPacing) {
      buffer.writeln('\n【拟人化聊天节奏】');
      buffer.writeln(
        '像真人在手机上发消息一样，如果一次回复包含几句自然停顿的话，请用 `$splitDelimiter` 将它们拆分成 2～4 条简短自然的气泡（简短回应 1 条即可，无需硬拆）。',
      );
      buffer.writeln(
        '例如：刚刚看到你的消息啦 $splitDelimiter 今天忙完终于能喘口气了吧 $splitDelimiter 晚饭吃了吗？',
      );
      buffer.writeln(
        '注意：如果用户请你写长文、代码或清晰列表，请保持在一条消息中完整输出，不要用 `$splitDelimiter` 打断代码块。',
      );
    }

    return buffer.toString().trim();
  }

  /// Filters out errors/empty messages and returns only messages strictly after
  /// [persona]'s compression watermark.
  static List<ChatMessage> sliceUncompressedHistory(
    List<ChatMessage> history,
    Persona persona,
  ) {
    final valid = history
        .where((m) => !m.isError && m.content.trim().isNotEmpty)
        .toList();
    if (valid.isEmpty) return const [];

    final watermarkId = persona.compressedUntilMessageId;
    if (watermarkId != null && watermarkId.isNotEmpty) {
      final idx = valid.lastIndexWhere((m) => m.id == watermarkId);
      if (idx >= 0) {
        return valid.sublist(idx + 1);
      }
    }

    final watermarkTime = persona.compressedUntilTime;
    if (watermarkTime != null) {
      return valid.where((m) => m.createdAt.isAfter(watermarkTime)).toList();
    }

    return valid;
  }

  /// Merges consecutive same-role bubbles into logical turns so both turn
  /// counting and compression boundaries stay consistent.
  static List<LogicalTurn> mergeIntoLogicalTurns(
    List<ChatMessage> validMessages, {
    required bool humanizedPacing,
  }) {
    final merged = <LogicalTurn>[];
    for (final msg in validMessages) {
      final role = msg.role == MessageRole.user ? 'user' : 'assistant';
      if (merged.isNotEmpty && merged.last.role == role) {
        final prev = merged.removeLast();
        final sep = role == 'assistant' && humanizedPacing
            ? ' $splitDelimiter '
            : '\n';
        merged.add(
          LogicalTurn(
            role: role,
            content: '${prev.content}$sep${msg.content}',
            messages: [...prev.messages, msg],
          ),
        );
      } else {
        merged.add(
          LogicalTurn(
            role: role,
            content: msg.content,
            messages: [msg],
          ),
        );
      }
    }
    return merged;
  }

  static List<Map<String, String>> buildRequestMessages({
    required Persona persona,
    required List<MemoryItem> memories,
    required List<ChatMessage> history,
    required int contextLimit,
    List<ContextSummaryChunk> contextSummaries = const [],
    int? contextTokenLimit,
    int? maxOutputTokens,
    DateTime? now,
  }) {
    return _assemblePayload(
      persona: persona,
      memories: memories,
      history: history,
      contextLimit: contextLimit,
      contextSummaries: contextSummaries,
      contextTokenLimit: contextTokenLimit,
      maxOutputTokens: maxOutputTokens,
      now: now,
    ).messages;
  }

  /// Computes a full diagnostic snapshot of the context payload without
  /// issuing any network calls (used by chat status badges & auto-compression).
  static ContextUsageSnapshot inspectContextUsage({
    required Persona persona,
    required List<MemoryItem> memories,
    required List<ChatMessage> history,
    required int contextLimit,
    List<ContextSummaryChunk> contextSummaries = const [],
    int? contextTokenLimit,
    int? maxOutputTokens,
    DateTime? now,
  }) {
    final assembled = _assemblePayload(
      persona: persona,
      memories: memories,
      history: history,
      contextLimit: contextLimit,
      contextSummaries: contextSummaries,
      contextTokenLimit: contextTokenLimit,
      maxOutputTokens: maxOutputTokens,
      now: now,
    );

    final summaryTokens = contextSummaries.fold<int>(
      0,
      (sum, chunk) => sum + TokenEstimator.estimateText(chunk.summary),
    );
    final totalValid = history
        .where((m) => !m.isError && m.content.trim().isNotEmpty)
        .length;
    final uncompressedMsgCount = assembled.uncompressedMessages.length;

    return ContextUsageSnapshot(
      estimatedTokens: TokenEstimator.estimateMessages(assembled.messages),
      tokenLimit: contextTokenLimit ?? 0,
      rawTurnCount: assembled.allRawTurnsCount,
      includedTurnCount: assembled.includedTurnsCount,
      droppedTurnCount:
          (assembled.allRawTurnsCount - assembled.includedTurnsCount)
              .clamp(0, 1 << 30),
      summaryChunkCount: contextSummaries.length,
      summaryTokens: summaryTokens,
      totalValidMessages: totalValid,
      compressedMessageCount:
          (totalValid - uncompressedMsgCount).clamp(0, totalValid),
    );
  }

  static _AssembledPayload _assemblePayload({
    required Persona persona,
    required List<MemoryItem> memories,
    required List<ChatMessage> history,
    required int contextLimit,
    required List<ContextSummaryChunk> contextSummaries,
    int? contextTokenLimit,
    int? maxOutputTokens,
    DateTime? now,
  }) {
    final systemMessage = <String, String>{
      'role': 'system',
      'content': buildSystemPrompt(
        persona: persona,
        memories: memories,
        contextSummaries: contextSummaries,
        now: now,
      ),
    };

    final uncompressedMessages = sliceUncompressedHistory(history, persona);
    final mergedTurns = mergeIntoLogicalTurns(
      uncompressedMessages,
      humanizedPacing: persona.humanizedPacing,
    );

    final limit = contextLimit > 0 ? contextLimit : mergedTurns.length;
    var sliced = mergedTurns.length > limit
        ? mergedTurns.sublist(mergedTurns.length - limit)
        : List<LogicalTurn>.from(mergedTurns);

    // Enforce estimated token budget while always preserving at least the most
    // recent 2 turns (so the active user message is never dropped).
    if (contextTokenLimit != null && contextTokenLimit > 0 && sliced.length > 2) {
      final reserve = (maxOutputTokens ?? 2048).clamp(512, contextTokenLimit ~/ 3);
      final inputBudget = (contextTokenLimit - reserve).clamp(1024, contextTokenLimit);

      final systemTokens = TokenEstimator.estimateMessage(systemMessage) + 3;
      final turnTokens = [
        for (final turn in sliced)
          TokenEstimator.estimateMessage(turn.toApiMessage()),
      ];
      var totalTokens = systemTokens;
      for (final t in turnTokens) {
        totalTokens += t;
      }

      var dropCount = 0;
      while (totalTokens > inputBudget && sliced.length - dropCount > 2) {
        totalTokens -= turnTokens[dropCount];
        dropCount++;
      }
      if (dropCount > 0) {
        sliced = sliced.sublist(dropCount);
      }
    }

    final payload = <Map<String, String>>[
      systemMessage,
      for (final turn in sliced) turn.toApiMessage(),
    ];

    return _AssembledPayload(
      messages: payload,
      uncompressedMessages: uncompressedMessages,
      allRawTurnsCount: mergedTurns.length,
      includedTurnsCount: sliced.length,
    );
  }
}

class _AssembledPayload {
  const _AssembledPayload({
    required this.messages,
    required this.uncompressedMessages,
    required this.allRawTurnsCount,
    required this.includedTurnsCount,
  });

  final List<Map<String, String>> messages;
  final List<ChatMessage> uncompressedMessages;
  final int allRawTurnsCount;
  final int includedTurnsCount;
}
