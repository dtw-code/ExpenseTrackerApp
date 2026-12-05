import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:expense_tracker/services/agent/agent_runner.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/agent/transport/api_key_store.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';
import 'package:expense_tracker/widgets/settings/agent_privacy_page.dart';
import 'package:expense_tracker/widgets/settings/agent_setup_page.dart';

const _key = 'sk-or-v1-0123456789abcdef';

String keyBody({Object? limit = 10.0, Object? remaining = 7.5}) {
  return jsonEncode({
    'data': {
      'label': 'phone',
      'limit': limit,
      'limit_remaining': remaining,
      'limit_reset': 'weekly',
      'usage': 2.5,
    },
  });
}

void main() {
  group('the setup screen', () {
    testWidgets('a pasted key is checked, then saved masked', (tester) async {
      final secrets = MemorySecretStore();
      final keys = ApiKeyStore(
        store: secrets,
        client: MockClient((_) async => http.Response(keyBody(), 200)),
      );

      await tester.pumpWidget(MaterialApp(home: AgentSetupPage(keys: keys)));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), _key);
      await tester.tap(find.text('Check and save'));
      await tester.pumpAndSettle();

      expect(await secrets.read(), _key);
      expect(find.text('Key saved.'), findsOneWidget);
      // Shown masked, never in full.
      expect(find.text(maskSecret(_key)), findsOneWidget);
      expect(find.text(_key), findsNothing);
      expect(find.textContaining('0123456789abcdef'), findsNothing);
      // The status read back from OpenRouter.
      expect(find.text('\$7.50'), findsOneWidget);
    });

    testWidgets('a key OpenRouter refuses is not saved', (tester) async {
      final secrets = MemorySecretStore();
      final keys = ApiKeyStore(
        store: secrets,
        client: MockClient((_) async => http.Response('nope', 401)),
      );

      await tester.pumpWidget(MaterialApp(home: AgentSetupPage(keys: keys)));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'sk-or-v1-wrong');
      await tester.tap(find.text('Check and save'));
      await tester.pumpAndSettle();

      expect(await secrets.read(), isNull);
      expect(find.textContaining('did not accept'), findsOneWidget);
    });

    testWidgets('a rate limit is not presented as the user being wrong', (
      tester,
    ) async {
      final keys = ApiKeyStore(
        store: MemorySecretStore(),
        client: MockClient((_) async => http.Response('slow down', 429)),
      );

      await tester.pumpWidget(MaterialApp(home: AgentSetupPage(keys: keys)));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), _key);
      await tester.tap(find.text('Check and save'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Wait a moment'), findsOneWidget);
      // Not the error colour: the key may well be fine.
      final icon = tester.widget<Icon>(find.byIcon(Icons.info_outline_rounded));
      expect(icon.icon, Icons.info_outline_rounded);
    });

    testWidgets('a key with no credit limit says so plainly', (tester) async {
      final secrets = MemorySecretStore();
      await secrets.write(_key);
      final keys = ApiKeyStore(
        store: secrets,
        client: MockClient(
          (_) async =>
              http.Response(keyBody(limit: null, remaining: null), 200),
        ),
      );

      await tester.pumpWidget(MaterialApp(home: AgentSetupPage(keys: keys)));
      await tester.pumpAndSettle();

      expect(find.text('None set'), findsOneWidget);
      expect(find.textContaining('whole OpenRouter balance'), findsOneWidget);
    });

    testWidgets('a test request shows the answer the model gave', (
      tester,
    ) async {
      final secrets = MemorySecretStore();
      await secrets.write(_key);
      final keys = ApiKeyStore(
        store: secrets,
        client: MockClient((_) async => http.Response(keyBody(), 200)),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AgentSetupPage(
            keys: keys,
            runner: _StubRunner(answer: '1 month has data.'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Send a test request'));
      await tester.pumpAndSettle();

      expect(find.text('1 month has data.'), findsOneWidget);
      expect(find.textContaining('using a tool on this phone'), findsOneWidget);
    });

    testWidgets('a failed test request says why, in plain words', (
      tester,
    ) async {
      final secrets = MemorySecretStore();
      await secrets.write(_key);
      final keys = ApiKeyStore(
        store: secrets,
        client: MockClient((_) async => http.Response(keyBody(), 200)),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AgentSetupPage(
            keys: keys,
            runner: _StubRunner(
              failure: const TransportException(
                TransportFailure.offline,
                'no route',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Send a test request'));
      await tester.pumpAndSettle();

      expect(find.textContaining('No connection'), findsOneWidget);
      // Not a stack trace.
      expect(find.textContaining('TransportException'), findsNothing);
    });

    testWidgets('removing the key clears it after a confirmation', (
      tester,
    ) async {
      final secrets = MemorySecretStore();
      await secrets.write(_key);
      final keys = ApiKeyStore(
        store: secrets,
        client: MockClient((_) async => http.Response(keyBody(), 200)),
      );

      await tester.pumpWidget(MaterialApp(home: AgentSetupPage(keys: keys)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Remove key'));
      await tester.pumpAndSettle();
      // The first answer is "keep": nothing is removed by a stray tap.
      await tester.tap(find.text('Keep'));
      await tester.pumpAndSettle();
      expect(await secrets.read(), _key);

      await tester.tap(find.text('Remove key'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      expect(await secrets.read(), isNull);
      expect(find.textContaining('removed from this device'), findsOneWidget);
    });
  });

  group('the privacy screen', () {
    late AgentSettings settings;

    setUp(() {
      // No database: a screen that waits on disk cannot be pumped, and
      // these settings are about policy, not storage.
      settings = AgentSettings(store: MemorySettingsStore());
    });

    SentRequest record() {
      return SentRequest.record(
        at: DateTime(2026, 12, 5, 9, 30),
        endpoint: 'https://openrouter.ai/api/v1/messages',
        model: 'anthropic/claude-opus-5.5',
        headers: const {
          'Authorization': 'Bearer $_key',
          'Content-Type': 'application/json',
        },
        body: const {
          'model': 'anthropic/claude-opus-5.5',
          'provider': {'data_collection': 'deny'},
        },
        toolNames: const ['get_snapshot', 'get_taxonomy'],
        dataCollectionDenied: true,
        secret: _key,
      ).withResult(
        inputTokens: 1200,
        outputTokens: 40,
        cacheReadTokens: 900,
        costUsd: 0.0021,
        stopReason: 'end_turn',
      );
    }

    testWidgets('with nothing sent it says so', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: AgentPrivacyPage(log: RequestLog(), settings: settings),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Nothing has been sent yet'), findsOneWidget);
    });

    testWidgets('the last payload is shown, with the key masked', (
      tester,
    ) async {
      final log = RequestLog()..add(record());

      await tester.pumpWidget(
        MaterialApp(
          home: AgentPrivacyPage(log: log, settings: settings),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('anthropic/claude-opus-5.5'), findsOneWidget);
      expect(find.textContaining('"data_collection": "deny"'), findsWidgets);
      expect(find.textContaining('Authorization: ••••••••'), findsOneWidget);
      expect(find.textContaining('0123456789abcdef'), findsNothing);

      expect(find.textContaining('1200 in, 40 out'), findsOneWidget);
      expect(find.textContaining('900 tokens'), findsOneWidget);
      expect(find.text('Refused'), findsOneWidget);
    });

    testWidgets('a cache miss is named rather than left blank', (tester) async {
      final log = RequestLog()
        ..add(
          SentRequest.record(
            at: DateTime(2026, 12, 5),
            endpoint: 'https://openrouter.ai/api/v1/messages',
            model: 'anthropic/claude-haiku-5.5',
            headers: const {'Authorization': 'Bearer $_key'},
            body: const {'model': 'x'},
            toolNames: const [],
            dataCollectionDenied: true,
          ).withResult(inputTokens: 10, outputTokens: 2, cacheReadTokens: 0),
        );

      await tester.pumpWidget(
        MaterialApp(
          home: AgentPrivacyPage(log: log, settings: settings),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('did not match'), findsOneWidget);
    });

    testWidgets('a failed request is shown as attempted, with why', (
      tester,
    ) async {
      final log = RequestLog()
        ..add(
          SentRequest.record(
            at: DateTime(2026, 12, 5),
            endpoint: 'https://openrouter.ai/api/v1/messages',
            model: 'anthropic/claude-opus-5.5',
            headers: const {'Authorization': 'Bearer $_key'},
            body: const {'model': 'x'},
            toolNames: const [],
            dataCollectionDenied: true,
          ).withResult(failure: 'unauthorized: HTTP 401'),
        );

      await tester.pumpWidget(
        MaterialApp(
          home: AgentPrivacyPage(log: log, settings: settings),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('failed'), findsOneWidget);
      expect(find.textContaining('unauthorized'), findsOneWidget);
    });

    testWidgets('on-device-only is persisted when switched on', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: AgentPrivacyPage(log: RequestLog(), settings: settings),
        ),
      );
      await tester.pumpAndSettle();

      expect(await settings.onDeviceOnly(), isFalse);

      await tester.tap(find.text('On-device only'));
      await tester.pumpAndSettle();

      expect(await settings.onDeviceOnly(), isTrue);
    });

    testWidgets('the data policy switch is on by default and persists', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: AgentPrivacyPage(log: RequestLog(), settings: settings),
        ),
      );
      await tester.pumpAndSettle();

      expect(await settings.denyDataCollection(), isTrue);

      await tester.tap(find.text('Refuse providers that keep data'));
      await tester.pumpAndSettle();

      expect(await settings.denyDataCollection(), isFalse);
    });

    testWidgets('the screen updates when a request is logged while open', (
      tester,
    ) async {
      final log = RequestLog();
      await tester.pumpWidget(
        MaterialApp(
          home: AgentPrivacyPage(log: log, settings: settings),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Nothing has been sent yet'), findsOneWidget);

      log.add(record());
      await tester.pumpAndSettle();

      expect(find.textContaining('Nothing has been sent yet'), findsNothing);
      expect(find.text('anthropic/claude-opus-5.5'), findsOneWidget);
    });
  });
}

/// Stands in for the runner, so the button can be driven without a model.
class _StubRunner extends AgentRunner {
  _StubRunner({this.answer, this.failure})
    : super(
        keys: ApiKeyStore(store: MemorySecretStore()),
        settings: AgentSettings(store: MemorySettingsStore()),
        log: RequestLog(),
      );

  final String? answer;
  final TransportException? failure;

  @override
  Future<String> selfTest() async {
    final error = failure;
    if (error != null) throw error;
    return answer ?? '';
  }
}
