import 'dart:convert';
import 'dart:math';

import 'package:dear_friend/data/models/im_channel_binding.dart';
import 'package:dear_friend/services/im/im_channel_adapter.dart';
import 'package:dear_friend/services/im/im_channel_manager.dart';
import 'package:dear_friend/services/im/im_pacing_scheduler.dart';
import 'package:dear_friend/services/im/qq_official_bot_adapter.dart';
import 'package:dear_friend/services/pacing_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _clock = DateTime.utc(2026, 12, 18);

ImChannelBinding _binding(
  ImChannelType type, {
  ImPacingMode mode = ImPacingMode.singleMessage,
}) => ImChannelBinding(
  id: 'soft-break-test',
  personaId: 'fixture-friend',
  type: type,
  pacingMode: mode,
  appId: 'fixture-app',
  secret: 'fixture-secret',
  createdAt: _clock,
  updatedAt: _clock,
);

List<ImScheduledSegment> _planned(String raw, ImChannelBinding binding) =>
    ImPacingScheduler.planSegments(
      raw,
      personaHumanizedPacing: true,
      binding: binding,
      random: Random(7),
    );

void main() {
  test('mock QQ private and group send folded prose, exact reply metadata and preserved breaks', () async {
    final requests = <({String path, Map<String, dynamic> body})>[];
    final client = MockClient((request) async {
      expect(request.url.host, 'fixture-qq.invalid');
      if (request.url.path == '/getAppAccessToken') {
        return http.Response(
          '{"access_token":"fixture-token","expires_in":"7200"}',
          200,
        );
      }
      requests.add((
        path: request.url.path,
        body:
            jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>,
      ));
      return http.Response('{"id":"fixture-sent"}', 200);
    });
    addTearDown(client.close);
    final binding = _binding(ImChannelType.qqOfficial);
    final adapter = QqOfficialBotAdapter(
      binding,
      httpClient: client,
      tokenEndpoint: 'https://fixture-qq.invalid/getAppAccessToken',
      apiBaseOverride: 'https://fixture-qq.invalid',
    );
    addTearDown(adapter.dispose);
    final manager = ImChannelManager(delayFn: (_) async {});
    addTearDown(manager.dispose);

    const first = '\u7b2c\u4e00\u6bb5';
    const second = '\u7b2c\u4e8c\u6bb5';
    final sample = <({String raw, String expected})>[
      (raw: '$first\r\n$second', expected: '$first $second'),
      (raw: '@friend first\nsecond', expected: '@friend first second'),
      (raw: 'first  \nsecond', expected: 'first  \nsecond'),
      (raw: '    code\nplain', expected: 'code\nplain'),
      (raw: 'One\n\nTwo\r\nThree', expected: 'One\n\nTwo Three'),
      (
        raw: '- first\n  second\n- third',
        expected: '- first\n  second\n- third',
      ),
      (
        raw: '```txt\nfirst\nsecond\n```',
        expected: '```txt\nfirst\nsecond\n```',
      ),
    ];
    for (final group in [false, true]) {
      final target = ImReplyTarget(
        senderId: 'friend-id',
        groupId: group ? 'group-id' : null,
        replyToMessageId: 'incoming-id',
      );
      for (final item in sample) {
        final bubble = _planned(item.raw, binding).single;
        expect(bubble.wireText, item.expected);
        expect(bubble.text, PacingEngine.splitReply(item.raw).join('\n'));
        expect(
          await manager.sendThrottledSegment(
            binding: binding,
            adapter: adapter,
            target: target,
            text: bubble.wireText,
            sequence: bubble.sequence,
            plannedDelay: bubble.delay,
          ),
          isTrue,
        );
      }
    }
    expect(requests, hasLength(sample.length * 2));
    for (final (i, request) in requests.indexed) {
      final group = i >= sample.length;
      expect(
        request.path,
        group ? '/v2/groups/group-id/messages' : '/v2/users/friend-id/messages',
      );
      expect(request.body, {
        'content': sample[i % sample.length].expected,
        'msg_type': 0,
        'msg_id': 'incoming-id',
        'msg_seq': 1,
      });
    }
  });

  test('OneBot QQ folds prose without collapsing deliberate single and overflow bubble boundaries', () {
    const raw = 'A\nB ||| C ||| D ||| E\nF ||| G ||| H\nI';
    final single = _planned(raw, _binding(ImChannelType.oneBotV11)).single;
    expect(single.text, 'A\nB\nC\nD\nE\nF\nG\nH\nI');
    expect(single.wireText, 'A B\nC\nD\nE F\nG\nH I');

    final split = _planned(
      raw,
      _binding(ImChannelType.oneBotV11, mode: ImPacingMode.followPersona),
    );
    expect(split.map((item) => item.sequence), [1, 2, 3, 4]);
    expect(split.map((item) => item.text), ['A\nB', 'C', 'D', 'E\nF\nG\nH\nI']);
    expect(split.map((item) => item.wireText), [
      'A B',
      'C',
      'D',
      'E F\nG\nH I',
    ]);
  });

  test(
    'WeChat delivery keeps previously established text in both pacing modes',
    () {
      const raw = 'First\nSecond ||| Third\nFourth';
      final single = _planned(
        raw,
        _binding(ImChannelType.wechatClawBot),
      ).single;
      expect(single.text, 'First\nSecond\nThird\nFourth');
      expect(single.wireText, single.text);
      final split = _planned(
        raw,
        _binding(ImChannelType.wechatClawBot, mode: ImPacingMode.followPersona),
      );
      expect(split.map((item) => item.wireText), [
        'First\nSecond',
        'Third\nFourth',
      ]);
      expect(
        split.map((item) => item.wireText),
        split.map((item) => item.text),
      );
    },
  );
}
