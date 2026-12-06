import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/agent/agent_runner.dart';
import 'package:expense_tracker/services/agent/ask_controller.dart';
import 'package:expense_tracker/services/agent/conversation.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/services/agent/write_gate.dart';
import 'package:expense_tracker/services/speech/speech_transcriber.dart';
import 'package:expense_tracker/widgets/chat/ask_page.dart';
import 'package:expense_tracker/widgets/chat/hold_to_talk_button.dart';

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
    expect(find.textContaining('you can undo anything'), findsOneWidget);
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

  testWidgets('the screen opens on an empty conversation, not the last one', (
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

    // What somebody has in mind when they press the button is the thing
    // they want to ask now, not Tuesday's thread.
    expect(find.text('What did I spend on food?'), findsNothing);
    expect(find.text('Rs 4,000.'), findsNothing);
    expect(find.text('Who owes me money?'), findsOneWidget);
  });

  group('stopping a turn', () {
    /// A controller whose turn will not finish until Stop is pressed.
    (AskController, stubs.StubRunner) heldTurn() {
      final runner = stubs.StubRunner(turns: [stubs.answer('Half an ans')])
        ..holdUntil = Completer<void>();
      return (
        AskController(
          conversation: Conversation(
            store: store,
            conversationId: 'conv-1',
            clock: () => DateTime(2026, 12, 12, 10),
          ),
          runner: runner,
        ),
        runner,
      );
    }

    testWidgets('the send button becomes Stop while a turn runs', (
      tester,
    ) async {
      final (controller, runner) = heldTurn();
      await open(tester, controller);

      expect(find.byTooltip('Send'), findsOneWidget);

      unawaited(controller.send('What did I spend?'));
      await tester.pump();

      // One control in one place: the thing a person reaches for when an
      // answer is going wrong is where Send was.
      expect(find.byTooltip('Send'), findsNothing);
      expect(find.byTooltip('Stop'), findsOneWidget);

      runner.stop();
      await tester.pumpAndSettle();
      expect(find.byTooltip('Send'), findsOneWidget);
    });

    testWidgets('tapping it stops the turn and keeps what arrived', (
      tester,
    ) async {
      final (controller, runner) = heldTurn();
      await open(tester, controller);

      unawaited(controller.send('What did I spend?'));
      await tester.pump();

      await tester.tap(find.byTooltip('Stop'));
      await tester.pumpAndSettle();

      expect(runner.stopped, isTrue);
      expect(find.text('Half an ans'), findsOneWidget);
    });

    testWidgets('while it is stopping the line says so', (tester) async {
      final (controller, runner) = heldTurn();
      // The gap this test is about: the button has been pressed and the
      // loop has not reached its exit yet.
      runner.releaseOnStop = false;
      await open(tester, controller);

      unawaited(controller.send('What did I spend?'));
      await tester.pump();
      expect(find.text('Reading your data'), findsOneWidget);

      controller.stop();
      await tester.pump();

      expect(find.text('Stopping'), findsOneWidget);
      expect(find.byTooltip('Stop'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip('Stop'),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
        reason: 'a second press has nothing left to ask for',
      );

      runner.holdUntil!.complete();
      await tester.pumpAndSettle();
    });
  });

  group('the answer as it is written', () {
    testWidgets('the partial answer is shown, formatted, then replaced', (
      tester,
    ) async {
      final runner = _SlowRunner();
      final controller = AskController(
        conversation: Conversation(
          store: store,
          conversationId: 'conv-1',
          clock: () => DateTime(2026, 12, 12, 10),
        ),
        runner: runner,
      );
      await open(tester, controller);

      final sending = controller.send('How much is left?');
      await tester.pump();

      // Nothing written yet: the spinner stands in.
      expect(find.text('Reading your data'), findsOneWidget);

      runner.write('You have **Rs 1,615**');
      await tester.pump();

      expect(find.text('Reading your data'), findsNothing);
      expect(find.textContaining('**'), findsNothing);
      expect(find.textContaining('Rs 1,615'), findsOneWidget);

      runner.finish('You have **Rs 1,615** left.');
      await sending;
      await tester.pumpAndSettle();

      // One bubble, not the partial and the finished one together.
      expect(find.textContaining('Rs 1,615'), findsOneWidget);
    });
  });

  group('the thread list', () {
    testWidgets('it lists saved conversations and opens one', (tester) async {
      final older = Conversation(
        store: store,
        conversationId: 'conv-1',
        clock: () => DateTime(2026, 12, 11, 10),
      );
      await older.addUser('What did I spend on food?');
      await older.addAssistant('Rs 4,000.');

      final controller = AskController(
        conversation: Conversation(
          store: store,
          conversationId: 'conv-2',
          clock: () => DateTime(2026, 12, 12, 10),
        ),
        runner: stubs.StubRunner(turns: [stubs.answer('Who owes you.')]),
      );
      // Opening the screen starts a thread of its own, so the older one
      // is only reachable from the list — which is what this is about.
      await open(tester, controller);
      expect(controller.conversationId, isNot('conv-1'));
      await controller.send('Who owes me money?');
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Your conversations'));
      await tester.pumpAndSettle();

      expect(find.text('Your conversations'), findsOneWidget);
      expect(find.text('Who owes me money?'), findsWidgets);
      expect(find.text('What did I spend on food?'), findsOneWidget);

      await tester.tap(find.text('What did I spend on food?'));
      await tester.pumpAndSettle();

      expect(controller.conversationId, 'conv-1');
      expect(find.text('Rs 4,000.'), findsOneWidget);
    });

    testWidgets('with nothing saved it says so', (tester) async {
      final controller = controllerWith(turns: [stubs.answer('Rs 60.')]);
      await open(tester, controller);

      await tester.tap(find.byTooltip('Your conversations'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Nothing saved yet'), findsOneWidget);
    });

    testWidgets('a thread can be deleted from the list', (tester) async {
      final controller = controllerWith(turns: [stubs.answer('Rs 4,000.')]);
      await open(tester, controller);
      await controller.send('What did I spend on food?');
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Your conversations'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();

      expect(find.byType(ListTile), findsNothing);
      expect(controller.messages, isEmpty);
    });
  });

  group('a write waiting on a tap', () {
    /// A controller whose runner has one write parked on its gate.
    /// The card is parked **after** the screen opens, because opening it
    /// now starts a conversation of its own and clears whatever the last
    /// one left on the gate.
    (AskController, List<String>, VoidCallback) withPendingWrite({
      Map<String, Object?> preview = const {
        'title': 'Chai',
        'amount': 60,
        'tag_name': 'Food',
        'monthly': false,
      },
      bool throws = false,
    }) {
      final ran = <String>[];
      final runner = stubs.StubRunner(turns: [stubs.answer('Confirm below.')]);
      final controller = AskController(
        conversation: Conversation(
          store: store,
          conversationId: 'conv-1',
          clock: () => DateTime(2026, 12, 12, 10),
        ),
        runner: runner,
      );
      void seed() => runner.gate.offer(
        PendingWrite(
          id: 'w1',
          toolName: 'create_expense',
          title: 'Add an expense',
          preview: preview,
          idempotencyKey: 'conv-1/1/create_expense',
          commit: () async {
            if (throws) throw StateError('disk full');
            ran.add('committed');
            return const WriteOutcome(
              summary: 'Added "Chai" for Rs 60',
              actionId: 'a1',
            );
          },
        ),
      );
      return (controller, ran, seed);
    }

    /// Opens the screen and then parks the card on it, which is the order
    /// the real thing happens in.
    Future<void> openWithCard(
      WidgetTester tester,
      AskController controller,
      VoidCallback seed,
    ) async {
      await open(tester, controller);
      seed();
      await tester.pumpAndSettle();
    }

    testWidgets('the card shows every field, and says nothing is saved', (
      tester,
    ) async {
      final (controller, _, seed) = withPendingWrite();
      await openWithCard(tester, controller, seed);

      expect(find.text('Add an expense'), findsOneWidget);
      expect(find.text('Chai'), findsOneWidget);
      expect(find.text('60'), findsOneWidget);
      expect(find.text('Food'), findsOneWidget);
      // A boolean is spelled out; "false" on a card means nothing to anyone.
      expect(find.text('No'), findsOneWidget);
      expect(find.text('Tag name'), findsOneWidget);
      expect(find.text('Nothing has been saved yet.'), findsOneWidget);
      expect(find.text('Confirm'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
    });

    testWidgets('a bulk card lists its rows instead of counting them', (
      tester,
    ) async {
      final (controller, _, seed) = withPendingWrite(
        preview: const {
          'new_tag': 'Groceries',
          'count': 3,
          'expenses': [
            '2026-12-06 · UPI debit · Rs 416',
            '2026-12-07 · UPI debit · Rs 417',
            '2026-12-08 · Big Bazaar · Rs 1240',
          ],
        },
      );
      await openWithCard(tester, controller, seed);

      expect(find.text('2026-12-06 · UPI debit · Rs 416'), findsOneWidget);
      expect(find.text('2026-12-07 · UPI debit · Rs 417'), findsOneWidget);
      expect(find.text('2026-12-08 · Big Bazaar · Rs 1240'), findsOneWidget);
      expect(find.text('Expenses'), findsOneWidget);
    });

    testWidgets('nothing runs until Confirm is tapped', (tester) async {
      final (controller, ran, seed) = withPendingWrite();
      await openWithCard(tester, controller, seed);

      expect(ran, isEmpty);

      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      expect(ran, ['committed']);
      expect(find.text('Add an expense'), findsNothing);
      expect(find.text('Added "Chai" for Rs 60'), findsWidgets);
      expect(find.text('Undo'), findsOneWidget);
    });

    testWidgets('Cancel runs nothing and the card goes', (tester) async {
      final (controller, ran, seed) = withPendingWrite();
      await openWithCard(tester, controller, seed);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(ran, isEmpty);
      expect(find.text('Add an expense'), findsNothing);
      expect(find.text('Undo'), findsNothing);
      expect(find.textContaining('Not saved'), findsOneWidget);
    });

    testWidgets('a write that fails says so where the card was', (
      tester,
    ) async {
      final (controller, _, seed) = withPendingWrite(throws: true);
      await openWithCard(tester, controller, seed);

      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      expect(find.textContaining('could not be saved'), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
    });
  });

  group('speaking instead of typing', () {
    late _FakeSpeech speech;

    setUp(() => speech = _FakeSpeech());
    tearDown(() => speech.dispose());

    final field = find.byType(TextField);
    final send = find.byIcon(Icons.arrow_upward_rounded);

    Future<AskController> openWithSpeech(
      WidgetTester tester, {
      AgentRunner? runner,
    }) async {
      final controller = runner == null
          ? controllerWith(turns: [stubs.answer('Rs 60.')])
          : AskController(
              conversation: Conversation(
                store: store,
                conversationId: 'conv-1',
                clock: () => DateTime(2026, 12, 12, 10),
              ),
              runner: runner,
            );
      await tester.pumpWidget(
        MaterialApp(
          home: AskPage(controller: controller, transcriber: speech),
        ),
      );
      await tester.pumpAndSettle();
      return controller;
    }

    /// Holds the microphone, lets [what] be heard, and lets go.
    ///
    /// The release matters: while the button is held the orb is animating,
    /// and a tree with a running animation in it never settles.
    Future<void> speak(WidgetTester tester, VoidCallback what) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(HoldToTalkButton)),
      );
      await tester.pump();
      what();
      await tester.pump();
      await gesture.up();
      await tester.pump();
    }

    testWidgets('the composer offers a microphone', (tester) async {
      await openWithSpeech(tester);

      expect(find.byType(HoldToTalkButton), findsOneWidget);
    });

    testWidgets('what is heard goes in the field, not to the model', (
      tester,
    ) async {
      final controller = await openWithSpeech(tester);

      await speak(tester, () => speech.say('what did I spend on food'));

      expect(
        tester.widget<TextField>(field).controller?.text,
        'what did I spend on food',
      );
      expect(
        controller.messages,
        isEmpty,
        reason: 'speech fills the box; only the send button sends',
      );
    });

    testWidgets('a revised guess corrects itself rather than stacking up', (
      tester,
    ) async {
      await openWithSpeech(tester);

      await speak(tester, () {
        speech.say('three');
        speech.say('three fifty');
      });

      expect(tester.widget<TextField>(field).controller?.text, 'three fifty');
    });

    testWidgets('speaking adds to a half-typed question', (tester) async {
      await openWithSpeech(tester);

      await tester.enterText(field, 'and also');
      await tester.pump();

      await speak(tester, () => speech.say('what about rent'));

      expect(
        tester.widget<TextField>(field).controller?.text,
        'and also what about rent',
      );
    });

    testWidgets('the spoken question can be edited before it is sent', (
      tester,
    ) async {
      final controller = await openWithSpeech(tester);

      await speak(
        tester,
        () => speech.say('spend 3500 on food', isFinal: true),
      );

      // The whole point of landing in the field: a mis-heard amount gets
      // corrected by the person who said it, before anything can act on it.
      await tester.enterText(field, 'spend 350 on food');
      await tester.tap(send);
      await tester.pumpAndSettle();

      expect(controller.messages.first.text, 'spend 350 on food');
    });

    testWidgets('a failure is shown where the user is looking', (tester) async {
      await openWithSpeech(tester);

      await speak(
        tester,
        () => speech.fail(
          const SpeechException(
            SpeechFailure.network,
            'Speech recognition needs the network right now.',
          ),
        ),
      );

      expect(
        find.text('Speech recognition needs the network right now.'),
        findsOneWidget,
      );
    });

    testWidgets('a microphone turned off for good offers Settings', (
      tester,
    ) async {
      await openWithSpeech(tester);

      await speak(
        tester,
        () => speech.fail(
          const SpeechException(
            SpeechFailure.permissionPermanentlyDenied,
            'The microphone is turned off for this app.',
          ),
        ),
      );

      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('the microphone is off while a turn is in flight', (
      tester,
    ) async {
      final runner = _SlowRunner();
      await openWithSpeech(tester, runner: runner);

      await tester.enterText(field, 'how much left');
      await tester.tap(send);
      await tester.pump();

      expect(
        tester.widget<HoldToTalkButton>(find.byType(HoldToTalkButton)).enabled,
        isFalse,
        reason: 'two questions at once is not a thing the screen can do',
      );

      runner.finish('Rs 400.');
      await tester.pumpAndSettle();
    });
  });
}

/// A runner that writes when the test tells it to, so the screen can be
/// looked at mid-answer.
class _SlowRunner extends stubs.StubRunner {
  _SlowRunner();

  final _done = Completer<AgentTurn>();
  void Function(String)? _onText;

  void write(String textSoFar) => _onText?.call(textSoFar);

  void finish(String text) => _done.complete(stubs.answer(text));

  @override
  Future<AgentTurn> ask(
    String userText, {
    AgentModelRole? role,
    void Function(String textSoFar)? onText,
  }) {
    asked.add(userText);
    _onText = onText;
    return _done.future;
  }
}

class _FakeSpeech implements SpeechTranscriber {
  final _results = StreamController<SpeechResult>.broadcast();

  void say(String text, {bool isFinal = false}) =>
      _results.add(SpeechResult(text: text, isFinal: isFinal));

  void fail(Object error) => _results.addError(error);

  @override
  bool get isAvailable => true;

  @override
  bool get isListening => false;

  @override
  Stream<SpeechResult> get results => _results.stream;

  @override
  Future<void> start({List<String> contextualPhrases = const []}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {
    if (!_results.isClosed) await _results.close();
  }
}
