import 'package:uuid/uuid.dart';

import '../data/models/api_provider.dart';
import '../data/models/chat_message.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';
import 'chat_context_policy.dart';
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
  final bool parsed;
}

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
    QqGroupMember? qqMember,
    Future<bool> Function()? mayDispatch,
  }) async {
    recentMessages = recentMessages.where((m) => m.qqMember == qqMember).toList();
    existingMemories = existingMemories.where((m) => m.qqMember == qqMember).toList();
    final barrier = ChatContextPolicy.barrier(persona, recentMessages);
    final eligibleMemories = ChatContextPolicy.memories(existingMemories, recentMessages, barrier);
    final task = qqMember == null
        ? '你是私人聊天的记忆整理助手。提炼用户明确表达、有后续价值的事实；可同时把前情融入不超过 160 字的客观摘要。'
        : '你在整理一位 QQ 群成员的记忆。只提炼这位成员明确表达的、关于自己的事实。'
          '不要把转述、引用或其他群友的信息记到此人名下。summary 留空。';
    final input = LlmResponseUtils.prepareEvidence(
      provider: provider,
      requestedOutput: 1024,
      system: '''
$task
没有新事实就返回空数组。
${LlmResponseUtils.evidenceInstruction}
严格返回 JSON：{"memories":[${LlmResponseUtils.memorySchema}],"summary":"简短摘要"}
''',
      history: _recentWindow(recentMessages, persona.id),
      memories: eligibleMemories,
      summaries: [if (qqMember == null && persona.mayUseRollingSummary(barrier)) persona.conversationSummary],
      personaId: persona.id,
    );
    if (input == null || input.covered.length < 2 || input.sources.isEmpty) {
      return const MemoryExtractionResult(newMemories: [], parsed: false);
    }

    final raw = await _chatService.completeChat(
      provider: provider,
      messages: input.messages,
      memoryTask: true,
      mayDispatch: mayDispatch,
      temperature: 0.25,
      maxTokens: LlmResponseUtils.outputBudget(provider, 1024),
    );
    final result = parseExtractionResponse(
      raw: raw,
      personaId: persona.id,
      existingMemories: eligibleMemories,
      sources: input.sources,
      visibleReferences: input.references,
    );
    if (!result.parsed) throw MemoryReplyIssue.invalid;
    return result;
  }

  static List<ChatMessage> _recentWindow(List<ChatMessage> history, String personaId) {
    final tail = <ChatMessage>[];
    MessageRole? previous;
    var turns = 0;
    for (final message in history.reversed) {
      if (message.personaId != personaId || !message.isModelContextAllowed) continue;
      if (message.role != previous) {
        if (++turns > recentTurnLimit) break;
        previous = message.role;
      }
      tail.add(message);
    }
    return tail.reversed.toList();
  }

  MemoryExtractionResult parseExtractionResponse({
    required String raw,
    required String personaId,
    required List<MemoryItem> existingMemories,
    Map<String, ChatMessage>? sources,
    List<MemoryItem> visibleReferences = const [],
  }) {
    final cleaned = LlmResponseUtils.stripCodeFences(
      LlmResponseUtils.stripThinkBlocks(raw),
    );
    final jsonMap = LlmResponseUtils.tryExtractJsonObject(cleaned);
    if (jsonMap == null || jsonMap['memories'] is! List) {
      return const MemoryExtractionResult(newMemories: [], parsed: false);
    }
    final summary = jsonMap['summary'];
    return MemoryExtractionResult(
      newMemories: LlmResponseUtils.parseNewMemories(
        rawList: jsonMap['memories'],
        personaId: personaId,
        existingMemories: existingMemories,
        uuid: _uuid,
        sources: sources,
        visibleReferences: visibleReferences,
      ),
      updatedSummary: summary is String && summary.trim().isNotEmpty
          ? LlmResponseUtils.clip(summary.trim(), 160) : null,
    );
  }
}
