import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/services/agent/agent_runner.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/agent/transport/api_key_store.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';

/// The loop, end to end, against a scripted transport and a real database.
/// The tools really run; only the network is fake.
final fixedNow = DateTime(2026, 12, 12, 12);

String turnBody({
  required String stopReason,
  required List<Map<String, Object?>> content,
  int inputTokens = 1000,
  int outputTokens = 50,
}) {
  return jsonEncode({
    'id': 'msg_x',
    'type': 'message',
    'role': 'assistant',
    'model': 'anthropic/claude-haiku-5.5',
    'content': content,
    'stop_reason': stopReason,
    'usage': {
      'input_tokens': inputTokens,
      'output_tokens': outputTokens,
      'cache_read_input_tokens': 800,
      'cost': 0.001,
    },
  });
}

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory tempDir;
  late RequestLog log;
  late AgentSettings settings;
  late ApiKeyStore keys;
  late List<Map<String, Object?>> bodiesSent;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_runner');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    log = RequestLog();
    settings = AgentSettings();
    keys = ApiKeyStore(
      store: MemorySecretStore(),
      client: MockClient((_) async => http.Response('{}', 200)),
    );
    await keys.save('sk-or-v1-0123456789abcdef');
    bodiesSent = [];

    await ExpenseRepository().createExpense(
      title: 'Chai',
      amount: 60,
      date: DateTime(2026, 12, 3),
      tagId: 'tag_food',
    );
  });

  tearDown(() async {
    await ExpenseDb.instance.configure();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows may still hold the file; the temp dir is disposable.
    }
  });

  /// Builds a runner whose transport replies with [script] in order.
  AgentRunner runnerWith(List<String> script, {int maxRounds = 8}) {
    var index = 0;
    final client = OpenRouterClient(
      log: log,
      clock: () => fixedNow,
      client: MockClient((request) async {
        bodiesSent.add((jsonDecode(request.body) as Map).cast());
        final body = script[index.clamp(0, script.length - 1)];
        index++;
        return http.Response(body, 200);
      }),
    );

    return AgentRunner(
      registry: ToolRegistry(
        expenses: ExpenseToolDeps(clock: () => fixedNow),
        ledger: LedgerToolDeps(clock: () => fixedNow),
      ),
      client: client,
      keys: keys,
      settings: settings,
      log: log,
      sessionId: 'et-test-session',
      maxRounds: maxRounds,
    );
  }

  group('a turn with no tools', () {
    test('answers in one round and reports usage', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'You have spent Rs 60 this month.'},
          ],
        ),
      ]);

      final turn = await runner.ask('How much have I spent?');

      expect(turn.rounds, 1);
      expect(turn.text, 'You have spent Rs 60 this month.');
      expect(turn.toolCalls, isEmpty);
      expect(turn.usage.inputTokens, 1000);
      expect(turn.usage.cacheReadTokens, 800);
      expect(turn.usage.costUsd, 0.001);
      expect(runner.tokensSpent, 1050);
    });

    test('the system prompt is not in the conversation', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'ok'},
          ],
        ),
      ]);
      await runner.ask('hello');

      // It belongs in the cached prefix, sent as `system`, so that the
      // conversation can grow without disturbing it.
      expect(bodiesSent.single['system'], isA<List<Object?>>());
      for (final message in runner.messages) {
        expect(message['role'], isNot('system'));
      }
    });
  });

  group('a turn that uses tools', () {
    test('runs the tool for real and comes back with an answer', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'get_months_with_data',
              'input': <String, Object?>{},
            },
          ],
        ),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'One month has data.'},
          ],
        ),
      ]);

      final turn = await runner.ask('Which months have data?');

      expect(turn.rounds, 2);
      expect(turn.text, 'One month has data.');
      expect(turn.toolCalls, hasLength(1));
      expect(turn.toolCalls.single.name, 'get_months_with_data');
      expect(turn.toolCalls.single.ok, isTrue);
      // Two rounds of usage, accumulated.
      expect(turn.usage.inputTokens, 2000);
      expect(runner.tokensSpent, 2100);

      // The real tool really ran: the result carries the seeded month.
      final results = bodiesSent.last['messages']! as List;
      final toolResult =
          ((results.last as Map)['content']! as List).single as Map;
      expect(toolResult['type'], 'tool_result');
      expect(toolResult['tool_use_id'], 'toolu_1');
      expect(toolResult['content'], contains('2026-12'));
    });

    test(
      'every result of one turn goes back in a single user message',
      () async {
        final runner = runnerWith([
          turnBody(
            stopReason: 'tool_use',
            content: [
              {
                'type': 'tool_use',
                'id': 'toolu_1',
                'name': 'get_months_with_data',
                'input': <String, Object?>{},
              },
              {
                'type': 'tool_use',
                'id': 'toolu_2',
                'name': 'get_snapshot',
                'input': <String, Object?>{},
              },
              {
                'type': 'tool_use',
                'id': 'toolu_3',
                'name': 'get_people',
                'input': <String, Object?>{},
              },
            ],
          ),
          turnBody(
            stopReason: 'end_turn',
            content: [
              {'type': 'text', 'text': 'Done.'},
            ],
          ),
        ]);

        final turn = await runner.ask('Give me everything');
        expect(turn.toolCalls, hasLength(3));

        // Splitting results across messages teaches the model to stop calling
        // tools in parallel, so this is the assertion that matters.
        final messages = bodiesSent.last['messages']! as List;
        final userMessages = messages
            .where((message) => (message as Map)['role'] == 'user')
            .toList();
        expect(userMessages, hasLength(2)); // the question, then the results

        final blocks = (userMessages.last as Map)['content']! as List;
        expect(blocks, hasLength(3));
        expect(blocks.map((block) => (block as Map)['tool_use_id']), [
          'toolu_1',
          'toolu_2',
          'toolu_3',
        ]);
      },
    );

    test('a refused tool comes back as a result the model can read', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'query_expenses',
              'input': <String, Object?>{'from': 'last tuesday'},
            },
          ],
        ),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Let me try a real date.'},
          ],
        ),
      ]);

      final turn = await runner.ask('What did I spend last Tuesday?');

      expect(turn.toolCalls.single.ok, isFalse);
      final blocks =
          ((bodiesSent.last['messages']! as List).last as Map)['content']!
              as List;
      final result = (blocks.single as Map).cast<String, Object?>();
      expect(result['is_error'], isTrue);
      expect(result['content'], contains('invalid_argument'));
      expect(result['content'], contains('from'));
      // The turn still finished: a refusal is data, not a crash.
      expect(turn.text, 'Let me try a real date.');
    });

    test('an invented tool name is answered, not thrown', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'delete_everything',
              'input': <String, Object?>{},
            },
          ],
        ),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'I cannot do that.'},
          ],
        ),
      ]);

      final turn = await runner.ask('delete it all');
      expect(turn.toolCalls.single.ok, isFalse);
      final blocks =
          ((bodiesSent.last['messages']! as List).last as Map)['content']!
              as List;
      expect((blocks.single as Map)['content'], contains('unknown_tool'));
    });

    test('a model that never stops calling tools is capped', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_loop',
              'name': 'get_months_with_data',
              'input': <String, Object?>{},
            },
          ],
        ),
      ], maxRounds: 3);

      final turn = await runner.ask('loop forever');

      expect(turn.rounds, 3);
      expect(turn.stopReason, 'max_rounds');
      expect(turn.toolCalls, hasLength(3));
      expect(turn.text, contains('narrower'));
    });
  });

  group('what stops a request leaving', () {
    test('on-device-only sends nothing at all', () async {
      await settings.setOnDeviceOnly(true);
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'should never be reached'},
          ],
        ),
      ]);

      await expectLater(
        runner.ask('anything'),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.onDeviceOnly,
          ),
        ),
      );

      expect(bodiesSent, isEmpty);
      expect(log.isEmpty, isTrue);
    });

    test('no key means setup, and still nothing sent', () async {
      await keys.remove();
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'x'},
          ],
        ),
      ]);

      await expectLater(
        runner.ask('anything'),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.unauthorized,
          ),
        ),
      );
      expect(bodiesSent, isEmpty);
    });

    test('a spent token budget stops the next turn', () async {
      // One turn of the script costs 1050 tokens, so a 1000 budget is gone
      // after it. The budget stops the turn after, not the turn that spends
      // it: nothing knows a turn's cost until it has run.
      await settings.setTokenBudget(1000);
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'first answer'},
          ],
        ),
      ]);

      // 1050 tokens: inside the budget.
      await runner.ask('first question');
      expect(runner.tokensSpent, 1050);

      await expectLater(
        runner.ask('second question'),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.budgetSpent,
          ),
        ),
      );
      expect(bodiesSent, hasLength(1));
    });

    test('reset clears the conversation and the spend', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'ok'},
          ],
        ),
      ]);

      await runner.ask('hello');
      expect(runner.messages, isNotEmpty);

      runner.reset();
      expect(runner.messages, isEmpty);
      expect(runner.tokensSpent, 0);
    });
  });

  group('choosing a model', () {
    test('a lookup goes to the fast model at low effort', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'ok'},
          ],
        ),
      ]);

      await runner.ask('how much did I spend on groceries in November?');

      expect(bodiesSent.single['model'], AgentSettings.defaultFastModel);
      expect((bodiesSent.single['output_config']! as Map)['effort'], 'low');
    });

    test(
      'a question asking for judgement goes to the planning model',
      () async {
        final runner = runnerWith([
          turnBody(
            stopReason: 'end_turn',
            content: [
              {'type': 'text', 'text': 'ok'},
            ],
          ),
        ]);

        await runner.ask('can I afford a 20k laptop this month?');

        expect(bodiesSent.single['model'], AgentSettings.defaultPlanningModel);
        expect((bodiesSent.single['output_config']! as Map)['effort'], 'high');
      },
    );

    test('a model id set on the device overrides the default', () async {
      await settings.setModelFor(
        AgentModelRole.fast,
        'anthropic/claude-sonnet-5.5',
      );
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'ok'},
          ],
        ),
      ]);

      await runner.ask('list my months');
      expect(bodiesSent.single['model'], 'anthropic/claude-sonnet-5.5');
    });

    test('an explicit role wins over the guess', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'ok'},
          ],
        ),
      ]);

      await runner.ask('can I afford this?', role: AgentModelRole.fast);
      expect(bodiesSent.single['model'], AgentSettings.defaultFastModel);
    });
  });

  group('the payload policy', () {
    test('the opening request carries no expense rows', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'ok'},
          ],
        ),
      ]);

      await runner.ask('how am I doing?');
      final body = jsonEncode(bodiesSent.single);

      // The seeded expense exists, but nothing has asked for it: the first
      // request is instructions, tool definitions and the question.
      expect(body, isNot(contains('Chai')));
      expect(body, contains('get_snapshot'));
    });

    test('rows leave only once a tool returns them', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'query_expenses',
              'input': <String, Object?>{
                'from': '2026-12-01',
                'to': '2026-12-31',
              },
            },
          ],
        ),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Rs 60 on chai.'},
          ],
        ),
      ]);

      await runner.ask('list my expenses');

      expect(jsonEncode(bodiesSent.first), isNot(contains('Chai')));
      // The model asked for them, so now they go — and the privacy screen
      // holds the payload that proves it.
      expect(jsonEncode(bodiesSent.last), contains('Chai'));
      expect(log.last!.body, isNot(contains('sk-or-v1')));
    });
  });

  group('the self test', () {
    test('one round trip calling one trivial tool', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'get_months_with_data',
              'input': <String, Object?>{},
            },
          ],
        ),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': '1 month has data.'},
          ],
        ),
      ]);

      final answer = await runner.selfTest();

      expect(answer, '1 month has data.');
      expect(bodiesSent, hasLength(2));
      expect(log.entries, hasLength(2));
      expect(log.last!.cacheHit, isTrue);
    });
  });
}
