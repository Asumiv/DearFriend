import 'dart:convert';

import 'package:cryptography/dart.dart';

import 'api_provider.dart';

/// Exact local route identity; never includes API credentials.
String providerRouteIdentity(ApiProviderConfig provider) {
  final bytes = const DartSha256().hashSync(utf8.encode(jsonEncode([
    provider.id, provider.protocol.wireValue,
    provider.normalizedBaseUrl, provider.normalizedModelId,
  ]))).bytes;
  return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

enum ApiRequestKind { completion, stream, modelList, connectionTest }

/// One request handed to the HTTP client. Counts and identifiers only:
/// never contains credentials, request or response bodies, or error text.
class ApiRequestUsage {
  const ApiRequestUsage({
    required this.providerId,
    required this.providerFingerprint,
    required this.modelId,
    required this.protocol,
    required this.kind,
    required this.startedAt,
    required this.succeeded,
    this.statusCode,
    this.inputTokens,
    this.outputTokens,
    this.estimatedInputTokens,
    this.estimatedOutputTokens,
  });

  final String providerId;
  final String providerFingerprint;
  final String modelId;
  final ApiProtocol protocol;
  final ApiRequestKind kind;
  final DateTime startedAt;
  final bool succeeded;
  final int? statusCode;
  final int? inputTokens;
  final int? outputTokens;
  final int? estimatedInputTokens;
  final int? estimatedOutputTokens;
}
