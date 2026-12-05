/// The one place a request leaves this device.
///
/// It posts to OpenRouter's **Anthropic-native** endpoint,
/// `POST https://openrouter.ai/api/v1/messages`, which takes Anthropic's own
/// body: `system`, `messages`, `tools[].input_schema`, `tool_use` blocks,
/// `thinking`, `output_config`, top-level `cache_control`, `stop_reason`.
/// That is why `AgentTool.definition()` goes over the wire untouched. The
/// OpenAI-shaped `/chat/completions` path would mean re-shaping every tool,
/// re-parsing `arguments` out of a JSON string, and replaying reasoning
/// blocks byte-identical — all for nothing.
///
/// Two habits this transport is built around:
///
/// * **A parameter a model does not support is ignored silently.** No error
///   comes back. So nothing here trusts that a field was honoured: the
///   effort setting, the cache breakpoint and the data policy are all
///   recorded as sent, and [ModelResponse.usage] is what proves the cache
///   actually worked.
/// * **A cache belongs to one provider.** OpenRouter serves Claude through
///   several, so an unpinned request can land elsewhere and miss a cache
///   that exists. Every request carries a `session_id` to pin it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';
import 'package:expense_tracker/services/agent/transport/response_parsing.dart';

/// Why a request did not produce an answer.
enum TransportFailure {
  /// The device has no usable connection. Everything on-device still works.
  offline,

  /// No key saved, or the key stopped working. Send the user back to setup.
  unauthorized,

  /// The key is out of credit, or past its own limit.
  outOfCredit,

  /// Too many requests. Worth retrying.
  rateLimited,

  /// OpenRouter or the provider failed. Worth retrying.
  server,

  /// A 200 that could not be read as a message.
  badResponse,

  /// On-device-only mode is on, so nothing was sent.
  onDeviceOnly,

  /// The conversation has spent its token budget.
  budgetSpent,

  /// The request's data policy ruled out every provider that serves this
  /// model. Free models are the usual cause: their endpoints generally keep
  /// and train on what they are sent, so "refuse providers that keep data"
  /// leaves nowhere to send the request. Not a retry — a choice.
  noProviderForPolicy,
}

class TransportException implements Exception {
  const TransportException(this.failure, this.message);

  final TransportFailure failure;
  final String message;

  /// What the user is told. Plain, and never blames them for a server fault.
  String get userMessage => switch (failure) {
    TransportFailure.offline =>
      'No connection. Everything except the conversation still works.',
    TransportFailure.unauthorized =>
      'Your OpenRouter key is no longer working. Enter it again to carry on.',
    TransportFailure.outOfCredit => 'That key is out of credit on OpenRouter.',
    TransportFailure.rateLimited => 'Too many requests. Try again shortly.',
    TransportFailure.server => 'OpenRouter had a problem. Try again shortly.',
    TransportFailure.badResponse => 'The answer could not be read. Try again.',
    TransportFailure.onDeviceOnly =>
      'On-device only is on, so nothing was sent.',
    TransportFailure.budgetSpent =>
      'This conversation has used its token budget. Start a new one.',
    TransportFailure.noProviderForPolicy =>
      'This model is only served by providers that keep what they are sent, '
          'which your data policy refuses. Allow them for this model, or '
          'pick a paid one.',
  };

  @override
  String toString() => 'TransportException($failure): $message';
}

/// What came back, in Anthropic's shape.
class ModelResponse {
  const ModelResponse({
    required this.id,
    required this.model,
    required this.content,
    required this.stopReason,
    required this.usage,
  });

  final String id;
  final String model;

  /// `text`, `tool_use` and `thinking` blocks, as sent.
  final List<Map<String, Object?>> content;

  /// `end_turn`, `tool_use`, `max_tokens`, `refusal`, and the rest.
  final String? stopReason;

  final TokenUsage usage;

  bool get wantsTools => stopReason == 'tool_use';

  /// Every `tool_use` block in the turn, validated. More than one is
  /// normal. The blocks were checked when the reply was read, so reading
  /// one here cannot throw.
  List<ToolUse> get toolUses => toolUsesIn(content);

