import 'dart:convert';

import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../data/models/api_provider.dart';
import '../data/models/chat_message.dart';
import '../data/models/context_summary_chunk.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import 'openai_chat_service.dart';
import 'token_estimator.dart';

class ContextCompressionResult {
  const ContextCompressionResult({
    required this.summary,
    this.newMemories = const [],
    this.parsedJson = true,
  });

  final String summary;
  final List<MemoryItem> newMemories;
  final bool parsedJson;
}

/// Compresses older chat turns into chronological summary chunks and merges
/// accumulated chunks into higher-level archive summaries via plain chat
/// completions (no tool calls).
class ContextCompressor {
  ContextCompressor(this._chatService);

  final OpenAiChatService _chatService;
  final _uuid = const Uuid();

  /// Detects common provider error messages indicating the request exceeded
  /// the model's context length / token window.
  static bool isContextLengthExceededError(Object error) {
    final lower = error.toString().toLowerCase();
    if (error is OpenAiApiException) {
      final status = error.statusCode;
      if (status != null && status != 400 && status != 413 && status != 422) {
        return false;
      }
    }
    const markers = [
      'context_length_exceeded',
      'maximum context length',
      'max context length',
      'context window',
      'too many tokens',
      'token limit',
      'prompt is too long',
      'input is too long',
      'exceeds the maximum',
      'reduce the length of the messages',
      'request too large',
      'tokens exceed',
      'token count exceeds',
      'exceeds the context',
      '上下文长度',
      '超出最大上下文',
      'token 超限',
    ];
    return markers.any(lower.contains);
  }

  /// Compresses a chronological slice of older messages into a rich narrative
  /// summary chunk, optionally extracting durable long-term memories in the
  /// same call to save latency and API cost.
  Future<ContextCompressionResult> compressBatch({
    required ApiProviderConfig provider,
    required Persona persona,
    required List<ChatMessage> messagesToCompress,
    List<ContextSummaryChunk> existingSummaries = const [],
    List<MemoryItem> existingMemories = const [],
    bool extractMemories = true,
  }) async {
    final valid = messagesToCompress
        .where((m) => !m.isError && m.hasRenderableBody)
        .toList();
    if (valid.isEmpty) {
      return const ContextCompressionResult(summary: '', parsedJson: false);
    }

    final transcript = _buildTranscript(valid, persona.name);
    final recentContext = existingSummaries.isEmpty
        ? '（无）'
        : existingSummaries
            .skip(existingSummaries.length > 2 ? existingSummaries.length - 2 : 0)
            .map((c) => '- ${c.summary.trim()}')
            .join('\n');

    final existingMemText = existingMemories.isEmpty
        ? '（暂无）'
        : existingMemories
            .map((e) => '- [${e.category}] ${e.content}')
            .join('\n');

    final systemMsg = extractMemories
        ? '''
你是一个细腻、精准的私人对话上下文压缩助手。你的任务是把下面这段较早的聊天记录压缩成一段【高信息密度、可直接作为后续聊天前情】的剧情摘要，同时顺便提炼值得长期记住的新事实。

【压缩摘要要求】
1. 长度控制在 220～420 字，用自然紧凑的中文叙述（如果原对话主要为英文，则使用英文）。
2. 必须保留：关键话题进展、双方观点/决定、情绪变化、重要具体细节（人名、地点、时间、作品、梗或玩笑）、以及尚未聊完或约定后续再提的事项。
3. 剔除纯寒暄、重复确认和口水话，不要逐句复述。
4. 承接已有前情但不要重复已有前情里已经写过的内容。

【长期记忆提炼要求】
- 仅提炼关于用户稳定、值得长期记住的新事实（偏好、经历、关系、约定、目标），忽略已在“已有长期记忆”中出现的内容与一次性情绪；没有则返回空数组 []。

请严格只返回如下 JSON 对象，不要包含额外解释：
{
  "summary": "压缩后的这段对话剧情摘要",
  "memories": [
    {"category": "偏好|经历|关系|约定|其他", "content": "简洁客观的一句话"}
  ]
}
'''
        : '''
你是一个细腻、精准的私人对话上下文压缩助手。请把下面这段较早的聊天记录压缩成一段 220～420 字的高信息密度剧情摘要。
必须保留：关键话题进展、双方观点/决定、情绪变化、具体细节（人名、地点、时间、梗）以及未完话题或约定；剔除寒暄和口水话。
请严格只返回如下 JSON 对象：
{
  "summary": "压缩后的这段对话剧情摘要"
}
''';

    final userMsg = '''
【已有前情参考（仅供衔接，勿重复复述）】
$recentContext
${extractMemories ? '\n【已有长期记忆（勿重复提取）】\n$existingMemText\n' : ''}
【待压缩的历史对话（共 ${valid.length} 条消息）】
$transcript
''';

    final raw = await _chatService.completeChat(
      provider: provider,
      messages: [
        {'role': 'system', 'content': systemMsg},
        {'role': 'user', 'content': userMsg},
      ],
      temperature: 0.25,
      maxTokens: 1200,
    );

    return parseCompressionResponse(
      raw: raw,
      personaId: persona.id,
      existingMemories: existingMemories,
      extractMemories: extractMemories,
    );
  }

