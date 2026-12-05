/// The agent loop: send, run whatever tools came back, send again.
///
/// Everything the model can reach is a tool in [ToolRegistry], so this file
/// holds no finance logic at all — it is transport, policy and bookkeeping.
/// The conversation lives in memory here; persisting it is C7's job.
///
/// What leaves the device, and what does not:
///
/// * The opening payload is the **snapshot plus the taxonomy** — figures
///   already totalled — never a dump of rows. Raw transactions go out only
///   when the model asks for them by calling a read tool, which is a choice
///   it has to make and the privacy screen shows.
/// * With on-device-only on, nothing is sent at all. Manual entry, every
///   read tool and every calculator keep working, because none of them need
///   this class.
library;

import 'dart:convert';

import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/agent/transport/api_key_store.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';

/// One tool call, for the transcript and for the UI.
class ToolCallRecord {
  const ToolCallRecord({
    required this.name,
    required this.arguments,
    required this.ok,
    required this.elapsed,
  });

  final String name;
  final Map<String, Object?> arguments;
  final bool ok;
  final Duration elapsed;
}

/// What one turn produced.
class AgentTurn {
  const AgentTurn({
    required this.text,
    required this.toolCalls,
    required this.usage,
    required this.rounds,
    this.stopReason,
  });

  final String text;
  final List<ToolCallRecord> toolCalls;

  /// Tokens and cost across every round of this turn.
  final TurnUsage usage;

  /// How many times the model was called. More than one means it used tools.
  final int rounds;

  final String? stopReason;
}

class TurnUsage {
  const TurnUsage({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cacheReadTokens = 0,
    this.costUsd = 0,
  });

  final int inputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final double costUsd;

  int get total => inputTokens + outputTokens;

  TurnUsage plus(TokenUsage other) {
    return TurnUsage(
      inputTokens: inputTokens + other.inputTokens,
      outputTokens: outputTokens + other.outputTokens,
      cacheReadTokens: cacheReadTokens + other.cacheReadTokens,
      costUsd: costUsd + (other.costUsd ?? 0),
    );
  }
}

class AgentRunner {
  AgentRunner({
    ToolRegistry? registry,
    OpenRouterClient? client,
    ApiKeyStore? keys,
    AgentSettings? settings,
    RequestLog? log,
    String? sessionId,
    int maxRounds = 8,
  }) : _registry = registry ?? ToolRegistry(),
       _client = client ?? OpenRouterClient(),
       _keys = keys ?? ApiKeyStore(),
       _settings = settings ?? AgentSettings(),
       _log = log ?? RequestLog.instance,
       // Pins every turn of this conversation to one provider, which is
       // where its cache lives.
       _sessionId =
           sessionId ??
           'et-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}',
       _maxRounds = maxRounds;

  final ToolRegistry _registry;
  final OpenRouterClient _client;
  final ApiKeyStore _keys;
  final AgentSettings _settings;
  final RequestLog _log;
  final String _sessionId;

  /// A ceiling on tool rounds in one turn, so a model that keeps calling
  /// tools cannot loop forever on someone's phone battery.
  final int _maxRounds;

  final List<Map<String, Object?>> _messages = [];
  int _tokensSpent = 0;

  List<Map<String, Object?>> get messages => List.unmodifiable(_messages);

  int get tokensSpent => _tokensSpent;

  String get sessionId => _sessionId;

  void reset() {
    _messages.clear();
    _tokensSpent = 0;
  }

  /// The instructions, held apart from the conversation so they sit in the
  /// cached prefix. Deliberately short: the tool descriptions carry the
  /// detail, and repeating it here would only be a second thing to keep in
  /// step.
  static const systemPrompt = '''
You are the finance assistant inside an expense tracker on the user's phone.
All amounts are Indian rupees.

Read before you answer. Call get_snapshot for where things stand, and
get_taxonomy before reasoning about any subcategory or tag — the user can
rename a group or move a tag, which changes what every total means.

Never do arithmetic yourself. Every rupee figure that is not a straight
total from a tool comes from a calc_* tool: safe-to-spend, affordability,
what-if, annualising, break-even, savings plans, settlement. Choose the
calculation and explain the result; do not perform the sum.

Budget and cash are different questions. Budget is "am I inside the plan I
set"; cash is "will the money be there", which counts bills still due. When
you answer a cash question, say what was counted.

Loans are a separate book. Money the user has lent or borrowed never enters
a budget or cash figure. Settling up is its own tool.

You can read and calculate. You cannot change anything yet, so if the user
asks you to add, edit or delete something, say so plainly and tell them
where in the app to do it.

Be brief and concrete. Give the figure, then the one sentence that makes it
useful. Do not pad, do not moralise about spending, and never invent a
number you did not get from a tool.
''';

