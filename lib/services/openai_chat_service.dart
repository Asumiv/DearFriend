import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../data/models/api_provider.dart';

class OpenAiApiException implements Exception {
  const OpenAiApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() =>
      statusCode != null ? '[$statusCode] $message' : message;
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

/// Pure chat-completions client strictly using OpenAI-compatible chat messages
/// (no tool calling, no agentic execution).
class OpenAiChatService {
  OpenAiChatService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  Map<String, String> _headers(ApiProviderConfig provider) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (provider.apiKey.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${provider.apiKey.trim()}';
    }
    return headers;
  }

  /// Streams assistant text chunks via Server-Sent Events (SSE).
  Stream<String> streamChatCompletion({
    required ApiProviderConfig provider,
    required List<Map<String, dynamic>> messages,
    double? temperature,
    int? maxTokens,
  }) async* {
    _validateProvider(provider);

    final uri = Uri.parse(provider.chatCompletionsUrl);
    final request = http.Request('POST', uri);
    request.headers.addAll(_headers(provider));
    request.headers['Accept'] = 'text/event-stream';
    request.body = jsonEncode({
      'model': provider.model.trim(),
      'messages': messages,
      'temperature': temperature ?? provider.temperature,
      'max_tokens': maxTokens ?? provider.maxTokens,
      'stream': true,
    });

    http.StreamedResponse response;
    try {
      response = await _client
          .send(request)
          .timeout(const Duration(seconds: 60));
    } on TimeoutException {
      throw const OpenAiApiException('请求超时，请检查网络或 API 地址是否可达');
    } catch (e) {
      throw OpenAiApiException('网络请求失败：$e');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = await response.stream.bytesToString();
      throw OpenAiApiException(
        _extractErrorMessage(body, response.statusCode),
        statusCode: response.statusCode,
      );
    }

    final lineStream = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter());

    var yieldedAny = false;
    final nonSseBuffer = StringBuffer();

    await for (final rawLine in lineStream) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith(':')) continue;

      if (line.startsWith('data:')) {
        final payload = line.substring(5).trim();
        if (payload == '[DONE]') {
          break;
        }
        try {
          final json = jsonDecode(payload);
          if (json is Map<String, dynamic>) {
            final choices = json['choices'] as List<dynamic>?;
            if (choices != null && choices.isNotEmpty) {
              final first = choices.first as Map<String, dynamic>;
              final delta = first['delta'] as Map<String, dynamic>?;
              final deltaContent = delta?['content'] as String?;
              if (deltaContent != null && deltaContent.isNotEmpty) {
                yieldedAny = true;
                yield deltaContent;
              } else {
                // Fallback if a proxy returns full message even with stream=true.
                final msg = first['message'] as Map<String, dynamic>?;
                final msgContent = msg?['content'] as String?;
                if (msgContent != null && msgContent.isNotEmpty) {
                  yieldedAny = true;
                  yield msgContent;
                }
              }
            }
          }
        } catch (_) {
          // Ignore malformed keepalive or partial SSE lines safely.
        }
      } else {
        nonSseBuffer.writeln(line);
      }
    }

    // Fallback: some proxies ignore `stream: true` and return plain JSON.
    if (!yieldedAny && nonSseBuffer.isNotEmpty) {
      final fallback = _extractContentFromJson(nonSseBuffer.toString());
      if (fallback != null && fallback.isNotEmpty) {
        yield fallback;
      }
    }
  }

  /// Non-streaming chat completion (used for memory extraction & humanized pacing).
  Future<String> completeChat({
    required ApiProviderConfig provider,
    required List<Map<String, dynamic>> messages,
    double? temperature,
    int? maxTokens,
  }) async {
    _validateProvider(provider);

    final uri = Uri.parse(provider.chatCompletionsUrl);
    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: _headers(provider),
            body: jsonEncode({
              'model': provider.model.trim(),
              'messages': messages,
              'temperature': temperature ?? provider.temperature,
              'max_tokens': maxTokens ?? provider.maxTokens,
              'stream': false,
            }),
          )
          .timeout(const Duration(seconds: 75));
    } on TimeoutException {
      throw const OpenAiApiException('请求超时，请稍后再试');
    } catch (e) {
      throw OpenAiApiException('网络请求失败：$e');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw OpenAiApiException(
        _extractErrorMessage(response.body, response.statusCode),
        statusCode: response.statusCode,
      );
    }

    final content = _extractContentFromJson(utf8.decode(response.bodyBytes));
    if (content == null) {
      throw const OpenAiApiException('模型返回格式异常，未能读取到回复内容');
    }
    return content;
  }

  /// Fetches available model IDs from `GET /v1/models`.
  Future<List<String>> fetchModels(ApiProviderConfig provider) async {
    if (provider.normalizedBaseUrl.isEmpty) {
      throw const OpenAiApiException('请先填写有效的 API Base URL');
    }

    final uri = Uri.parse(provider.modelsUrl);
    http.Response response;
    try {
      response = await _client
          .get(uri, headers: _headers(provider))
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const OpenAiApiException('拉取模型列表超时');
    } catch (e) {
      throw OpenAiApiException('拉取模型列表失败：$e');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw OpenAiApiException(
        _extractErrorMessage(response.body, response.statusCode),
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic> && decoded['data'] is List) {
      final list = (decoded['data'] as List)
          .whereType<Map<String, dynamic>>()
          .map((e) => e['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList()
        ..sort();
      return list;
    }
    return const [];
  }

  /// Quick connectivity test against the configured model.
  Future<ConnectionTestResult> testConnection(ApiProviderConfig provider) async {
    final sw = Stopwatch()..start();
    try {
      final reply = await completeChat(
        provider: provider,
        messages: const [
          {'role': 'user', 'content': 'Hi, reply with OK.'},
        ],
        temperature: 0.1,
        maxTokens: 16,
      );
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
      return ConnectionTestResult(success: false, message: '连接失败：$e');
    }
  }

  void _validateProvider(ApiProviderConfig provider) {
    if (provider.normalizedBaseUrl.isEmpty) {
      throw const OpenAiApiException('API Base URL 不能为空');
    }
    if (provider.model.trim().isEmpty) {
      throw const OpenAiApiException('请填写或选择一个模型名称');
    }
  }

  String? _extractContentFromJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final choices = decoded['choices'] as List<dynamic>?;
        if (choices != null && choices.isNotEmpty) {
          final first = choices.first as Map<String, dynamic>;
          final message = first['message'] as Map<String, dynamic>?;
          final content = message?['content'];
          if (content is String) return content;
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  String _extractErrorMessage(String body, int statusCode) {
    try {
      final decoded = jsonDecode(body);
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
    if (statusCode == 404) return '接口地址或模型不存在，请检查 Base URL 与模型名';
    if (statusCode == 429) return '请求频率过高或额度不足（429）';
    return body.trim().isNotEmpty ? body.trim() : '服务器返回错误 ($statusCode)';
  }

  void dispose() {
    _client.close();
  }
}
