import 'package:intl/intl.dart';

import '../data/models/api_provider.dart';
import '../data/models/chat_message.dart';
import '../data/models/context_summary_chunk.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import 'token_estimator.dart';

class ContextBudgetExceeded implements Exception {
  const ContextBudgetExceeded(this.requiredTokens, this.inputBudget);

  final int requiredTokens;
  final int inputBudget;

  @override
  String toString() =>
      'Required context ($requiredTokens tokens) exceeds the input budget '
      '($inputBudget tokens). Increase the context budget in API settings.';
}

/// A logical conversation turn formed by merging consecutive bubbles from the
/// same speaker. Keeps source message references so compression watermarks
/// align cleanly with turn boundaries.
class LogicalTurn {
  const LogicalTurn({
    required this.role,
    required this.content,
    required this.messages,
    this.imagePaths = const [],
  });

  final String role;
  final String content;
  final List<ChatMessage> messages;
  final List<String> imagePaths;

  bool get hasImages => imagePaths.isNotEmpty;

  ChatMessage get firstMessage => messages.first;
  ChatMessage get lastMessage => messages.last;

  String get textWithImageFallback {
    final trimmed = content.trim();
    if (imagePaths.isEmpty) return trimmed;
    final tag =
        imagePaths.length == 1 ? '[图片]' : '[${imagePaths.length} 张图片]';
    if (trimmed.isEmpty) return tag;
    return '$trimmed\n$tag';
  }

  /// Builds an OpenAI-compatible message object.
  ///
  /// When [resolvedImageDataUrls] is non-empty, emits a multimodal content
  /// array (`text` + `image_url` parts); otherwise emits a plain string
  /// `content` for maximum compatibility with text-only models.
  Map<String, dynamic> toApiMessage({
    List<String> resolvedImageDataUrls = const [],
  }) {
    if (resolvedImageDataUrls.isEmpty) {
      return {'role': role, 'content': textWithImageFallback};
    }
    final trimmed = content.trim();
    return {
      'role': role,
      'content': <Map<String, dynamic>>[
        {
          'type': 'text',
          'text': trimmed.isNotEmpty ? trimmed : '（发送了图片）',
        },
        for (final url in resolvedImageDataUrls)
          {
            'type': 'image_url',
            'image_url': {'url': url, 'detail': 'auto'},
          },
      ],
    };
  }
}

/// Real-time diagnostics for the prompt payload that will be sent to the LLM.
class ContextUsageSnapshot {
  const ContextUsageSnapshot({
    required this.estimatedTokens,
    required this.tokenLimit,
    int? inputBudget,
    required this.rawTurnCount,
    required this.includedTurnCount,
    required this.droppedTurnCount,
    required this.summaryChunkCount,
    required this.summaryTokens,
    required this.totalValidMessages,
    required this.compressedMessageCount,
  }) : inputBudget = inputBudget ?? tokenLimit;

  final int estimatedTokens;