  /// Merges several oldest [ContextSummaryChunk]s into one higher-level
  /// archived summary so very long multi-day chats stay bounded.
  Future<ContextSummaryChunk> archiveChunks({
    required ApiProviderConfig provider,
    required Persona persona,
    required List<ContextSummaryChunk> chunksToMerge,
  }) async {
    assert(chunksToMerge.length >= 2);
    final dateFmt = DateFormat('MM-dd HH:mm');
    final body = StringBuffer();
    var totalMessages = 0;
    var maxLevel = 0;
    for (var i = 0; i < chunksToMerge.length; i++) {
      final c = chunksToMerge[i];
      totalMessages += c.messageCount;
      if (c.level > maxLevel) maxLevel = c.level;
      final range =
          '${dateFmt.format(c.fromCreatedAt)} ~ ${dateFmt.format(c.toCreatedAt)}';
      body.writeln('片段 ${i + 1}（$range，${c.messageCount} 条消息）：');
      body.writeln(c.summary.trim());
      body.writeln();
    }

    const systemMsg = '''
你是一个私人对话上下文归档助手。请把下面按时间顺序排列的多段早期对话摘要，合并提炼成一段 300～550 字的【归档总览摘要】。
要求：
1. 保持时间脉络清晰，保留重要转折、关键事实细节、反复提及的梗/情绪线索以及仍然有效的约定或未完话题。
2. 合并重复背景，去除已经过时的一次性细节。
3. 严格只返回 JSON 对象：
{"summary": "合并后的归档摘要"}
''';

    final raw = await _chatService.completeChat(
      provider: provider,
      messages: [
        {'role': 'system', 'content': systemMsg},
        {
          'role': 'user',
          'content': '角色名称：${persona.name}\n\n待合并的早期对话片段：\n$body',
        },
      ],
      temperature: 0.2,
      maxTokens: 1200,
    );

    final parsed = parseCompressionResponse(
      raw: raw,
      personaId: persona.id,
      existingMemories: const [],
      extractMemories: false,
    );

    final mergedText = parsed.summary.trim().isNotEmpty
        ? parsed.summary.trim()
        : chunksToMerge.map((c) => c.summary.trim()).join('\n');

    final first = chunksToMerge.first;
    final last = chunksToMerge.last;
    return ContextSummaryChunk(
      id: _uuid.v4(),
      personaId: persona.id,
      summary: mergedText,
      fromMessageId: first.fromMessageId,
      toMessageId: last.toMessageId,
      fromCreatedAt: first.fromCreatedAt,
      toCreatedAt: last.toCreatedAt,
      messageCount: totalMessages,
      estimatedTokens: TokenEstimator.estimateText(mergedText),
      level: maxLevel + 1,
      createdAt: DateTime.now(),
    );
  }

  /// Parses model output tolerantly: accepts JSON or fenced JSON, and falls
  /// back to cleaned plain text so compression never silently fails.
  ContextCompressionResult parseCompressionResponse({
    required String raw,
    required String personaId,
    required List<MemoryItem> existingMemories,
    bool extractMemories = true,
  }) {
    final cleaned = _stripCodeFences(_stripThinkBlocks(raw));
    final jsonMap = _tryExtractJsonObject(cleaned);
    if (jsonMap == null) {
      final fallback = cleaned.trim();
      return ContextCompressionResult(
        summary: fallback,
        newMemories: const [],
        parsedJson: false,
      );
    }

    final summary = (jsonMap['summary'] ?? '').toString().trim();
    final extracted = <MemoryItem>[];

    if (extractMemories) {
      final existingNormalized = existingMemories
          .map((m) => _normalizeForDedup(m.content))
          .toSet();
      final now = DateTime.now();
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
    }

    return ContextCompressionResult(
      summary: summary.isNotEmpty ? summary : cleaned.trim(),
      newMemories: extracted,
      parsedJson: true,
    );
  }

  String _buildTranscript(List<ChatMessage> messages, String personaName) {
    final dayFmt = DateFormat('yyyy-MM-dd');
    final timeFmt = DateFormat('HH:mm');
    final buf = StringBuffer();
    String? lastDay;

    // Merge consecutive bubbles from the same speaker for a cleaner transcript.
    final merged = <(MessageRole role, DateTime time, String content)>[];
    for (final m in messages) {
      final text = _formatMessageForTranscript(m);
      if (text.isEmpty) continue;
      if (merged.isNotEmpty &&
          merged.last.$1 == m.role &&
          m.createdAt.difference(merged.last.$2).inMinutes.abs() <= 5) {
        final prev = merged.removeLast();
        merged.add((prev.$1, prev.$2, '${prev.$3} $text'));
      } else {
        merged.add((m.role, m.createdAt, text));
      }
    }

    for (final entry in merged) {
      final day = dayFmt.format(entry.$2);
      if (day != lastDay) {
        buf.writeln('--- $day ---');
        lastDay = day;
      }
      final speaker = entry.$1 == MessageRole.user ? '用户' : personaName;
      buf.writeln('[${timeFmt.format(entry.$2)}] $speaker: ${entry.$3}');
    }
    return buf.toString().trim();
  }

  String _formatMessageForTranscript(ChatMessage m) {
    final trimmed = m.content.trim();
    if (!m.hasImages) return trimmed;
    final tag = m.imagePaths.length == 1
        ? '[发送了图片]'
        : '[发送了 ${m.imagePaths.length} 张图片]';
    if (trimmed.isEmpty) return tag;
    return '$trimmed $tag';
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
