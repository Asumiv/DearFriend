import 'dart:convert';
import 'dart:typed_data';

import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/memory_item.dart';
import 'package:dear_friend/data/models/provider_routing.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:dear_friend/services/prompt_builder.dart';
import 'package:dear_friend/services/token_estimator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../providers/provider_routing_runtime.dart'
    show Harness, answer, backup, failed, image, primary, vision;

Map<String, dynamic> _body(http.Request request) =>
    jsonDecode(request.body) as Map<String, dynamic>;

List<Map<String, dynamic>> _messages(http.Request request) =>
    (_body(request)['messages'] as List).cast<Map<String, dynamic>>();

int _tokens(http.Request request) =>
    TokenEstimator.estimateMessages(_messages(request));

int _images(http.Request request) =>
    _messages(request)
        .expand((m) => m['content'] is List ? m['content'] as List : const [])
        .where((part) => part is Map && part['type'] == 'image_url')
        .length;

PendingChatImage _photo(int discriminator) => PendingChatImage(
  bytes: Uint8List.fromList([...base64Decode(image), discriminator]),
  fileName: 'photo-$discriminator.png',
);

Future<void> _prepare(Harness h) async {
  await h.open();
  addTearDown(h.close);
  await h.state.setAutoCompressEnabled(false);
  await h.state.setMessageDebounceSettings(enabled: true, delayMs: 6000);
}

Future<String> _seedPhoto(Harness h, int discriminator) {
  final shot = _photo(discriminator);
  return ChatImageStore(customRootDir: h.dir).saveImageBytes(
    personaId: h.state.activePersonaId!,
    bytes: shot.bytes,
    originalFileName: shot.fileName,
  );
}

