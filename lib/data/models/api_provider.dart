import 'dart:io';

enum ApiProtocol {
  openAi,
  anthropic,
  gemini;

  String get wireValue => switch (this) {
        ApiProtocol.openAi => 'openai',
        ApiProtocol.anthropic => 'anthropic',
        ApiProtocol.gemini => 'gemini',
      };

  static ApiProtocol fromWireValue(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'anthropic' || 'claude' => ApiProtocol.anthropic,
      'gemini' || 'google' => ApiProtocol.gemini,
      _ => ApiProtocol.openAi,
    };
  }

  String get defaultBaseUrl => switch (this) {
        ApiProtocol.openAi => 'https://api.openai.com/v1',
        ApiProtocol.anthropic => 'https://api.anthropic.com/v1',
        ApiProtocol.gemini =>
          'https://generativelanguage.googleapis.com/v1beta',
      };

  String get displayShortName => switch (this) {
        ApiProtocol.openAi => 'OpenAI',
        ApiProtocol.anthropic => 'Anthropic',
        ApiProtocol.gemini => 'Gemini',
      };

  String get apiKeyHint => switch (this) {
        ApiProtocol.openAi => 'sk-...',
        ApiProtocol.anthropic => 'sk-ant-...',
        ApiProtocol.gemini => 'AIza...',
      };

  double get maxTemperature => switch (this) {
        ApiProtocol.anthropic => 1.0,
        ApiProtocol.openAi || ApiProtocol.gemini => 1.5,
      };
}

enum ApiEndpointSecurity {
  https,
  loopbackHttp,
  lanHttp,
  blockedHttp,
  invalid,
}

/// Classify literal network addresses without DNS lookups. An arbitrary host
/// name is never treated as local for plaintext transport.
ApiEndpointSecurity classifyApiEndpoint(Uri? uri) {
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty ||
      uri.authority.contains('@') || uri.hasFragment || uri.hasQuery) {
    return ApiEndpointSecurity.invalid;
  }
  if (uri.scheme == 'https') return ApiEndpointSecurity.https;
  if (uri.scheme != 'http') return ApiEndpointSecurity.invalid;
  final host = uri.host.toLowerCase();
  if (host == 'localhost' || host == 'localhost.') {
    return ApiEndpointSecurity.loopbackHttp;
  }
  final address = InternetAddress.tryParse(host);
  if (address == null) return ApiEndpointSecurity.blockedHttp;
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    // Accept only unambiguous dotted-decimal literals.
    if (host != bytes.join('.')) return ApiEndpointSecurity.blockedHttp;
    if (bytes[0] == 127) return ApiEndpointSecurity.loopbackHttp;
    if (bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168)) {
      return ApiEndpointSecurity.lanHttp;
    }
  } else {
    if (bytes.take(15).every((byte) => byte == 0) && bytes.last == 1) {
      return ApiEndpointSecurity.loopbackHttp;
    }
    if ((bytes[0] & 0xfe) == 0xfc) return ApiEndpointSecurity.lanHttp;
  }
  return ApiEndpointSecurity.blockedHttp;
}

