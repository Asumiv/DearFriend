class ApiProviderConfig {
  const ApiProviderConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.temperature = 0.85,
    this.maxTokens = 2048,
    this.contextMessageLimit = 60,
    this.contextTokenLimit = 32000,
    this.createdAt,
  });

  static const int defaultContextMessageLimit = 60;
  static const int defaultContextTokenLimit = 32000;

  final String id;
  final String name;
  final String baseUrl;
  final String apiKey;
  final String model;
  final double temperature;
  final int maxTokens;

  /// Max logical turns of uncompressed history to carry (`0` = unlimited).
  final int contextMessageLimit;

  /// Estimated total input token budget (`0` = unlimited).
  final int contextTokenLimit;
  final DateTime? createdAt;

  ApiProviderConfig copyWith({
    String? id,
    String? name,
    String? baseUrl,
    String? apiKey,
    String? model,
    double? temperature,
    int? maxTokens,
    int? contextMessageLimit,
    int? contextTokenLimit,
    DateTime? createdAt,
  }) {
    return ApiProviderConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      model: model ?? this.model,
      temperature: temperature ?? this.temperature,
      maxTokens: maxTokens ?? this.maxTokens,
      contextMessageLimit: contextMessageLimit ?? this.contextMessageLimit,
      contextTokenLimit: contextTokenLimit ?? this.contextTokenLimit,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  /// Normalizes user-entered Base URLs so both `https://host` and `https://host/v1` work.
  String get normalizedBaseUrl {
    var trimmed = baseUrl.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    if (trimmed.isEmpty) return '';
    if (trimmed.endsWith('/chat/completions')) {
      return trimmed.substring(
        0,
        trimmed.length - '/chat/completions'.length,
      );
    }
    if (!trimmed.endsWith('/v1') && !trimmed.contains('/v1/')) {
      return '$trimmed/v1';
    }
    return trimmed;
  }

  String get chatCompletionsUrl => '$normalizedBaseUrl/chat/completions';

  String get modelsUrl => '$normalizedBaseUrl/models';

  /// Never persists plaintext `apiKey` to SQLite; secrets are stored exclusively
  /// in the platform secure keystore via `SecretStore`.
  Map<String, dynamic> toDbMap() {
    return {
      'id': id,
      'name': name,
      'base_url': baseUrl,
      'api_key': '',
      'model': model,
      'temperature': temperature,
      'max_tokens': maxTokens,
      'context_message_limit': contextMessageLimit,
      'context_token_limit': contextTokenLimit,
      'created_at': (createdAt ?? DateTime.now()).millisecondsSinceEpoch,
    };
  }

  /// Extracts any legacy plaintext key stored by pre-migration builds so
  /// `LocalStore` can move it into `SecretStore` and wipe the SQLite column.
  static String extractLegacyDbApiKey(Map<String, dynamic> map) {
    return (map['api_key'] as String? ?? '').trim();
  }

  factory ApiProviderConfig.fromDbMap(
    Map<String, dynamic> map, {
    String? secretApiKey,
  }) {
    return ApiProviderConfig(
      id: map['id'] as String,
      name: map['name'] as String,
      baseUrl: map['base_url'] as String,
      apiKey: secretApiKey ?? '',
      model: map['model'] as String,
      temperature: (map['temperature'] as num?)?.toDouble() ?? 0.85,
      maxTokens: (map['max_tokens'] as num?)?.toInt() ?? 2048,
      contextMessageLimit:
          (map['context_message_limit'] as num?)?.toInt() ??
              defaultContextMessageLimit,
      contextTokenLimit:
          (map['context_token_limit'] as num?)?.toInt() ??
              defaultContextTokenLimit,
      createdAt: map['created_at'] != null
          ? DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int)
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'baseUrl': baseUrl,
      'apiKey': apiKey,
      'model': model,
      'temperature': temperature,
      'maxTokens': maxTokens,
      'contextMessageLimit': contextMessageLimit,
      'contextTokenLimit': contextTokenLimit,
      'createdAt': (createdAt ?? DateTime.now()).toIso8601String(),
    };
  }

  factory ApiProviderConfig.fromJson(Map<String, dynamic> json) {
    return ApiProviderConfig(
      id: json['id'] as String,
      name: json['name'] as String? ?? 'Unnamed API',
      baseUrl: json['baseUrl'] as String? ?? '',
      apiKey: json['apiKey'] as String? ?? '',
      model: json['model'] as String? ?? '',
      temperature: (json['temperature'] as num?)?.toDouble() ?? 0.85,
      maxTokens: (json['maxTokens'] as num?)?.toInt() ?? 2048,
      contextMessageLimit:
          (json['contextMessageLimit'] as num?)?.toInt() ??
              defaultContextMessageLimit,
      contextTokenLimit:
          (json['contextTokenLimit'] as num?)?.toInt() ??
              defaultContextTokenLimit,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'] as String)
          : null,
    );
  }
}
