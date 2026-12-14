import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../data/models/api_provider.dart';
import '../data/models/chat_message.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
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

  final OpenAiChatService _chatService;
  final _uuid = const Uuid();

  Future<MemoryExtractionResult> extract({
    required ApiProviderConfig provider,
    required Persona persona,
    required List<MemoryItem> existingMemories,
    required List<ChatMessage> recentMessages,
  }) async {
    final validMessages = recentMessages
        .where((m) => !m.isError && m.hasRenderableBody)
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

    final window = mergedEntries.length > 24
        ? mergedEntries.sublist(mergedEntries.length - 24)
        : mergedEntries;

    final transcript = StringBuffer();
    for (final entry in window) {
      final speaker = entry.$1 == MessageRole.user ? '用户' : persona.name;
      transcript.writeln('$speaker: ${entry.$2}');
    }

    final existingText = existingMemories.isEmpty
        ? '（暂无）'
        : existingMemories
            .map((e) => '- [${e.category}] ${e.content}')
            .join('\n');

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
    final cleaned = _stripCodeFences(_stripThinkBlocks(raw));
    final jsonMap = _tryExtractJsonObject(cleaned);
    if (jsonMap == null) {
      return const MemoryExtractionResult(newMemories: [], parsed: false);
    }

    final existingNormalized = existingMemories
        .map((m) => _normalizeForDedup(m.content))
        .toSet();

    final now = DateTime.now();
    final extracted = <MemoryItem>[];
    final rawList = jsonMap['memories'];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is! Map) continue;
        final content = (item['content'] ?? '').toString().trim();
        if (content.length < 2) continue;

        final norm = _normalizeForDedup(content);
        if (existingNormalized.contains(norm)) continue;
        existingNormalized.add(norm);

        final rawCat = (item['category'] ?? '其他').toString().trim();
        final category =
            MemoryItem.categories.contains(rawCat) ? rawCat : '其他';

        extracted.add(
          MemoryItem(
            id: _uuid.v4(),
            personaId: personaId,
            content: content,
            category: category,
            enabled: true,
            createdAt: now,
          ),
        );
      }
    }

    final summaryRaw = jsonMap['summary']?.toString().trim();
    return MemoryExtractionResult(
      newMemories: extracted,
      updatedSummary:
          (summaryRaw != null && summaryRaw.isNotEmpty) ? summaryRaw : null,
      parsed: true,
    );
  }

  String _stripThinkBlocks(String raw) {
    return raw
        .replaceAll(
          RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false),
          '',
        )
        .trim();
  }

  String _stripCodeFences(String raw) {
    final trimmed = raw.trim();
    final fenceMatch =
        RegExp(r'```(?:json)?\s*([\s\S]*?)\s*```').firstMatch(trimmed);
    if (fenceMatch != null) {
      return fenceMatch.group(1)!.trim();
    }
    return trimmed;
  }

  Map<String, dynamic>? _tryExtractJsonObject(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      final start = text.indexOf('{');
      final end = text.lastIndexOf('}');
      if (start >= 0 && end > start) {
        try {
          final decoded = jsonDecode(text.substring(start, end + 1));
          if (decoded is Map<String, dynamic>) return decoded;
        } catch (_) {
          return null;
        }
      }
    }
    return null;
  }

  String _normalizeForDedup(String s) {
    return s
        .toLowerCase()
        .replaceAll(RegExp(r'[\s，。！？、,.!?；;：:"“”‘’]+'), '');
  }
}
