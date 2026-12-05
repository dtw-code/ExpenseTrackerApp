import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/agent_message.dart';
import 'package:expense_tracker/services/agent/conversation.dart';

void main() {
  late MemoryMessageStore store;
  late DateTime now;

  setUp(() {
    store = MemoryMessageStore();
    now = DateTime(2026, 12, 12, 9);
  });

  Conversation build({String? id}) => Conversation(
    store: store,
    conversationId: id,
    clock: () => now = now.add(const Duration(seconds: 1)),
  );

  group('the saved transcript', () {
    test('a question and its answer are both written', () async {
      final conversation = build(id: 'conv-1');

      await conversation.addUser('Am I inside my budget?');
      await conversation.addAssistant(
        'Yes, by Rs 1,200.',
        toolCalls: const [
          ToolCallSummary(
            name: 'get_budget_status',
            arguments: {'month': '2026-12'},
            ok: true,
            milliseconds: 4,
          ),
        ],
      );

      final saved = await store.messagesFor('conv-1');
      expect(saved, hasLength(2));
      expect(saved.first.role, MessageRole.user);
      expect(saved.last.role, MessageRole.assistant);
      expect(saved.last.toolCalls.single.name, 'get_budget_status');
    });

    test('a tool result is never stored, only the call', () async {
      final conversation = build(id: 'conv-1');
      await conversation.addAssistant(
        'You spent Rs 4,000 on food.',
        toolCalls: const [
          ToolCallSummary(
            name: 'aggregate_expenses',
            arguments: {'group_by': 'tag'},
            ok: true,
          ),
        ],
      );

      final row = (await store.messagesFor('conv-1')).single.toMap();
      final json = row['tool_calls_json'] as String;

      expect(json, contains('aggregate_expenses'));
      expect(json, contains('group_by'));
      // The thing this whole design exists to keep out.
      expect(json, isNot(contains('result')));
      expect(json, isNot(contains('4000')));
    });

    test('a message survives a round trip through the row', () {
      final message = AgentMessage(
        messageId: 'm1',
        conversationId: 'conv-1',
        role: MessageRole.assistant,
        text: 'Rs 60 so far.',
        createdAt: DateTime(2026, 12, 12, 9, 30),
        toolCalls: const [
          ToolCallSummary(
            name: 'query_expenses',
            arguments: {'from': '2026-12-01'},
            ok: false,
            milliseconds: 11,
          ),
        ],
      );

      final restored = AgentMessage.fromMap(message.toMap());

      expect(restored.messageId, 'm1');
      expect(restored.text, 'Rs 60 so far.');
      expect(restored.createdAt, DateTime(2026, 12, 12, 9, 30));
      expect(restored.toolCalls.single.ok, isFalse);
      expect(restored.toolCalls.single.milliseconds, 11);
      expect(restored.toolCalls.single.arguments['from'], '2026-12-01');
    });

    test('unreadable tool-call json loses the calls, not the message', () {
      final restored = AgentMessage.fromMap({
        'message_id': 'm1',
        'conversation_id': 'conv-1',
        'role': 'assistant',
        'content': 'Still readable.',
        'tool_calls_json': '{not json',
        'created_at': '2026-12-12T09:00:00.000',
      });

      expect(restored.text, 'Still readable.');
      expect(restored.toolCalls, isEmpty);
    });
  });

  group('coming back to the screen', () {
    test('the last conversation is reopened, with its messages', () async {
      final first = build(id: 'conv-1');
      await first.addUser('What did I spend on food?');
      await first.addAssistant('Rs 4,000.');

      final reopened = Conversation(store: store, clock: () => now);
      await reopened.resumeLatest();

      expect(reopened.conversationId, 'conv-1');
      expect(reopened.messages, hasLength(2));
      expect(reopened.messages.first.text, 'What did I spend on food?');
    });

    test('nothing saved means a fresh conversation, not a crash', () async {
      final conversation = Conversation(store: store, clock: () => now);
      await conversation.resumeLatest();

      expect(conversation.messages, isEmpty);
      expect(conversation.conversationId, isNotEmpty);
    });

    test('starting a new one leaves the old messages on disk', () async {
      final conversation = build(id: 'conv-1');
      await conversation.addUser('First question');

      await conversation.startNew();

      expect(conversation.messages, isEmpty);
      expect(conversation.conversationId, isNot('conv-1'));
      expect(await store.messagesFor('conv-1'), hasLength(1));
    });

    test('deleting everything clears the store and the screen', () async {
      final conversation = build(id: 'conv-1');
      await conversation.addUser('First question');

      await conversation.deleteEverything();

      expect(conversation.messages, isEmpty);
      expect(store.rows, isEmpty);
    });
  });

  group('what the model is given back', () {
    test(
      'the wire transcript is text, in order, with no tool blocks',
      () async {
        final conversation = build(id: 'conv-1');
        await conversation.addUser('Am I inside my budget?');
        await conversation.addAssistant(
          'Yes, by Rs 1,200.',
          toolCalls: const [
            ToolCallSummary(name: 'get_budget_status', arguments: {}, ok: true),
          ],
        );

        final wire = conversation.toWireMessages();

        expect(wire, hasLength(2));
        expect(wire.first, {
          'role': 'user',
          'content': 'Am I inside my budget?',
        });
        expect(wire.last, {
          'role': 'assistant',
          'content': 'Yes, by Rs 1,200.',
        });
        expect(wire.last.containsKey('tool_calls'), isFalse);
      },
    );

    test('an empty assistant turn is left out', () async {
      final conversation = build(id: 'conv-1');
      await conversation.addUser('Question');
      await conversation.addAssistant('   ');

      // A message with empty content is not a valid turn to send back.
      expect(conversation.toWireMessages(), hasLength(1));
    });
  });

  test('listeners fire, so the screen follows the conversation', () async {
    final conversation = build(id: 'conv-1');
    var notifications = 0;
    conversation.addListener(() => notifications++);

    await conversation.addUser('One');
    await conversation.addAssistant('Two');
    await conversation.startNew();

    expect(notifications, 3);
  });
}