class ApiProviderConfig {
  const ApiProviderConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.protocol = ApiProtocol.openAi,
    this.temperature = 0.85,
    this.maxTokens = 2048,
    this.contextMessageLimit = 60,
    this.contextTokenLimit = 32000,
    this.createdAt,
  });

  static const int defaultContextMessageLimit = 60;
  static const int defaultContextTokenLimit = 32000;

  static final RegExp _geminiActionSuffixPattern = RegExp(
    r'/models/[^/]+:(?:streamGenerateContent|generateContent)(?:\?.*)?$',
    caseSensitive: false,
  );
  static final RegExp _geminiVersionSegmentPattern = RegExp(
    r'/v1(?:beta|alpha)?(?:/|$)',
    caseSensitive: false,
  );

  final String id;
  final String name;
  final String baseUrl;
  final String apiKey;
  final String model;
  final ApiProtocol protocol;
  final double temperature;
  final int maxTokens;

  /// Max logical turns of uncompressed history to carry (`0` = unlimited).
  final int contextMessageLimit;

  /// Estimated total window, including reserved output (`0` = unlimited).
  final int contextTokenLimit;
  final DateTime? createdAt;

  ApiProviderConfig copyWith({
    String? id,
    String? name,
    String? baseUrl,
    String? apiKey,
    String? model,
    ApiProtocol? protocol,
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
      protocol: protocol ?? this.protocol,
      temperature: temperature ?? this.temperature,
      maxTokens: maxTokens ?? this.maxTokens,
      contextMessageLimit: contextMessageLimit ?? this.contextMessageLimit,
      contextTokenLimit: contextTokenLimit ?? this.contextTokenLimit,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  static double _clampTemperature(dynamic raw) {
    final v = (raw is num) ? raw.toDouble() : 0.85;
    if (v.isNaN || v.isInfinite) return 0.85;
    return v.clamp(0.0, 2.0);
  }

  static int _clampMaxTokens(dynamic raw) {
    final v = (raw is num) ? raw.toInt() : 2048;
    return v.clamp(64, 131072);
  }

  static int _clampContextMessageLimit(dynamic raw) {
    final v = (raw is num) ? raw.toInt() : defaultContextMessageLimit;
    return v.clamp(0, 500);
  }

  static int normalizeContextTokenLimit(Object? raw) {
    final v = raw is num && raw.isFinite ? raw.toInt() : defaultContextTokenLimit;
    return v.clamp(0, 2000000);
  }

  /// Keep the configured output maximum for an unlimited window. Otherwise
  /// reserve up to one third, without imposing an impossible fixed minimum.
  static int outputTokenBudget(int window, int? configuredMax) {
    final requested = (configuredMax ?? 2048).clamp(1, 131072);
    if (window <= 0) return requested;
    final maxReserve = window < 3 ? 1 : window ~/ 3;
    return requested.clamp(1, maxReserve);
  }

  ApiEndpointSecurity get endpointSecurity {
    final raw = Uri.tryParse(baseUrl.trim());
    // A pasted Gemini stream URL may include its standard SSE flag; the
    // normalizer strips that action and flag before building any requests.
    final isGeminiSseUrl = raw != null &&
        protocol == ApiProtocol.gemini &&
        raw.query == 'alt=sse' &&
        !raw.hasFragment &&
        _geminiActionSuffixPattern.hasMatch(baseUrl.trim());
    if (!isGeminiSseUrl &&
        classifyApiEndpoint(raw) == ApiEndpointSecurity.invalid) {
      return ApiEndpointSecurity.invalid;
    }
    return classifyApiEndpoint(Uri.tryParse(normalizedBaseUrl));
  }

  bool get hasValidBaseUrl => endpointSecurity != ApiEndpointSecurity.invalid;

  /// Normalizes user-entered Base URLs according to [protocol] so bare hosts,
  /// versioned prefixes, and pasted full endpoint URLs all resolve cleanly.
  String get normalizedBaseUrl {
    var trimmed = baseUrl.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    if (trimmed.isEmpty) return '';

    switch (protocol) {
      case ApiProtocol.openAi:
        if (trimmed.endsWith('/chat/completions')) {
          trimmed = trimmed.substring(
            0,
            trimmed.length - '/chat/completions'.length,
          );
          while (trimmed.endsWith('/')) {
            trimmed = trimmed.substring(0, trimmed.length - 1);
          }
        }
        if (!trimmed.endsWith('/v1') && !trimmed.contains('/v1/')) {
          return '$trimmed/v1';
        }
        return trimmed;

      case ApiProtocol.anthropic:
        if (trimmed.endsWith('/messages')) {
          trimmed = trimmed.substring(0, trimmed.length - '/messages'.length);
          while (trimmed.endsWith('/')) {
            trimmed = trimmed.substring(0, trimmed.length - 1);
          }
        }
        if (!trimmed.endsWith('/v1') && !trimmed.contains('/v1/')) {
          return '$trimmed/v1';
        }
        return trimmed;

      case ApiProtocol.gemini:
        trimmed = trimmed.replaceFirst(_geminiActionSuffixPattern, '');
        if (trimmed.endsWith('/models')) {
          trimmed = trimmed.substring(0, trimmed.length - '/models'.length);
        }
        while (trimmed.endsWith('/')) {
          trimmed = trimmed.substring(0, trimmed.length - 1);
        }
        if (trimmed.isEmpty) return '';
        if (!_geminiVersionSegmentPattern.hasMatch(trimmed)) {
          return '$trimmed/v1beta';
        }
        return trimmed;
    }
  }

  /// Model identifier with optional Gemini `models/` resource prefix stripped.
  String get normalizedModelId {
    final trimmed = model.trim();
    if (protocol == ApiProtocol.gemini && trimmed.startsWith('models/')) {
      return trimmed.substring('models/'.length);
    }
    return trimmed;
  }

  /// Non-streaming chat endpoint URL for the configured [protocol].
  String get chatCompletionsUrl => switch (protocol) {
        ApiProtocol.openAi => '$normalizedBaseUrl/chat/completions',
        ApiProtocol.anthropic => '$normalizedBaseUrl/messages',
        ApiProtocol.gemini =>
          '$normalizedBaseUrl/models/${Uri.encodeComponent(normalizedModelId)}:generateContent',
      };

  /// Streaming chat endpoint URL for the configured [protocol].
  String get streamChatUrl => switch (protocol) {
        ApiProtocol.openAi => '$normalizedBaseUrl/chat/completions',
        ApiProtocol.anthropic => '$normalizedBaseUrl/messages',
        ApiProtocol.gemini =>
          '$normalizedBaseUrl/models/${Uri.encodeComponent(normalizedModelId)}:streamGenerateContent?alt=sse',
      };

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
      'protocol': protocol.wireValue,
      'temperature': temperature,
      'max_tokens': maxTokens,
      'context_message_limit': contextMessageLimit,
      'context_token_limit': normalizeContextTokenLimit(contextTokenLimit),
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
      protocol: ApiProtocol.fromWireValue(map['protocol']?.toString()),
      temperature: _clampTemperature(map['temperature']),
      maxTokens: _clampMaxTokens(map['max_tokens']),
      contextMessageLimit: _clampContextMessageLimit(
        map['context_message_limit'],
      ),
      contextTokenLimit: normalizeContextTokenLimit(map['context_token_limit']),
      createdAt: map['created_at'] is num
          ? DateTime.fromMillisecondsSinceEpoch(
              (map['created_at'] as num).toInt(),
            )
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
      'protocol': protocol.wireValue,
      'temperature': temperature,
      'maxTokens': maxTokens,
      'contextMessageLimit': contextMessageLimit,
      'contextTokenLimit': normalizeContextTokenLimit(contextTokenLimit),
      'createdAt': (createdAt ?? DateTime.now()).toIso8601String(),
    };
  }

  factory ApiProviderConfig.fromJson(Map<String, dynamic> json) {
    final rawId = json['id'];
    if (rawId is! String || rawId.trim().isEmpty) {
      throw const FormatException('ApiProviderConfig 缺少有效的 id');
    }
    return ApiProviderConfig(
      id: rawId,
      name: json['name'] is String ? json['name'] as String : 'Unnamed API',
      baseUrl: json['baseUrl'] is String ? json['baseUrl'] as String : '',
      apiKey: json['apiKey'] is String ? json['apiKey'] as String : '',
      model: json['model'] is String ? json['model'] as String : '',
      protocol: ApiProtocol.fromWireValue(json['protocol']?.toString()),
      temperature: _clampTemperature(json['temperature']),
      maxTokens: _clampMaxTokens(json['maxTokens']),
      contextMessageLimit: _clampContextMessageLimit(
        json['contextMessageLimit'],
      ),
      contextTokenLimit: normalizeContextTokenLimit(json['contextTokenLimit']),
      createdAt: json['createdAt'] is String
          ? DateTime.tryParse(json['createdAt'] as String)
          : null,
    );
  }
}
