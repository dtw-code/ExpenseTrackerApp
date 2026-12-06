import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/agent_message.dart';
import 'package:expense_tracker/services/agent/agent_runner.dart';
import 'package:expense_tracker/services/agent/ask_controller.dart';
import 'package:expense_tracker/services/agent/conversation.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/agent/transport/api_key_store.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';
import 'package:expense_tracker/services/agent/write_gate.dart';

/// A runner whose answers are decided by the test. The loop itself is
/// covered in `agent_runner_test.dart`; what matters here is what the screen
/// does with a turn.
class StubRunner extends AgentRunner {
  StubRunner({this.turns = const [], this.failure, this.streamInPieces = 0})
    : super(
        keys: ApiKeyStore(store: MemorySecretStore()),
        settings: AgentSettings(store: MemorySettingsStore()),
        log: RequestLog(),
      );

  final List<AgentTurn> turns;
  final TransportException? failure;

  /// How many pieces the answer arrives in, for the screen's sake. Zero
  /// means it lands whole, as most tests want.
  final int streamInPieces;

  final List<String> asked = [];
  final List<Map<String, Object?>> restored = [];

  /// When set, a turn waits on this before answering, so a test can hold
  /// one in flight and press Stop while it is there.
  Completer<void>? holdUntil;

  /// True once the screen has asked this runner to stop.
  bool stopped = false;

  /// Whether [stop] lets the held turn finish. False models the real
  /// gap between pressing Stop and the loop reaching its exit.
  bool releaseOnStop = true;

  @override
  void stop() {
    stopped = true;
    super.stop();
    // The real loop reaches its exit a moment later; here that moment is
    // the turn being released.
    final held = holdUntil;
    if (releaseOnStop && held != null && !held.isCompleted) held.complete();
  }

  @override
  void restore(Iterable<Map<String, Object?>> wireMessages) {
    restored
      ..clear()
      ..addAll(wireMessages);
    super.restore(wireMessages);
  }

  @override
  Future<AgentTurn> ask(
    String userText, {
    AgentModelRole? role,
    void Function(String textSoFar)? onText,
  }) async {
    asked.add(userText);
    final error = failure;
    if (error != null) throw error;

    final held = holdUntil;
    if (held != null) await held.future;

    final turn = turns[(asked.length - 1).clamp(0, turns.length - 1)];
    if (onText != null && streamInPieces > 0) {
      final step = (turn.text.length / streamInPieces).ceil();
      for (var end = step; end < turn.text.length; end += step) {
        onText(turn.text.substring(0, end));
      }
      onText(turn.text);
    }
    return turn;
  }
}

AgentTurn answer(
  String text, {
  List<ToolCallRecord> calls = const [],
  String stopReason = 'end_turn',
}) {
  return AgentTurn(
    text: text,
    toolCalls: calls,
    usage: const TurnUsage(inputTokens: 900, outputTokens: 60),
    rounds: calls.isEmpty ? 1 : 2,
    stopReason: stopReason,
  );
}

ToolCallRecord call(
  String name, {
  Map<String, Object?> arguments = const {},
  String resultJson = '{"ok":true}',
  bool ok = true,
}) {
  return ToolCallRecord(
    name: name,
    arguments: arguments,
    ok: ok,
    elapsed: const Duration(milliseconds: 3),
    resultJson: resultJson,
  );
}

