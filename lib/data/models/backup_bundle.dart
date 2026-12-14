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
    List<Map<String, dynamic>> readList(String key) {
      final raw = json[key];
      if (raw == null) return const [];
      if (raw is! List) {
        throw FormatException('备份字段 $key 格式无效：应为列表');
      }
      final out = <Map<String, dynamic>>[];
      for (final item in raw) {
        if (item is! Map) {
          throw FormatException('备份字段 $key 中包含非对象元素');
        }
        out.add(Map<String, dynamic>.from(item));
      }
      return out;
    }

    final exportedAtRaw = json['exportedAt'];
    final exportedAt = exportedAtRaw is String
        ? (DateTime.tryParse(exportedAtRaw) ?? DateTime.now())
        : DateTime.now();

    return BackupBundle(
      schemaVersion: (json['schemaVersion'] is num)
          ? (json['schemaVersion'] as num).toInt()
          : 1,
      exportedAt: exportedAt,
      personas: readList('personas').map(Persona.fromJson).toList(),
      messages: readList('messages').map(ChatMessage.fromJson).toList(),
      memories: readList('memories').map(MemoryItem.fromJson).toList(),
      contextSummaries: readList('contextSummaries')
          .map(ContextSummaryChunk.fromJson)
          .toList(),
      providers: readList('providers').map(ApiProviderConfig.fromJson).toList(),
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
