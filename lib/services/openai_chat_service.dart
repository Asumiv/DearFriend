import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/models/api_provider.dart';
import '../data/models/api_request_usage.dart';
import '../data/models/provider_capabilities.dart';
import 'token_estimator.dart';

class OpenAiApiException implements Exception {
  const OpenAiApiException(this.message, {this.statusCode, this.beforeResponse = false});

  final String message;
  final int? statusCode;
  final bool beforeResponse;

  @override
  String toString() =>
      statusCode != null ? '[$statusCode] $message' : message;
}

/// No bytes were sent. A caller may rebuild a stale snapshot once, but only
/// after rechecking that the originating conversation/route is still active.
class DispatchNotAuthorized extends OpenAiApiException {
  const DispatchNotAuthorized() : super('Request canceled before sending');
}

/// Keep provider payloads (including reasoning and user data) out of toasts.
enum MemoryReplyIssue implements Exception { truncated, empty, invalid, blocked }

class ApiEndpointPolicyException extends OpenAiApiException {
  const ApiEndpointPolicyException(this.security)
      : super('API endpoint is invalid, blocked, or requires confirmation.');

  final ApiEndpointSecurity security;
}

class ConnectionTestResult {
  const ConnectionTestResult({
    required this.success,
    required this.message,
    this.latencyMs,
  });

  final bool success;
  final String message;
  final int? latencyMs;
}

/// Pure chat client supporting OpenAI-compatible, Anthropic native Messages API,
/// and Google Gemini native GenerateContent API (no tool calling, no agentic
/// execution).
class OpenAiChatService {
  OpenAiChatService({
    http.Client? client,
    this.onRequestUsage,
    this.streamIdleTimeout = const Duration(seconds: 45),
    this.errorBodyTimeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  static const String anthropicVersion = '2023-06-01';
  static const int _maxNonSseBufferChars = 1024 * 1024;
  static const int _maxErrorBodyChars = 8192;
  static final RegExp _bearerHeaderPattern = RegExp(
    r'(Bearer\s+)[^\s",;\r\n]+',
    caseSensitive: false,
  );
  static final RegExp _queryKeyPattern = RegExp(
    r'([?&](?:key|api_key|access_token)=)[^&\s]+',
    caseSensitive: false,
  );

  final http.Client _client;
  void Function(ApiRequestUsage)? onRequestUsage;
  static final _connectionTest = Object();

  _UsageAttempt _usage(ApiProviderConfig provider, ApiRequestKind kind,
      [List<Map<String, dynamic>>? messages]) => _UsageAttempt(
    provider, Zone.current[_connectionTest] == true
        ? ApiRequestKind.connectionTest : kind,
    onRequestUsage,
    messages == null || onRequestUsage == null
        ? null : TokenEstimator.estimateMessages(messages),
  );

  /// Runs the same local endpoint/consent guard used immediately before HTTP.
  Future<void> validateEndpoint(ApiProviderConfig provider) =>
      _validateEndpoint(provider);

  final Duration streamIdleTimeout;
  final Duration errorBodyTimeout;

  Map<String, String> _headers(
    ApiProviderConfig provider, {
    bool stream = false,
  }) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': stream ? 'text/event-stream' : 'application/json',
    };
    final key = provider.apiKey.trim();
    switch (provider.protocol) {
      case ApiProtocol.openAi:
        if (key.isNotEmpty) {
          headers['Authorization'] = 'Bearer $key';
        }
      case ApiProtocol.anthropic:
        headers['anthropic-version'] = anthropicVersion;
        if (key.isNotEmpty) {
          headers['x-api-key'] = key;
        }
      case ApiProtocol.gemini:
        // Always pass Gemini keys via header instead of `?key=` query string
        // so credentials never leak into URL logs or exception messages.
        if (key.isNotEmpty) {
          headers['x-goog-api-key'] = key;
        }
    }
    return headers;
  }

