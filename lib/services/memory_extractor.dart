import 'package:uuid/uuid.dart';

import '../data/models/api_provider.dart';
import '../data/models/chat_message.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import 'llm_response_utils.dart';
import 'openai_chat_service.dart';

class MemoryExtractionResult {
  const MemoryExtractionResult({
    required this.newMemories,
    this.updatedSummary,
    this.parsed = true,
  });

  final List<MemoryItem> newMemories;
  final String? updatedSummary;

  /// Whether the model response was parsed as a valid JSON payload.
  final bool parsed;
}

/// Extracts durable, user-relevant long-term memories and an optional rolling
/// conversation summary via a plain chat completion request (no tool calls).
class MemoryExtractor {
  MemoryExtractor(this._chatService);

  static const int recentTurnLimit = 24;

  final OpenAiChatService _chatService;
  final _uuid = const Uuid();

  Future<MemoryExtractionResult> extract({
    required ApiProviderConfig provider,
    required Persona persona,
    required List<MemoryItem> existingMemories,
    required List<ChatMessage> recentMessages,
  }) async {
    final validMessages = recentMessages
        .where((m) => m.isValidHistoryMessage)
        .toList();
    final hasUserMessage =
        validMessages.any((m) => m.role == MessageRole.user);
    if (validMessages.length < 2 || !hasUserMessage) {
      return const MemoryExtractionResult(newMemories: [], parsed: false);
    }

    // Merge consecutive bubbles from the same speaker before slicing so split
    // humanized replies don't crowd out earlier conversation turns.
    final mergedEntries = <(MessageRole role, String content)>[];
    for (final m in validMessages) {
      final trimmed = m.content.trim();
      final imgTag = m.hasImages
          ? (m.imagePaths.length == 1
              ? '[发送了图片]'
              : '[发送了 ${m.imagePaths.length} 张图片]')
          : '';
      final piece = trimmed.isEmpty
          ? imgTag
          : (imgTag.isEmpty ? trimmed : '$trimmed $imgTag');
      if (piece.isEmpty) continue;
      if (mergedEntries.isNotEmpty && mergedEntries.last.$1 == m.role) {
        final prev = mergedEntries.removeLast();
        mergedEntries.add((prev.$1, '${prev.$2} $piece'));
      } else {
        mergedEntries.add((m.role, piece));
      }
    }

    final window = mergedEntries.length > recentTurnLimit
        ? mergedEntries.sublist(mergedEntries.length - recentTurnLimit)
        : mergedEntries;

    final transcript = StringBuffer();
    for (final entry in window) {
      final speaker = entry.$1 == MessageRole.user ? '用户' : persona.name;
      transcript.writeln('$speaker: ${entry.$2}');
    }

    final existingText =
        LlmResponseUtils.formatExistingMemoriesForPrompt(existingMemories);

    final systemMsg = '''
你是一个安静、克制的对话记忆整理助手。请从下面的私人聊天记录中：
1. 提炼出【值得长期记住的关于用户的新事实】（如个人偏好、习惯、重要经历、人际关系、双方约定、长期目标等）。
2. 忽略寒暄、一次性小情绪、已经存在于“已有记忆”中的重复内容。
3. 同时输出一段不超过 160 字的“对话前情摘要”，把旧摘要和最近对话的关键脉络自然融合。

请严格只返回如下 JSON 对象，不要包含多余解释：
{
  "memories": [
    {"category": "偏好|经历|关系|约定|其他", "content": "简洁客观的一句话"}
  ],
  "summary": "融合后的最新前情摘要"
}
如果没有新的长期记忆，memories 返回空数组 []。
''';

    final userMsg = '''
【已有记忆】
$existingText

【旧前情摘要】
${persona.conversationSummary.trim().isEmpty ? '（暂无）' : persona.conversationSummary.trim()}

【最近对话记录】
$transcript
''';

    final raw = await _chatService.completeChat(
      provider: provider,
      messages: [
        {'role': 'system', 'content': systemMsg},
        {'role': 'user', 'content': userMsg},
      ],
      temperature: 0.25,
      maxTokens: 1024,
    );

    return parseExtractionResponse(
      raw: raw,
      personaId: persona.id,
      existingMemories: existingMemories,
    );
  }

  /// Parses model output tolerantly (handles fenced JSON blocks & deduplication).
  MemoryExtractionResult parseExtractionResponse({
    required String raw,
    required String personaId,
    required List<MemoryItem> existingMemories,
  }) {
    final cleaned = LlmResponseUtils.stripCodeFences(
      LlmResponseUtils.stripThinkBlocks(raw),
    );
    final jsonMap = LlmResponseUtils.tryExtractJsonObject(cleaned);
    if (jsonMap == null) {
      return const MemoryExtractionResult(newMemories: [], parsed: false);
    }

    final extracted = LlmResponseUtils.parseNewMemories(
      rawList: jsonMap['memories'],
      personaId: personaId,
      existingMemories: existingMemories,
      uuid: _uuid,
    );

    final summaryRaw = jsonMap['summary']?.toString().trim();
    return MemoryExtractionResult(
      newMemories: extracted,
      updatedSummary:
          (summaryRaw != null && summaryRaw.isNotEmpty) ? summaryRaw : null,
      parsed: true,
    );
  }
}
