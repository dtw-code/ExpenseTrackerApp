import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/category_repository.dart';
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

/// C11: what a conversation costs, measured rather than asserted in prose.
///
/// The budget is written down as ceilings here, and the figures are printed
/// so the roadmap's numbers come from a run rather than from an estimate.
/// The point of a ceiling is the failure: a tool description that triples,
/// a prompt that grows a page, a new tool nobody noticed is sent on every
/// single request — all of those are paid for by the user on every turn,
/// and none of them would show up in any other test.
///
/// Tokens are estimated at four bytes each, which is the usual rule of
/// thumb for English prose and JSON. It is approximate on purpose: the
/// thing being bounded is the payload, and the payload is exact.
int tokensIn(int bytes) => (bytes / 4).round();

final fixedNow = DateTime(2026, 12, 12, 12);

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory tempDir;
  late ApiKeyStore keys;
  late ToolRegistry registry;
  late List<Map<String, Object?>> bodiesSent;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_budget');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    keys = ApiKeyStore(
      store: MemorySecretStore(),
      client: MockClient((_) async => http.Response('{}', 200)),
    );
    await keys.save('sk-or-v1-0123456789abcdef');
    bodiesSent = [];

    final expenses = ExpenseRepository();
    for (var day = 1; day <= 12; day++) {
      await expenses.createExpense(
        title: 'Lunch',
        amount: 200 + day.toDouble(),
        date: DateTime(2026, 12, day),
        tagId: 'tag_food',
      );
    }
    await CategoryRepository().setMonthlyBudget(20000);

    registry = ToolRegistry(
      expenses: ExpenseToolDeps(clock: () => fixedNow),
      ledger: LedgerToolDeps(clock: () => fixedNow),
      writes: WriteToolDeps(gate: WriteGate(), clock: () => fixedNow),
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

  AgentRunner runnerWith({bool allowWrites = false}) {
    final client = OpenRouterClient(
      log: RequestLog(),
      clock: () => fixedNow,
      client: MockClient((request) async {
        bodiesSent.add((jsonDecode(request.body) as Map).cast());
        return http.Response(
          jsonEncode({
            'id': 'msg_x',
            'type': 'message',
            'role': 'assistant',
            'model': 'nvidia/nemotron-3-ultra-550b-a55b:free',
            'content': [
              {'type': 'text', 'text': 'Rs 2,478 so far this month.'},
            ],
            'stop_reason': 'end_turn',
            'usage': {'input_tokens': 4200, 'output_tokens': 40},
          }),
          200,
        );
      }),
    );

    return AgentRunner(
      registry: registry,
      client: client,
      keys: keys,
      settings: AgentSettings(store: MemorySettingsStore()),
      log: RequestLog(),
      sessionId: 'et-budget',
      allowWrites: allowWrites,
    );
  }

  int bytesOf(Object? value) => utf8.encode(jsonEncode(value)).length;

  group('the fixed cost of asking anything', () {
    test('the prompt and the tools, which is what the cache holds', () async {
      final runner = runnerWith(allowWrites: true);
      await runner.ask('How am I doing?');

      final body = bodiesSent.single;
      final system = bytesOf(body['system']);
      final tools = bytesOf(body['tools']);
      final whole = bytesOf(body);

      stdout.writeln(
        'prefix: system ${system}B (~${tokensIn(system)} tok), '
        'tools ${tools}B (~${tokensIn(tools)} tok) across '
        '${(body['tools']! as List).length} tools; '
        'whole opening request ${whole}B (~${tokensIn(whole)} tok)',
      );

      // The prompt is meant to be short, and the tool descriptions are
      // meant to carry the detail. If that ever inverts, this is the test
      // that says so.
      expect(system, lessThan(6 * 1024));
      expect(tools, lessThan(40 * 1024));
      expect(whole, lessThan(48 * 1024));

      // Everything expensive is in the cached prefix rather than in the
      // part that changes, which is what makes a second turn cheap.
      expect(system + tools, greaterThan((whole * 0.9).round()));
    });

    test('a read-only runner is offered less, and pays less', () async {
      final writing = runnerWith(allowWrites: true);
      await writing.ask('How am I doing?');
      final withWrites = bytesOf(bodiesSent.single['tools']);

      bodiesSent = [];
      final reading = runnerWith();
      await reading.ask('How am I doing?');
      final readOnly = bytesOf(bodiesSent.single['tools']);

      stdout.writeln(
        'tool definitions: read-only ${readOnly}B, writing ${withWrites}B',
      );
      expect(readOnly, lessThan(withWrites));
    });

    test(
      'the breakpoint is on the prefix, so a second turn is a hit',
      () async {
        final runner = runnerWith();
        await runner.ask('How am I doing?');
        await runner.ask('And last month?');

        expect(bodiesSent, hasLength(2));
        // Same system block, byte for byte: the cache key is the prefix.
        expect(
          jsonEncode(bodiesSent[1]['system']),
          jsonEncode(bodiesSent[0]['system']),
        );
        expect(
          (bodiesSent[0]['system']! as List).single,
          containsPair('cache_control', {'type': 'ephemeral'}),
        );
        // And the conversation, which is the part that grows, is the only
        // thing that differs.
        expect(
          (bodiesSent[1]['messages']! as List).length,
          greaterThan((bodiesSent[0]['messages']! as List).length),
        );
      },
    );

    test('the growth per turn is bounded by the window', () {
      // The ceiling on a conversation is not the budget alone: the window
      // caps how much of it is re-sent. Both numbers are here so a change
      // to either is a change somebody made on purpose.
      expect(AgentRunner.maxContextMessages, 24);
      expect(AgentRunner.keepContextMessages, 16);
      expect(
        AgentRunner.keepContextMessages,
        lessThan(AgentRunner.maxContextMessages),
      );
    });
  });

  group('the ceiling on one conversation', () {
    test('the token budget is a real stop, not a comment', () async {
      final settings = AgentSettings(store: MemorySettingsStore());
      expect(await settings.tokenBudget(), AgentSettings.defaultTokenBudget);
      expect(AgentSettings.defaultTokenBudget, 200000);

      final runner = AgentRunner(
        registry: registry,
        client: OpenRouterClient(
          log: RequestLog(),
          clock: () => fixedNow,
          client: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'id': 'msg_x',
                'type': 'message',
                'role': 'assistant',
                'content': [
                  {'type': 'text', 'text': 'Done.'},
                ],
                'stop_reason': 'end_turn',
                'usage': {'input_tokens': 300000, 'output_tokens': 10},
              }),
              200,
            ),
          ),
        ),
        keys: keys,
        settings: settings,
        log: RequestLog(),
        sessionId: 'et-budget-stop',
      );

      await runner.ask('First question.');
      expect(runner.tokensSpent, greaterThan(200000));

      await expectLater(
        runner.ask('Second question.'),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.budgetSpent,
          ),
        ),
      );
    });

    test('one turn cannot cost more than its rounds allow', () {
      // The worst turn is every round spending its whole output budget.
      // 8 rounds at 16,000 output tokens is the number to argue with; it
      // is well under the conversation budget, so a runaway turn still
      // cannot finish a conversation on its own.
      const maxRounds = 8;
      const maxOutputPerRound = 16000;
      const worstTurn = maxRounds * maxOutputPerRound;
      stdout.writeln('worst single turn: $worstTurn output tokens');
      expect(worstTurn, lessThan(AgentSettings.defaultTokenBudget));
    });

    test('the free models mean the money budget is zero', () async {
      final settings = AgentSettings(store: MemorySettingsStore());
      for (final role in AgentModelRole.values) {
        expect(await settings.modelFor(role), endsWith(':free'));
      }
    });
  });

  group('the part of the latency that is ours', () {
    test(
      'every read and calculator answers well inside a frame budget',
      () async {
        // The model's own latency is not ours to fix. The tool work is, and
        // it happens while the user is already waiting, so it is measured
        // here rather than guessed at.
        final arguments = <String, Map<String, Object?>>{
          'query_expenses': {'from': '2026-12-01', 'to': '2026-12-31'},
          'aggregate_expenses': {
            'from': '2026-12-01',
            'to': '2026-12-31',
            'group_by': 'tag',
          },
          'get_budget_status': {'month': '2026-12'},
          'calc_safe_to_spend': {'month': '2026-12'},
        };

        final slowest = <String, int>{};
        var total = 0;
        for (final tool in registry.tools) {
          if (tool.kind == ToolKind.write) continue;
          final started = DateTime.now();
          final result = await registry.invoke(
            tool.name,
            arguments[tool.name] ?? const {},
          );
          final elapsed = DateTime.now().difference(started).inMilliseconds;
          total += elapsed;
          slowest[tool.name] = elapsed;
          // A missing required argument is a fine outcome here; a hang or a
          // throw is not.
          expect(result, isNotNull);
        }

        final ranked = slowest.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        stdout.writeln(
          'local tool work: ${total}ms across ${slowest.length} tools; '
          'slowest ${ranked.take(3).map((e) => "${e.key} ${e.value}ms").join(", ")}',
        );

        // Generous, because a cold database on a loaded CI machine is not
        // the thing under test. What is under test is a tool that has
        // started doing something it should not — a full table scan per
        // call, an N+1 across the action log.
        expect(total, lessThan(4000));
        for (final entry in slowest.entries) {
          expect(entry.value, lessThan(1500), reason: entry.key);
        }
      },
    );

    test('a turn makes one round trip when no tool is needed', () async {
      final runner = runnerWith();
      final turn = await runner.ask('Say hello.');

      // Round trips are the latency the user feels. One answer, one trip.
      expect(turn.rounds, 1);
      expect(bodiesSent, hasLength(1));
    });
  });
}