  /// Streams assistant text chunks via Server-Sent Events (SSE) using the
  /// native wire protocol configured on [provider].
  Stream<String> streamChatCompletion({
    required ApiProviderConfig provider,
    required List<Map<String, dynamic>> messages,
    double? temperature,
    int? maxTokens,
    Future<void>? abortTrigger,
    Future<void> Function()? onAccepted,
    FutureOr<bool> Function()? mayDispatch,
  }) async* {
    await _validateEndpoint(provider);
    _validateModel(provider);

    final uri = Uri.parse(provider.streamChatUrl);
    final http.Request request = abortTrigger != null
        ? http.AbortableRequest('POST', uri, abortTrigger: abortTrigger)
        : http.Request('POST', uri);
    request.followRedirects = false;
    request.headers.addAll(_headers(provider, stream: true));
    request.body = jsonEncode(
      _buildRequestBody(
        provider: provider,
        messages: messages,
        temperature: temperature,
        maxTokens: maxTokens,
        stream: true,
      ),
    );

    if (mayDispatch != null && !await mayDispatch()) {
      throw const DispatchNotAuthorized();
    }
    final attempt = _usage(provider, ApiRequestKind.stream, messages);
    try {
      http.StreamedResponse response;
      try {
        attempt.attempted = true;
        response = await _client
            .send(request)
            .timeout(const Duration(seconds: 60));
      } on http.RequestAbortedException {
        return;
      } on TimeoutException {
        throw const OpenAiApiException('请求超时，请检查网络或 API 地址是否可达', beforeResponse: true);
      } catch (e) {
        throw OpenAiApiException(
          '网络请求失败：${_redactSecret(e.toString(), provider.apiKey)}',
          beforeResponse: e is SocketException,
        );
      }

      attempt.statusCode = response.statusCode;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        String body;
        try {
          body = await _readStreamLimitedUtf8(
            response.stream,
            maxChars: _maxErrorBodyChars,
            timeout: errorBodyTimeout,
          );
        } on http.RequestAbortedException {
          return;
        } on TimeoutException {
          body = '';
        } catch (e) {
          body = e.toString();
        }
        throw OpenAiApiException(
          _redactSecret(
            _extractErrorMessage(body, response.statusCode),
            provider.apiKey,
          ),
          statusCode: response.statusCode,
        );
      }

      await onAccepted?.call();

      final lineStream = response.stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .timeout(streamIdleTimeout);

      var yieldedAny = false;
      String? geminiBlockReason;
      final nonSseBuffer = StringBuffer();

      try {
        await for (final rawLine in lineStream) {
          final line = rawLine.trim();
          if (line.isEmpty || line.startsWith(':')) continue;

          if (line.startsWith('event:')) {
            // SSE event headers (used by Anthropic); data payloads already carry
            // the `type` discriminator, so skip event lines from nonSseBuffer.
            continue;
          }

          if (line.startsWith('data:')) {
            final payload = line.substring(5).trim();
            if (payload == '[DONE]') {
              break;
            }
            if (payload.isEmpty) continue;

            dynamic decoded;
            try {
              decoded = jsonDecode(payload);
            } catch (_) {
              // Ignore malformed keepalive or partial SSE lines safely.
              continue;
            }

            attempt.read(decoded);
            switch (provider.protocol) {
              case ApiProtocol.openAi:
                if (decoded is Map<String, dynamic> && decoded['error'] != null) {
                  throw OpenAiApiException(
                    _redactSecret(
                      _extractErrorMessage(payload, 500),
                      provider.apiKey,
                    ),
                  );
                }
                final chunk = _extractOpenAiStreamDelta(decoded);
                if (chunk != null && chunk.isNotEmpty) {
                  yieldedAny = true;
                  attempt.output(chunk);
                  yield chunk;
                }

              case ApiProtocol.anthropic:
                if (decoded is Map<String, dynamic>) {
                  final eventType = decoded['type'] as String?;
                  if (eventType == 'message_stop') {
                    attempt.succeeded = yieldedAny;
                    return;
                  }
                  if (eventType == 'error') {
                    throw OpenAiApiException(
                      _redactSecret(
                        _extractErrorMessage(payload, 500),
                        provider.apiKey,
                      ),
                    );
                  }
                  final chunk = _extractAnthropicStreamDelta(decoded);
                  if (chunk != null && chunk.isNotEmpty) {
                    yieldedAny = true;
                    attempt.output(chunk);
                    yield chunk;
                  }
                }

              case ApiProtocol.gemini:
                if (decoded is Map<String, dynamic> && decoded['error'] != null) {
                  throw OpenAiApiException(
                    _redactSecret(
                      _extractErrorMessage(payload, 500),
                      provider.apiKey,
                    ),
                  );
                }
                if (decoded is Map<String, dynamic>) {
                  geminiBlockReason ??= _extractGeminiBlockReason(decoded);
                }
                final chunk = _extractGeminiTextFromDecoded(decoded);
                if (chunk != null && chunk.isNotEmpty) {
                  yieldedAny = true;
                  attempt.output(chunk);
                  yield chunk;
                }
            }
          } else if (nonSseBuffer.length < _maxNonSseBufferChars) {
            nonSseBuffer.writeln(line);
          }
        }
      } on OpenAiApiException {
        rethrow;
      } on http.RequestAbortedException {
        return;
      } on TimeoutException {
        throw const OpenAiApiException('流式响应超时，连接可能已中断');
      } catch (e) {
        throw OpenAiApiException(
          '流式读取失败：${_redactSecret(e.toString(), provider.apiKey)}',
        );
      }

      // Fallback: some proxies ignore SSE and return plain JSON (or a Gemini
      // JSON array of response chunks).
      if (!yieldedAny && nonSseBuffer.isNotEmpty) {
        attempt.readJson(nonSseBuffer.toString());
        final fallback = _extractContentFromJson(
          provider.protocol,
          nonSseBuffer.toString(),
        );
        if (fallback != null && fallback.isNotEmpty) {
          attempt.output(fallback);
          yield fallback;
          attempt.succeeded = true;
          return;
        }
      }

      if (!yieldedAny &&
          provider.protocol == ApiProtocol.gemini &&
          geminiBlockReason != null) {
        throw OpenAiApiException('请求被安全策略拦截（$geminiBlockReason）');
      }
      attempt.succeeded = yieldedAny;
    } finally {
      attempt.finish();
    }
  }

  /// Non-streaming chat completion (used for memory extraction, context
  /// compression, proactive check-ins, and humanized pacing).
  Future<String> completeChat({
    required ApiProviderConfig provider,
    required List<Map<String, dynamic>> messages,
    double? temperature,
    int? maxTokens,
    Future<void>? abortTrigger,
    Future<void> Function()? onAccepted,
    FutureOr<bool> Function()? mayDispatch,
    bool memoryTask = false,
  }) async {
    Future<String> send(int? limit, bool disable) => _sendCompletion(
      provider: provider, messages: messages, temperature: temperature, maxTokens: limit,
      abortTrigger: abortTrigger, onAccepted: onAccepted, mayDispatch: mayDispatch,
      memoryTask: memoryTask, disableThinking: disable,
    );
    if (!memoryTask) return send(maxTokens, false);

    final model = provider.normalizedModelId.toLowerCase().split('/').last;
    final disableThinking = provider.protocol == ApiProtocol.openAi &&
        const {'deepseek-v4-flash', 'deepseek-flash', 'deepseek-v4-pro'}.contains(model);
    // A thinking model may exhaust the short extraction allowance before
    // emitting any answer. Retry at most once, on the same route and evidence.
    final window = ApiProviderConfig.normalizeContextTokenLimit(provider.contextTokenLimit);
    final ceiling = ApiProviderConfig.outputTokenBudget(window, provider.maxTokens);
    final first = (maxTokens ?? ceiling).clamp(1, ceiling);
    int retryLimit() {
      final larger = (first * 2).clamp(1, ceiling);
      final fits = window == 0 || TokenEstimator.estimateMessages(messages) + larger <= window;
      return fits ? larger : first;
    }
    try {
      return await send(first, disableThinking);
    } on MemoryReplyIssue catch (issue) {
      if (issue != MemoryReplyIssue.truncated) rethrow;
      final larger = retryLimit();
      if (larger <= first) rethrow;
      return send(larger, disableThinking);
    } on OpenAiApiException catch (error) {
      // Some compatible endpoints explicitly reject DeepSeek extensions.
      if (!disableThinking || (error.statusCode != 400 && error.statusCode != 422) ||
          !error.message.toLowerCase().contains('thinking')) {
        rethrow;
      }
      return send(retryLimit(), false);
    }
  }

  Future<String> _sendCompletion({
    required ApiProviderConfig provider,
    required List<Map<String, dynamic>> messages,
    required bool memoryTask,
    required bool disableThinking,
    double? temperature,
    int? maxTokens,
    Future<void>? abortTrigger,
    Future<void> Function()? onAccepted,
    FutureOr<bool> Function()? mayDispatch,
  }) async {
    await _validateEndpoint(provider);
    _validateModel(provider);

    final uri = Uri.parse(provider.chatCompletionsUrl);
    final body = _buildRequestBody(
      provider: provider,
      messages: messages,
      temperature: temperature,
      maxTokens: maxTokens,
      stream: false,
    );
    if (disableThinking) body['thinking'] = {'type': 'disabled'};
    final bodyJson = jsonEncode(body);
    if (mayDispatch != null && !await mayDispatch()) {
      throw const DispatchNotAuthorized();
    }
    final attempt = _usage(provider, ApiRequestKind.completion, messages);
    try {
      http.Response response;
      try {
        final request = abortTrigger == null
            ? http.Request('POST', uri)
            : http.AbortableRequest('POST', uri, abortTrigger: abortTrigger);
        request
          ..followRedirects = false
          ..headers.addAll(_headers(provider))
          ..body = bodyJson;
        attempt.attempted = true;
        final streamed = await _client
            .send(request)
            .timeout(const Duration(seconds: 75));
        attempt.statusCode = streamed.statusCode;
        if (streamed.statusCode >= 200 && streamed.statusCode < 300) {
          await onAccepted?.call();
        }
        response = await http.Response.fromStream(streamed)
            .timeout(const Duration(seconds: 75));
      } on http.RequestAbortedException {
        throw const OpenAiApiException('请求已取消');
      } on TimeoutException {
        throw OpenAiApiException('请求超时，请稍后再试',
            beforeResponse: attempt.statusCode == null);
      } catch (e) {
        throw OpenAiApiException(
          '网络请求失败：${_redactSecret(e.toString(), provider.apiKey)}',
          beforeResponse: attempt.statusCode == null && e is SocketException,
        );
      }

      final rawBody = utf8.decode(response.bodyBytes, allowMalformed: true);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw OpenAiApiException(
          _redactSecret(
            _extractErrorMessage(rawBody, response.statusCode),
            provider.apiKey,
          ),
          statusCode: response.statusCode,
        );
      }

      final String? content;
      if (memoryTask) {
        content = _readMemoryReply(provider.protocol, rawBody, attempt);
      } else {
        attempt.readJson(rawBody);
        content = _extractContentFromJson(provider.protocol, rawBody);
      }
      if (content == null) {
        if (provider.protocol == ApiProtocol.gemini) {
          final blockReason = _extractGeminiBlockReasonFromRaw(rawBody);
          if (blockReason != null) {
            throw OpenAiApiException('请求被安全策略拦截（$blockReason）');
          }
        }
        throw const OpenAiApiException('模型返回格式异常，未能读取到回复内容');
      }
      attempt.output(content);
      attempt.succeeded = true;
      return content;
    } finally {
      attempt.finish();
    }
  }


  /// Some proxies send SSE even for stream=false. Only accept final-answer
  /// fields, never reasoning_content, tool arguments or an error body.
  String _readMemoryReply(ApiProtocol protocol, String raw, _UsageAttempt attempt) {
    final output = StringBuffer();
    var sawReasoning = false;
    var truncated = false;
    var finished = false;
    void read(dynamic decoded) {
      attempt.read(decoded);
      if (decoded is Map && decoded['error'] != null) throw MemoryReplyIssue.invalid;
      switch (protocol) {
        case ApiProtocol.openAi:
          final choices = decoded is Map ? decoded['choices'] : null;
          if (choices is! List) throw MemoryReplyIssue.invalid;
          if (choices.isEmpty) return; // Usage-only SSE chunk.
          final choice = choices.first;
          if (choice is! Map) throw MemoryReplyIssue.invalid;
          final reason = choice['finish_reason'];
          if (reason == 'content_filter') throw MemoryReplyIssue.blocked;
          if (reason == 'length') truncated = true;
          if (reason == 'stop') finished = true;
          final message = choice['message'] ?? choice['delta'];
          if (message is Map) {
            if (message['refusal'] != null) throw MemoryReplyIssue.blocked;
            if (message['reasoning_content'] case String text when text.isNotEmpty) {
              sawReasoning = true;
            }
          }
          final text = _extractOpenAiStreamDelta(decoded) ?? choice['text'];
          if (text is String) output.write(text);
        case ApiProtocol.anthropic:
          if (decoded is Map && decoded['stop_reason'] == 'max_tokens') truncated = true;
          output.write(_extractAnthropicTextFromDecoded(decoded) ?? '');
        case ApiProtocol.gemini:
          for (final item in decoded is List ? decoded : [decoded]) {
            if (item is! Map<String, dynamic>) throw MemoryReplyIssue.invalid;
            if (_extractGeminiBlockReason(item) != null) throw MemoryReplyIssue.blocked;
            final candidates = item['candidates'];
            if (candidates is List && candidates.isNotEmpty) {
              final candidate = candidates.first;
              if (candidate is! Map) throw MemoryReplyIssue.invalid;
              final reason = candidate['finishReason'];
              if (reason == 'MAX_TOKENS') truncated = true;
              if (reason == 'SAFETY') throw MemoryReplyIssue.blocked;
            }
          }
          output.write(_extractGeminiTextFromDecoded(decoded) ?? '');
      }
    }

    try {
      final body = raw.trim();
      if (body.isEmpty) throw MemoryReplyIssue.empty;
      if (protocol == ApiProtocol.openAi &&
          (body.startsWith('data:') || body.startsWith(':') || body.startsWith('event:'))) {
        for (final line in const LineSplitter().convert(body)) {
          if (!line.startsWith('data:')) continue;
          final payload = line.substring(5).trim();
          if (payload == '[DONE]') {
            finished = true;
            break;
          }
          if (payload.isNotEmpty) read(jsonDecode(payload));
        }
        if (!finished && !truncated) throw MemoryReplyIssue.invalid;
      } else {
        read(jsonDecode(body));
      }
    } on FormatException {
      throw MemoryReplyIssue.invalid;
    } on TypeError {
      throw MemoryReplyIssue.invalid;
    }
    final text = output.toString().trim();
    if (truncated || (text.isEmpty && sawReasoning)) throw MemoryReplyIssue.truncated;
    if (text.isEmpty) throw MemoryReplyIssue.empty;
    return text;
  }

  /// Fetches available model IDs from the protocol's models listing endpoint.
  Future<List<String>> fetchModels(ApiProviderConfig provider) async =>
      (await fetchModelCapabilities(provider)).map((model) => model.id).toList();

  /// Only what this endpoint actually declares, plus separately labeled hints.
  Future<List<ProviderModelCapabilities>> fetchModelCapabilities(
    ApiProviderConfig provider,
  ) async {
    await _validateEndpoint(provider);

    final uri = Uri.parse(provider.modelsUrl);
    final attempt = _usage(provider, ApiRequestKind.modelList);
    try {
      String rawBody;
      try {
        final request = http.Request('GET', uri)
          ..followRedirects = false
          ..headers.addAll(_headers(provider));
        attempt.attempted = true;
        final response = await _client.send(request).timeout(const Duration(seconds: 20));
        attempt.statusCode = response.statusCode;
        rawBody = await _readStreamLimitedUtf8(
          response.stream,
          maxChars: response.statusCode >= 200 && response.statusCode < 300
              ? 2 * 1024 * 1024 : _maxErrorBodyChars,
          timeout: const Duration(seconds: 20),
          rejectTruncation: response.statusCode >= 200 && response.statusCode < 300,
        );
      } on TimeoutException {
        throw const OpenAiApiException('拉取模型列表超时');
      } on OpenAiApiException {
        rethrow;
      } catch (e) {
        throw OpenAiApiException(
          '拉取模型列表失败：${_redactSecret(e.toString(), provider.apiKey)}',
        );
      }
      final status = attempt.statusCode!;
      if (status < 200 || status >= 300) {
        throw OpenAiApiException(
          _redactSecret(_extractErrorMessage(rawBody, status), provider.apiKey),
          statusCode: status,
        );
      }
      dynamic decoded;
      try {
        decoded = jsonDecode(rawBody);
      } on FormatException {
        throw const OpenAiApiException('模型列表接口返回格式异常（非有效 JSON）');
      }

      final list = <String, ProviderModelCapabilities>{};
      final gemini = provider.protocol == ApiProtocol.gemini &&
          decoded is Map && decoded['models'] is List;
      final rows = decoded is Map ? decoded[gemini ? 'models' : 'data'] : null;
      if (rows is List) {
        for (final row in rows.take(4096).whereType<Map<String, dynamic>>()) {
          final methods = row['supportedGenerationMethods'];
          if (gemini && methods is List && !methods.contains('generateContent')) continue;
          final rawId = gemini ? row['name'] ?? row['id'] : row['id'];
          if (rawId is! String || rawId.length > 512) continue;
          var id = rawId.trim();
          if (gemini && id.startsWith('models/')) id = id.substring(7);
          if (id.isEmpty) continue;
          list.putIfAbsent(id, () => ProviderModelCapabilities.fromMetadata(
            id, provider.protocol, row,
          ));
        }
      }
      attempt.succeeded = true;
      return list.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    } finally {
      attempt.finish();
    }
  }

  /// Quick connectivity test against the configured model.
  Future<ConnectionTestResult> testConnection(ApiProviderConfig provider) async {
    final sw = Stopwatch()..start();
    try {
      final reply = await runZoned(() => completeChat(
        provider: provider,
        messages: const [
          {'role': 'user', 'content': 'Hi, reply with OK.'},
        ],
        temperature: 0.1,
        maxTokens: 64,
      ), zoneValues: {_connectionTest: true});
      sw.stop();
      final preview = reply.trim();
      return ConnectionTestResult(
        success: true,
        latencyMs: sw.elapsedMilliseconds,
        message:
            '连接成功（${sw.elapsedMilliseconds}ms）${preview.isNotEmpty ? ' · 返回: $preview' : ''}',
      );
    } on OpenAiApiException catch (e) {
      sw.stop();
      return ConnectionTestResult(success: false, message: e.toString());
    } catch (e) {
      sw.stop();
      return ConnectionTestResult(
        success: false,
        message: '连接失败：${_redactSecret(e.toString(), provider.apiKey)}',
      );
    }
  }

  static String _consentKey(String id) => 'api.lanHttpConsent.$id';

  /// Local-only consent, scoped to this provider and its exact normalized URL.
  /// It is never read from imported provider configurations.
  Future<bool> hasLanHttpConsent(ApiProviderConfig provider) async {
    if (provider.endpointSecurity != ApiEndpointSecurity.lanHttp) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_consentKey(provider.id)) == provider.normalizedBaseUrl;
  }

  Future<bool> confirmLanHttp(ApiProviderConfig provider) async {
    if (provider.endpointSecurity != ApiEndpointSecurity.lanHttp) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.setString(_consentKey(provider.id), provider.normalizedBaseUrl);
  }

  Future<void> clearLanHttpConsent(String providerId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_consentKey(providerId));
  }

  Future<void> _validateEndpoint(ApiProviderConfig provider) async {
    final security = provider.endpointSecurity;
    switch (security) {
      case ApiEndpointSecurity.https:
      case ApiEndpointSecurity.loopbackHttp:
        return;
      case ApiEndpointSecurity.lanHttp:
        if (await hasLanHttpConsent(provider)) return;
      case ApiEndpointSecurity.blockedHttp:
      case ApiEndpointSecurity.invalid:
        break;
    }
    throw ApiEndpointPolicyException(security);
  }

  void _validateModel(ApiProviderConfig provider) {
    if (provider.normalizedModelId.isEmpty) {
      throw const OpenAiApiException('请填写或选择一个模型名称');
    }
  }

  Map<String, dynamic> _buildRequestBody({
    required ApiProviderConfig provider,
    required List<Map<String, dynamic>> messages,
    double? temperature,
    int? maxTokens,
    required bool stream,
  }) {
    final effectiveTemp = temperature ?? provider.temperature;
    final effectiveMaxTokens = maxTokens?.clamp(1, 1 << 20) ??
        ApiProviderConfig.outputTokenBudget(
          ApiProviderConfig.normalizeContextTokenLimit(provider.contextTokenLimit),
          provider.maxTokens,
        );

    switch (provider.protocol) {
      case ApiProtocol.openAi:
        return <String, dynamic>{
          'model': provider.model.trim(),
          'messages': messages,
          'temperature': effectiveTemp,
          'max_tokens': effectiveMaxTokens,
          'stream': stream,
          // OpenAI documents this option. Compatible proxies do not always
          // accept it, so use their reported usage when present without asking.
          if (stream && provider.normalizedBaseUrl == ApiProtocol.openAi.defaultBaseUrl)
            'stream_options': {'include_usage': true},
        };

      case ApiProtocol.anthropic:
        return _buildAnthropicRequestBody(
          model: provider.model.trim(),
          messages: messages,
          temperature: effectiveTemp.clamp(0.0, 1.0),
          maxTokens: effectiveMaxTokens,
          stream: stream,
        );

      case ApiProtocol.gemini:
        return _buildGeminiRequestBody(
          messages: messages,
          temperature: effectiveTemp.clamp(0.0, 2.0),
          maxTokens: effectiveMaxTokens,
        );
    }
  }

  Map<String, dynamic> _buildAnthropicRequestBody({
    required String model,
    required List<Map<String, dynamic>> messages,
    required double temperature,
    required int maxTokens,
    required bool stream,
  }) {
    final systemParts = <String>[];
    final turns = <({String role, List<Map<String, dynamic>> blocks})>[];

    for (final msg in messages) {
      final rawRole = (msg['role'] ?? '').toString().trim().toLowerCase();
      final content = msg['content'];

      if (rawRole == 'system') {
        final sysText = _extractPlainText(content);
        if (sysText.isNotEmpty) {
          systemParts.add(sysText);
        }
        continue;
      }

      final role = rawRole == 'assistant' ? 'assistant' : 'user';
      final blocks = _toAnthropicBlocks(content);
      if (blocks.isEmpty) continue;

      if (turns.isNotEmpty && turns.last.role == role) {
        turns.last.blocks.addAll(blocks);
      } else {
        turns.add((role: role, blocks: blocks));
      }
    }

    // Anthropic requires the first turn to use role "user". Personas often
    // start history with an assistant greeting bubble, so anchor it cleanly.
    if (turns.isEmpty) {
      turns.add((
        role: 'user',
        blocks: [
          {'type': 'text', 'text': 'Hello'},
        ],
      ));
    } else if (turns.first.role != 'user') {
      turns.insert(0, (
        role: 'user',
        blocks: [
          {'type': 'text', 'text': '（对话开始）'},
        ],
      ));
    }

    final wireMessages = <Map<String, dynamic>>[
      for (final turn in turns)
        {
          'role': turn.role,
          'content': turn.blocks.every((b) => b['type'] == 'text')
              ? turn.blocks
                  .map((b) => (b['text'] ?? '').toString())
                  .where((t) => t.isNotEmpty)
                  .join('\n\n')
              : turn.blocks,
        },
    ];

    final body = <String, dynamic>{
      'model': model,
      'max_tokens': maxTokens,
      'temperature': temperature,
      'messages': wireMessages,
      'stream': stream,
    };
    final systemPrompt = systemParts.join('\n\n').trim();
    if (systemPrompt.isNotEmpty) {
      body['system'] = systemPrompt;
    }
    return body;
  }

  static ({String mimeType, String data})? _parseBase64DataUrl(String url) {
    if (url.length < 15) return null;
    if (!url.substring(0, 5).toLowerCase().startsWith('data:')) return null;
    final markerIdx = url.toLowerCase().indexOf(';base64,', 5);
    if (markerIdx <= 5) return null;
    final mimeType = url.substring(5, markerIdx).trim();
    final data = url.substring(markerIdx + 8).trim();
    if (mimeType.isEmpty || data.isEmpty) return null;
    return (mimeType: mimeType, data: data);
  }

  List<Map<String, dynamic>> _toAnthropicBlocks(dynamic content) {
    if (content is String) {
      final text = content.trim();
      if (text.isEmpty) return const [];
      return [
        {'type': 'text', 'text': text},
      ];
    }
    if (content is List) {
      final blocks = <Map<String, dynamic>>[];
      for (final item in content) {
        if (item is! Map) continue;
        final type = item['type']?.toString();
        if (type == 'text') {
          final text = (item['text'] ?? '').toString();
          if (text.isNotEmpty) {
            blocks.add({'type': 'text', 'text': text});
          }
        } else if (type == 'image_url') {
          final url = _extractImageUrl(item);
          if (url == null || url.isEmpty) continue;
          final parsedData = _parseBase64DataUrl(url);
          if (parsedData != null) {
            blocks.add({
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': parsedData.mimeType,
                'data': parsedData.data,
              },
            });
          } else if (url.startsWith('http://') || url.startsWith('https://')) {
            blocks.add({
              'type': 'image',
              'source': {'type': 'url', 'url': url},
            });
          }
        }
      }
      return blocks;
    }
    return const [];
  }

  Map<String, dynamic> _buildGeminiRequestBody({
    required List<Map<String, dynamic>> messages,
    required double temperature,
    required int maxTokens,
  }) {
    final systemParts = <String>[];
    final contents = <({String role, List<Map<String, dynamic>> parts})>[];

    for (final msg in messages) {
      final rawRole = (msg['role'] ?? '').toString().trim().toLowerCase();
      final content = msg['content'];

      if (rawRole == 'system') {
        final sysText = _extractPlainText(content);
        if (sysText.isNotEmpty) {
          systemParts.add(sysText);
        }
        continue;
      }

      final role = rawRole == 'assistant' ? 'model' : 'user';
      final parts = _toGeminiParts(content);
      if (parts.isEmpty) continue;

      if (contents.isNotEmpty && contents.last.role == role) {
        contents.last.parts.addAll(parts);
      } else {
        contents.add((role: role, parts: parts));
      }
    }

    if (contents.isEmpty) {
      contents.add((
        role: 'user',
        parts: [
          {'text': 'Hello'},
        ],
      ));
    } else if (contents.first.role != 'user') {
      contents.insert(0, (
        role: 'user',
        parts: [
          {'text': '（对话开始）'},
        ],
      ));
    }

    final body = <String, dynamic>{
      'contents': [
        for (final turn in contents)
          {
            'role': turn.role,
            'parts': turn.parts,
          },
      ],
      'generationConfig': <String, dynamic>{
        'temperature': temperature,
        'maxOutputTokens': maxTokens,
      },
    };
    final systemPrompt = systemParts.join('\n\n').trim();
    if (systemPrompt.isNotEmpty) {
      body['systemInstruction'] = <String, dynamic>{
        'parts': [
          {'text': systemPrompt},
        ],
      };
    }
    return body;
  }

  List<Map<String, dynamic>> _toGeminiParts(dynamic content) {
    if (content is String) {
      final text = content.trim();
      if (text.isEmpty) return const [];
      return [
        {'text': text},
      ];
    }
    if (content is List) {
      final parts = <Map<String, dynamic>>[];
      for (final item in content) {
        if (item is! Map) continue;
        final type = item['type']?.toString();
        if (type == 'text') {
          final text = (item['text'] ?? '').toString();
          if (text.isNotEmpty) {
            parts.add({'text': text});
          }
        } else if (type == 'image_url') {
          final url = _extractImageUrl(item);
          if (url == null || url.isEmpty) continue;
          final parsedData = _parseBase64DataUrl(url);
          if (parsedData != null) {
            parts.add({
              'inlineData': {
                'mimeType': parsedData.mimeType,
                'data': parsedData.data,
              },
            });
          } else if (url.startsWith('http://') || url.startsWith('https://')) {
            parts.add({
              'fileData': {'fileUri': url},
            });
          }
        }
      }
      return parts;
    }
    return const [];
  }

  String _extractPlainText(dynamic content) {
    if (content is String) return content.trim();
    if (content is List) {
      final buf = <String>[];
      for (final item in content) {
        if (item is Map && item['type'] == 'text') {
          final t = (item['text'] ?? '').toString().trim();
          if (t.isNotEmpty) buf.add(t);
        }
      }
      return buf.join('\n');
    }
    return '';
  }

  String? _extractImageUrl(Map item) {
    final imageUrl = item['image_url'];
    if (imageUrl is Map) {
      return imageUrl['url']?.toString().trim();
    }
    if (imageUrl is String) {
      return imageUrl.trim();
    }
    return null;
  }

  String? _extractOpenAiStreamDelta(dynamic decoded) {
    if (decoded is! Map<String, dynamic>) return null;
    final choices = decoded['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) return null;
    final first = choices.first;
    if (first is! Map<String, dynamic>) return null;
    final delta = first['delta'] as Map<String, dynamic>?;
    final deltaContent = _extractOpenAiContentValue(delta?['content']);
    if (deltaContent != null && deltaContent.isNotEmpty) {
      return deltaContent;
    }
    // Fallback if a proxy returns full message even with stream=true.
    final msg = first['message'] as Map<String, dynamic>?;
    return _extractOpenAiContentValue(msg?['content']);
  }

  String? _extractAnthropicStreamDelta(Map<String, dynamic> decoded) {
    final type = decoded['type'] as String?;
    if (type == 'content_block_delta') {
      final delta = decoded['delta'];
      if (delta is Map<String, dynamic> && delta['type'] == 'text_delta') {
        final text = delta['text'];
        if (text is String && text.isNotEmpty) return text;
      }
      return null;
    }
    // Fallback if a proxy emits a full Anthropic message object inside SSE.
    if (type == 'message') {
      return _extractAnthropicTextFromDecoded(decoded);
    }
    return null;
  }

  String? _extractContentFromJson(ApiProtocol protocol, String raw) {
    try {
      final decoded = jsonDecode(raw);
      return switch (protocol) {
        ApiProtocol.openAi => _extractOpenAiTextFromDecoded(decoded),
        ApiProtocol.anthropic => _extractAnthropicTextFromDecoded(decoded),
        ApiProtocol.gemini => _extractGeminiTextFromDecoded(decoded),
      };
    } catch (_) {
      return null;
    }
  }

  String? _extractOpenAiTextFromDecoded(dynamic decoded) {
    if (decoded is! Map<String, dynamic>) return null;
    final choices = decoded['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) return null;
    final first = choices.first;
    if (first is! Map<String, dynamic>) return null;
    final message = first['message'] as Map<String, dynamic>?;
    return _extractOpenAiContentValue(message?['content']);
  }

  String? _extractOpenAiContentValue(dynamic content) {
    if (content is String) return content;
    if (content is List) {
      final buf = StringBuffer();
      var foundText = false;
      for (final part in content) {
        if (part is Map && part['type'] == 'text' && part['text'] is String) {
          buf.write(part['text'] as String);
          foundText = true;
        }
      }
      if (foundText) return buf.toString();
    }
    return null;
  }

  String? _extractAnthropicTextFromDecoded(dynamic decoded) {
    if (decoded is! Map<String, dynamic>) return null;
    final content = decoded['content'];
    if (content is String) return content;
    if (content is List) {
      final buf = StringBuffer();
      var foundText = false;
      for (final block in content) {
        if (block is Map &&
            block['type'] == 'text' &&
            block['text'] is String) {
          buf.write(block['text'] as String);
          foundText = true;
        }
      }
      if (foundText) return buf.toString();
    }
    return null;
  }

  String? _extractGeminiTextFromDecoded(dynamic decoded) {
    if (decoded is List) {
      final buf = StringBuffer();
      var found = false;
      for (final item in decoded) {
        final piece = _extractGeminiTextFromDecoded(item);
        if (piece != null) {
          buf.write(piece);
          found = true;
        }
      }
      return found ? buf.toString() : null;
    }
    if (decoded is! Map<String, dynamic>) return null;
    final candidates = decoded['candidates'] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) return null;
    final first = candidates.first;
    if (first is! Map<String, dynamic>) return null;
    final content = first['content'] as Map<String, dynamic>?;
    final parts = content?['parts'] as List<dynamic>?;
    if (parts == null || parts.isEmpty) return null;

    final buf = StringBuffer();
    var foundText = false;
    for (final part in parts) {
      if (part is! Map) continue;
      // Skip Gemini thinking parts (`"thought": true`) so internal reasoning
      // never leaks into user-visible chat replies.
      if (part['thought'] == true) continue;
      final text = part['text'];
      if (text is String) {
        buf.write(text);
        foundText = true;
      }
    }
    return foundText ? buf.toString() : null;
  }

  String? _extractGeminiBlockReason(Map<String, dynamic> decoded) {
    final feedback = decoded['promptFeedback'];
    if (feedback is Map<String, dynamic>) {
      final reason = feedback['blockReason']?.toString().trim();
      if (reason != null && reason.isNotEmpty) return reason;
    }
    return null;
  }

  String? _extractGeminiBlockReasonFromRaw(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return _extractGeminiBlockReason(decoded);
      }
    } catch (_) {}
    return null;
  }

  String _extractErrorMessage(String body, int statusCode) {
    try {
      var decoded = jsonDecode(body);
      // Gemini streaming errors sometimes arrive wrapped in a JSON array.
      if (decoded is List && decoded.isNotEmpty) {
        decoded = decoded.first;
      }
      if (decoded is Map<String, dynamic>) {
        final err = decoded['error'];
        if (err is Map<String, dynamic> && err['message'] != null) {
          return err['message'].toString();
        }
        if (err is String && err.isNotEmpty) return err;
        if (decoded['message'] != null) return decoded['message'].toString();
      }
    } catch (_) {
      // Fall through to status code summary.
    }
    if (statusCode == 401) return 'API Key 无效或未授权，请检查配置';
    if (statusCode == 403) return '权限不足或 API Key 被拒绝（403），请检查配置';
    if (statusCode == 404) return '接口地址或模型不存在，请检查 Base URL 与模型名';
    if (statusCode == 429) return '请求频率过高或额度不足（429）';
    return body.trim().isNotEmpty ? body.trim() : '服务器返回错误 ($statusCode)';
  }

  Future<String> _readStreamLimitedUtf8(
    Stream<List<int>> stream, {
    required int maxChars,
    required Duration timeout,
    bool rejectTruncation = false,
  }) async {
    final buffer = StringBuffer();
    final completer = Completer<String>();
    late StreamSubscription<String> sub;
    sub = stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(
          (chunk) {
            if (buffer.length >= maxChars) return;
            final remaining = maxChars - buffer.length;
            if (chunk.length <= remaining) {
              buffer.write(chunk);
            } else {
              buffer.write(chunk.substring(0, remaining));
            }
            if (buffer.length >= maxChars && !completer.isCompleted) {
              if (rejectTruncation) {
                completer.completeError(
                  const OpenAiApiException('模型列表超出安全大小限制'),
                );
              } else {
                completer.complete(buffer.toString());
              }
              unawaited(sub.cancel());
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!completer.isCompleted) {
              completer.completeError(error, stackTrace);
            }
          },
          onDone: () {
            if (!completer.isCompleted) {
              completer.complete(buffer.toString());
            }
          },
          cancelOnError: true,
        );
    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      unawaited(sub.cancel());
      rethrow;
    }
  }

  String _redactSecret(String text, String secret) {
    var result = text;
    final trimmed = secret.trim();
    if (trimmed.isNotEmpty) {
      result = result.replaceAll(trimmed, '***');
    }
    result = result.replaceAllMapped(
      _bearerHeaderPattern,
      (m) => '${m.group(1)}***',
    );
    result = result.replaceAllMapped(
      _queryKeyPattern,
      (m) => '${m.group(1)}***',
    );
    return result;
  }

  void dispose() {
    _client.close();
  }
}