  /// The visible text, joined.
  String get text => [
    for (final block in content)
      if (block['type'] == 'text') (block['text'] as String? ?? ''),
  ].where((part) => part.isNotEmpty).join('\n');
}

class TokenUsage {
  const TokenUsage({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cacheReadTokens = 0,
    this.cacheWriteTokens = 0,
    this.costUsd,
  });

  final int inputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;

  /// What OpenRouter says the call cost, in dollars.
  final double? costUsd;

  int get total => inputTokens + outputTokens;

  /// Throws [ResponseFormatException] if a field is there but unreadable.
  /// A numeric string is read as the number it plainly is; see
  /// `response_parsing.dart` for why that lenience is safe and the rest is
  /// not.
  static TokenUsage fromJson(Map<String, Object?>? usage) {
    if (usage == null) return const TokenUsage();
    int count(String field) => optionalNumber(usage, field)?.toInt() ?? 0;
    return TokenUsage(
      inputTokens: count('input_tokens'),
      outputTokens: count('output_tokens'),
      cacheReadTokens: count('cache_read_input_tokens'),
      cacheWriteTokens: count('cache_creation_input_tokens'),
      costUsd: optionalNumber(usage, 'cost')?.toDouble(),
    );
  }
}

class OpenRouterClient {
  OpenRouterClient({
    http.Client? client,
    RequestLog? log,
    Duration? timeout,
    DateTime Function()? clock,
  }) : _client = client ?? http.Client(),
       _log = log ?? RequestLog.instance,
       _timeout = timeout ?? const Duration(seconds: 90),
       _now = clock ?? DateTime.now;

  final http.Client _client;
  final RequestLog _log;
  final Duration _timeout;
  final DateTime Function() _now;

  static final endpoint = Uri.parse('https://openrouter.ai/api/v1/messages');

