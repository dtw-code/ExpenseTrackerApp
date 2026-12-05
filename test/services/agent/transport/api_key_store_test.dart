import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:expense_tracker/services/agent/transport/api_key_store.dart';

/// A plausible `GET /api/v1/key` body. Only the documented fields are
/// relied on: the sample payload carries others that are not in the schema.
String keyBody({
  Object? limit = 10.0,
  Object? limitRemaining = 7.5,
  Object? limitReset = 'weekly',
  double usage = 2.5,
  String label = 'expense tracker',
}) {
  return jsonEncode({
    'data': {
      'label': label,
      'limit': limit,
      'limit_remaining': limitRemaining,
      'limit_reset': limitReset,
      'usage': usage,
      'is_free_tier': false,
      'usage_daily': 0.4,
      'usage_weekly': 2.5,
    },
  });
}

void main() {
  group('reading the key status', () {
    test('a 200 is parsed out of the data wrapper', () async {
      Uri? seen;
      Map<String, String>? headers;
      final store = ApiKeyStore(
        store: MemorySecretStore(),
        client: MockClient((request) async {
          seen = request.url;
          headers = request.headers;
          return http.Response(keyBody(), 200);
        }),
      );

      final result = await store.check('sk-or-v1-abcdef123456');

      expect(result.isOk, isTrue);
      expect(seen, ApiKeyStore.keyEndpoint);
      expect(headers!['Authorization'], 'Bearer sk-or-v1-abcdef123456');

      final status = result.status!;
      expect(status.label, 'expense tracker');
      expect(status.limit, 10.0);
      expect(status.limitRemaining, 7.5);
      expect(status.limitReset, 'weekly');
      expect(status.usage, 2.5);
      expect(status.isUnlimited, isFalse);
    });

    test('a null limit means unlimited, which the screen must say', () async {
      final store = ApiKeyStore(
        store: MemorySecretStore(),
        client: MockClient(
          (_) async => http.Response(
            keyBody(limit: null, limitRemaining: null, limitReset: null),
            200,
          ),
        ),
      );

      final status = (await store.check('sk-or-v1-abcdef123456')).status!;
      expect(status.isUnlimited, isTrue);
      expect(status.limit, isNull);
      expect(status.limitRemaining, isNull);
    });

    test('fields missing from the body do not throw', () async {
      final store = ApiKeyStore(
        store: MemorySecretStore(),
        client: MockClient(
          (_) async => http.Response(jsonEncode({'data': {}}), 200),
        ),
      );

      final result = await store.check('sk-or-v1-abcdef123456');
      expect(result.isOk, isTrue);
      expect(result.status!.label, isNull);
      expect(result.status!.usage, 0);
      expect(result.status!.isUnlimited, isTrue);
    });

    test('a body that is not JSON is a refusal, not a crash', () async {
      final store = ApiKeyStore(
        store: MemorySecretStore(),
        client: MockClient((_) async => http.Response('<html>502</html>', 200)),
      );

      final result = await store.check('sk-or-v1-abcdef123456');
      expect(result.check, KeyCheck.invalid);
      expect(result.message, isNotNull);
    });
  });

  group('what counts as a bad key', () {
    test('a 429 is NOT a bad key: it is rate limiting, per IP', () async {
      final store = ApiKeyStore(
        store: MemorySecretStore(),
        client: MockClient(
          (_) async => http.Response('{"error":{"code":429}}', 429),
        ),
      );

      final result = await store.check('sk-or-v1-abcdef123456');
      expect(result.check, KeyCheck.rateLimited);
      expect(result.isOk, isFalse);
      // The distinction is the whole point: a burst while someone pastes
      // must not throw away a working key.
      expect(result.check, isNot(KeyCheck.invalid));
      expect(result.message, contains('Wait'));
    });

    test('every other non-200 is treated as unusable, 401 included', () async {
      for (final status in [400, 401, 403, 404, 500, 503]) {
        final store = ApiKeyStore(
          store: MemorySecretStore(),
          client: MockClient((_) async => http.Response('nope', status)),
        );
        final result = await store.check('sk-or-v1-abcdef123456');
        expect(
          result.check,
          KeyCheck.invalid,
          reason: 'HTTP $status should be refused',
        );
      }
    });

    test('an empty key never reaches the network', () async {
      var called = false;
      final store = ApiKeyStore(
        store: MemorySecretStore(),
        client: MockClient((_) async {
          called = true;
          return http.Response(keyBody(), 200);
        }),
      );

      final result = await store.check('   ');
      expect(result.check, KeyCheck.invalid);
      expect(called, isFalse);
    });

    test('no connection says nothing about the key', () async {
      final store = ApiKeyStore(
        store: MemorySecretStore(),
        client: MockClient((_) async => throw const SocketException('down')),
      );

      final result = await store.check('sk-or-v1-abcdef123456');
      expect(result.check, KeyCheck.offline);
      expect(result.check, isNot(KeyCheck.invalid));
    });

    test('a dropped connection is offline too', () async {
      final store = ApiKeyStore(
        store: MemorySecretStore(),
        client: MockClient(
          (_) async => throw http.ClientException('connection closed'),
        ),
      );

      expect((await store.check('sk-or-v1-abc12345')).check, KeyCheck.offline);
    });
  });

  group('custody', () {
    test('a key is saved trimmed, read back, and removed', () async {
      final secrets = MemorySecretStore();
      final store = ApiKeyStore(
        store: secrets,
        client: MockClient((_) async => http.Response(keyBody(), 200)),
      );

      expect(await store.hasKey(), isFalse);

      await store.save('  sk-or-v1-abcdef123456  ');
      expect(await store.read(), 'sk-or-v1-abcdef123456');
      expect(await store.hasKey(), isTrue);

      await store.remove();
      expect(await store.read(), isNull);
      expect(await store.hasKey(), isFalse);
    });

    test(
      'checking the stored key with nothing stored is not a network call',
      () async {
        var called = false;
        final store = ApiKeyStore(
          store: MemorySecretStore(),
          client: MockClient((_) async {
            called = true;
            return http.Response(keyBody(), 200);
          }),
        );

        final result = await store.checkStored();
        expect(result.check, KeyCheck.invalid);
        expect(result.message, 'No key saved yet.');
        expect(called, isFalse);
      },
    );
  });

  group('masking', () {
    test('a key is never shown in full', () {
      const key = 'sk-or-v1-0123456789abcdef';
      final masked = maskSecret(key);

      expect(masked, isNot(contains('0123456789abcdef')));
      expect(masked, startsWith('sk-or-'));
      expect(masked, endsWith('cdef'));
      expect(masked.length, lessThan(key.length));
    });

    test('a short or absent secret gives nothing away', () {
      expect(maskSecret('abc'), '••••');
      expect(maskSecret(''), '(none)');
      expect(maskSecret(null), '(none)');
    });
  });
}
