enum ImChannelType {
  qqOfficial('qq_official'),
  oneBotV11('onebot_v11'),
  wechatClawBot('wechat_clawbot');

  const ImChannelType(this.storageKey);

  final String storageKey;

  String get messageSource => storageKey;

  bool get isWechat => this == ImChannelType.wechatClawBot;

  static ImChannelType fromKey(String? raw) {
    return switch (raw) {
      'onebot_v11' => ImChannelType.oneBotV11,
      'wechat_clawbot' => ImChannelType.wechatClawBot,
      _ => ImChannelType.qqOfficial,
    };
  }
}

enum ImPacingMode {
  followPersona('follow_persona'),
  singleMessage('single_message');

  const ImPacingMode(this.storageKey);

  final String storageKey;

  static ImPacingMode fromKey(String? raw) {
    return switch (raw) {
      'single_message' => ImPacingMode.singleMessage,
      _ => ImPacingMode.followPersona,
    };
  }
}

enum ImConnectionState {
  disconnected,
  connecting,
  connected,
  reconnecting,
  error,
}

/// Live runtime status reported by an [ImChannelAdapter] and surfaced in UI.
class ImChannelRuntimeStatus {
  const ImChannelRuntimeStatus({
    required this.channelId,
    this.state = ImConnectionState.disconnected,
    this.accountLabel,
    this.lastError,
    this.lastSeenSenderId,
    this.lastActiveAt,
    this.autoDisabled = false,
  });

  final String channelId;
  final ImConnectionState state;
  final String? accountLabel;
  final String? lastError;
  final String? lastSeenSenderId;
  final DateTime? lastActiveAt;

  /// `true` when the adapter hit the consecutive failure limit and was
  /// automatically switched off so the UI can keep displaying the reason.
  final bool autoDisabled;

  bool get isOnline => state == ImConnectionState.connected;

  ImChannelRuntimeStatus copyWith({
    ImConnectionState? state,
    String? accountLabel,
    bool clearAccountLabel = false,
    String? lastError,
    bool clearLastError = false,
    String? lastSeenSenderId,
    DateTime? lastActiveAt,
    bool? autoDisabled,
  }) {
    return ImChannelRuntimeStatus(
      channelId: channelId,
      state: state ?? this.state,
      accountLabel: clearAccountLabel
          ? null
          : (accountLabel ?? this.accountLabel),
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      lastSeenSenderId: lastSeenSenderId ?? this.lastSeenSenderId,
      lastActiveAt: lastActiveAt ?? this.lastActiveAt,
      autoDisabled: autoDisabled ?? this.autoDisabled,
    );
  }
}

/// Persistent binding connecting a [Persona] to an external IM channel.
///
/// Sensitive credentials ([secret]: QQ Official AppSecret or OneBot Access
/// Token) live in memory and OS [SecretStore] only — never in plaintext SQLite.
class ImChannelBinding {
  const ImChannelBinding({
    required this.id,
    required this.personaId,
    required this.type,
    this.displayName = '',
    this.enabled = false,
    this.appId = '',
    this.endpointUrl = '',
    this.secret = '',
    this.allowedSenderIdsRaw = '',
    this.sandbox = false,
    this.allowGroupAt = false,
    this.pacingMode = ImPacingMode.followPersona,
    this.minReplyIntervalMs = defaultMinReplyIntervalMs,
    this.lastSenderId = '',
    this.lastContextToken = '',
    required this.createdAt,
    required this.updatedAt,
  });

  static const int defaultMinReplyIntervalMs = 1500;
  static const int minAllowedReplyIntervalMs = 600;
  static const int maxAllowedReplyIntervalMs = 15000;

  final String id;
  final String personaId;
  final ImChannelType type;
  final String displayName;
  final bool enabled;

  /// QQ Official Bot AppID (non-secret identifier).
  final String appId;

  /// OneBot v11 forward WebSocket URL (e.g. `ws://127.0.0.1:3001`).
  final String endpointUrl;

  /// Sensitive credential stored strictly in platform [SecretStore]:
  /// - [ImChannelType.qqOfficial]: AppSecret
  /// - [ImChannelType.oneBotV11]: Access Token (optional when server has none)
  final String secret;

  /// Comma / newline / whitespace separated whitelist of allowed sender IDs
  /// (OpenID for QQ Official, QQ number for OneBot v11).
  final String allowedSenderIdsRaw;

  /// Whether QQ Official Bot connects to Tencent's sandbox gateway.
  final bool sandbox;

  /// Whether group `@bot` mentions are accepted (defaults to private chat only).
  final bool allowGroupAt;

  /// How persona humanized pacing is adapted for this external IM channel.
  final ImPacingMode pacingMode;

  /// Minimum cooldown interval (ms) between consecutive outbound messages.
  final int minReplyIntervalMs;

  /// Last private chat sender ID observed on this channel (used for proactive
  /// outreach when IM delivery is enabled).
  final String lastSenderId;

  /// Last session context token (e.g. WeChat ClawBot `context_token`).
  final String lastContextToken;

  final DateTime createdAt;
  final DateTime updatedAt;

