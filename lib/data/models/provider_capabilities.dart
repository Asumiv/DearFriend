import 'api_provider.dart';

enum CapabilitySource { metadata, inferred, unknown }

class ProviderModelCapabilities {
  const ProviderModelCapabilities({
    required this.id,
    this.vision,
    this.reasoning,
    this.contextTokens,
    this.visionSource = CapabilitySource.unknown,
    this.reasoningSource = CapabilitySource.unknown,
    this.contextSource = CapabilitySource.unknown,
  });

  final String id;
  final bool? vision;
  final bool? reasoning;
  final int? contextTokens;
  final CapabilitySource visionSource;
  final CapabilitySource reasoningSource;
  final CapabilitySource contextSource;

  static bool? _bool(Map<dynamic, dynamic> row, List<String> fields) {
    for (final field in fields) {
      final value = row[field];
      if (value is bool) return value;
      if (value is Map && value['supported'] is bool) {
        return value['supported'] as bool;
      }
    }
    return null;
  }

  static int? _context(Map<dynamic, dynamic> row) {
    for (final field in const [
      'context_window', 'context_length', 'max_context_tokens',
      'max_input_tokens', 'inputTokenLimit',
    ]) {
      final value = row[field];
      if (value is int && value > 0 && value <= 2000000) return value;
    }
    return null;
  }

  factory ProviderModelCapabilities.fromMetadata(
    String id, ApiProtocol protocol, Map<String, dynamic> row,
  ) {
    final caps = row['capabilities'];
    final capabilities = caps is Map ? caps : const {};
    const visionKeys = ['vision', 'supports_vision', 'image_input'];
    const reasoningKeys = [
      'reasoning', 'thinking', 'supports_reasoning', 'extended_thinking',
      'adaptive_thinking',
    ];
    final architecture = row['architecture'];
    final modality = row['input_modalities'] ?? row['inputModalities'] ??
        capabilities['input_modalities'] ??
        (architecture is Map ? architecture['input_modalities'] : null);
    bool? explicitVision = _bool(capabilities, visionKeys) ?? _bool(row, visionKeys);
    if (explicitVision == null && modality is List && modality.length <= 32 &&
        modality.isNotEmpty && modality.every((v) => v is String)) {
      explicitVision = modality.any((v) => const ['image', 'vision']
          .contains((v as String).toLowerCase()));
    }
    final explicitReasoning = _bool(capabilities, reasoningKeys) ??
        _bool(row, reasoningKeys);
    final explicitContext = _context(row) ?? _context(capabilities);

    final model = id.toLowerCase();
    // Positive hints only. Models without a known marker remain unknown.
    final inferredVision = model.contains('vision') ||
        (protocol == ApiProtocol.openAi && RegExp(r'^gpt-4o(?:-|$)').hasMatch(model));
    final inferredReasoning = model.contains('reasoning') ||
        model.contains('thinking') ||
        (protocol == ApiProtocol.openAi &&
            RegExp(r'^o[134](?:-|$)').hasMatch(model));
    return ProviderModelCapabilities(
      id: id,
      vision: explicitVision ?? (inferredVision ? true : null),
      reasoning: explicitReasoning ?? (inferredReasoning ? true : null),
      contextTokens: explicitContext,
      visionSource: explicitVision != null ? CapabilitySource.metadata :
          (inferredVision ? CapabilitySource.inferred : CapabilitySource.unknown),
      reasoningSource: explicitReasoning != null ? CapabilitySource.metadata :
          (inferredReasoning ? CapabilitySource.inferred : CapabilitySource.unknown),
      contextSource: explicitContext != null
          ? CapabilitySource.metadata : CapabilitySource.unknown,
    );
  }
}
