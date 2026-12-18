import 'dart:convert';

import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/data/models/provider_routing.dart';
import 'package:dear_friend/data/repositories/local_store.dart';
import 'package:dear_friend/data/repositories/secret_store.dart';
import 'package:dear_friend/services/chat_image_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../providers/provider_routing_runtime.dart' show Harness, answer, primary, vision, image;

class _CountingStore extends LocalStore {
  _CountingStore(super.db) : super(secretStore: InMemorySecretStore());
  var reads = 0;

  @override
  Future<List<ChatMessage>> getEffectiveMessageTurns(Persona p, {
    required int turnLimit, bool oldestFirst = false, ChatMessage? before, ChatMessage? through,
    QqGroupMember? qqMember,
  }) {
    reads++;
    return super.getEffectiveMessageTurns(p, turnLimit: turnLimit, oldestFirst: oldestFirst,
        before: before, through: through, qqMember: qqMember);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final mutateSource in [false, true]) {
    test('vision and primary share history unless current persona changes: $mutateSource', () async {
      late Harness h;
      late _CountingStore store;
      h = Harness((request) async {
        if (request.url.host == 'charlie.example') {
          final id = h.state.activePersonaId!;
          if (mutateSource) {
            final photo = h.userTurns.last;
            await store.updateChatMessageManagement(id, photo.id, excludedFromContext: true);
          } else {
            // A write for another persona must not invalidate an in-flight
            // image request or discard the still-authorized caption.
            await store.insertMessage(ChatMessage(
              id: 'unrelated', personaId: 'other', role: MessageRole.user,
              content: 'other chat', createdAt: DateTime.now(),
            ));
          }
          return answer('VISION-SENTINEL');
        }
        return answer('done');
      }, makeStore: (db) => store = _CountingStore(db));
      await h.open();
      addTearDown(h.close);
      await h.state.setAutoCompressEnabled(false);
      await store.upsertPersona(h.state.activePersona!.copyWith(id: 'other', name: 'other'));
      await h.state.setProviderRoute(primary, vision, kind: ProviderRouteKind.vision);
      store.reads = 0;
      await h.state.sendMessage('ORIGINAL-CAPTION', images: [
        PendingChatImage(bytes: base64Decode(image), fileName: 'photo.png'),
      ]);
      expect(h.hosts, ['charlie.example', 'alpha.example']);
      expect(store.reads, mutateSource ? 2 : 1);
      expect(h.requests.last.body, isNot(contains('data:image')));
      for (final text in ['VISION-SENTINEL', 'ORIGINAL-CAPTION']) {
        expect(h.requests.last.body, mutateSource ? isNot(contains(text)) : contains(text));
      }
    });
  }

  test('opening a long conversation does not read model history for its badge', () async {
    late _CountingStore store;
    final h = Harness((_) => answer('done'),
        makeStore: (db) => store = _CountingStore(db));
    await h.open();
    addTearDown(h.close);
    final p = h.state.activePersona!;
    await store.clearMessages(p.id);
    final time = DateTime.now();
    for (var i = 0; i < 160; i++) {
      await store.insertMessage(ChatMessage(id: 'r$i', personaId: p.id,
          role: MessageRole.values[i % 2], content: 'x$i', createdAt: time));
    }
    await h.state.savePersona(p);
    expect(h.state.messages.length, 80);
    store.reads = 0;
    final header = h.state.activeContextUsage!;
    expect(header.partialHistory, isTrue);
    expect(identical(h.state.activeContextUsage, header), isTrue);
    expect(store.reads, 0);
    final detailed = (await h.state.inspectActiveContextUsage())!;
    expect(detailed.partialHistory, isFalse);
    expect(detailed.rawTurnCount, 160);
    expect(detailed.totalValidMessages, 160);
    expect(store.reads, 1);
  });

  test('old quote is addressable but not replayed, including same-time watermark ties', () async {
    final h = Harness((_) => answer('done'));
    await h.open();
    addTearDown(h.close);
    await h.state.setAutoCompressEnabled(false);
    final p = h.state.activePersona!;
    final time = DateTime.now().subtract(const Duration(minutes: 1));
    await h.store.clearMessages(p.id);
    for (final (id, content) in [
      ('quote', 'DISTANT-QUOTE'), ('cold', 'COLD-HISTORY'), ('cut', 'WATERMARK'),
      ('tie', 'AFTER-SAME-TIME'),
    ]) {
      await h.store.insertMessage(ChatMessage(id: id, personaId: p.id, role: MessageRole.assistant,
          content: content, createdAt: time));
    }
    await h.store.upsertPersona(p.copyWith(compressedUntilMessageId: 'cut',
        compressedUntilTime: time));
    await h.state.sendMessage('new request', replyToMessageId: 'quote');
    final payload = h.requests.single.body;
    expect(payload, contains('AFTER-SAME-TIME'));
    expect(payload, contains('quotedHistorical'));
    expect('DISTANT-QUOTE'.allMatches(payload), hasLength(1));
    expect(payload, isNot(contains('COLD-HISTORY')));
    expect(payload, isNot(contains('WATERMARK')));
  });
}
