import 'package:intl/intl.dart';

import '../data/models/chat_message.dart';
import '../data/models/memory_item.dart';
import '../data/models/persona.dart';

/// Builds pure-chat OpenAI message payloads from persona, long-term memories,
/// rolling summary, and recent chat history.
class PromptBuilder {
  static const String splitDelimiter = '|||';

  static String buildSystemPrompt({
    required Persona persona,
    required List<MemoryItem> memories,
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final timeStr = DateFormat('yyyy-MM-dd HH:mm (EEEE)').format(current);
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

  static List<Map<String, String>> buildRequestMessages({
    required Persona persona,
    required List<MemoryItem> memories,
    required List<ChatMessage> history,
    required int contextLimit,
    DateTime? now,
  }) {
    final result = <Map<String, String>>[
      {
        'role': 'system',
        'content': buildSystemPrompt(
          persona: persona,
          memories: memories,
          now: now,
        ),
      },
    ];

    final validHistory =
        history.where((m) => !m.isError && m.content.trim().isNotEmpty).toList();

    // Merge consecutive messages from the same role first (e.g. split pacing
    // bubbles) so `contextLimit` counts logical turns instead of raw bubbles
    // and OpenAI-compatible APIs always see clean alternating turns.
    final mergedTurns = <Map<String, String>>[];
    for (final msg in validHistory) {
      final role = msg.role == MessageRole.user ? 'user' : 'assistant';
      if (mergedTurns.isNotEmpty && mergedTurns.last['role'] == role) {
        final sep = role == 'assistant' && persona.humanizedPacing
            ? ' $splitDelimiter '
            : '\n';
        mergedTurns.last['content'] =
            '${mergedTurns.last['content']}$sep${msg.content}';
      } else {
        mergedTurns.add({'role': role, 'content': msg.content});
      }
    }

    final limit = contextLimit > 0 ? contextLimit : mergedTurns.length;
    final sliced = mergedTurns.length > limit
        ? mergedTurns.sublist(mergedTurns.length - limit)
        : mergedTurns;

    result.addAll(sliced);
    return result;
  }
}