  /// Runs one user turn to completion.
  ///
  /// Throws [TransportException] when nothing could be sent or the answer
  /// never arrived; the failure is already on the privacy screen by then.
  Future<AgentTurn> ask(String userText, {AgentModelRole? role}) async {
    if (await _settings.onDeviceOnly()) {
      throw const TransportException(
        TransportFailure.onDeviceOnly,
        'On-device-only mode is on.',
      );
    }

    // The budget is a stop, not a cap. A turn's cost is unknown until it has
    // run, so this refuses the turn *after* the budget runs out, and the
    // check inside the loop stops further rounds. The last turn can
    // overshoot; the point is that a conversation cannot run away.
    final budget = await _settings.tokenBudget();
    if (_tokensSpent >= budget) {
      throw const TransportException(
        TransportFailure.budgetSpent,
        'Conversation token budget spent.',
      );
    }

    final apiKey = await _keys.read();
    if (apiKey == null || apiKey.trim().isEmpty) {
      throw const TransportException(
        TransportFailure.unauthorized,
        'No OpenRouter key saved.',
      );
    }

    final chosen = role ?? _roleFor(userText);
    final model = await _settings.modelFor(chosen);
    final denyCollection = await _settings.denyDataCollection();

    _messages.add({'role': 'user', 'content': userText});

    final toolCalls = <ToolCallRecord>[];
    var usage = const TurnUsage();
    var rounds = 0;

    while (true) {
      rounds++;
      final response = await _client.send(
        apiKey: apiKey,
        model: model,
        messages: _messages,
        systemPrompt: systemPrompt,
        tools: _registry.tools,
        sessionId: _sessionId,
        effort: chosen == AgentModelRole.fast ? 'low' : 'high',
        denyDataCollection: denyCollection,
      );

      usage = usage.plus(response.usage);
      _tokensSpent += response.usage.total;

      _messages.add({'role': 'assistant', 'content': response.content});

      if (!response.wantsTools) {
        return AgentTurn(
          text: response.text,
          toolCalls: toolCalls,
          usage: usage,
          rounds: rounds,
          stopReason: response.stopReason,
        );
      }

      // One user message carrying every result. Splitting them across
      // several messages teaches the model to stop calling tools in
      // parallel.
      final results = <Map<String, Object?>>[];
      for (final call in response.toolUses) {
        final name = call['name'] as String? ?? '';
        final arguments =
            (call['input'] as Map?)?.cast<String, Object?>() ?? const {};

        final started = DateTime.now();
        final result = await _registry.invoke(name, arguments);
        final elapsed = DateTime.now().difference(started);

        toolCalls.add(
          ToolCallRecord(
            name: name,
            arguments: arguments,
            ok: result.ok,
            elapsed: elapsed,
          ),
        );

        results.add({
          'type': 'tool_result',
          'tool_use_id': call['id'],
          // A refused tool is a result, not a transport error: the model
          // reads the reason and tries something else.
          'content': jsonEncode(result.toJson()),
          if (!result.ok) 'is_error': true,
        });
      }

      _messages.add({'role': 'user', 'content': results});

      if (rounds >= _maxRounds) {
        return AgentTurn(
          text: response.text.isEmpty
              ? 'That question needed more steps than one turn allows. Ask '
                    'for a narrower piece of it.'
              : response.text,
          toolCalls: toolCalls,
          usage: usage,
          rounds: rounds,
          stopReason: 'max_rounds',
        );
      }

      if (_tokensSpent >= budget) {
        throw const TransportException(
          TransportFailure.budgetSpent,
          'Conversation token budget spent mid-turn.',
        );
      }
    }
  }

  /// Which model a question goes to.
  ///
  /// A lookup does not need the model that writes advice. This is a cheap
  /// guess on the way in; it is not a promise, and anything it gets wrong
  /// costs a little more rather than being wrong.
  static AgentModelRole _roleFor(String userText) {
    final text = userText.toLowerCase();
    const planningWords = [
      'should',
      'afford',
      'advice',
      'plan',
      'why',
      'cut',
      'save',
      'goal',
      'compare',
      'worth',
      'better',
      'improve',
      'what if',
    ];
    for (final word in planningWords) {
      if (text.contains(word)) return AgentModelRole.planning;
    }
    return AgentModelRole.fast;
  }

  /// A single round trip calling one trivial tool, for the setup screen to
  /// prove the transport end to end.
  Future<String> selfTest() async {
    final turn = await ask(
      'Call get_months_with_data and tell me only how many months have '
      'data. One sentence.',
      role: AgentModelRole.fast,
    );
    return turn.text;
  }

  /// What the last request cost, for the indicator in the UI.
  double get costSoFar => _log.costSoFar;
}
