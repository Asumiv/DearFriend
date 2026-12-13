import 'dart:convert';

import 'api_provider.dart';
import 'chat_message.dart';
import 'context_summary_chunk.dart';
import 'memory_item.dart';
import 'persona.dart';

class BackupBundle {
  const BackupBundle({
    this.schemaVersion = 2,
    required this.exportedAt,
    required this.personas,
    required this.messages,
    required this.memories,
    this.contextSummaries = const [],
    this.providers = const [],
  });

  final int schemaVersion;
  final DateTime exportedAt;
  final List<Persona> personas;
  final List<ChatMessage> messages;
  final List<MemoryItem> memories;
  final List<ContextSummaryChunk> contextSummaries;
  final List<ApiProviderConfig> providers;

  Map<String, dynamic> toJson() {
    return {
      'app': 'DearFriend',
      'schemaVersion': schemaVersion,
      'exportedAt': exportedAt.toIso8601String(),
      'personas': personas.map((e) => e.toJson()).toList(),
      'messages': messages.map((e) => e.toJson()).toList(),
      'memories': memories.map((e) => e.toJson()).toList(),
      'contextSummaries': contextSummaries.map((e) => e.toJson()).toList(),
      'providers': providers.map((e) => e.toJson()).toList(),
    };
  }

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory BackupBundle.fromJson(Map<String, dynamic> json) {
    final personasRaw = (json['personas'] as List<dynamic>? ?? []);
    final messagesRaw = (json['messages'] as List<dynamic>? ?? []);
    final memoriesRaw = (json['memories'] as List<dynamic>? ?? []);
    final summariesRaw = (json['contextSummaries'] as List<dynamic>? ?? []);
    final providersRaw = (json['providers'] as List<dynamic>? ?? []);

    return BackupBundle(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
      exportedAt: json['exportedAt'] != null
          ? DateTime.tryParse(json['exportedAt'] as String) ?? DateTime.now()
          : DateTime.now(),
      personas: personasRaw
          .map((e) => Persona.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      messages: messagesRaw
          .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      memories: memoriesRaw
          .map((e) => MemoryItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      contextSummaries: summariesRaw
          .map(
            (e) => ContextSummaryChunk.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
      providers: providersRaw
          .map(
            (e) => ApiProviderConfig.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
  }

  factory BackupBundle.fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('备份文件格式无效：根节点必须是 JSON 对象');
    }
    return BackupBundle.fromJson(decoded);
  }
}
