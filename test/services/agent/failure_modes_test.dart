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

/// C11: every way a turn can go wrong, and what the user is left with.
///
/// The standard the checkpoint sets is "a clear message, never a silent
/// wrong answer". Two halves to that, and both are here: a failure the
/// transport can name reaches the user as words they can act on, and a
/// failure in the middle of a turn leaves a conversation that still works
/// afterwards rather than one the API will reject from then on.
final fixedNow = DateTime(2026, 12, 12, 12);

String turnBody({
  required String stopReason,
  required List<Map<String, Object?>> content,
}) {
  return jsonEncode({
    'id': 'msg_x',
    'type': 'message',
    'role': 'assistant',
    'model': 'nvidia/nemotron-3-ultra-550b-a55b:free',
    'content': content,
    'stop_reason': stopReason,
    'usage': {'input_tokens': 900, 'output_tokens': 40},
  });
}

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory tempDir;
  late RequestLog log;
  late ApiKeyStore keys;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_failures');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    log = RequestLog();
    keys = ApiKeyStore(
      store: MemorySecretStore(),
      client: MockClient((_) async => http.Response('{}', 200)),
    );
    await keys.save('sk-or-v1-0123456789abcdef');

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

  AgentRunner runnerOn(MockClient client, {int maxRounds = 8}) => AgentRunner(
    registry: ToolRegistry(
      expenses: ExpenseToolDeps(clock: () => fixedNow),
      ledger: LedgerToolDeps(clock: () => fixedNow),
    ),
    client: OpenRouterClient(
      log: log,
      clock: () => fixedNow,
      client: client,
      timeout: const Duration(milliseconds: 80),
    ),
    keys: keys,
    settings: AgentSettings(store: MemorySettingsStore()),
    log: log,
    sessionId: 'et-failures',
    maxRounds: maxRounds,
  );

  AgentRunner scripted(List<String> script, {int maxRounds = 8}) {
    var index = 0;
    return runnerOn(
      MockClient((_) async {
        final body = script[index.clamp(0, script.length - 1)];
        index++;
        return http.Response(body, 200);
      }),
      maxRounds: maxRounds,
    );
  }

  void expectAlternating(List<Map<String, Object?>> messages) {
    for (var i = 1; i < messages.length; i++) {
      expect(
        messages[i]['role'],
        isNot(messages[i - 1]['role']),
        reason: 'two ${messages[i]['role']} messages in a row at $i',
      );
    }
  }

  group('arguments the model got wrong', () {
    test('a number sent as prose is a result it can read and retry', () async {
      final runner = scripted([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'query_expenses',
              'input': {
                'from': '2026-12-01',
                'to': '2026-12-31',
                'min_amount': 'about fifty rupees',
              },
            },
          ],
        ),
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_2',
              'name': 'query_expenses',
              'input': {
                'from': '2026-12-01',
                'to': '2026-12-31',
                'min_amount': 50,
              },
            },
          ],
        ),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'One expense over Rs 50.'},
          ],
        ),
      ]);

      final turn = await runner.ask('Anything over fifty rupees?');

      // The first call failed, the second worked, and the turn answered.
      expect(turn.toolCalls.first.ok, isFalse);
      final failed = jsonDecode(turn.toolCalls.first.resultJson) as Map;
      expect((failed['error']! as Map)['code'], 'invalid_argument');
      expect((failed['error']! as Map)['field'], 'min_amount');
      expect(turn.toolCalls.last.ok, isTrue);
      expect(turn.text, 'One expense over Rs 50.');
      expectAlternating(runner.messages);
    });

    test('a required argument left out names the field', () async {
      final runner = scripted([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'aggregate_expenses',
              'input': {'from': '2026-12-01'},
            },
          ],
        ),
        turnBody(
          stopReason: 'end_turn',
          content: [
            {'type': 'text', 'text': 'I need the end of the range.'},
          ],
        ),
      ]);

      final turn = await runner.ask('Break down my month.');

      final failed = jsonDecode(turn.toolCalls.single.resultJson) as Map;
      expect(failed['ok'], isFalse);
      expect((failed['error']! as Map)['field'], isNotNull);
    });

    test(
      'a tool_use block that is not the right shape fails the turn',
      () async {
        final runner = scripted([
          turnBody(
            stopReason: 'tool_use',
            content: [
              {
                'type': 'tool_use',
                'id': 'toolu_1',
                'name': 'query_expenses',
                // Not an object. Nothing downstream can make sense of it, so
                // it is one named failure here rather than a TypeError in
                // the middle of the loop.
                'input': 'from 2026-12-01 to 2026-12-31',
              },
            ],
          ),
        ]);

        await expectLater(
          runner.ask('List them.'),
          throwsA(
            isA<TransportException>().having(
              (error) => error.failure,
              'failure',
              TransportFailure.badResponse,
            ),
          ),
        );
        expect(runner.messages, isEmpty);
      },
    );

    test(
      'a tool that throws comes back as a result, not an exception',
      () async {
        final result = await _ExplodingTool().invoke(const {});

        expect(result.ok, isFalse);
        expect(result.error!.code, 'tool_failed');
        expect(jsonEncode(result.toJson()), contains('the database fell over'));
      },
    );
  });

  group('the network giving up', () {
    test('a timeout is a retry, and says so', () async {
      final runner = runnerOn(
        MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 400));
          return http.Response('{}', 200);
        }),
      );

      await expectLater(
        runner.ask('How am I doing?'),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.server,
          ),
        ),
      );
      expect(
        const TransportException(TransportFailure.server, '').userMessage,
        contains('Try again'),
      );
      // And the attempt is on the privacy screen, with why it failed.
      expect(log.last!.failure, contains('server'));
      expect(log.last!.failure, contains('Timed out'));
    });

    test('dying after a tool ran leaves nothing of the turn behind', () async {
      var round = 0;
      final runner = runnerOn(
        MockClient((_) async {
          round++;
          if (round == 1) {
            return http.Response(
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
              200,
            );
          }
          if (round == 2) throw const SocketException('connection lost');
          return http.Response(
            turnBody(
              stopReason: 'end_turn',
              content: [
                {'type': 'text', 'text': 'Rs 60 this month.'},
              ],
            ),
            200,
          );
        }),
      );

      await expectLater(
        runner.ask('How much have I spent?'),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.offline,
          ),
        ),
      );

      // The tool really ran, and the half-turn it belonged to is gone:
      // an assistant tool_use whose results were never answered would
      // make every later question invalid.
      expect(runner.messages, isEmpty);

      final turn = await runner.ask('How much have I spent?');
      expect(turn.text, 'Rs 60 this month.');
      expectAlternating(runner.messages);
    });

    test(
      'an answer with no text in it is not passed off as an answer',
      () async {
        final runner = scripted([
          turnBody(stopReason: 'end_turn', content: const []),
        ]);

        final turn = await runner.ask('How am I doing?');

        // The runner reports it empty rather than inventing something; the
        // screen is what turns that into a sentence.
        expect(turn.text, isEmpty);
        expect(turn.stopReason, 'end_turn');
      },
    );

    test('a refusal stop reason is carried, not hidden', () async {
      final runner = scripted([
        turnBody(
          stopReason: 'refusal',
          content: [
            {'type': 'text', 'text': 'I cannot help with that.'},
          ],
        ),
      ]);

      final turn = await runner.ask('Do something unpleasant.');

      expect(turn.stopReason, 'refusal');
      expect(turn.text, isNotEmpty);
    });
  });

  group('what the user is told', () {
    test('no failure is ever shown as a stack trace', () {
      for (final failure in TransportFailure.values) {
        final message = TransportException(failure, 'detail').userMessage;
        expect(message, isNotEmpty, reason: failure.name);
        expect(message, isNot(contains('Exception')));
        expect(message, isNot(contains('#0')));
        // A sentence, not a code.
        expect(message.trim(), endsWith('.'), reason: failure.name);
      }
    });

    test('a failed request is on the privacy screen with its reason', () async {
      final runner = runnerOn(
        MockClient((_) async => http.Response('nope', 503)),
      );

      await expectLater(
        runner.ask('How am I doing?'),
        throwsA(isA<TransportException>()),
      );

      expect(log.entries, hasLength(1));
      expect(log.last!.failure, startsWith('server:'));
      expect(log.last!.body, isNotEmpty);
    });
  });
}

/// A tool whose body throws, which is a bug and must still be a result.
class _ExplodingTool extends AgentTool {
  @override
  String get name => 'explode';

  @override
  String get description => 'Throws.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema();

  @override
  Future<ToolResult> run(ToolArgs args) async {
    throw StateError('the database fell over');
  }
}
