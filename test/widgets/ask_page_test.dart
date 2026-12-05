import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/agent/agent_runner.dart';
import 'package:expense_tracker/services/agent/ask_controller.dart';
import 'package:expense_tracker/services/agent/conversation.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/widgets/chat/ask_page.dart';

import '../services/agent/ask_controller_test.dart' as stubs;

void main() {
  late MemoryMessageStore store;

  setUp(() => store = MemoryMessageStore());

  AskController controllerWith({
    List<AgentTurn> turns = const [],
    TransportException? failure,
  }) {
    return AskController(
      conversation: Conversation(
        store: store,
        conversationId: 'conv-1',
        clock: () => DateTime(2026, 12, 12, 10),
      ),
      runner: stubs.StubRunner(turns: turns, failure: failure),
    );
  }

  Future<void> open(WidgetTester tester, AskController controller) async {
    await tester.pumpWidget(MaterialApp(home: AskPage(controller: controller)));
    await tester.pumpAndSettle();
  }

  testWidgets('an empty conversation suggests what to ask', (tester) async {
    final controller = controllerWith(turns: [stubs.answer('Rs 60.')]);
    await open(tester, controller);

    expect(find.text('Ask about your money'), findsWidgets);
    expect(find.text('Who owes me money?'), findsOneWidget);
    expect(find.textContaining('cannot change anything'), findsOneWidget);
  });

  testWidgets('tapping a suggestion asks it', (tester) async {
    final controller = controllerWith(turns: [stubs.answer('Nobody does.')]);
    await open(tester, controller);

    await tester.tap(find.text('Who owes me money?'));
    await tester.pumpAndSettle();

    expect(find.text('Who owes me money?'), findsOneWidget);
    expect(find.text('Nobody does.'), findsOneWidget);
  });

  testWidgets('a question and its answer both appear', (tester) async {
    final controller = controllerWith(
      turns: [stubs.answer('You have spent ₹8,450.50.')],
    );
    await open(tester, controller);

    await tester.enterText(find.byType(TextField), 'How much this month?');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(find.text('How much this month?'), findsOneWidget);
    expect(find.text('You have spent ₹8,450.50.'), findsOneWidget);
    // The box is cleared, so the question is not sent twice.
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('the answer shows what it read, on demand', (tester) async {
    final controller = controllerWith(
      turns: [
        stubs.answer(
          'You are inside it.',
          calls: [
            stubs.call(
              'get_budget_status',
              arguments: {'month': '2026-12'},
              resultJson: '{"ok":true}',
            ),
            stubs.call('get_snapshot', resultJson: '{"ok":true}'),
          ],
        ),
      ],
    );
    await open(tester, controller);

    await tester.enterText(find.byType(TextField), 'Am I inside my budget?');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Read 2 things'), findsOneWidget);
    expect(find.text('get_snapshot'), findsNothing);

    await tester.tap(find.text('Read 2 things'));
    await tester.pumpAndSettle();

    expect(find.text('get_budget_status — month: 2026-12'), findsOneWidget);
    expect(find.text('get_snapshot'), findsOneWidget);
  });

  testWidgets('a figure no tool produced is flagged on the screen', (
    tester,
  ) async {
    final controller = controllerWith(
      turns: [
        stubs.answer(
          'That is ₹608 a day.',
          calls: [
            stubs.call(
              'get_budget_status',
              resultJson: '{"ok":true,"remaining":11549.5}',
            ),
          ],
        ),
      ],
    );
    await open(tester, controller);

    await tester.enterText(find.byType(TextField), 'How much a day?');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(find.textContaining('Check this one'), findsOneWidget);
    expect(find.textContaining('608'), findsWidgets);
  });

  testWidgets('a grounded answer is shown without a warning', (tester) async {
    final controller = controllerWith(
      turns: [
        stubs.answer(
          'You have ₹11,549.50 left.',
          calls: [
            stubs.call(
              'get_budget_status',
              resultJson: '{"ok":true,"remaining":11549.5}',
            ),
          ],
        ),
      ],
    );
    await open(tester, controller);

    await tester.enterText(find.byType(TextField), 'Budget?');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(find.textContaining('Check this one'), findsNothing);
  });

  testWidgets('a dead key offers setup rather than a pointless retry', (
    tester,
  ) async {
    final controller = controllerWith(
      failure: const TransportException(
        TransportFailure.unauthorized,
        'no key',
      ),
    );
    await open(tester, controller);

    await tester.enterText(find.byType(TextField), 'Budget?');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Set up'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('being offline offers another go', (tester) async {
    final controller = controllerWith(
      failure: const TransportException(TransportFailure.offline, 'down'),
    );
    await open(tester, controller);

    await tester.enterText(find.byType(TextField), 'Budget?');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Try again'), findsOneWidget);
    expect(find.textContaining('still works'), findsOneWidget);
    // The question is still there to be retried.
    expect(find.text('Budget?'), findsOneWidget);
  });

  testWidgets('a policy refusal offers the data policy, not a retry', (
    tester,
  ) async {
    final controller = controllerWith(
      failure: const TransportException(
        TransportFailure.noProviderForPolicy,
        'no endpoints found matching your data policy',
      ),
    );
    await open(tester, controller);

    await tester.enterText(find.byType(TextField), 'Budget?');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Data policy'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Set up'), findsNothing);
  });

  testWidgets('on-device-only says so instead of blaming the network', (
    tester,
  ) async {
    final controller = controllerWith(
      failure: const TransportException(TransportFailure.onDeviceOnly, 'off'),
    );
    await open(tester, controller);

    await tester.enterText(find.byType(TextField), 'Budget?');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Try again'), findsNothing);
    expect(find.text('Set up'), findsNothing);
    expect(find.textContaining('On-device only'), findsOneWidget);
  });

  testWidgets('a new conversation empties the screen', (tester) async {
    final controller = controllerWith(turns: [stubs.answer('Rs 60.')]);
    await open(tester, controller);

    await tester.enterText(find.byType(TextField), 'How much?');
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Rs 60.'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.add_comment_outlined));
    await tester.pumpAndSettle();

    expect(find.text('Rs 60.'), findsNothing);
    expect(find.text('Who owes me money?'), findsOneWidget);
  });

  testWidgets('a saved conversation is there when the screen opens', (
    tester,
  ) async {
    final seed = Conversation(
      store: store,
      conversationId: 'conv-1',
      clock: () => DateTime(2026, 12, 11, 10),
    );
    await seed.addUser('What did I spend on food?');
    await seed.addAssistant('Rs 4,000.');

    await open(
      tester,
      AskController(
        conversation: Conversation(store: store),
        runner: stubs.StubRunner(turns: [stubs.answer('x')]),
      ),
    );

    expect(find.text('What did I spend on food?'), findsOneWidget);
    expect(find.text('Rs 4,000.'), findsOneWidget);
  });
}