  /// Sends one turn and returns the answer.
  ///
  /// [sessionId] pins the request to one provider so a warm cache is still
  /// there next turn. [effort] is the depth control: thinking is always on
  /// for these models and cannot be switched off, so `low` is the lever for
  /// a lookup and `high` for advice.
  Future<ModelResponse> send({
    required String apiKey,
    required String model,
    required List<Map<String, Object?>> messages,
    required String systemPrompt,
    List<AgentTool> tools = const [],
    required String sessionId,
    String effort = 'medium',
    int maxTokens = 16000,
    bool denyDataCollection = true,
    bool requireZeroRetention = false,
  }) async {
    final definitions = [for (final tool in tools) tool.definition()];

    final body = <String, Object?>{
      'model': model,
      'max_tokens': maxTokens,
      // The stable prefix, and the cache breakpoint with it. The snapshot
      // and the conversation go after it, in `messages`, because they change
      // every turn and would otherwise invalidate everything behind them.
      'system': [
        {
          'type': 'text',
          'text': systemPrompt,
          'cache_control': {'type': 'ephemeral'},
        },
      ],
      if (definitions.isNotEmpty) 'tools': definitions,
      'messages': messages,
      // Depth only. Thinking cannot be disabled on these models, and asking
      // for that is a 400, so the parameter is left out entirely.
      'output_config': {'effort': effort},
      // The user's own OpenRouter account, so the app cannot assume its
      // privacy settings. The policy rides on every request instead.
      'provider': {
        if (denyDataCollection) 'data_collection': 'deny',
        if (requireZeroRetention) 'zdr': true,
      },
      // Keeps the turn on one provider, which is where the cache lives.
      'session_id': sessionId,
    };

    final headers = {
      'Authorization': 'Bearer $apiKey',
      'Content-Type': 'application/json',
    };

    var record = SentRequest.record(
      at: _now(),
      endpoint: endpoint.toString(),
      model: model,
      headers: headers,
      body: body,
      toolNames: [for (final tool in tools) tool.name],
      dataCollectionDenied: denyDataCollection,
      secret: apiKey,
    );
    _log.add(record);

    http.Response response;
    try {
      response = await _client
          .post(endpoint, headers: headers, body: jsonEncode(body))
          .timeout(_timeout);
    } on SocketException catch (error) {
      throw _fail(record, TransportFailure.offline, error.message);
    } on http.ClientException catch (error) {
      throw _fail(record, TransportFailure.offline, error.message);
    } on TimeoutException {
      throw _fail(record, TransportFailure.server, 'Timed out.');
    }

    if (_isPolicyRefusal(response.statusCode, response.body)) {
      throw _fail(
        record,
        TransportFailure.noProviderForPolicy,
        'HTTP ${response.statusCode}: ${_briefly(response.body)}',
      );
    }

    final failure = _failureFor(response.statusCode);
    if (failure != null) {
      throw _fail(
        record,
        failure,
        'HTTP ${response.statusCode}: ${_briefly(response.body)}',
      );
    }

    final Map<String, Object?> decoded;
    try {
      final parsed = jsonDecode(response.body);
      if (parsed is! Map) throw const FormatException('not an object');
      decoded = parsed.cast<String, Object?>();
    } on FormatException catch (error) {
      throw _fail(record, TransportFailure.badResponse, error.message);
    }

    // A 200 can still carry an error object.
    if (decoded['error'] != null) {
      throw _fail(
        record,
        TransportFailure.server,
        _briefly(jsonEncode(decoded['error'])),
      );
    }

    // Everything from here reads fields a translator assembled, so it goes
    // through the strict readers and any surprise becomes one controlled
    // failure rather than a TypeError nobody catches.
    final TokenUsage usage;
    final String? stopReason;
    final List<Map<String, Object?>> content;
    final String id;
    final String answeringModel;
    try {
      usage = TokenUsage.fromJson(optionalObject(decoded, 'usage'));
      stopReason = optionalString(decoded, 'stop_reason');
      content = contentBlocks(decoded);
      id = optionalString(decoded, 'id') ?? '';
      answeringModel = optionalString(decoded, 'model') ?? model;
      // Reading them once here means a malformed tool call is caught now,
      // beside the request that caused it, and not later in the loop.
      toolUsesIn(content);
    } on ResponseFormatException catch (error) {
      throw _fail(record, TransportFailure.badResponse, error.message);
    }

    record = record.withResult(
      inputTokens: usage.inputTokens,
      outputTokens: usage.outputTokens,
      cacheReadTokens: usage.cacheReadTokens,
      cacheWriteTokens: usage.cacheWriteTokens,
      costUsd: usage.costUsd,
      stopReason: stopReason,
    );
    _log.completeLast(record);

    return ModelResponse(
      id: id,
      model: answeringModel,
      content: content,
      stopReason: stopReason,
      usage: usage,
    );
  }

  /// Records the failure against the request before throwing, so the privacy
  /// screen shows what was attempted and not only what succeeded.
  TransportException _fail(
    SentRequest record,
    TransportFailure failure,
    String message,
  ) {
    _log.completeLast(record.withResult(failure: '${failure.name}: $message'));
    return TransportException(failure, message);
  }

  /// Nothing branches on 401 alone: OpenRouter does not document what an
  /// invalid or revoked key returns, so every 4xx about authentication is
  /// treated the same way — tell the user the key stopped working.
  static TransportFailure? _failureFor(int status) {
    if (status == 200) return null;
    if (status == 401 || status == 403) return TransportFailure.unauthorized;
    if (status == 402) return TransportFailure.outOfCredit;
    if (status == 429) return TransportFailure.rateLimited;
    if (status >= 500) return TransportFailure.server;
    return TransportFailure.badResponse;
  }

  /// "No endpoints found matching your data policy".
  ///
  /// OpenRouter answers this with a 404, which would otherwise be read as a
  /// malformed response and told to the user as "try again" — advice that
  /// can only ever fail, because nothing about trying again changes the
  /// policy. The body is matched rather than the status: 404 alone means
  /// something else entirely.
  static bool _isPolicyRefusal(int status, String body) {
    if (status == 200) return false;
    final text = body.toLowerCase();
    return text.contains('data policy') ||
        text.contains('no endpoints found matching');
  }

  static String _briefly(String body) {
    final trimmed = body.trim();
    return trimmed.length <= 300 ? trimmed : '${trimmed.substring(0, 300)}…';
  }

  void close() => _client.close();
}
