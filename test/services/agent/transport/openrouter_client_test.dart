import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';

/// A tool with no dependencies, so the transport can be tested on its own.
class _Trivial extends AgentTool {
  const _Trivial();

  @override
  String get name => 'get_months_with_data';

  @override
  String get description => 'Months that have at least one expense.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema();

  @override
  Future<ToolResult> run(ToolArgs args) async => ToolResult.ok(const {});
}

String answerBody({
  String stopReason = 'end_turn',
  List<Map<String, Object?>>? content,
  Map<String, Object?>? usage,
}) {
  return jsonEncode({
    'id': 'msg_01',
    'type': 'message',
    'role': 'assistant',
    'model': 'anthropic/claude-opus-5.5',
    'content':
        content ??
        [
          {'type': 'text', 'text': 'Two months have data.'},
        ],
    'stop_reason': stopReason,
    'usage':
        usage ??
        {
          'input_tokens': 1200,
          'output_tokens': 40,
          'cache_read_input_tokens': 900,
          'cache_creation_input_tokens': 0,
          'cost': 0.0021,
        },
  });
}

void main() {
  const apiKey = 'sk-or-v1-0123456789abcdef';

  late RequestLog log;
  late List<http.Request> sent;

  setUp(() {
    log = RequestLog();
    sent = [];
  });

  OpenRouterClient clientReturning(
    Future<http.Response> Function(http.Request request) handler,
  ) {
    return OpenRouterClient(
      log: log,
      clock: () => DateTime(2026, 12, 5, 10, 30),
      client: MockClient((request) {
        sent.add(request);
        return handler(request);
      }),
    );
  }

  Future<ModelResponse> send(OpenRouterClient client) {
    return client.send(
      apiKey: apiKey,
      model: 'anthropic/claude-opus-5.5',
      messages: [
        {'role': 'user', 'content': 'How many months have data?'},
      ],
      systemPrompt: 'You are a finance assistant.',
      tools: const [_Trivial()],
      sessionId: 'et-session-1',
      effort: 'low',
    );
  }

  Map<String, Object?> bodyOf(http.Request request) =>
      (jsonDecode(request.body) as Map).cast<String, Object?>();

  group('the request that goes out', () {
    test('goes to the Anthropic-native endpoint with a bearer key', () async {
      await send(
        clientReturning((_) async => http.Response(answerBody(), 200)),
      );

      expect(sent.single.url, OpenRouterClient.endpoint);
      expect(
        sent.single.url.toString(),
        'https://openrouter.ai/api/v1/messages',
      );
      expect(sent.single.headers['Authorization'], 'Bearer $apiKey');
      expect(sent.single.method, 'POST');
    });

    test(
      'tools keep input_schema: the C5 definitions go over unchanged',
      () async {
        await send(
          clientReturning((_) async => http.Response(answerBody(), 200)),
        );

        final tools = bodyOf(sent.single)['tools']! as List;
        final tool = (tools.single as Map).cast<String, Object?>();
        expect(tool['name'], 'get_months_with_data');
        expect(tool['input_schema'], isA<Map<String, Object?>>());
        // Not the OpenAI shape.
        expect(tool.containsKey('function'), isFalse);
        expect(tool.containsKey('parameters'), isFalse);
      },
    );

    test(
      'the cache breakpoint sits on the system prompt, not the messages',
      () async {
        await send(
          clientReturning((_) async => http.Response(answerBody(), 200)),
        );
        final body = bodyOf(sent.single);

        final system = (body['system']! as List).single as Map;
        expect(system['cache_control'], {'type': 'ephemeral'});
        expect(system['text'], contains('finance assistant'));

        // The conversation changes every turn; a breakpoint there would
        // invalidate the prefix behind it.
        final messages = body['messages']! as List;
        for (final message in messages) {
          expect((message as Map).containsKey('cache_control'), isFalse);
        }
      },
    );

    test('the data policy rides on the request, not on the account', () async {
      await send(
        clientReturning((_) async => http.Response(answerBody(), 200)),
      );
      final provider = bodyOf(sent.single)['provider']! as Map;
      expect(provider['data_collection'], 'deny');
      expect(provider.containsKey('zdr'), isFalse);
    });

    test('zero-retention is sent only when asked for', () async {
      final client = clientReturning(
        (_) async => http.Response(answerBody(), 200),
      );
      await client.send(
        apiKey: apiKey,
        model: 'anthropic/claude-opus-5.5',
        messages: const [],
        systemPrompt: 'x',
        sessionId: 'et-1',
        requireZeroRetention: true,
      );
      expect((bodyOf(sent.single)['provider']! as Map)['zdr'], isTrue);
    });

    test(
      'allowing collection omits the field rather than sending allow',
      () async {
        final client = clientReturning(
          (_) async => http.Response(answerBody(), 200),
        );
        await client.send(
          apiKey: apiKey,
          model: 'anthropic/claude-opus-5.5',
          messages: const [],
          systemPrompt: 'x',
          sessionId: 'et-1',
          denyDataCollection: false,
        );
        final provider = bodyOf(sent.single)['provider']! as Map;
        expect(provider.containsKey('data_collection'), isFalse);
      },
    );

    test(
      'a session id pins the provider, which is where the cache lives',
      () async {
        await send(
          clientReturning((_) async => http.Response(answerBody(), 200)),
        );
        expect(bodyOf(sent.single)['session_id'], 'et-session-1');
      },
    );

    test('effort is sent and thinking is left out entirely', () async {
      await send(
        clientReturning((_) async => http.Response(answerBody(), 200)),
      );
      final body = bodyOf(sent.single);

      expect((body['output_config']! as Map)['effort'], 'low');
      // Thinking cannot be disabled on these models and configuring it is a
      // 400, so the parameter must not appear at all.
      expect(body.containsKey('thinking'), isFalse);
    });
  });

  group('the answer that comes back', () {
    test('text, stop reason and usage are read', () async {
      final response = await send(
        clientReturning((_) async => http.Response(answerBody(), 200)),
      );

      expect(response.text, 'Two months have data.');
      expect(response.stopReason, 'end_turn');
      expect(response.wantsTools, isFalse);
      expect(response.usage.inputTokens, 1200);
      expect(response.usage.outputTokens, 40);
      expect(response.usage.cacheReadTokens, 900);
      expect(response.usage.costUsd, 0.0021);
      expect(response.usage.total, 1240);
    });

    test('tool_use blocks are found, and more than one is normal', () async {
      final response = await send(
        clientReturning(
          (_) async => http.Response(
            answerBody(
              stopReason: 'tool_use',
              content: [
                {'type': 'text', 'text': 'Let me look.'},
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
              ],
            ),
            200,
          ),
        ),
      );

      expect(response.wantsTools, isTrue);
      expect(response.toolUses, hasLength(2));
      expect(response.toolUses.first.id, 'toolu_1');
      expect(response.text, 'Let me look.');
    });

    test('a 200 carrying an error object is still a failure', () async {
      await expectLater(
        send(
          clientReturning(
            (_) async => http.Response(
              jsonEncode({
                'error': {'code': 502, 'message': 'provider unavailable'},
              }),
              200,
            ),
          ),
        ),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.server,
          ),
        ),
      );
    });

    test('a 200 that is not JSON is a bad response', () async {
      await expectLater(
        send(clientReturning((_) async => http.Response('<html>', 200))),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.badResponse,
          ),
        ),
      );
    });
  });

  group('failures the user has to be told apart', () {
    Future<TransportFailure> failureFor(
      Future<http.Response> Function(http.Request) handler,
    ) async {
      try {
        await send(clientReturning(handler));
      } on TransportException catch (error) {
        return error.failure;
      }
      fail('expected a TransportException');
    }

    test('an auth failure sends the user back to setup', () async {
      expect(
        await failureFor((_) async => http.Response('no', 401)),
        TransportFailure.unauthorized,
      );
      expect(
        await failureFor((_) async => http.Response('no', 403)),
        TransportFailure.unauthorized,
      );
    });

    test('402 is out of credit, not a broken key', () async {
      expect(
        await failureFor((_) async => http.Response('no credit', 402)),
        TransportFailure.outOfCredit,
      );
    });

    test('429 and 5xx are worth retrying', () async {
      expect(
        await failureFor((_) async => http.Response('slow down', 429)),
        TransportFailure.rateLimited,
      );
      expect(
        await failureFor((_) async => http.Response('oops', 503)),
        TransportFailure.server,
      );
    });

    test(
      'no connection is offline, and the message does not blame the key',
      () async {
        final failure = await failureFor(
          (_) async => throw const SocketException('no route'),
        );
        expect(failure, TransportFailure.offline);
        expect(
          const TransportException(TransportFailure.offline, '').userMessage,
          contains('still works'),
        );
      },
    );

    test(
      'a free model refused by the data policy says what to change',
      () async {
        // The body a device actually got, asking a free Nemotron model with
        // "refuse providers that keep data" on.
        const body =
            '{"type":"error","error":{"type":"not_found_error","message":'
            '"No endpoints found matching your data policy (Free model '
            'training). Configure: https://openrouter.ai/settings/privacy"},'
            '"request_id":"gen-1796473249-QYcnUyUEbIGLOdy7ahb0"}';

        final failure = await failureFor((_) async => http.Response(body, 404));

        expect(failure, TransportFailure.noProviderForPolicy);
        // Not "try again": trying again cannot change a policy.
        expect(failure, isNot(TransportFailure.badResponse));

        final message = TransportException(failure, body).userMessage;
        expect(message, contains('data policy'));
        expect(message, isNot(contains('Try again')));
      },
    );

    test('an ordinary 404 is still just a bad response', () async {
      expect(
        await failureFor((_) async => http.Response('not here', 404)),
        TransportFailure.badResponse,
      );
    });

    test('the refusal is matched on the body, not on the status', () async {
      expect(
        await failureFor(
          (_) async => http.Response(
            '{"error":{"message":"No endpoints found matching your data '
            'policy"}}',
            403,
          ),
        ),
        TransportFailure.noProviderForPolicy,
      );
    });

    test('every failure has a message fit to show someone', () {
      for (final failure in TransportFailure.values) {
        final message = TransportException(failure, 'detail').userMessage;
        expect(message, isNotEmpty, reason: failure.name);
        expect(message, isNot(contains('Exception')));
      }
    });
  });

  group('what the privacy screen is given', () {
    test('the request is recorded before the answer arrives', () async {
      await send(
        clientReturning((_) async => http.Response(answerBody(), 200)),
      );

      expect(log.entries, hasLength(1));
      final record = log.last!;
      expect(record.endpoint, 'https://openrouter.ai/api/v1/messages');
      expect(record.model, 'anthropic/claude-opus-5.5');
      expect(record.toolNames, ['get_months_with_data']);
      expect(record.dataCollectionDenied, isTrue);
      expect(record.byteCount, greaterThan(0));
      expect(record.inputTokens, 1200);
      expect(record.cacheReadTokens, 900);
      expect(record.cacheHit, isTrue);
      expect(record.costUsd, 0.0021);
      expect(record.stopReason, 'end_turn');
    });

    test('the key is nowhere in the record', () async {
      await send(
        clientReturning((_) async => http.Response(answerBody(), 200)),
      );
      final record = log.last!;

      expect(record.headers['Authorization'], '••••••••');
      expect(record.headers['Authorization'], isNot(contains(apiKey)));
      expect(record.body, isNot(contains(apiKey)));
      expect(record.body, isNot(contains('0123456789abcdef')));
      // The body is still the real payload, not a paraphrase.
      expect(record.body, contains('get_months_with_data'));
      expect(record.body, contains('"data_collection": "deny"'));
    });

    test('a failed request is recorded too, with why', () async {
      try {
        await send(clientReturning((_) async => http.Response('nope', 401)));
      } on TransportException {
        // expected
      }

      expect(log.entries, hasLength(1));
      expect(log.last!.failure, contains('unauthorized'));
      expect(log.last!.inputTokens, isNull);
    });

    test('a cache miss is visible rather than silent', () async {
      await send(
        clientReturning(
          (_) async => http.Response(
            answerBody(
              usage: const {
                'input_tokens': 1200,
                'output_tokens': 40,
                'cache_read_input_tokens': 0,
                'cache_creation_input_tokens': 1100,
              },
            ),
            200,
          ),
        ),
      );

      expect(log.last!.cacheHit, isFalse);
      expect(log.last!.cacheWriteTokens, 1100);
    });
  });

  group('streaming', () {
    /// One SSE frame.
    String frame(String event, Map<String, Object?> data) =>
        'event: $event\ndata: ${jsonEncode({'type': event, ...data})}\n\n';

    /// A client that answers with [chunks], one network chunk each.
    OpenRouterClient streamingClient(List<String> chunks, {int status = 200}) {
      return OpenRouterClient(
        log: log,
        clock: () => DateTime(2026, 12, 5, 10, 30),
        client: MockClient.streaming((request, _) async {
          sent.add(request as http.Request);
          return http.StreamedResponse(
            Stream.fromIterable(chunks.map(utf8.encode)),
            status,
            headers: const {'content-type': 'text/event-stream'},
          );
        }),
      );
    }

    List<String> textAnswer() => [
      frame('message_start', {
        'message': {
          'id': 'msg_stream',
          'model': 'anthropic/claude-opus-5.5',
          'usage': {'input_tokens': 1200, 'cache_read_input_tokens': 900},
        },
      }),
      frame('content_block_start', {
        'index': 0,
        'content_block': {'type': 'text', 'text': ''},
      }),
      frame('content_block_delta', {
        'index': 0,
        'delta': {'type': 'text_delta', 'text': 'You have '},
      }),
      frame('content_block_delta', {
        'index': 0,
        'delta': {'type': 'text_delta', 'text': '**Rs 1,615**'},
      }),
      frame('content_block_delta', {
        'index': 0,
        'delta': {'type': 'text_delta', 'text': ' left.'},
      }),
      frame('content_block_stop', {'index': 0}),
      frame('message_delta', {
        'delta': {'stop_reason': 'end_turn'},
        'usage': {'output_tokens': 40, 'cost': 0.0021},
      }),
      frame('message_stop', {}),
      'data: [DONE]\n\n',
    ];

    Future<ModelResponse> stream(
      OpenRouterClient client, {
      void Function(String)? onText,
    }) {
      return client.send(
        apiKey: apiKey,
        model: 'anthropic/claude-opus-5.5',
        messages: [
          {'role': 'user', 'content': 'How much is left?'},
        ],
        systemPrompt: 'You are a finance assistant.',
        tools: const [_Trivial()],
        sessionId: 'et-session-1',
        onText: onText ?? (_) {},
      );
    }

    test('the text arrives in pieces and ends up whole', () async {
      final seen = <String>[];

      final response = await stream(
        streamingClient(textAnswer()),
        onText: seen.add,
      );

      expect(seen, [
        'You have ',
        'You have **Rs 1,615**',
        'You have **Rs 1,615** left.',
      ]);
      expect(response.text, 'You have **Rs 1,615** left.');
      expect(response.stopReason, 'end_turn');
      expect(response.id, 'msg_stream');
    });

    test('usage is assembled from both ends of the stream', () async {
      final response = await stream(streamingClient(textAnswer()));

      expect(response.usage.inputTokens, 1200);
      expect(response.usage.outputTokens, 40);
      expect(response.usage.cacheReadTokens, 900);
      expect(response.usage.costUsd, 0.0021);
      expect(log.last!.outputTokens, 40);
    });

    test('streaming is asked for only when somebody is watching', () async {
      await stream(streamingClient(textAnswer()));
      expect(jsonDecode(sent.single.body), containsPair('stream', true));

      sent.clear();
      await send(
        clientReturning((_) async => http.Response(answerBody(), 200)),
      );
      expect(
        (jsonDecode(sent.single.body) as Map).containsKey('stream'),
        isFalse,
      );
    });

    test('a tool call is reassembled from its JSON pieces', () async {
      final response = await stream(
        streamingClient([
          frame('message_start', {
            'message': {'id': 'msg_tools', 'usage': <String, Object?>{}},
          }),
          frame('content_block_start', {
            'index': 0,
            'content_block': {
              'type': 'tool_use',
              'id': 'toolu_1',
              'name': 'query_expenses',
              'input': <String, Object?>{},
            },
          }),
          frame('content_block_delta', {
            'index': 0,
            'delta': {'type': 'input_json_delta', 'partial_json': '{"tag_'},
          }),
          frame('content_block_delta', {
            'index': 0,
            'delta': {'type': 'input_json_delta', 'partial_json': 'id":"tag'},
          }),
          frame('content_block_delta', {
            'index': 0,
            'delta': {'type': 'input_json_delta', 'partial_json': '_food"}'},
          }),
          frame('content_block_stop', {'index': 0}),
          frame('message_delta', {
            'delta': {'stop_reason': 'tool_use'},
            'usage': {'output_tokens': 20},
          }),
        ]),
      );

      expect(response.wantsTools, isTrue);
      final call = response.toolUses.single;
      expect(call.name, 'query_expenses');
      expect(call.input, {'tag_id': 'tag_food'});
    });

    test('an empty text block is left out of the message', () async {
      // A block that opened and never received a delta is not a turn the
      // API will accept back.
      final response = await stream(
        streamingClient([
          frame('message_start', {
            'message': {'id': 'msg_empty', 'usage': <String, Object?>{}},
          }),
          frame('content_block_start', {
            'index': 0,
            'content_block': {'type': 'text', 'text': ''},
          }),
          frame('content_block_stop', {'index': 0}),
          frame('message_delta', {
            'delta': {'stop_reason': 'end_turn'},
            'usage': <String, Object?>{},
          }),
        ]),
      );

      expect(response.content, isEmpty);
      expect(response.text, '');
    });

    test('a line that is not an event is ignored, not fatal', () async {
      final response = await stream(
        streamingClient([
          ': a comment the server sent\n\n',
          'data: not json at all\n\n',
          ...textAnswer(),
        ]),
      );

      expect(response.text, 'You have **Rs 1,615** left.');
    });

    test('a refusal mid-stream is still the failure it is', () async {
      await expectLater(
        stream(
          streamingClient(['{"error":{"message":"bad key"}}'], status: 401),
        ),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.unauthorized,
          ),
        ),
      );
    });

    test('a 200 carrying an error object instead of a stream', () async {
      await expectLater(
        stream(streamingClient(['{"error":{"message":"provider exploded"}}'])),
        throwsA(
          isA<TransportException>().having(
            (error) => error.failure,
            'failure',
            TransportFailure.server,
          ),
        ),
      );
    });

    test('an error event inside the stream is a server failure', () async {
      await expectLater(
        stream(
          streamingClient([
            frame('message_start', {
              'message': {'id': 'msg_x', 'usage': <String, Object?>{}},
            }),
            frame('error', {
              'error': {'message': 'overloaded'},
            }),
          ]),
        ),
        throwsA(isA<TransportException>()),
      );
    });

    test('the key is still masked in the log', () async {
      await stream(streamingClient(textAnswer()));

      expect(log.last!.headers['Authorization'], isNot(contains(apiKey)));
    });
  });
}