void _expectWireBudget(ContextUsageSnapshot estimate, http.Request request) {
  final body = _body(request);
  expect(estimate.model, body['model']);
  expect(estimate.estimatedTokens, _tokens(request));
  expect(
    estimate.inputBudget,
    estimate.tokenLimit - (body['max_tokens'] as int),
  );
  expect(estimate.estimatedTokens, lessThanOrEqualTo(estimate.inputBudget));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'context badge memoizes effective copies, not different routing or history',
    () async {
      final h = Harness((request) {
        if (request.method != 'GET') return answer('done');
        return http.Response(
          jsonEncode({
            'data': [
              {
                'id': primary.model,
                'context_window': 24000,
                'supports_vision': true,
              },
            ],
          }),
          200,
        );
      });
      await _prepare(h);
      final state = h.state;
      final original = state.activeContextUsage!;
      expect(original.model, primary.model);
      expect(state.activeContextUsage, same(original));
      expect(original.fallback, isNull);
      expect(original.independentVision, isNull);

      await state.discoverProviderCapabilities(primary);
      final metadata = state.activeContextUsage!;
      expect(metadata, isNot(same(original)));
      expect(metadata.tokenLimit, 24000);
      expect(metadata.inputBudget, 24000 - primary.maxTokens);
      expect(
        identical(
          state.resolveProviderFor(state.activePersona),
          state.resolveProviderFor(state.activePersona),
        ),
        isFalse,
      );
      expect(state.activeContextUsage, same(metadata));

      await state.setProviderModelOverride(
        primary,
        const ProviderModelOverride(contextTokens: 11000, vision: true),
      );
      final manual = state.activeContextUsage!;
      expect(manual, isNot(same(metadata)));
      expect(manual.tokenLimit, 11000);
      expect(manual.inputBudget, 11000 - primary.maxTokens);
      expect(state.activeContextUsage, same(manual));

      await state.setProviderModelOverride(
        primary,
        const ProviderModelOverride(contextTokens: 11000, vision: false),
      );
      final textOnly = state.activeContextUsage!;
      expect(textOnly.tokenLimit, manual.tokenLimit);
      expect(textOnly, isNot(same(manual)));
      expect(state.activeContextUsage, same(textOnly));

      await state.setProviderRoute(
        primary,
        vision,
        kind: ProviderRouteKind.vision,
      );
      final separateVision = state.activeContextUsage!;
      expect(
        separateVision,
        isNot(same(textOnly)),
        reason: 'route changes even when the primary is already text-only',
      );
      expect(state.activeContextUsage, same(separateVision));
      await state.clearProviderRoute(primary.id, ProviderRouteKind.vision);
      final visionRemoved = state.activeContextUsage!;
      expect(visionRemoved, isNot(same(separateVision)));

      await state.setProviderRoute(
        primary,
        backup,
        kind: ProviderRouteKind.fallback,
      );
      final routed = state.activeContextUsage!;
      expect(routed, isNot(same(visionRemoved)));
      expect(
        (await state.inspectActiveContextUsage())!.fallbackModel,
        backup.model,
      );
      expect(state.activeContextUsage, same(routed));
      await state.clearProviderRoute(primary.id, ProviderRouteKind.fallback);
      final routeRemoved = state.activeContextUsage!;
      expect(routeRemoved, isNot(same(routed)));
      expect((await state.inspectActiveContextUsage())!.fallbackModel, isNull);

      await state.saveProvider(
        primary.copyWith(
          model: 'new-chat-model',
          contextTokenLimit: routeRemoved.tokenLimit,
        ),
      );
      final modelChanged = state.activeContextUsage!;
      expect(modelChanged, isNot(same(routeRemoved)));
      expect(modelChanged.model, 'new-chat-model');
      expect(modelChanged.inputBudget, routeRemoved.inputBudget);

      await state.sendMessage('new conversational context');
      final historyChanged = state.activeContextUsage!;
      expect(historyChanged, isNot(same(modelChanged)));
      await state.saveMemory(
        MemoryItem(
          id: 'usage-cache-memory',
          personaId: state.activePersonaId!,
          content: 'new memory for this chat',
          createdAt: DateTime.now(),
        ),
      );
      final memoryChanged = state.activeContextUsage!;
      expect(memoryChanged, isNot(same(historyChanged)));
      expect(state.activeContextUsage, same(memoryChanged));

      await state.updateChatMessage(
        state.messages.last,
        excludedFromContext: true,
      );
      expect(state.activeContextUsage, isNot(same(memoryChanged)));
      expect(h.requests.where((r) => r.method != 'GET'), isEmpty);
    },
  );

  for (final nativeVision in [false, true]) {
    test(
      'context details match wire without recognition or fallback: native=$nativeVision',
      () async {
        final h = Harness((_) => answer('done'));
        await _prepare(h);
        await h.state.setProviderModelOverride(
          primary,
          ProviderModelOverride(contextTokens: 10000, vision: nativeVision),
        );
        final p = h.state.activePersona!;
        final t = DateTime.now().subtract(const Duration(days: 1));
        final oldPhotos = [for (var i = 1; i <= 4; i++) await _seedPhoto(h, i)];
        await h.store.insertMessage(
          ChatMessage(
            id: 'older-images',
            personaId: p.id,
            role: MessageRole.user,
            content: 'four stored images',
            imagePaths: oldPhotos,
            createdAt: t,
          ),
        );
        await h.store.insertMessage(
          ChatMessage(
            id: 'reply-between',
            personaId: p.id,
            role: MessageRole.assistant,
            content: 'previous response',
            createdAt: t.add(const Duration(seconds: 1)),
          ),
        );
        await h.state.sendMessage(
          'mandatory latest request',
          images: [for (var i = 5; i <= 8; i++) _photo(i)],
        );
        final detail = (await h.state.inspectActiveContextUsage())!;
        expect(
          h.requests,
          isEmpty,
          reason: 'opening details cannot call providers',
        );
        expect(detail.pendingVisionCaption, isFalse);
        expect(detail.independentVision, isNull);
        expect(detail.fallbackModel, isNull);
        expect(detail.fallback, isNull);
        await h.state.flushPendingDebounce();

        expect(h.hosts, ['alpha.example']);
        final request = h.requests.single;
        _expectWireBudget(detail, request);
        expect(detail.tokenLimit, 10000);
        expect(_body(request)['max_tokens'], primary.maxTokens);
        expect(
          _images(request),
          nativeVision ? PromptBuilder.defaultMaxVisionImages : 0,
        );
        expect(request.body, contains('mandatory latest request'));
      },
    );
  }

  test('approved independent vision and fallback have distinct matching wire budgets', () async {
    late Harness h;
    ContextUsageSnapshot? whileSendingMain;
    h = Harness((request) async {
      if (request.url.host == 'charlie.example') {
        return answer('VISION-CAPTION-FROM-MOCK');
      }
      if (request.url.host == 'alpha.example') {
        whileSendingMain = await h.state.inspectActiveContextUsage();
        return failed(503, 'Service unavailable');
      }
      return answer('alternate reply');
    });
    await _prepare(h);
    final state = h.state;
    await state.setProviderModelOverride(
      primary,
      const ProviderModelOverride(contextTokens: 12000, vision: false),
    );
    await state.setProviderModelOverride(
      vision,
      const ProviderModelOverride(contextTokens: 4500, vision: true),
    );
    await state.setProviderModelOverride(
      backup,
      const ProviderModelOverride(contextTokens: 3000, vision: true),
    );

    final p = state.activePersona!;
    final t = DateTime.now().subtract(const Duration(days: 1));
    final secret = await _seedPhoto(h, 11);
    final tail = [for (var i = 12; i <= 14; i++) await _seedPhoto(h, i)];
    await h.store.insertMessage(
      ChatMessage(
        id: 'hidden-photo',
        personaId: p.id,
        role: MessageRole.user,
        content: 'NEVER-UPLOAD-PRIVATE',
        excludedFromContext: true,
        imagePaths: [secret],
        createdAt: t,
      ),
    );
    await h.store.insertMessage(
      ChatMessage(
        id: 'older-in-burst',
        personaId: p.id,
        role: MessageRole.user,
        content: 'earlier eligible text',
        imagePaths: tail,
        createdAt: t.add(const Duration(seconds: 1)),
      ),
    );
    await state.sendMessage(
      'the current image request',
      images: [for (var i = 15; i <= 18; i++) _photo(i)],
    );

    final captionless = (await state.inspectActiveContextUsage())!;
    expect(captionless.pendingVisionCaption, isFalse);
    expect(captionless.independentVision, isNull);
    await state.setProviderRoute(
      primary,
      vision,
      kind: ProviderRouteKind.vision,
    );
    await state.setProviderRoute(
      primary,
      backup,
      kind: ProviderRouteKind.fallback,
      allowImages: true,
    );
    final detail = (await state.inspectActiveContextUsage())!;
    expect(h.requests, isEmpty);
    expect(detail.model, primary.model);
    expect(detail.pendingVisionCaption, isTrue);
    expect(
      detail.estimatedTokens,
      captionless.estimatedTokens,
      reason: 'unknown caption tokens are not fabricated',
    );
    expect(detail.fallbackModel, backup.model);
    final recognition = detail.independentVision!;
    expect(recognition.model, vision.model);
    expect(recognition.imageCount, ChatImageStore.maxImagesPerMessage);
    expect(recognition.inputBudget, 4500 - 512);

    await state.flushPendingDebounce();
    expect(h.hosts, ['charlie.example', 'alpha.example', 'bravo.example']);
    final imageRequest = h.requests[0];
    final mainRequest = h.requests[1];
    final fallbackRequest = h.requests[2];
    expect(recognition.imageCount, _images(imageRequest));
    expect(recognition.estimatedTokens, _tokens(imageRequest));
    expect(_body(imageRequest)['max_tokens'], 512);
    expect(imageRequest.body, isNot(contains('the current image request')));
    expect(imageRequest.body, isNot(contains('earlier eligible text')));
    expect(_images(mainRequest), 0);
    expect(_images(fallbackRequest), 0);
    expect(mainRequest.body, contains('VISION-CAPTION-FROM-MOCK'));
    expect(_tokens(mainRequest), greaterThan(detail.estimatedTokens));
    final captionReady = whileSendingMain!;
    expect(captionReady.pendingVisionCaption, isFalse);
    _expectWireBudget(captionReady, mainRequest);
    expect(
      captionReady.fallback!.estimatedTokens,
      detail.fallback!.estimatedTokens,
    );
    expect(
      (await state.inspectActiveContextUsage())!.pendingVisionCaption,
      isFalse,
      reason: 'recognition preview must not persist after the reply ends',
    );
    expect(_body(mainRequest)['max_tokens'], primary.maxTokens);
    expect(fallbackRequest.body, isNot(contains('VISION-CAPTION-FROM-MOCK')));
    expect(detail.fallback!.tokenLimit, 3000);
    _expectWireBudget(detail.fallback!, fallbackRequest);
    final hidden = base64Encode(_photo(11).bytes);
    for (final request in h.requests) {
      expect(request.body, isNot(contains('NEVER-UPLOAD-PRIVATE')));
      expect(request.body, isNot(contains(hidden)));
    }
  });

  test(
    'fallback image opt-in uses fallback policy, not the primary capability',
    () async {
      final h = Harness(
        (request) => request.url.host == 'alpha.example'
            ? failed(503, 'Service unavailable')
            : answer('alternate reply'),
      );
      await _prepare(h);
      final state = h.state;
      await state.setProviderModelOverride(
        primary,
        const ProviderModelOverride(contextTokens: 12000, vision: false),
      );
      await state.setProviderModelOverride(
        backup,
        const ProviderModelOverride(contextTokens: 8000, vision: true),
      );
      await state.sendMessage(
        'can send photos to the fallback only if approved',
        images: [_photo(21)],
      );

      await state.setProviderRoute(
        primary,
        backup,
        kind: ProviderRouteKind.fallback,
      );
      final noImages = (await state.inspectActiveContextUsage())!;
      final before = state.activeContextUsage;
      await state.setProviderRoute(
        primary,
        backup,
        kind: ProviderRouteKind.fallback,
        allowImages: true,
      );
      final optedIn = (await state.inspectActiveContextUsage())!;
      expect(state.activeContextUsage, isNot(same(before)));
      expect(optedIn.estimatedTokens, noImages.estimatedTokens);
      expect(
        optedIn.fallback!.estimatedTokens - noImages.fallback!.estimatedTokens,
        greaterThan(700),
      );
      expect(h.requests, isEmpty);

      await state.flushPendingDebounce();
      expect(h.hosts, ['alpha.example', 'bravo.example']);
      expect(_images(h.requests[0]), 0);
      expect(_images(h.requests[1]), 1);
      _expectWireBudget(optedIn, h.requests[0]);
      _expectWireBudget(optedIn.fallback!, h.requests[1]);
    },
  );

  test(
    'missing independent-vision attachment is not counted as uploaded',
    () async {
      final h = Harness((_) => answer('done'));
      await _prepare(h);
      await h.state.setProviderRoute(
        primary,
        vision,
        kind: ProviderRouteKind.vision,
      );
      await h.state.sendMessage('image file disappeared', images: [_photo(26)]);
      final path = h.state.messages.last.imagePaths.single;
      await h.state.resolveChatImageFile(path)!.delete();

      final detail = (await h.state.inspectActiveContextUsage())!;
      expect(detail.pendingVisionCaption, isFalse);
      expect(detail.independentVision?.imageCount ?? 0, 0);
      expect(detail.independentVision?.estimatedTokens ?? 0, 0);
      expect(h.requests, isEmpty);
      await h.state.flushPendingDebounce();
      expect(h.hosts, ['alpha.example']);
      expect(_images(h.requests.single), 0);
      _expectWireBudget(detail, h.requests.single);
    },
  );
}