void main() {
  late MemoryMessageStore store;
  var clock = DateTime(2026, 12, 12, 10);

  setUp(() {
    store = MemoryMessageStore();
    clock = DateTime(2026, 12, 12, 10);
  });

  Conversation conversationOn({String? id}) => Conversation(
    store: store,
    conversationId: id,
    clock: () => clock = clock.add(const Duration(seconds: 1)),
  );

  group('opening the screen', () {
    test('it opens on a conversation of its own, not the last one', () async {
      final seed = conversationOn(id: 'conv-1');
      await seed.addUser('What did I spend on food?');
      await seed.addAssistant('Rs 4,000.');

      final runner = StubRunner(turns: [answer('Fine.')]);
      final controller = AskController(
        conversation: conversationOn(),
        runner: runner,
      );

      await controller.load();

      expect(controller.isLoading, isFalse);
      expect(controller.messages, isEmpty);
      expect(controller.conversationId, isNot('conv-1'));
      // Nothing of the old thread is sent with the next question either,
      // which is the half of this that costs money.
      expect(runner.restored, isEmpty);
    });

    test('and the old thread is still there to be opened', () async {
      final seed = conversationOn(id: 'conv-1');
      await seed.addUser('What did I spend on food?');
      await seed.addAssistant('Rs 4,000.');

      final controller = AskController(
        conversation: conversationOn(),
        runner: StubRunner(turns: [answer('Fine.')]),
      );
      await controller.load();

      expect(controller.threads.map((thread) => thread.id),
          contains('conv-1'));

      await controller.openThread('conv-1');
      expect(controller.messages, hasLength(2));
    });

    test('opening and leaving without asking saves nothing', () async {
      final controller = AskController(
        conversation: conversationOn(),
        runner: StubRunner(turns: [answer('Fine.')]),
      );
      await controller.load();

      expect(controller.threads, isEmpty);
    });
  });

  group('stopping a turn', () {
    test('it asks the runner to stop and says so while it does', () async {
      final runner = StubRunner(turns: [answer('Half an ans')])
        ..holdUntil = Completer<void>();
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );

      final turn = controller.send('What did I spend?');
      await Future<void>.delayed(Duration.zero);
      expect(controller.isSending, isTrue);
      expect(controller.isStopping, isFalse);

      controller.stop();
      expect(runner.stopped, isTrue);

      await turn;
      // The flag belongs to the turn it stopped, so the next one starts
      // from a composer that sends rather than one that stops.
      expect(controller.isSending, isFalse);
      expect(controller.isStopping, isFalse);
    });

    test('pressing it twice asks once', () async {
      final runner = StubRunner(turns: [answer('Half an ans')])
        ..holdUntil = Completer<void>();
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );

      final turn = controller.send('What did I spend?');
      await Future<void>.delayed(Duration.zero);
      controller.stop();
      expect(controller.isStopping, isTrue);
      controller.stop();

      await turn;
      expect(controller.messages.last.text, 'Half an ans');
    });

    test('with nothing running it does nothing', () async {
      final runner = StubRunner(turns: [answer('Rs 60.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );

      controller.stop();

      expect(runner.stopped, isFalse);
      expect(controller.isStopping, isFalse);
    });
  });

  group('asking a question', () {
    test('the question is saved before the answer arrives', () async {
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: StubRunner(turns: [answer('Rs 8,450 so far.')]),
      );

      await controller.send('How much this month?');

      expect(controller.messages, hasLength(2));
      expect(controller.messages.first.role, MessageRole.user);
      expect(controller.messages.first.text, 'How much this month?');
      expect(controller.messages.last.text, 'Rs 8,450 so far.');
      expect(controller.failure, isNull);
    });

    test('the tools the answer used are kept with it', () async {
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: StubRunner(
          turns: [
            answer(
              'You are inside the budget.',
              calls: [
                call(
                  'get_budget_status',
                  arguments: {'month': '2026-12'},
                  resultJson: '{"ok":true,"remaining":11549.5}',
                ),
              ],
            ),
          ],
        ),
      );

      await controller.send('Am I inside my budget?');

      final summary = controller.messages.last.toolCalls.single;
      expect(summary.name, 'get_budget_status');
      expect(summary.argumentLine, 'month: 2026-12');
      expect(summary.ok, isTrue);
    });

    test(
      'an answer whose figures are all from tools passes the check',
      () async {
        final controller = AskController(
          conversation: conversationOn(id: 'conv-1'),
          runner: StubRunner(
            turns: [
              answer(
                'You have ₹11,549.50 left.',
                calls: [
                  call(
                    'get_budget_status',
                    resultJson: '{"ok":true,"remaining":11549.5}',
                  ),
                ],
              ),
            ],
          ),
        );

        await controller.send('Am I inside my budget?');

        expect(controller.lastGrounding!.isGrounded, isTrue);
      },
    );

    test('a figure no tool produced is reported, not hidden', () async {
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: StubRunner(
          turns: [
            answer(
              'That is ₹608 a day.',
              calls: [
                call(
                  'get_budget_status',
                  resultJson: '{"ok":true,"remaining":11549.5}',
                ),
              ],
            ),
          ],
        ),
      );

      await controller.send('How much a day can I spend?');

      expect(controller.lastGrounding!.isGrounded, isFalse);
      expect(controller.lastGrounding!.describe(), contains('608'));
      // The answer is still shown: the user decides what to do with it.
      expect(controller.messages.last.text, 'That is ₹608 a day.');
    });

    test(
      'an empty answer is replaced with something a person can read',
      () async {
        final controller = AskController(
          conversation: conversationOn(id: 'conv-1'),
          runner: StubRunner(turns: [answer('   ')]),
        );

        await controller.send('Anything?');

        expect(controller.messages.last.text, contains('Ask again'));
      },
    );

    test('blank input sends nothing', () async {
      final runner = StubRunner(turns: [answer('x')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );

      await controller.send('   ');

      expect(runner.asked, isEmpty);
      expect(controller.messages, isEmpty);
    });
  });

  group('when it cannot be sent', () {
    Future<AskController> failWith(TransportFailure failure) async {
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: StubRunner(failure: TransportException(failure, 'detail')),
      );
      await controller.send('How much this month?');
      return controller;
    }

    test('a dead key sends the user to setup, not to a retry', () async {
      final controller = await failWith(TransportFailure.unauthorized);

      expect(controller.blocker, AskBlocker.needsKey);
      expect(controller.failure, isNotNull);
      expect(controller.failure, isNot(contains('Exception')));
    });

    test('on-device-only is the user\'s own choice, named as such', () async {
      final controller = await failWith(TransportFailure.onDeviceOnly);
      expect(controller.blocker, AskBlocker.onDeviceOnly);
    });

    test('a policy refusal points at the setting, not at a retry', () async {
      final controller = await failWith(TransportFailure.noProviderForPolicy);

      expect(controller.blocker, AskBlocker.dataPolicy);
      expect(controller.blocker, isNot(AskBlocker.retryable));
      expect(controller.failure, contains('data policy'));
    });

    test('a spent budget is its own blocker', () async {
      final controller = await failWith(TransportFailure.budgetSpent);
      expect(controller.blocker, AskBlocker.budgetSpent);
    });

    test('offline and server trouble are worth another go', () async {
      expect(
        (await failWith(TransportFailure.offline)).blocker,
        AskBlocker.retryable,
      );
      expect(
        (await failWith(TransportFailure.server)).blocker,
        AskBlocker.retryable,
      );
      expect(
        (await failWith(TransportFailure.rateLimited)).blocker,
        AskBlocker.retryable,
      );
    });

    test(
      'every transport failure reaches the screen as something to do',
      () async {
        // Exhaustive on purpose. A failure added to the transport that
        // nobody wired to a blocker would reach the user as a message with
        // no way out of it, and this is where that shows.
        for (final failure in TransportFailure.values) {
          final controller = await failWith(failure);
          expect(controller.blocker, isNotNull, reason: failure.name);
          expect(controller.failure, isNotNull, reason: failure.name);
          expect(
            controller.failure,
            isNot(contains('Exception')),
            reason: failure.name,
          );
          // The question is still there to retry or to re-read.
          expect(controller.messages.last.role, MessageRole.user);
        }
      },
    );

    test('the question stays on screen after a failure', () async {
      final controller = await failWith(TransportFailure.offline);

      expect(controller.messages, hasLength(1));
      expect(controller.messages.single.text, 'How much this month?');
    });

    test('retrying does not ask the user to type it again', () async {
      final runner = _FailThenAnswer();
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );

      await controller.send('How much this month?');
      expect(controller.failure, isNotNull);

      await controller.retryLast();

      expect(runner.asked, ['How much this month?', 'How much this month?']);
      expect(controller.failure, isNull);
      expect(controller.messages, hasLength(2));
      expect(controller.messages.last.text, 'Rs 8,450 so far.');
    });

    test('retrying with nothing to retry does nothing', () async {
      final runner = StubRunner(turns: [answer('x')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );

      await controller.retryLast();

      expect(runner.asked, isEmpty);
    });
  });

  test(
    'a new conversation clears the screen, the model and the failure',
    () async {
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: StubRunner(
          failure: const TransportException(TransportFailure.offline, 'x'),
        ),
      );
      await controller.send('How much this month?');
      expect(controller.failure, isNotNull);

      await controller.startNew();

      expect(controller.messages, isEmpty);
      expect(controller.failure, isNull);
      expect(controller.blocker, isNull);
      expect(controller.lastGrounding, isNull);
    },
  );

  test('listeners fire, so the screen can follow a turn', () async {
    final controller = AskController(
      conversation: conversationOn(id: 'conv-1'),
      runner: StubRunner(turns: [answer('Done.')]),
    );
    var notifications = 0;
    controller.addListener(() => notifications++);

    await controller.send('Question?');

    // Sending, the question landing, the answer landing, and done.
    expect(notifications, greaterThanOrEqualTo(3));
  });
  group('the answer as it arrives', () {
    test('the partial answer is published, then cleared', () async {
      final seen = <String>[];
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: StubRunner(
          turns: [answer('You have Rs 1,615 left.')],
          streamInPieces: 4,
        ),
      );
      controller.addListener(() {
        if (controller.streamingText.isNotEmpty) {
          seen.add(controller.streamingText);
        }
      });

      await controller.send('How much is left?');

      expect(seen, isNotEmpty);
      expect(seen.last, 'You have Rs 1,615 left.');
      // Each one a prefix of the next: the screen never un-writes a word.
      for (var i = 1; i < seen.length; i++) {
        expect(seen[i], startsWith(seen[i - 1]));
      }
      // Once the real message lands the partial has to go, or the answer
      // shows twice.
      expect(controller.streamingText, isEmpty);
      expect(controller.messages.last.text, 'You have Rs 1,615 left.');
    });

    test('a turn that fails leaves no half-written answer behind', () async {
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: StubRunner(
          failure: const TransportException(
            TransportFailure.offline,
            'no route',
          ),
        ),
      );

      await controller.send('How much is left?');

      expect(controller.streamingText, isEmpty);
      expect(controller.failure, isNotNull);
    });
  });

  group('threads', () {
    test('the list is titled by each thread\'s first question', () async {
      final first = conversationOn(id: 'conv-1');
      await first.addUser('What did I spend on food?');
      await first.addAssistant('Rs 4,000.');
      final second = conversationOn(id: 'conv-2');
      await second.addUser('Who owes me money?');

      final controller = AskController(
        conversation: conversationOn(id: 'conv-2'),
        runner: StubRunner(turns: [answer('Fine.')]),
      );
      await controller.refreshThreads();

      expect(controller.threads.map((thread) => thread.title), [
        'Who owes me money?',
        'What did I spend on food?',
      ]);
      expect(controller.threads.first.messageCount, 1);
    });

    test('opening one swaps the screen and what the model is told', () async {
      final other = conversationOn(id: 'conv-2');
      await other.addUser('Who owes me money?');
      await other.addAssistant('Ramesh owes you Rs 2,000.');

      final runner = StubRunner(turns: [answer('Fine.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );
      await controller.send('What did I spend on food?');

      await controller.openThread('conv-2');

      expect(controller.conversationId, 'conv-2');
      expect(controller.messages.first.text, 'Who owes me money?');
      expect(runner.restored, hasLength(2));
      expect(runner.restored.first['content'], 'Who owes me money?');
    });

    test('two threads never see each other\'s messages', () async {
      final runner = StubRunner(turns: [answer('Rs 4,000.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );
      await controller.send('What did I spend on food?');

      await controller.startNew();
      await controller.send('Who owes me money?');

      expect(controller.messages, hasLength(2));
      expect(
        controller.messages.map((message) => message.text),
        isNot(contains('What did I spend on food?')),
      );

      await controller.openThread('conv-1');
      expect(controller.messages.first.text, 'What did I spend on food?');
    });

    test(
      'a new thread is in the list once it has been asked something',
      () async {
        final controller = AskController(
          conversation: conversationOn(id: 'conv-1'),
          runner: StubRunner(turns: [answer('Rs 4,000.')]),
        );

        await controller.refreshThreads();
        expect(controller.threads, isEmpty);

        await controller.send('What did I spend on food?');
        expect(controller.threads, hasLength(1));
        expect(controller.threads.single.title, 'What did I spend on food?');
      },
    );

    test(
      'deleting the open thread leaves an empty screen, not a ghost',
      () async {
        final controller = AskController(
          conversation: conversationOn(id: 'conv-1'),
          runner: StubRunner(turns: [answer('Rs 4,000.')]),
        );
        await controller.send('What did I spend on food?');

        await controller.deleteThread('conv-1');

        expect(controller.messages, isEmpty);
        expect(controller.threads, isEmpty);
        expect(controller.conversationId, isNot('conv-1'));
      },
    );

    test('deleting another thread leaves this one alone', () async {
      final other = conversationOn(id: 'conv-2');
      await other.addUser('Who owes me money?');

      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: StubRunner(turns: [answer('Rs 4,000.')]),
      );
      await controller.send('What did I spend on food?');

      await controller.deleteThread('conv-2');

      expect(controller.conversationId, 'conv-1');
      expect(controller.messages, hasLength(2));
      expect(controller.threads.map((thread) => thread.id), ['conv-1']);
    });

    test('opening the thread already open does nothing', () async {
      final runner = StubRunner(turns: [answer('Rs 4,000.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );
      await controller.send('What did I spend on food?');
      runner.restored.clear();

      await controller.openThread('conv-1');

      expect(runner.restored, isEmpty);
      expect(controller.messages, hasLength(2));
    });
  });

  group('a write waiting on the user', () {
    /// Parks a write on the runner's gate, the way a write tool would.
    PendingWrite pending(
      WriteGate gate, {
      String id = 'w1',
      required Future<WriteOutcome> Function() commit,
    }) {
      return gate.offer(
        PendingWrite(
          id: id,
          toolName: 'create_expense',
          title: 'Add an expense',
          preview: const {'title': 'Chai', 'amount': 60},
          idempotencyKey: 'conv-1/1/create_expense/$id',
          commit: commit,
        ),
      );
    }

    test('it shows on the screen and nothing has run', () async {
      var ran = false;
      final runner = StubRunner(turns: [answer('Confirm it below.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );
      pending(
        runner.gate,
        commit: () async {
          ran = true;
          return const WriteOutcome(summary: 'Added "Chai"');
        },
      );

      expect(controller.pendingWrites, hasLength(1));
      expect(controller.pendingWrites.single.preview['amount'], 60);
      expect(ran, isFalse);
      expect(controller.lastWrite, isNull);
    });

    test('confirming runs it and says so in the transcript', () async {
      var ran = 0;
      final runner = StubRunner(turns: [answer('Confirm it below.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );
      pending(
        runner.gate,
        commit: () async {
          ran++;
          return const WriteOutcome(summary: 'Added "Chai"', actionId: 'a1');
        },
      );

      await controller.confirmWrite('w1');

      expect(ran, 1);
      expect(controller.pendingWrites, isEmpty);
      expect(controller.lastWrite?.actionId, 'a1');
      expect(controller.messages.single.text, 'Added "Chai"');
      expect(controller.messages.single.role, MessageRole.assistant);
    });

    test('confirming the same card twice runs it once', () async {
      var ran = 0;
      final runner = StubRunner(turns: [answer('Confirm it below.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );
      pending(
        runner.gate,
        commit: () async {
          ran++;
          return const WriteOutcome(summary: 'Added "Chai"', actionId: 'a1');
        },
      );

      await controller.confirmWrite('w1');
      await controller.confirmWrite('w1');

      expect(ran, 1, reason: 'the second tap has nothing to commit');
    });

    test('cancelling runs nothing and records that it did not', () async {
      var ran = false;
      final runner = StubRunner(turns: [answer('Confirm it below.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );
      pending(
        runner.gate,
        commit: () async {
          ran = true;
          return const WriteOutcome(summary: 'Added "Chai"');
        },
      );

      await controller.cancelWrite('w1');

      expect(ran, isFalse);
      expect(controller.pendingWrites, isEmpty);
      expect(controller.lastWrite, isNull);
      expect(controller.messages.single.text, contains('Not saved'));
    });

    test('a write that throws is said out loud, not swallowed', () async {
      final runner = StubRunner(turns: [answer('Confirm it below.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );
      pending(runner.gate, commit: () async => throw StateError('disk full'));

      await controller.confirmWrite('w1');

      expect(controller.failure, contains('could not be saved'));
      expect(controller.lastWrite, isNull);
    });

    test('starting a new conversation drops a card nobody answered', () async {
      final runner = StubRunner(turns: [answer('Confirm it below.')]);
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: runner,
      );
      pending(
        runner.gate,
        commit: () async => const WriteOutcome(summary: 'Added "Chai"'),
      );

      await controller.startNew();

      expect(controller.pendingWrites, isEmpty);
    });

    test('an undo with nothing to undo does nothing', () async {
      final controller = AskController(
        conversation: conversationOn(id: 'conv-1'),
        runner: StubRunner(turns: [answer('Fine.')]),
      );

      await controller.undoLastWrite();

      expect(controller.messages, isEmpty);
      expect(controller.undoMessage, isNull);
    });
  });
}

/// Fails the first question and answers the second.
class _FailThenAnswer extends StubRunner {
  _FailThenAnswer();

  @override
  Future<AgentTurn> ask(
    String userText, {
    AgentModelRole? role,
    void Function(String textSoFar)? onText,
  }) async {
    asked.add(userText);
    if (asked.length == 1) {
      throw const TransportException(TransportFailure.offline, 'no route');
    }
    return answer('Rs 8,450 so far.');
  }
}
