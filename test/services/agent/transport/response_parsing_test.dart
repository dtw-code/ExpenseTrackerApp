import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';
import 'package:expense_tracker/services/agent/transport/response_parsing.dart';

/// Layer 3: a reply the app cannot read must become a controlled failure,
/// never a crash.
///
/// The shapes below are not hypothetical awkwardness. The app speaks
/// Anthropic's format to OpenRouter, which translates it for whichever
/// provider serves the model; with an open-weight model the reply is
/// assembled by that translator. Each case here is something a translator
/// plausibly emits.
void main() {
  group('reading a field', () {
    test('a string field that is not a string is named, not cast', () {
      expect(
        () => requireString(const {'id': 42}, 'id'),
        throwsA(
          isA<ResponseFormatException>()
              .having((error) => error.field, 'field', 'id')
              .having((error) => error.detail, 'detail', contains('string')),
        ),
      );
    });

    test('a missing required string is named', () {
      expect(
        () => requireString(const {}, 'name'),
        throwsA(
          isA<ResponseFormatException>().having(
            (error) => error.message,
            'message',
            contains('name'),
          ),
        ),
      );
    });

    test('an absent optional field is simply absent', () {
      expect(optionalString(const {}, 'stop_reason'), isNull);
      expect(optionalNumber(const {}, 'cost'), isNull);
      expect(optionalObject(const {}, 'usage'), isNull);
    });

    test('a numeric string is read as the number it plainly is', () {
      // Worth being lenient about: failing a completed turn over the
      // formatting of a figure used for the cost display would be worse.
      expect(
        optionalNumber(const {'input_tokens': '1200'}, 'input_tokens'),
        1200,
      );
      expect(optionalNumber(const {'cost': '0.0021'}, 'cost'), 0.0021);
    });

    test('a string that is not a number is refused', () {
      expect(
        () => optionalNumber(const {'cost': 'free'}, 'cost'),
        throwsA(isA<ResponseFormatException>()),
      );
    });

    test('an object field that is a list is refused', () {
      expect(
        () => optionalObject(const {'usage': []}, 'usage'),
        throwsA(isA<ResponseFormatException>()),
      );
    });
  });

  group('content blocks', () {
    test('absent content is empty, not an error', () {
      expect(contentBlocks(const {}), isEmpty);
    });

    test('content as a bare string is refused', () {
      // The single likeliest translation slip.
      expect(
        () => contentBlocks(const {'content': 'Two months have data.'}),
        throwsA(
          isA<ResponseFormatException>().having(
            (error) => error.field,
            'field',
            'content',
          ),
        ),
      );
    });

    test('a block that is not an object names its index', () {
      expect(
        () => contentBlocks(const {
          'content': [
            {'type': 'text', 'text': 'fine'},
            'not a block',
          ],
        }),
        throwsA(
          isA<ResponseFormatException>().having(
            (error) => error.field,
            'field',
            'content[1]',
          ),
        ),
      );
    });

    test('a text block whose text is a number is refused here, not later', () {
      expect(
        () => contentBlocks(const {
          'content': [
            {'type': 'text', 'text': 8450},
          ],
        }),
        throwsA(
          isA<ResponseFormatException>().having(
            (error) => error.field,
            'field',
            'content[0].text',
          ),
        ),
      );
    });

    test('an unknown block type is kept, not dropped', () {
      // Dropping a block silently is how an answer loses the thing it was
      // built on; an unfamiliar type is not an error.
      final blocks = contentBlocks(const {
        'content': [
          {'type': 'thinking', 'thinking': 'hmm'},
          {'type': 'text', 'text': 'Two months.'},
        ],
      });
      expect(blocks, hasLength(2));
    });
  });

  group('a tool call', () {
    Map<String, Object?> block(Object? input) => {
      'type': 'tool_use',
      'id': 'toolu_1',
      'name': 'get_budget_status',
      if (input != null) 'input': input,
    };

    test('the ordinary shape reads through', () {
      final use = ToolUse.parse(block(const {'month': '2026-12'}), 'c[0]');
      expect(use.id, 'toolu_1');
      expect(use.name, 'get_budget_status');
      expect(use.input, {'month': '2026-12'});
    });

    test('arguments as JSON text are decoded, not refused', () {
      // An OpenAI-shaped tool call carries its arguments as a string, and
      // the translation does not always undo that.
      final use = ToolUse.parse(block('{"month":"2026-12"}'), 'c[0]');
      expect(use.input, {'month': '2026-12'});
    });

    test('no arguments at all is an empty object', () {
      expect(ToolUse.parse(block(null), 'c[0]').input, isEmpty);
      expect(ToolUse.parse(block('  '), 'c[0]').input, isEmpty);
    });

    test('arguments that are a string of nonsense are refused', () {
      expect(
        () => ToolUse.parse(block('month=2026-12'), 'c[0]'),
        throwsA(
          isA<ResponseFormatException>().having(
            (error) => error.detail,
            'detail',
            contains('not JSON'),
          ),
        ),
      );
    });

    test('arguments that decode to a list are refused', () {
      expect(
        () => ToolUse.parse(block('[1,2]'), 'c[0]'),
        throwsA(isA<ResponseFormatException>()),
      );
    });

    test('arguments that are a number are refused', () {
      expect(
        () => ToolUse.parse(block(42), 'c[0]'),
        throwsA(isA<ResponseFormatException>()),
      );
    });

    test('a call with no id is malformed, because the reply needs it', () {
      // A tool_result has to quote the id; without one the next request is
      // rejected by the API, far from the cause.
      expect(
        () => ToolUse.parse(const {
          'type': 'tool_use',
          'name': 'get_snapshot',
          'input': <String, Object?>{},
        }, 'c[0]'),
        throwsA(
          isA<ResponseFormatException>().having(
            (error) => error.field,
            'field',
            'id',
          ),
        ),
      );
    });

    test('a call with no name is malformed', () {
      expect(
        () =>
            ToolUse.parse(const {'type': 'tool_use', 'id': 'toolu_1'}, 'c[0]'),
        throwsA(isA<ResponseFormatException>()),
      );
    });
  });

  group('through the client, it is one controlled failure', () {
    late RequestLog log;

    setUp(() => log = RequestLog());

    Future<TransportException> failureFrom(String body) async {
      final client = OpenRouterClient(
        log: log,
        clock: () => DateTime(2026, 12, 12),
        client: MockClient((_) async => http.Response(body, 200)),
      );
      try {
        await client.send(
          apiKey: 'sk-or-v1-0123456789abcdef',
          model: 'nvidia/nemotron-3-ultra-550b-a55b:free',
          messages: const [
            {'role': 'user', 'content': 'How much this month?'},
          ],
          systemPrompt: 'x',
          sessionId: 'et-1',
        );
      } on TransportException catch (error) {
        return error;
      }
      fail('expected a TransportException');
    }

    test('content as a string fails the turn without crashing', () async {
      final error = await failureFrom(
        jsonEncode({
          'id': 'msg_1',
          'content': 'Two months have data.',
          'stop_reason': 'end_turn',
        }),
      );

      expect(error.failure, TransportFailure.badResponse);
      expect(error.message, contains('content'));
      // And the user is told something they can read.
      expect(error.userMessage, isNot(contains('TypeError')));
    });

    test('a malformed tool call fails now, not in the loop', () async {
      final error = await failureFrom(
        jsonEncode({
          'id': 'msg_1',
          'content': [
            {'type': 'tool_use', 'name': 'get_snapshot', 'input': 12},
          ],
          'stop_reason': 'tool_use',
        }),
      );

      expect(error.failure, TransportFailure.badResponse);
      expect(error.message, anyOf(contains('id'), contains('input')));
    });

    test('unreadable token counts fail the turn rather than the app', () async {
      final error = await failureFrom(
        jsonEncode({
          'id': 'msg_1',
          'content': [
            {'type': 'text', 'text': 'Fine.'},
          ],
          'stop_reason': 'end_turn',
          'usage': {'input_tokens': 'lots'},
        }),
      );

      expect(error.failure, TransportFailure.badResponse);
      expect(error.message, contains('input_tokens'));
    });

    test('a stop reason that is a number is refused', () async {
      final error = await failureFrom(
        jsonEncode({'id': 'msg_1', 'content': <Object?>[], 'stop_reason': 7}),
      );
      expect(error.message, contains('stop_reason'));
    });

    test(
      'the failure is on the privacy screen, with the field named',
      () async {
        await failureFrom(jsonEncode({'id': 'msg_1', 'content': 'oops'}));

        expect(log.entries, hasLength(1));
        expect(log.last!.failure, contains('content'));
      },
    );

    test('a reply that is odd but legal still works', () async {
      // Numeric strings in usage, no id, an unfamiliar block, arguments as
      // JSON text: all of it readable, so none of it should fail.
      final client = OpenRouterClient(
        log: log,
        clock: () => DateTime(2026, 12, 12),
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'content': [
                {'type': 'thinking', 'thinking': 'considering'},
                {'type': 'text', 'text': 'Looking that up.'},
                {
                  'type': 'tool_use',
                  'id': 'toolu_9',
                  'name': 'get_budget_status',
                  'input': '{"month":"2026-12"}',
                },
              ],
              'stop_reason': 'tool_use',
              'usage': {'input_tokens': '900', 'output_tokens': '40'},
            }),
            200,
          ),
        ),
      );

      final response = await client.send(
        apiKey: 'sk-or-v1-0123456789abcdef',
        model: 'nvidia/nemotron-3-ultra-550b-a55b:free',
        messages: const [
          {'role': 'user', 'content': 'Budget?'},
        ],
        systemPrompt: 'x',
        sessionId: 'et-1',
      );

      expect(response.wantsTools, isTrue);
      expect(response.toolUses.single.input, {'month': '2026-12'});
      expect(response.text, 'Looking that up.');
      expect(response.usage.inputTokens, 900);
      expect(response.id, isEmpty);
    });
  });
}