class _UsageAttempt {
  _UsageAttempt(this.provider, this.kind, this.callback, this.estimatedInput);

  final ApiProviderConfig provider;
  final ApiRequestKind kind;
  final void Function(ApiRequestUsage)? callback;
  final int? estimatedInput;
  final startedAt = DateTime.now();
  int? statusCode;
  bool attempted = false;
  bool succeeded = false;
  int? _input;
  int? _output;
  int? _cacheCreation;
  int? _cacheRead;
  int? _thoughts;
  double _outputUnits = 0;
  bool _hasOutput = false;

  static int? _count(dynamic value) =>
      value is int && value >= 0 && value <= 100000000 ? value : null;

  static int? _cumulative(int? last, dynamic rawValue) {
    final value = _count(rawValue);
    return value == null || (last != null && last > value) ? last : value;
  }

  void readJson(String raw) {
    if (callback == null) return;
    try {
      read(jsonDecode(raw));
    } on FormatException {
      // Invalid JSON is handled by the existing response parser.
    }
  }

  void read(dynamic value) {
    if (callback == null) return;
    if (value is List && provider.protocol == ApiProtocol.gemini) {
      for (final entry in value) {
        if (entry is Map) read(entry);
      }
      return;
    }
    if (value is! Map) return;
    switch (provider.protocol) {
      case ApiProtocol.openAi:
        final usage = value['usage'];
        if (usage is! Map) return;
        _input = _cumulative(_input, usage['prompt_tokens']);
        _output = _cumulative(_output, usage['completion_tokens']);
      case ApiProtocol.anthropic:
        final message = value['message'];
        final usage = value['usage'] ?? (message is Map ? message['usage'] : null);
        if (usage is! Map) return;
        _input = _cumulative(_input, usage['input_tokens']);
        _cacheCreation = _cumulative(_cacheCreation, usage['cache_creation_input_tokens']);
        _cacheRead = _cumulative(_cacheRead, usage['cache_read_input_tokens']);
        _output = _cumulative(_output, usage['output_tokens']);
      case ApiProtocol.gemini:
        final usage = value['usageMetadata'];
        if (usage is! Map) return;
        _input = _cumulative(_input, usage['promptTokenCount']);
        _output = _cumulative(_output, usage['candidatesTokenCount']);
        _thoughts = _cumulative(_thoughts, usage['thoughtsTokenCount']);
    }
  }

  void output(String text) {
    if (callback == null) return;
    _hasOutput = true;
    _outputUnits += TokenEstimator.estimateTextUnits(text);
  }

  void finish() {
    if (!attempted || callback == null) return;
    try {
      callback!(ApiRequestUsage(
        providerId: provider.id,
        providerFingerprint: providerRouteIdentity(provider),
        modelId: provider.normalizedModelId,
        protocol: provider.protocol,
        kind: kind,
        startedAt: startedAt,
        succeeded: succeeded,
        statusCode: statusCode,
        inputTokens: _input == null ? null :
            _input! + (_cacheCreation ?? 0) + (_cacheRead ?? 0),
        outputTokens: _output == null ? null : _output! + (_thoughts ?? 0),
        estimatedInputTokens: estimatedInput,
        estimatedOutputTokens: _hasOutput ? _outputUnits.ceil() : null,
      ));
    } catch (_) {
      // Accounting must not fail or alter the API response.
    }
  }
}
