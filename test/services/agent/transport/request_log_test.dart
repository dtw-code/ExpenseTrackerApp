import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/agent/transport/request_log.dart';

void main() {
  SentRequest sample({
    Map<String, Object?>? body,
    String? secret,
    Map<String, String>? headers,
  }) {
    return SentRequest.record(
      at: DateTime(2026, 12, 5, 9),
      endpoint: 'https://openrouter.ai/api/v1/messages',
      model: 'anthropic/claude-opus-5.5',
      headers:
          headers ??
          const {
            'Authorization': 'Bearer sk-or-v1-0123456789abcdef',
            'Content-Type': 'application/json',
          },
      body: body ?? const {'model': 'anthropic/claude-opus-5.5'},
      toolNames: const ['get_snapshot'],
      dataCollectionDenied: true,
      secret: secret ?? 'sk-or-v1-0123456789abcdef',
    );
  }

  group('recording', () {
    test('credential headers are masked, ordinary ones are not', () {
      final record = sample();
      expect(record.headers['Authorization'], '••••••••');
      expect(record.headers['Content-Type'], 'application/json');
    });

    test('x-api-key and cookie are masked too', () {
      final record = sample(
        headers: const {
          'x-api-key': 'abc123',
          'Cookie': 'session=zzz',
          'Accept': 'application/json',
        },
      );
      expect(record.headers['x-api-key'], '••••••••');
      expect(record.headers['Cookie'], '••••••••');
      expect(record.headers['Accept'], 'application/json');
    });

    test('a key that reaches the body is scrubbed from it', () {
      final record = sample(
        body: const {
          'model': 'anthropic/claude-opus-5.5',
          'oops': 'sk-or-v1-0123456789abcdef',
        },
      );
      expect(record.body, isNot(contains('0123456789abcdef')));
      expect(record.body, contains('••••••••'));
    });

    test('the body is the real payload, pretty-printed', () {
      final record = sample(
        body: const {
          'model': 'anthropic/claude-opus-5.5',
          'provider': {'data_collection': 'deny'},
        },
      );
      expect(record.body, contains('"data_collection": "deny"'));
      expect(record.body, contains('\n'));
    });

    test('the byte count is of the body as sent, not of the pretty copy', () {
      final record = sample(body: const {'a': 'b'});
      expect(record.byteCount, '{"a":"b"}'.length);
    });

    test('a short or absent secret does not turn into a wildcard scrub', () {
      final record = sample(
        body: const {'text': 'the quick brown fox'},
        secret: 'abc',
      );
      expect(record.body, contains('the quick brown fox'));
    });
  });

  group('the log', () {
    test('newest first, and the last one is the one the screen shows', () {
      final log = RequestLog();
      expect(log.isEmpty, isTrue);
      expect(log.last, isNull);

      log.add(sample(body: const {'n': 1}));
      log.add(sample(body: const {'n': 2}));

      expect(log.entries, hasLength(2));
      expect(log.last!.body, contains('"n": 2'));
    });

    test('it stops growing at capacity', () {
      final log = RequestLog(capacity: 3);
      for (var i = 0; i < 10; i++) {
        log.add(sample(body: {'n': i}));
      }
      expect(log.entries, hasLength(3));
      expect(log.last!.body, contains('"n": 9'));
    });

    test('completing the last entry replaces it rather than adding one', () {
      final log = RequestLog();
      log.add(sample());

      log.completeLast(
        log.last!.withResult(
          inputTokens: 100,
          outputTokens: 10,
          costUsd: 0.002,
          stopReason: 'end_turn',
        ),
      );

      expect(log.entries, hasLength(1));
      expect(log.last!.inputTokens, 100);
      expect(log.last!.totalTokens, 110);
      expect(log.last!.stopReason, 'end_turn');
      // Masking survives the update.
      expect(log.last!.headers['Authorization'], '••••••••');
    });

    test('completing with nothing recorded does not lose the entry', () {
      final log = RequestLog();
      log.completeLast(sample());
      expect(log.entries, hasLength(1));
    });

    test('cost adds up across what is still in memory', () {
      final log = RequestLog();
      log.add(sample());
      log.completeLast(log.last!.withResult(costUsd: 0.002));
      log.add(sample());
      log.completeLast(log.last!.withResult(costUsd: 0.003));

      expect(log.costSoFar, closeTo(0.005, 1e-9));
    });

    test('listeners are told, so the privacy screen can be live', () {
      final log = RequestLog();
      var notifications = 0;
      log.addListener(() => notifications++);

      log.add(sample());
      log.completeLast(log.last!.withResult(inputTokens: 1));
      log.clear();

      expect(notifications, 3);
      expect(log.isEmpty, isTrue);
    });
  });
}
