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

/// C11, item 5: the privacy surface read end to end, in one place.
///
/// Each claim the app makes to the user is one test. They are scattered
/// across the transport, the runner and the conversation store, which is
/// where they belong as code and the wrong place to check them from — a
/// promise kept in four files is a promise nobody can audit. This file is
/// the audit.
///
/// The private detail in every test below is the same string, so a leak
/// anywhere shows up as the same failure.
const privateTitle = 'Dr Mehta psychiatry consultation';
const theKey = 'sk-or-v1-9f3c2b1a7e6d5c4b3a291807';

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
  late AgentSettings settings;
  late MemorySettingsStore settingsStore;
  late List<http.Request> requestsSent;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_privacy');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    log = RequestLog();
    settingsStore = MemorySettingsStore();
    settings = AgentSettings(store: settingsStore);
    keys = ApiKeyStore(
      store: MemorySecretStore(),
      client: MockClient((_) async => http.Response('{}', 200)),
    );
    await keys.save(theKey);
    requestsSent = [];

    await ExpenseRepository().createExpense(
      title: privateTitle,
      amount: 1800,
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

  AgentRunner runnerWith(List<String> script) {
    var index = 0;
    return AgentRunner(
      registry: ToolRegistry(
        expenses: ExpenseToolDeps(clock: () => fixedNow),
        ledger: LedgerToolDeps(clock: () => fixedNow),
      ),
      client: OpenRouterClient(
        log: log,
        clock: () => fixedNow,
        client: MockClient((request) async {
          requestsSent.add(request);
          final body = script[index.clamp(0, script.length - 1)];
          index++;
          return http.Response(body, 200);
        }),
      ),
      keys: keys,
      settings: settings,
      log: log,
      sessionId: 'et-privacy',
    );
  }

  final answers = turnBody(
    stopReason: 'end_turn',
    content: [
      {'type': 'text', 'text': 'Rs 1,800 so far.'},
    ],
  );

  group('"nothing is sent until you ask it something"', () {
    test('on-device-only sends nothing at all', () async {
      await settings.setOnDeviceOnly(true);
      final runner = runnerWith([answers]);

      await expectLater(
        runner.ask('How am I doing?'),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.onDeviceOnly,
          ),
        ),
      );

      expect(requestsSent, isEmpty);
      expect(log.entries, isEmpty);
    });

    test('and everything that does not need the network still works', () async {
      await settings.setOnDeviceOnly(true);
      final registry = ToolRegistry(
        expenses: ExpenseToolDeps(clock: () => fixedNow),
        ledger: LedgerToolDeps(clock: () => fixedNow),
      );

      final snapshot = await registry.invoke('get_snapshot', const {});
      final safe = await registry.invoke('calc_safe_to_spend', {
        'month': '2026-12',
      });

      expect(snapshot.ok, isTrue);
      expect(safe.ok, isTrue);
      expect(requestsSent, isEmpty);
    });
  });

  group('"the opening payload is totals, not your transactions"', () {
    test('a question alone carries no expense title', () async {
      final runner = runnerWith([answers]);

      await runner.ask('How am I doing this month?');

      expect(requestsSent.single.body, isNot(contains(privateTitle)));
      expect(requestsSent.single.body, isNot(contains('Mehta')));
    });

    test('a row leaves only once the model calls a read tool', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'query_expenses',
              'input': {'from': '2026-12-01', 'to': '2026-12-31'},
            },
          ],
        ),
        answers,
      ]);

      await runner.ask('List my December expenses.');

      expect(requestsSent, hasLength(2));
      expect(requestsSent[0].body, isNot(contains(privateTitle)));
      // The second one does, because the model asked for it — which is
      // the decision the privacy screen exists to show.
      expect(requestsSent[1].body, contains(privateTitle));
    });

    test('the choice is visible on the privacy screen afterwards', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'query_expenses',
              'input': {'from': '2026-12-01', 'to': '2026-12-31'},
            },
          ],
        ),
        answers,
      ]);

      await runner.ask('List my December expenses.');

      // Newest first, and the body is the one that was sent.
      expect(log.entries, hasLength(2));
      expect(log.entries.first.body, contains(privateTitle));
      expect(log.entries.last.body, isNot(contains(privateTitle)));
      expect(log.entries.first.toolNames, contains('query_expenses'));
    });
  });

  group('"your key is never shown and never stored in the open"', () {
    test('it travels as a header and is masked in the record', () async {
      final runner = runnerWith([answers]);

      await runner.ask('How am I doing?');

      expect(requestsSent.single.headers['Authorization'], 'Bearer $theKey');
      final record = log.last!;
      expect(
        record.headers['Authorization'],
        '\u2022\u2022\u2022\u2022\u2022\u2022\u2022\u2022',
      );
      expect(jsonEncode(record.headers), isNot(contains('sk-or-v1')));
      expect(record.body, isNot(contains('sk-or-v1')));
    });

    test('a failed request does not become the place it appears', () async {
      var index = 0;
      final runner = AgentRunner(
        registry: ToolRegistry(
          expenses: ExpenseToolDeps(clock: () => fixedNow),
          ledger: LedgerToolDeps(clock: () => fixedNow),
        ),
        client: OpenRouterClient(
          log: log,
          clock: () => fixedNow,
          client: MockClient((_) async {
            index++;
            // A provider that echoes the key back in its error, which is
            // not hypothetical and is exactly what must not be displayed.
            return http.Response(
              '{"error":{"message":"bad key $theKey"}}',
              401,
            );
          }),
        ),
        keys: keys,
        settings: settings,
        log: log,
      );

      await expectLater(
        runner.ask('How am I doing?'),
        throwsA(isA<TransportException>()),
      );

      expect(index, 1);
      final record = log.last!;
      expect(record.body, isNot(contains('sk-or-v1')));
      expect(jsonEncode(record.headers), isNot(contains('sk-or-v1')));
      // What the user is shown says to re-enter it, and does not quote it.
      final message = const TransportException(
        TransportFailure.unauthorized,
        '',
      ).userMessage;
      expect(message, isNot(contains('sk-or-v1')));
    });

    test('the key store is the keystore, and can be emptied', () async {
      expect(await keys.read(), theKey);
      await keys.remove();
      expect(await keys.read(), isNull);
    });
  });

  group('"nothing keeps a second copy of your finances"', () {
    test('a tool result is held for the turn and never persisted', () async {
      final runner = runnerWith([
        turnBody(
          stopReason: 'tool_use',
          content: [
            {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'query_expenses',
              'input': {'from': '2026-12-01', 'to': '2026-12-31'},
            },
          ],
        ),
        answers,
      ]);

      final turn = await runner.ask('List my December expenses.');

      // The call carried the rows this turn...
      expect(turn.toolCalls.single.resultJson, contains(privateTitle));
      // ...and what the transcript keeps is the call, not its answer.
      final saved = jsonEncode(turn.toolCalls.single.toSummary().toJson());
      expect(saved, isNot(contains(privateTitle)));
      expect(saved, contains('query_expenses'));
    });

    test('the request log lives in memory and is capped', () async {
      final small = RequestLog(capacity: 2);
      for (var i = 0; i < 5; i++) {
        small.add(
          SentRequest.record(
            at: fixedNow,
            endpoint: 'https://example.test',
            model: 'm',
            headers: const {},
            body: {'n': i},
            toolNames: const [],
            dataCollectionDenied: true,
          ),
        );
      }

      expect(small.entries, hasLength(2));
      small.clear();
      expect(small.isEmpty, isTrue);
    });
  });

  group('"the data policy goes with every request"', () {
    test('refusing providers that keep data is the default', () async {
      expect(await settings.denyDataCollection(), isTrue);

      final runner = runnerWith([answers]);
      await runner.ask('How am I doing?');

      final body = jsonDecode(requestsSent.single.body) as Map;
      expect(body['provider'], containsPair('data_collection', 'deny'));
      expect(log.last!.dataCollectionDenied, isTrue);
    });

    test('allowing them is recorded as the choice it is', () async {
      await settings.setDenyDataCollection(false);

      final runner = runnerWith([answers]);
      await runner.ask('How am I doing?');

      final body = jsonDecode(requestsSent.single.body) as Map;
      expect(body['provider'], isNot(contains('data_collection')));
      expect(log.last!.dataCollectionDenied, isFalse);
    });

    test('the policy is read per request, not cached at startup', () async {
      final runner = runnerWith([answers, answers]);

      await runner.ask('First.');
      await settings.setDenyDataCollection(false);
      await runner.ask('Second.');

      expect(log.entries.last.dataCollectionDenied, isTrue);
      expect(log.entries.first.dataCollectionDenied, isFalse);
    });
  });
}
