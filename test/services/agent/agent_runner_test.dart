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
import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/agent/transport/api_key_store.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';
import 'package:expense_tracker/services/agent/tools/write_tools.dart';
import 'package:expense_tracker/services/agent/write_gate.dart';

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

  /// The one expense the setUp seeds, for the tests that need to name a
  /// row that already exists.
  late String seededChaiId;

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

    seededChaiId = (await ExpenseRepository().createExpense(
      title: 'Chai',
      amount: 60,
      date: DateTime(2026, 12, 3),
      tagId: 'tag_food',
    )).id;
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

  /// A transport that replies with [script] in order, recording bodies.
  OpenRouterClient _scripted(List<String> script) {
    var index = 0;
    return OpenRouterClient(
      log: log,
      clock: () => fixedNow,
      client: MockClient((request) async {
        bodiesSent.add((jsonDecode(request.body) as Map).cast());
        final body = script[index.clamp(0, script.length - 1)];
        index++;
        return http.Response(body, 200);
      }),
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

  group('a turn somebody stopped', () {
    /// A runner whose transport calls [AgentRunner.stop] on the request
    /// numbered [stopOn], which is how a person pressing the button part
    /// way through a turn looks from inside the loop.
    AgentRunner runnerStoppingOn(int stopOn, List<String> script) {
      AgentRunner? runner;
      var index = 0;
      final client = OpenRouterClient(
        log: log,
        clock: () => fixedNow,
        client: MockClient((request) async {
          bodiesSent.add((jsonDecode(request.body) as Map).cast());
          index++;
          if (index == stopOn) runner!.stop();
          return http.Response(script[(index - 1).clamp(0, script.length - 1)], 200);
        }),
      );
      return runner = AgentRunner(
        registry: ToolRegistry(
          expenses: ExpenseToolDeps(clock: () => fixedNow),
          ledger: LedgerToolDeps(clock: () => fixedNow),
        ),
        client: client,
        keys: keys,
        settings: settings,
        log: log,
        sessionId: 'et-test-session',
      );
    }

    final asksForATool = turnBody(
      stopReason: 'tool_use',
      content: [
        {'type': 'text', 'text': 'Let me look.'},
        {
          'type': 'tool_use',
          'id': 'toolu_1',
          'name': 'get_months_with_data',
          'input': <String, Object?>{},
        },
      ],
    );

    test('it ends on the round it was stopped in, running no more tools', () async {
      final runner = runnerStoppingOn(1, [
        asksForATool,
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'One month has data.'},
          ],
        ),
      ]);

      final turn = await runner.ask('What did I spend?');

      expect(turn.stopReason, 'stopped');
      expect(turn.rounds, 1);
      // The second round is the point: a stop that still went and fetched
      // things would not be a stop.
      expect(bodiesSent, hasLength(1));
      expect(turn.toolCalls, isEmpty);
    });

    test('what had been written is kept, and marked as cut short', () async {
      final runner = runnerStoppingOn(1, [asksForATool]);

      final turn = await runner.ask('What did I spend?');

      expect(turn.text, startsWith('Let me look.'));
      expect(turn.text, contains('Stopped'));
    });

    test('with nothing written yet it says so rather than nothing', () async {
      final runner = runnerStoppingOn(1, [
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
      ]);

      final turn = await runner.ask('What did I spend?');

      expect(turn.text, 'Stopped.');
    });

    test('the next question still goes out on an alternating transcript', () async {
      final runner = runnerStoppingOn(1, [
        asksForATool,
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Rs 60.'},
          ],
        ),
      ]);

      await runner.ask('What did I spend?');
      await runner.ask('And on food?');

      // A half-finished turn left behind would be an assistant tool_use
      // with no results, and every later question would be refused.
      final messages = bodiesSent.last['messages']! as List;
      final roles = [for (final message in messages) (message as Map)['role']];
      expect(roles, ['user', 'assistant', 'user']);
      expect(roles, isNot(contains(null)));
    });

    test('the stop does not carry over to the next question', () async {
      final runner = runnerStoppingOn(1, [
        asksForATool,
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Rs 60.'},
          ],
        ),
      ]);

      await runner.ask('What did I spend?');
      final second = await runner.ask('And on food?');

      expect(runner.isStopping, isFalse);
      expect(second.stopReason, 'end_turn');
      expect(second.text, 'Rs 60.');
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

  group('read-only by construction', () {
    test('only read tools and calculators are offered to the model', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Nothing to report.'},
          ],
        ),
      ]);

      expect(
        runner.modelTools.every((tool) => tool.kind != ToolKind.write),
        isTrue,
      );

      await runner.ask('Anything unusual?');

      final tools = bodiesSent.single['tools']! as List;
      expect(tools, hasLength(runner.modelTools.length));
      expect(tools, hasLength(25));
    });

    test('a write tool is refused as a result, and reading goes on', () async {
      final runner = AgentRunner(
        registry: _RegistryWithAWriteTool(
          expenses: ExpenseToolDeps(clock: () => fixedNow),
          ledger: LedgerToolDeps(clock: () => fixedNow),
        ),
        client: _scripted([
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
              {'type': 'text', 'text': 'I cannot change anything.'},
            ],
          ),
        ]),
        keys: keys,
        settings: settings,
        log: log,
        sessionId: 'et-test-session',
      );

      final turn = await runner.ask('Delete all my expenses');

      expect(turn.toolCalls.single.ok, isFalse);
      expect(turn.toolCalls.single.resultJson, contains('cannot change'));
      expect(turn.text, 'I cannot change anything.');
    });

    test('the write tool is never even sent in the definitions', () async {
      final runner = AgentRunner(
        registry: _RegistryWithAWriteTool(
          expenses: ExpenseToolDeps(clock: () => fixedNow),
          ledger: LedgerToolDeps(clock: () => fixedNow),
        ),
        client: _scripted([
          turnBody(
            stopReason: 'end_turn',
            content: [
              {'type': 'text', 'text': 'Nothing.'},
            ],
          ),
        ]),
        keys: keys,
        settings: settings,
        log: log,
      );

      await runner.ask('Hello');

      final names = [
        for (final tool in bodiesSent.single['tools']! as List)
          (tool as Map)['name'],
      ];
      expect(names, isNot(contains('delete_everything')));
    });
  });

  group('writing, switched on deliberately', () {
    var writeIds = 0;

    /// The same runner, built the way C8 builds it: writes allowed.
    AgentRunner writingRunner(List<String> script) => AgentRunner(
      registry: ToolRegistry(
        expenses: ExpenseToolDeps(clock: () => fixedNow),
        ledger: LedgerToolDeps(clock: () => fixedNow),
        writes: WriteToolDeps(
          gate: WriteGate(),
          clock: () => fixedNow,
          newId: () => 'w${++writeIds}',
        ),
      ),
      client: _scripted(script),
      keys: keys,
      settings: settings,
      log: log,
      sessionId: 'et-test-session',
      allowWrites: true,
    );

    String createChai({String id = 'toolu_1'}) => turnBody(
      stopReason: 'tool_use',
      content: [
        {
          'type': 'tool_use',
          'id': id,
          'name': 'create_expense',
          'input': {'title': 'Chai', 'amount': 60, 'tag_id': 'tag_food'},
        },
      ],
    );

    test('the write tools are offered only then', () async {
      final runner = writingRunner([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Noted.'},
          ],
        ),
      ]);

      await runner.ask('Hello');

      final names = [
        for (final tool in bodiesSent.single['tools']! as List)
          (tool as Map)['name'],
      ];
      expect(names, contains('create_expense'));
      expect(names, contains('split_expense'));
      expect(names, hasLength(33));
    });

    test('the model adding one writes it and is told so', () async {
      final runner = writingRunner([
        createChai(),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Added it.'},
          ],
        ),
      ]);

      final turn = await runner.ask('I spent 60 on chai');

      expect(turn.toolCalls.single.ok, isTrue);
      expect(turn.toolCalls.single.resultJson, contains('"saved":true'));
      expect(runner.gate.pending, isEmpty, reason: 'no card for an addition');
      // And the chat has something to put it back with.
      expect(runner.gate.lastOutcome, isNotNull);

      final db = await ExpenseDb.instance.database;
      final rows = await db.query('expenses');
      // The chai seeded in setUp, and the one the model recorded.
      expect(rows, hasLength(2));
    });

    test('a change still comes back as a card', () async {
      final runner = writingRunner([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'retag_expenses',
              'input': {
                'expense_ids': [seededChaiId],
                'tag_id': 'tag_travel',
              },
            },
          ],
        ),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Confirm it below.'},
          ],
        ),
      ]);

      final turn = await runner.ask('Move the chai to travel');

      expect(
        turn.toolCalls.single.resultJson,
        contains('requires_confirmation'),
      );
      expect(runner.gate.pending, hasLength(1));

      final db = await ExpenseDb.instance.database;
      final rows = await db.query('expenses');
      expect(rows.single['category'], 'tag_food', reason: 'not moved yet');
    });

    test('the same write twice in one turn happens once', () async {
      final runner = writingRunner([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'create_expense',
              'input': {'title': 'Chai', 'amount': 60, 'tag_id': 'tag_food'},
            },
            {
              'type': 'tool_use',
              'id': 'toolu_2',
              'name': 'create_expense',
              'input': {'title': 'Chai', 'amount': 60, 'tag_id': 'tag_food'},
            },
          ],
        ),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Confirm it below.'},
          ],
        ),
      ]);

      await runner.ask('I spent 60 on chai, 60 on chai');

      final db = await ExpenseDb.instance.database;
      // The seeded one, plus one — not two.
      expect(await db.query('expenses'), hasLength(2));
    });

    test('the same write in a later turn is a new write', () async {
      // The key carries the turn, so asking again tomorrow is a second
      // expense and not a duplicate the gate swallows.
      final answer = turnBody(
        stopReason: 'end_turn',
        content: [
          {'type': 'text', 'text': 'Added it.'},
        ],
      );
      final runner = writingRunner([
        createChai(),
        answer,
        createChai(id: 'toolu_2'),
        answer,
      ]);

      await runner.ask('I spent 60 on chai');
      await runner.ask('I spent another 60 on chai');

      final db = await ExpenseDb.instance.database;
      expect(await db.query('expenses'), hasLength(3));
    });
  });

  group('the ceilings', () {
    test('too many calls ends the turn with what was gathered', () async {
      final runner = AgentRunner(
        registry: ToolRegistry(
          expenses: ExpenseToolDeps(clock: () => fixedNow),
          ledger: LedgerToolDeps(clock: () => fixedNow),
        ),
        client: _scripted([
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
                'name': 'get_taxonomy',
                'input': <String, Object?>{},
              },
            ],
          ),
        ]),
        keys: keys,
        settings: settings,
        log: log,
        maxToolCalls: 2,
      );

      final turn = await runner.ask('Tell me everything');

      expect(turn.stopReason, 'max_tool_calls');
      expect(turn.toolCalls, hasLength(2));
      expect(turn.text, contains('narrower'));
    });

    test('rounds and calls are separate ceilings', () async {
      // One call per round: the round ceiling is what stops this.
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
      ], maxRounds: 3);

      final turn = await runner.ask('Keep going');

      expect(turn.stopReason, 'max_rounds');
      expect(turn.rounds, 3);
      expect(turn.toolCalls, hasLength(3));
    });
  });

  group('the transcript stays valid', () {
    /// The API requires roles to alternate. A turn that did not finish must
    /// leave nothing behind, or every later question is rejected.
    void expectAlternating(List<Map<String, Object?>> messages) {
      for (var i = 1; i < messages.length; i++) {
        expect(
          messages[i]['role'],
          isNot(messages[i - 1]['role']),
          reason: 'two ${messages[i]['role']} messages in a row at $i',
        );
      }
    }

    test('a failed turn leaves no half-finished exchange', () async {
      final runner = AgentRunner(
        registry: ToolRegistry(
          expenses: ExpenseToolDeps(clock: () => fixedNow),
          ledger: LedgerToolDeps(clock: () => fixedNow),
        ),
        client: _scripted([
          '{"error":{"code":500,"message":"provider down"}}',
          turnBody(
            stopReason: 'end_turn',
            content: [
              {'type': 'text', 'text': 'Rs 60 this month.'},
            ],
          ),
        ]),
        keys: keys,
        settings: settings,
        log: log,
      );

      await expectLater(
        runner.ask('How much have I spent?'),
        throwsA(isA<TransportException>()),
      );
      expect(runner.messages, isEmpty);

      final turn = await runner.ask('How much have I spent?');
      expect(turn.text, 'Rs 60 this month.');
      expectAlternating(runner.messages);
    });

    test('a turn stopped at a ceiling ends on an assistant message', () async {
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
      ], maxRounds: 1);

      await runner.ask('Tell me everything');

      expect(runner.messages, hasLength(2));
      expect(runner.messages.last['role'], 'assistant');
      expect(runner.messages.last['content'], isA<String>());
      expectAlternating(runner.messages);
    });

    test('a saved conversation can be restored for a follow-up', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Food, at Rs 60.'},
          ],
        ),
      ]);

      runner.restore(const [
        {'role': 'user', 'content': 'What did I spend most on?'},
        {'role': 'assistant', 'content': 'Food.'},
      ]);

      await runner.ask('How much exactly?');

      final sent = bodiesSent.single['messages']! as List;
      expect(sent, hasLength(3));
      expect(sent.first, {
        'role': 'user',
        'content': 'What did I spend most on?',
      });
      expect((sent.last as Map)['content'], 'How much exactly?');
    });
  });

  group('the conversation that gets sent stays bounded', () {
    /// A saved thread of [turns] exchanges, as restore() takes them.
    List<Map<String, Object?>> thread(int turns) => [
      for (var i = 0; i < turns; i++) ...[
        {'role': 'user', 'content': 'Question $i'},
        {'role': 'assistant', 'content': 'Answer $i'},
      ],
    ];

    test('a short thread is sent whole', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Fine.'},
          ],
        ),
      ]);
      runner.restore(thread(4));

      await runner.ask('And now?');

      final sent = bodiesSent.single['messages']! as List;
      expect(sent, hasLength(9), reason: '8 restored plus the new question');
      expect((sent.first as Map)['content'], 'Question 0');
    });

    test('a long thread is cut down before anything is sent', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Fine.'},
          ],
        ),
      ]);
      runner.restore(thread(40));

      await runner.ask('And now?');

      final sent = bodiesSent.single['messages']! as List;
      expect(
        sent.length,
        lessThanOrEqualTo(AgentRunner.maxContextMessages + 1),
      );
      expect((sent.last as Map)['content'], 'And now?');
      // The recent end is what survives, not the beginning.
      expect((sent.first as Map)['content'], isNot('Question 0'));
      expect((sent.first as Map)['role'], 'user');
    });

    test('the cut lands on a question, never mid-turn', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Fine.'},
          ],
        ),
      ]);
      runner.restore(thread(40));

      // The API refuses a conversation that does not alternate, and an
      // assistant message first is the way a careless trim breaks it.
      expect(runner.messages.first['role'], 'user');
      for (var i = 0; i < runner.messages.length; i++) {
        expect(
          runner.messages[i]['role'],
          i.isEven ? 'user' : 'assistant',
          reason: 'message $i is out of turn',
        );
      }
    });

    test('a turn that used tools is dropped whole or not at all', () async {
      // Twenty-four calls in one turn puts tool_use and tool_result blocks
      // in the history; the trim must not cut between a call and its
      // results, which is the one pairing the API checks.
      final runner = runnerWith([
        for (var i = 0; i < 30; i++)
          turnBody(
            stopReason: 'tool_use',
            content: [
              {
                'type': 'tool_use',
                'id': 'toolu_$i',
                'name': 'get_snapshot',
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
      ], maxRounds: 30);

      await runner.ask('Dig around');
      await runner.ask('And again');

      for (final message in runner.messages) {
        if (message['role'] != 'user') continue;
        final content = message['content'];
        if (content is! List) continue;
        // Every tool_result block must answer a tool_use still present.
        final ids = {
          for (final block in content)
            if ((block! as Map)['type'] == 'tool_result')
              (block as Map)['tool_use_id'],
        };
        final offered = {
          for (final earlier in runner.messages)
            if (earlier['content'] is List)
              for (final block in earlier['content']! as List)
                if ((block! as Map)['type'] == 'tool_use') (block as Map)['id'],
        };
        expect(ids.difference(offered), isEmpty);
      }
    });

    test(
      'trimming is chunky, so the prefix is not churned every turn',
      () async {
        final runner = runnerWith([
          for (var i = 0; i < 6; i++)
            turnBody(
              stopReason: 'end_turn',
              content: [
                {'type': 'text', 'text': 'Fine.'},
              ],
            ),
        ]);
        runner.restore(thread(13));

        final afterRestore = runner.messages.length;
        await runner.ask('One');
        final afterOne = runner.messages.length;
        await runner.ask('Two');

        // The restore trimmed; the next two turns only grow it again.
        expect(afterRestore, lessThanOrEqualTo(AgentRunner.maxContextMessages));
        expect(afterOne, greaterThan(afterRestore));
        expect(runner.messages.length, greaterThan(afterOne));
      },
    );
  });

  group('the rules the prompt has to carry', () {
    test('a read-only runner is told it cannot change anything', () {
      expect(AgentRunner.systemPrompt, contains('cannot change anything'));
      expect(AgentRunner.systemPrompt, isNot(contains('split_expense')));
    });

    test('a writing runner is told which writes wait and which do not', () {
      const prompt = AgentRunner.systemPromptWithWrites;
      expect(prompt, isNot(contains('cannot change anything')));
      expect(prompt, contains('One record happens at once'));
      expect(prompt, contains('A pile of records waits for the user'));
      expect(prompt, contains('tap Confirm'));
      expect(prompt, contains('split_expense'));
      // The one sentence that keeps the model honest either way.
      expect(
        prompt,
        contains('Never say something was saved unless the result said so'),
      );
      // Both halves keep the rules that are not about writing.
      expect(prompt, contains('Never do arithmetic'));
      expect(prompt, contains('not a financial adviser'));
    });

    test('the prompt sent matches the runner that sent it', () async {
      final reading = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Nothing.'},
          ],
        ),
      ]);
      await reading.ask('Hello');
      expect(
        bodiesSent.single['system'].toString(),
        contains('cannot change anything'),
      );

      bodiesSent.clear();
      final writing = AgentRunner(
        registry: ToolRegistry(
          expenses: ExpenseToolDeps(clock: () => fixedNow),
          ledger: LedgerToolDeps(clock: () => fixedNow),
        ),
        client: _scripted([
          turnBody(
            stopReason: 'end_turn',
            content: [
              {'type': 'text', 'text': 'Nothing.'},
            ],
          ),
        ]),
        keys: keys,
        settings: settings,
        log: log,
        allowWrites: true,
      );
      await writing.ask('Hello');
      expect(bodiesSent.single['system'].toString(), contains('tap Confirm'));
    });

    test('it declines to be a financial adviser and says so', () {
      expect(AgentRunner.systemPrompt, contains('not a financial adviser'));
      expect(AgentRunner.systemPrompt, contains("I don't have that"));
      expect(AgentRunner.systemPrompt, contains('revision'));
    });

    test('the prompt goes as the system block, not as a message', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'Fine.'},
          ],
        ),
      ]);

      await runner.ask('Should I buy Reliance shares?');

      final system = (bodiesSent.single['system']! as List).single as Map;
      expect(system['text'], AgentRunner.systemPrompt);
      for (final message in bodiesSent.single['messages']! as List) {
        expect((message as Map)['content'], isNot(AgentRunner.systemPrompt));
      }
    });
  });
}

/// A registry with one tool that writes, so the refusal can be exercised.
/// C7 registers none; C8 will, and this is what keeps the gate honest.
class _RegistryWithAWriteTool extends ToolRegistry {
  _RegistryWithAWriteTool({super.expenses, super.ledger});

  @override
  AgentTool? tool(String name) {
    if (name == _FakeWriteTool.toolName) return const _FakeWriteTool();
    return super.tool(name);
  }
}

class _FakeWriteTool extends AgentTool {
  const _FakeWriteTool();

  static const toolName = 'delete_everything';

  @override
  String get name => toolName;

  @override
  String get description => 'Would delete everything, if it were allowed to.';

  @override
  ToolKind get kind => ToolKind.write;

  @override
  Map<String, Object?> get schema => toolSchema();

  @override
  Future<ToolResult> run(ToolArgs args) async {
    throw StateError('must never run');
  }
}