  /// Total configured window (`0` = unlimited).
  final int tokenLimit;
  final int inputBudget;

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
      tokenLimit == 0 ? 0.0 : (inputBudget == 0
          ? 2.0
          : (estimatedTokens / inputBudget).clamp(0.0, 2.0));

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
        .where((m) => !m.isError && m.hasRenderableBody)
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
      final msgText = msg.content.trim();
      if (merged.isNotEmpty && merged.last.role == role) {
        final prev = merged.removeLast();
        final sep = role == 'assistant' && humanizedPacing
            ? ' $splitDelimiter '
            : '\n';
        final nextContent = prev.content.isEmpty
            ? msgText
            : (msgText.isEmpty ? prev.content : '${prev.content}$sep$msgText');
        merged.add(
          LogicalTurn(
            role: role,
            content: nextContent,
            messages: [...prev.messages, msg],
            imagePaths: [...prev.imagePaths, ...msg.imagePaths],
          ),
        );
      } else {
        merged.add(
          LogicalTurn(
            role: role,
            content: msgText,
            messages: [msg],
            imagePaths: List<String>.from(msg.imagePaths),
          ),
        );
      }
    }
    return merged;
  }

  /// Max number of recent image attachments encoded as base64 `image_url` in a
  /// single API payload; older image turns stay in history as `[图片]` text.
  static const int defaultMaxVisionImages = 6;

  static List<Map<String, dynamic>> buildRequestMessages({
    required Persona persona,
    required List<MemoryItem> memories,
    required List<ChatMessage> history,
    required int contextLimit,
    List<ContextSummaryChunk> contextSummaries = const [],
    int? contextTokenLimit,
    int? maxOutputTokens,
    DateTime? now,
    String? Function(String storedPath)? imageDataUrlResolver,
    int maxVisionImages = defaultMaxVisionImages,
    Map<String, dynamic>? trailingMessage,
  }) {
    final plan = _planPayload(
      persona: persona,
      memories: memories,
      history: history,
      contextLimit: contextLimit,
      contextSummaries: contextSummaries,
      contextTokenLimit: contextTokenLimit,
      maxOutputTokens: maxOutputTokens,
      now: now,
      includeImages: imageDataUrlResolver != null,
      maxVisionImages: maxVisionImages,
      trailingMessage: trailingMessage,
    );

    plan.checkBudget();
    final turnPayloads = <Map<String, dynamic>>[
      for (var i = 0; i < plan.keptTurns.length; i++)
        plan.keptTurns[i].toApiMessage(
          resolvedImageDataUrls: imageDataUrlResolver == null
              ? const <String>[]
              : [
                  for (final path in plan.selectedImagePathsPerTurn[i])
                    if (imageDataUrlResolver(path) case final url?
                        when url.isNotEmpty)
                      url,
                ],
        ),
    ];

    return <Map<String, dynamic>>[
      plan.systemMessage,
      ...turnPayloads,
      ?trailingMessage,
    ];
  }

  /// Asynchronous counterpart to [buildRequestMessages] that trims turns
  /// against [contextTokenLimit] first and only then resolves kept image paths
  /// via [imageDataUrlResolver] (allowing non-blocking disk I/O & Isolate
  /// base64 encoding).
  static Future<List<Map<String, dynamic>>> buildRequestMessagesAsync({
    required Persona persona,
    required List<MemoryItem> memories,
    required List<ChatMessage> history,
    required int contextLimit,
    List<ContextSummaryChunk> contextSummaries = const [],
    int? contextTokenLimit,
    int? maxOutputTokens,
    DateTime? now,
    Future<String?> Function(String storedPath)? imageDataUrlResolver,
    int maxVisionImages = defaultMaxVisionImages,
  }) async {
    final plan = _planPayload(
      persona: persona,
      memories: memories,
      history: history,
      contextLimit: contextLimit,
      contextSummaries: contextSummaries,
      contextTokenLimit: contextTokenLimit,
      maxOutputTokens: maxOutputTokens,
      now: now,
      includeImages: imageDataUrlResolver != null,
      maxVisionImages: maxVisionImages,
    );

    plan.checkBudget();
    final turnPayloads = <Map<String, dynamic>>[];
    for (var i = 0; i < plan.keptTurns.length; i++) {
      final urls = <String>[];
      if (imageDataUrlResolver != null) {
        for (final path in plan.selectedImagePathsPerTurn[i]) {
          final url = await imageDataUrlResolver(path);
          if (url != null && url.isNotEmpty) {
            urls.add(url);
          }
        }
      }
      turnPayloads.add(
        plan.keptTurns[i].toApiMessage(resolvedImageDataUrls: urls),
      );
    }

    return <Map<String, dynamic>>[
      plan.systemMessage,
      ...turnPayloads,
    ];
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
    int maxVisionImages = defaultMaxVisionImages,
  }) {
    final plan = _planPayload(
      persona: persona,
      memories: memories,
      history: history,
      contextLimit: contextLimit,
      contextSummaries: contextSummaries,
      contextTokenLimit: contextTokenLimit,
      maxOutputTokens: maxOutputTokens,
      now: now,
      includeImages: true,
      maxVisionImages: maxVisionImages,
    );

    final summaryTokens = contextSummaries.fold<int>(
      0,
      (sum, chunk) => sum + TokenEstimator.estimateText(chunk.summary),
    );
    final uncompressedMsgCount = plan.uncompressedMessages.length;

    return ContextUsageSnapshot(
      estimatedTokens: plan.estimatedTokens,
      tokenLimit: plan.window,
      inputBudget: plan.inputBudget,
      rawTurnCount: plan.allRawTurnsCount,
      includedTurnCount: plan.keptTurns.length,
      droppedTurnCount:
          (plan.allRawTurnsCount - plan.keptTurns.length).clamp(0, 1 << 30),
      summaryChunkCount: contextSummaries.length,
      summaryTokens: summaryTokens,
      totalValidMessages: plan.totalValidMessages,
      compressedMessageCount: (plan.totalValidMessages - uncompressedMsgCount)
          .clamp(0, plan.totalValidMessages),
    );
  }

  static _PlannedPayload _planPayload({
    required Persona persona,
    required List<MemoryItem> memories,
    required List<ChatMessage> history,
    required int contextLimit,
    required List<ContextSummaryChunk> contextSummaries,
    int? contextTokenLimit,
    int? maxOutputTokens,
    DateTime? now,
    required bool includeImages,
    int maxVisionImages = defaultMaxVisionImages,
    Map<String, dynamic>? trailingMessage,
  }) {
    final systemMessage = <String, dynamic>{
      'role': 'system',
      'content': buildSystemPrompt(
        persona: persona,
        memories: memories,
        contextSummaries: contextSummaries,
        now: now,
      ),
    };

    var totalValidMessages = 0;
    for (final m in history) {
      if (!m.isError && m.hasRenderableBody) {
        totalValidMessages++;
      }
    }

    final uncompressedMessages = sliceUncompressedHistory(history, persona);
    final mergedTurns = mergeIntoLogicalTurns(
      uncompressedMessages,
      humanizedPacing: persona.humanizedPacing,
    );

    final limit = contextLimit > 0 ? contextLimit : mergedTurns.length;
    var sliced = mergedTurns.length > limit
        ? mergedTurns.sublist(mergedTurns.length - limit)
        : List<LogicalTurn>.from(mergedTurns);

    // Choose up to [maxVisionImages] most recent image paths (scanning newest
    // to oldest) without performing any disk I/O yet.
    var selectedImagePaths = List<List<String>>.generate(
      sliced.length,
      (_) => const <String>[],
    );
    if (includeImages && maxVisionImages > 0) {
      var remaining = maxVisionImages;
      for (var i = sliced.length - 1; i >= 0 && remaining > 0; i--) {
        final paths = sliced[i].imagePaths;
        if (paths.isEmpty) continue;
        final startIdx =
            paths.length > remaining ? paths.length - remaining : 0;
        final chosen = paths.sublist(startIdx);
        if (chosen.isNotEmpty) {
          selectedImagePaths[i] = chosen;
          remaining -= chosen.length;
        }
      }
    }

    final systemTokens = TokenEstimator.estimateMessage(systemMessage) + 3;
    final turnTokens = <int>[
      for (var i = 0; i < sliced.length; i++)
        TokenEstimator.estimateMessage(
          sliced[i].toApiMessage(
            resolvedImageDataUrls: selectedImagePaths[i].isEmpty
                ? const <String>[]
                : List<String>.filled(
                    selectedImagePaths[i].length,
                    'image://estimate',
                  ),
          ),
        ),
    ];

    var totalTokens = systemTokens + (trailingMessage == null
        ? 0
        : TokenEstimator.estimateMessage(trailingMessage));
    for (final t in turnTokens) {
      totalTokens += t;
    }

    final window = contextTokenLimit == null
        ? 0
        : ApiProviderConfig.normalizeContextTokenLimit(contextTokenLimit);
    final inputBudget = window == 0
        ? 0
        : window - ApiProviderConfig.outputTokenBudget(window, maxOutputTokens);
    if (window > 0) {
      // Trim oldest history first, never the latest user turn or the system
      // prompt. A zero input budget from a one-token window is not unlimited.
      final latestUser = sliced.lastIndexWhere((turn) => turn.role == 'user');
      final mandatoryStart = trailingMessage != null
          ? sliced.length
          : latestUser >= 0
              ? latestUser
              : (sliced.isEmpty ? 0 : sliced.length - 1);
      var dropCount = 0;
      while (totalTokens > inputBudget && dropCount < mandatoryStart) {
        totalTokens -= turnTokens[dropCount];
        dropCount++;
      }
      if (dropCount > 0) {
        sliced = sliced.sublist(dropCount);
        selectedImagePaths = selectedImagePaths.sublist(dropCount);
      }
    }

    return _PlannedPayload(
      systemMessage: systemMessage,
      keptTurns: sliced,
      selectedImagePathsPerTurn: selectedImagePaths,
      uncompressedMessages: uncompressedMessages,
      allRawTurnsCount: mergedTurns.length,
      totalValidMessages: totalValidMessages,
      estimatedTokens: totalTokens,
      inputBudget: inputBudget,
      window: window,
    );
  }
}

class _PlannedPayload {
  const _PlannedPayload({
    required this.systemMessage,
    required this.keptTurns,
    required this.selectedImagePathsPerTurn,
    required this.uncompressedMessages,
    required this.allRawTurnsCount,
    required this.totalValidMessages,
    required this.estimatedTokens,
    required this.inputBudget,
    required this.window,
  });

  final Map<String, dynamic> systemMessage;
  final List<LogicalTurn> keptTurns;
  final List<List<String>> selectedImagePathsPerTurn;
  final List<ChatMessage> uncompressedMessages;
  final int allRawTurnsCount;
  final int totalValidMessages;
  final int estimatedTokens;
  final int inputBudget;
  final int window;

  void checkBudget() {
    if (window > 0 && estimatedTokens > inputBudget) {
      throw ContextBudgetExceeded(estimatedTokens, inputBudget);
    }
  }
}
