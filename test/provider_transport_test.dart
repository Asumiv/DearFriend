
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dear_friend/data/models/api_provider.dart';
import 'package:dear_friend/data/models/api_request_usage.dart';
import 'package:dear_friend/data/models/provider_capabilities.dart';
import 'package:dear_friend/services/openai_chat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const messages = [
  {'role': 'user', 'content': 'private example'},
];

ApiProviderConfig provider(ApiProtocol protocol, {String? url}) =>
    ApiProviderConfig(id: 'provider', name: 'Provider', model: 'test',
        baseUrl: url ?? protocol.defaultBaseUrl, apiKey: 'fake-secret',
        protocol: protocol);

http.Response sse(List<Object> chunks) {
  final body = chunks.map((chunk) =>
      'data: ${chunk is String ? chunk : jsonEncode(chunk)}\n\n').join();
  return http.Response(body, 200, headers: {
    'content-type': 'text/event-stream; charset=utf-8',
  });
}

void main() {
  test('native model metadata, inference, and unknown are distinct', () async {
    final usage = <ApiRequestUsage>[];
    final client = MockClient((r) async {
      if (r.url.host == 'generativelanguage.googleapis.com') {
        return http.Response(jsonEncode({'models': [
          {'name': 'models/gemini-test', 'thinking': true, 'inputTokenLimit': 100000},
          {'name': 'models/embed', 'supportedGenerationMethods': ['embedContent']},
        ]}), 200);
      }
      if (r.url.host == 'api.anthropic.com') {
        return http.Response(jsonEncode({'data': [
          {'id': 'claude-test', 'max_input_tokens': 200000, 'capabilities': {
            'image_input': {'supported': true},
            'thinking': {'supported': false},
          }},
        ]}), 200);
      }
      return http.Response(jsonEncode({'data': [
        {'id': 'gpt-4o'},
        {'id': 'explicit', 'input_modalities': ['text'], 'context_length': 1000},
        {'id': 'unknown', 'context_length': 'untrusted'},
      ]}), 200);
    });
    final service = OpenAiChatService(client: client, onRequestUsage: usage.add);
    addTearDown(service.dispose);
    final openAi = await service.fetchModelCapabilities(provider(ApiProtocol.openAi));
    expect(openAi.map((v) => v.id), ['explicit', 'gpt-4o', 'unknown']);
    expect(openAi[0].vision, isFalse);
    expect(openAi[0].visionSource, CapabilitySource.metadata);
    expect(openAi[0].contextTokens, 1000);
    expect(openAi[1].vision, isTrue);
    expect(openAi[1].visionSource, CapabilitySource.inferred);
    expect(openAi[2].vision, isNull);
    expect(openAi[2].contextSource, CapabilitySource.unknown);
    final claude = (await service.fetchModelCapabilities(provider(ApiProtocol.anthropic))).single;
    expect(claude.vision, isTrue);
    expect(claude.reasoning, isFalse);
    expect(claude.contextTokens, 200000);
    final gemini = (await service.fetchModelCapabilities(provider(ApiProtocol.gemini))).single;
    expect(gemini.id, 'gemini-test');
    expect(gemini.reasoning, isTrue);
    expect(gemini.reasoningSource, CapabilitySource.metadata);
    expect(gemini.contextTokens, 100000);
    expect(gemini.vision, isNull);
    expect(usage.map((v) => v.kind), everyElement(ApiRequestKind.modelList));
    expect(usage, hasLength(3));
  });

  test('OpenAI standard stream asks for and captures usage-only trailer', () async {
    final usage = <ApiRequestUsage>[];
    final service = OpenAiChatService(onRequestUsage: usage.add,
      client: MockClient((r) async {
        final body = jsonDecode(r.body) as Map;
        expect(body['stream_options'], {'include_usage': true});
        return sse([
          {'choices': [{'delta': {'content': 'OK'}}]},
          {'choices': [], 'usage': {'prompt_tokens': 11, 'completion_tokens': 2}},
          '[DONE]',
        ]);
      }),
    );
    addTearDown(service.dispose);
    final route = provider(ApiProtocol.openAi);
    expect(await service.streamChatCompletion(provider: route, messages: messages).join(), 'OK');
    final event = usage.single;
    expect(event.providerFingerprint, providerRouteIdentity(route));
    expect(event.kind, ApiRequestKind.stream);
    expect(event.statusCode, 200);
    expect(event.succeeded, isTrue);
    expect(event.inputTokens, 11);
    expect(event.outputTokens, 2);
    expect(event.estimatedInputTokens, greaterThan(0));
  });

  test('Anthropic split cumulative counts and cache usage are not double-counted', () async {
    final usage = <ApiRequestUsage>[];
    final service = OpenAiChatService(onRequestUsage: usage.add,
      client: MockClient((_) async => sse([
        {'type': 'message_start', 'message': {'usage': {
          'input_tokens': 9, 'cache_creation_input_tokens': 2,
          'cache_read_input_tokens': 4, 'output_tokens': 1,
        }}},
        {'type': 'content_block_delta', 'delta': {'type': 'text_delta', 'text': 'OK'}},
        {'type': 'message_delta', 'usage': {'output_tokens': 6}},
        {'type': 'message_stop'},
      ])),
    );
    addTearDown(service.dispose);
    expect(await service.streamChatCompletion(
      provider: provider(ApiProtocol.anthropic), messages: messages,
    ).join(), 'OK');
    expect(usage.single.inputTokens, 15);
    expect(usage.single.outputTokens, 6);
    expect(usage.single.succeeded, isTrue);
  });

  test('Gemini usage separates cumulative prompt, candidate, and thinking counts', () async {
    final usage = <ApiRequestUsage>[];
    final service = OpenAiChatService(onRequestUsage: usage.add,
      client: MockClient((_) async => sse([
        {'usageMetadata': {'promptTokenCount': 12, 'candidatesTokenCount': 1}},
        {'candidates': [{'content': {'parts': [{'text': 'OK'}]}}],
          'usageMetadata': {'promptTokenCount': 12, 'candidatesTokenCount': 2,
            'thoughtsTokenCount': 3}},
      ])),
    );
    addTearDown(service.dispose);
    expect(await service.streamChatCompletion(
      provider: provider(ApiProtocol.gemini), messages: messages,
    ).join(), 'OK');
    expect(usage.single.inputTokens, 12);
    expect(usage.single.outputTokens, 5);
  });

  test('local block, model list, connection test and completion are counted separately', () async {
    final usage = <ApiRequestUsage>[];
    final service = OpenAiChatService(onRequestUsage: usage.add,
      client: MockClient((request) async {
        if (request.method == 'GET') return http.Response('{"data":[]}', 200);
        return http.Response('{"choices":[{"message":{"content":"OK"}}],'
            '"usage":{"prompt_tokens":4,"completion_tokens":1}}', 200);
      }),
    );
    addTearDown(service.dispose);
    final route = provider(ApiProtocol.openAi, url: 'https://proxy.example/v1');
    await expectLater(
      service.completeChat(
        provider: route.copyWith(baseUrl: 'http://public.example'),
        messages: messages,
      ),
      throwsA(isA<ApiEndpointPolicyException>()),
    );
    expect(usage, isEmpty);
    expect(await service.fetchModels(route), isEmpty);
    expect((await service.testConnection(route)).success, isTrue);
    expect(await service.completeChat(provider: route, messages: messages), 'OK');
    expect(usage.map((v) => v.kind), [
      ApiRequestKind.modelList, ApiRequestKind.connectionTest, ApiRequestKind.completion,
    ]);
    expect(usage.map((v) => v.inputTokens), [null, 4, 4]);
    expect(usage.map((v) => v.outputTokens), [null, 1, 1]);
    expect(providerRouteIdentity(route.copyWith(apiKey: 'rotated')), providerRouteIdentity(route));
    expect(providerRouteIdentity(route.copyWith(model: 'changed')), isNot(providerRouteIdentity(route)));
  });

  test('only qualifying pre-header network failure is marked beforeResponse', () async {
    final events = <ApiRequestUsage>[];
    final route = provider(ApiProtocol.openAi);
    final client = OpenAiChatService(onRequestUsage: events.add,
      client: MockClient((_) async => throw const SocketException('offline')),
    );
    addTearDown(client.dispose);
    await expectLater(
      client.completeChat(provider: route, messages: messages),
      throwsA(isA<OpenAiApiException>().having((e) => e.beforeResponse, 'beforeResponse', isTrue)),
    );
    expect(events.single.statusCode, isNull);
    expect(events.single.succeeded, isFalse);
  });

  test('partial stream errors are not fallback errors; count one failed attempt', () async {
    final events = <ApiRequestUsage>[];
    final client = OpenAiChatService(onRequestUsage: events.add,
      client: MockClient((_) async => sse([
        {'type': 'content_block_delta', 'delta': {'type': 'text_delta', 'text': 'partial'}},
        {'type': 'error', 'error': {'type': 'overloaded_error', 'message': 'retry later'}},
      ])),
    );
    addTearDown(client.dispose);
    await expectLater(client.streamChatCompletion(
      provider: provider(ApiProtocol.anthropic), messages: messages,
    ), emitsInOrder([
      'partial',
      emitsError(isA<OpenAiApiException>()
          .having((e) => e.beforeResponse, 'beforeResponse', isFalse)
          .having((e) => e.statusCode, 'statusCode', isNull)),
      emitsDone,
    ]));
    expect(events.single.succeeded, isFalse);
    expect(events.single.estimatedOutputTokens, greaterThan(0));
    expect(events.single.outputTokens, isNull);
  });

  test('cancellation is not an error eligible for cross-route fallback', () async {
    final events = <ApiRequestUsage>[];
    final cancelled = Completer<void>();
    final client = OpenAiChatService(onRequestUsage: events.add,
      client: MockClient((_) async {
        await cancelled.future;
        throw http.RequestAbortedException();
      }),
    );
    addTearDown(client.dispose);
    final pending = client.streamChatCompletion(
      provider: provider(ApiProtocol.openAi), messages: messages,
      abortTrigger: cancelled.future,
    ).toList();
    cancelled.complete();
    expect(await pending, isEmpty);
    expect(events.single.succeeded, isFalse);
    expect(events.single.statusCode, isNull);
  });
}