  static final RegExp _senderSplitPattern = RegExp(r'[,，;\s]+');

  Set<String> get allowedSenderIds {
    final trimmed = allowedSenderIdsRaw.trim();
    if (trimmed.isEmpty) return const {};
    return trimmed
        .split(_senderSplitPattern)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
  }

  String get normalizedEndpointUrl => endpointUrl.trim();

  bool get isValidEndpointUrl {
    final uri = Uri.tryParse(normalizedEndpointUrl);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return false;
    final scheme = uri.scheme.toLowerCase();
    return scheme == 'ws' || scheme == 'wss';
  }

  bool get isValidHttpBaseUrl {
    final trimmed = normalizedEndpointUrl;
    if (trimmed.isEmpty) return true;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return false;
    final scheme = uri.scheme.toLowerCase();
    return scheme == 'https' || scheme == 'http';
  }

  bool get usesInsecureRemoteWs {
    final uri = Uri.tryParse(normalizedEndpointUrl);
    if (uri == null) return false;
    if (uri.scheme.toLowerCase() != 'ws') return false;
    final host = uri.host.toLowerCase();
    return host != '127.0.0.1' && host != 'localhost' && host != '::1';
  }

  ImChannelBinding copyWith({
    String? id,
    String? personaId,
    ImChannelType? type,
    String? displayName,
    bool? enabled,
    String? appId,
    String? endpointUrl,
    String? secret,
    String? allowedSenderIdsRaw,
    bool? sandbox,
    bool? allowGroupAt,
    ImPacingMode? pacingMode,
    int? minReplyIntervalMs,
    String? lastSenderId,
    String? lastContextToken,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return ImChannelBinding(
      id: id ?? this.id,
      personaId: personaId ?? this.personaId,
      type: type ?? this.type,
      displayName: displayName ?? this.displayName,
      enabled: enabled ?? this.enabled,
      appId: appId ?? this.appId,
      endpointUrl: endpointUrl ?? this.endpointUrl,
      secret: secret ?? this.secret,
      allowedSenderIdsRaw: allowedSenderIdsRaw ?? this.allowedSenderIdsRaw,
      sandbox: sandbox ?? this.sandbox,
      allowGroupAt: allowGroupAt ?? this.allowGroupAt,
      pacingMode: pacingMode ?? this.pacingMode,
      minReplyIntervalMs: (minReplyIntervalMs ?? this.minReplyIntervalMs).clamp(
        minAllowedReplyIntervalMs,
        maxAllowedReplyIntervalMs,
      ),
      lastSenderId: lastSenderId ?? this.lastSenderId,
      lastContextToken: lastContextToken ?? this.lastContextToken,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// SQLite map intentionally omits [secret]; credentials live in SecretStore.
  Map<String, dynamic> toDbMap() {
    return {
      'id': id,
      'persona_id': personaId,
      'channel_type': type.storageKey,
      'display_name': displayName.trim(),
      'enabled': enabled ? 1 : 0,
      'app_id': appId.trim(),
      'endpoint_url': normalizedEndpointUrl,
      'allowed_sender_ids': allowedSenderIdsRaw.trim(),
      'sandbox': sandbox ? 1 : 0,
      'allow_group_at': allowGroupAt ? 1 : 0,
      'pacing_mode': pacingMode.storageKey,
      'min_reply_interval_ms': minReplyIntervalMs.clamp(
        minAllowedReplyIntervalMs,
        maxAllowedReplyIntervalMs,
      ),
      'last_sender_id': lastSenderId.trim(),
      'last_context_token': lastContextToken.trim(),
      'created_at': createdAt.millisecondsSinceEpoch,
      'updated_at': updatedAt.millisecondsSinceEpoch,
    };
  }

  factory ImChannelBinding.fromDbMap(
    Map<String, dynamic> map, {
    String secret = '',
  }) {
    final rawInterval = (map['min_reply_interval_ms'] as num?)?.toInt() ??
        defaultMinReplyIntervalMs;
    return ImChannelBinding(
      id: map['id'] as String,
      personaId: map['persona_id'] as String,
      type: ImChannelType.fromKey(map['channel_type'] as String?),
      displayName: map['display_name'] as String? ?? '',
      enabled: (map['enabled'] as int? ?? 0) == 1,
      appId: map['app_id'] as String? ?? '',
      endpointUrl: map['endpoint_url'] as String? ?? '',
      secret: secret,
      allowedSenderIdsRaw: map['allowed_sender_ids'] as String? ?? '',
      sandbox: (map['sandbox'] as int? ?? 0) == 1,
      allowGroupAt: (map['allow_group_at'] as int? ?? 0) == 1,
      pacingMode: ImPacingMode.fromKey(map['pacing_mode'] as String?),
      minReplyIntervalMs: rawInterval.clamp(
        minAllowedReplyIntervalMs,
        maxAllowedReplyIntervalMs,
      ),
      lastSenderId: (map['last_sender_id'] as String? ?? '').trim(),
      lastContextToken: (map['last_context_token'] as String? ?? '').trim(),
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (map['created_at'] as num).toInt(),
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (map['updated_at'] as num).toInt(),
      ),
    );
  }
}
