import 'package:dear_friend/app/app_l10n.dart';
import 'package:dear_friend/app/theme.dart';
import 'package:dear_friend/data/models/chat_message.dart';
import 'package:dear_friend/data/models/persona.dart';
import 'package:dear_friend/ui/widgets/message_bubble.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final now = DateTime(2026, 12, 18, 9, 15);
  final persona = Persona(
    id: 'f',
    name: 'Fish',
    tagline: '',
    systemPrompt: '',
    greeting: '',
    createdAt: now,
    updatedAt: now,
  );

  Widget subject(
    String content, {
    String id = 'r',
    bool streaming = false,
    bool showTimestamp = false,
    bool showHeader = false,
    MessageRole role = MessageRole.assistant,
    VoidCallback? onLayout,
  }) {
    return AppL10nScope(
      l10n: AppL10n.en,
      child: MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(
          body: ListView(
            children: [
              MessageBubble(
                message: ChatMessage(
                  id: id,
                  personaId: persona.id,
                  role: role,
                  content: content,
                  createdAt: now,
                ),
                persona: persona,
                isStreaming: streaming,
                showTimestamp: showTimestamp,
                showAssistantHeader: showHeader,
                onReadingLayoutChanged: onLayout,
              ),
              const SizedBox(key: ValueKey('next'), height: 20),
            ],
          ),
        ),
      ),
    );
  }

  testWidgets(
    'fences copy only their own raw content and preserve mixed EOL, tabs, and nested fences',
    (tester) async {
      final copies = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copies.add(call.arguments['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      const first = '  if (a < b) {  \r\n\tprint("~~~");\n```\r\n}\r\n';
      const second = ' echo "a & b"  \r\n\n';
      const input =
          'Intro with `inline`.\n\n````dart\r\n$first````\n\n'
          '> ~~~sh\n>  echo "a & b"  \r\n> \n> ~~~\n\n'
          '[kept][ref]\n\n[ref]: https://example.com';
      await tester.pumpWidget(subject(input));
      await tester.pumpAndSettle();
      final toggle = find.text('Show full message');
      if (toggle.evaluate().isNotEmpty) {
        await tester.tap(toggle);
        await tester.pumpAndSettle();
      }
      final code = find.byTooltip('Copy code');
      expect(code, findsNWidgets(2));
      for (var i = 0; i < 2; i++) {
        await tester.ensureVisible(code.at(i));
        await tester.tap(code.at(i));
        await tester.pumpAndSettle();
      }
      expect(copies, [first, second]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'measures rendered body, restores expanded state, whole-message copy remains exact',
    (tester) async {
      const id = 'bulky';
      final long = List.filled(28, 'some **bold** text\n').join('\n');
      var layoutRequests = 0;
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        subject(long, id: id, onLayout: () => layoutRequests++),
      );
      final firstHeight = tester.getSize(find.byType(MessageBubble)).height;
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(MessageBubble)).height,
        closeTo(firstHeight, 0.01),
      );
      expect(tester.widget<MarkdownBody>(find.byType(MarkdownBody)).data, long);
      expect(find.byType(SelectionArea), findsOneWidget);
      final next = find.byKey(const ValueKey('next'), skipOffstage: false);
      final y = tester.getTopLeft(next).dy;
      await tester.longPressAt(
        tester.getTopLeft(find.byKey(const ValueKey('managed-message-bulky'))) +
            const Offset(3, 6),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(AppL10n.en.copyContent));
      await tester.pumpAndSettle();
      expect(copied, long);
      await tester.tap(find.text('Show full message'));
      await tester.pumpAndSettle();
      expect(layoutRequests, 1);
      expect(
        tester.getSize(find.byType(MessageBubble)).height,
        greaterThan(y + 300),
      );
      // Simulate lazy-list eviction/reinsertion without changing the route bucket.
      await tester.pumpWidget(subject('short', id: 'other'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-fold-other')), findsNothing);
      await tester.pumpWidget(subject(long, id: id));
      await tester.pumpAndSettle();
      final collapse = find.text('Collapse message');
      await tester.ensureVisible(collapse);
      await tester.pumpAndSettle();
      await tester.tap(collapse);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(MessageBubble)).height, closeTo(y, 1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'user fenced snippet copies independently; clipboard failure is reported',
    (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            throw PlatformException(code: 'denied');
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        subject(
          'Keep **my markup**.\n~~~\n hello\n~~~',
          role: MessageRole.user,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Keep **my markup**.'), findsOneWidget);
      await tester.tap(find.byTooltip('Copy code'));
      await tester.pumpAndSettle();
      expect(
        find.text('Couldn’t copy to the clipboard. Try again.'),
        findsOneWidget,
      );
      expect(find.text(AppL10n.en.copiedToClipboard), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'streaming body never collapses and an unfinished block has no copy button',
    (tester) async {
      await tester.pumpWidget(
        subject(
          '~~~\n${List.filled(45, "print(1);").join("\n")}\n    ~~~',
          id: 'streaming',
          streaming: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Copy code'), findsNothing);
      expect(find.text('Show full message'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'showTimestamp controls every role including a grouped reply on touch',
    (tester) async {
      for (final role in MessageRole.values) {
        for (final header in [false, true]) {
          for (final clocks in [false, true]) {
            await tester.pumpWidget(
              subject(
                'Sample',
                role: role,
                showHeader: header,
                showTimestamp: clocks,
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text('09:15'), clocks ? findsOneWidget : findsNothing);
            expect(find.byKey(const ValueKey('chat-fold-r')), findsNothing);
          }
        }
      }
    },
  );
}
