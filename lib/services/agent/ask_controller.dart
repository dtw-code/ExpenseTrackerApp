/// What the chat screen talks to.
///
/// Holds the conversation, drives one turn at a time, and turns a transport
/// failure into something a person can act on. No finance logic and no
/// widgets, so the whole of the screen's behaviour can be tested without
/// pumping a frame.
library;

import 'package:flutter/foundation.dart';

import 'package:expense_tracker/models/agent_message.dart';
import 'package:expense_tracker/services/agent/agent_runner.dart';
import 'package:expense_tracker/services/agent/conversation.dart';
import 'package:expense_tracker/services/agent/grounding.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';

/// Why the screen cannot send anything right now.
enum AskBlocker {
  /// No key saved, or the saved one stopped working: setup, not a retry.
  needsKey,

  /// The user turned conversation off themselves.
  onDeviceOnly,

  /// The conversation's token budget is spent.
  budgetSpent,

  /// The data policy left no provider able to serve this model. Changing a
  /// setting is the only thing that helps, so the screen offers that and
  /// not a retry.
  dataPolicy,

  /// Anything else — offline, rate limited, a provider having a bad day.
  retryable,
}

class AskController extends ChangeNotifier {
  AskController({Conversation? conversation, AgentRunner? runner})
    : conversation = conversation ?? Conversation(),
      _runner = runner ?? AgentRunner() {
    // The transcript is the conversation's to own, so the screen has to
    // hear about a message the moment it lands rather than at the end of
    // the turn.
    this.conversation.addListener(notifyListeners);
  }

  @override
  void dispose() {
    conversation.removeListener(notifyListeners);
    super.dispose();
  }

  final Conversation conversation;
  final AgentRunner _runner;

  bool _isLoading = false;
  bool _isSending = false;
  String? _failure;
  AskBlocker? _blocker;
  GroundingReport? _lastGrounding;

  /// True while the saved conversation is being read back.
  bool get isLoading => _isLoading;

  /// True while a turn is in flight.
  bool get isSending => _isSending;

  /// The last failure, in the words the user should see.
  String? get failure => _failure;

  AskBlocker? get blocker => _blocker;

  /// Whether the last answer's figures all came from tool results.
  ///
  /// Shown rather than hidden: an answer the check cannot account for is
  /// exactly the answer someone should not act on.
  GroundingReport? get lastGrounding => _lastGrounding;

  List<AgentMessage> get messages => conversation.messages;

  double get costSoFar => _runner.costSoFar;

  int get tokensSpent => _runner.tokensSpent;

  /// Reads the saved conversation and primes the model's view of it.
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();

    await conversation.resumeLatest();
    _runner.restore(conversation.toWireMessages());

    _isLoading = false;
    notifyListeners();
  }

  Future<void> startNew() async {
    await conversation.startNew();
    _runner.reset();
    _failure = null;
    _blocker = null;
    _lastGrounding = null;
    notifyListeners();
  }

  /// Asks one question and records the answer.
  ///
  /// The user's words are saved before the request goes out, so a failed
  /// turn still shows what was asked; [retryLast] sends it again without
  /// making them type it twice.
  Future<void> send(String text) async {
    final question = text.trim();
    if (question.isEmpty || _isSending) return;

    await conversation.addUser(question);
    await _runTurn(question);
  }

  /// Sends the last question again, after a failure.
  ///
  /// The question is already in the transcript, so this adds no second copy
  /// of the user's words.
  Future<void> retryLast() async {
    final last = messages.isEmpty ? null : messages.last;
    if (last == null || last.role != MessageRole.user || _isSending) return;
    await _runTurn(last.text);
  }

  Future<void> _runTurn(String question) async {
    _isSending = true;
    _failure = null;
    _blocker = null;
    _lastGrounding = null;
    notifyListeners();

    try {
      final turn = await _runner.ask(question);
      final answer = turn.text.trim().isEmpty
          ? 'I did not get an answer back. Ask again.'
          : turn.text.trim();

      _lastGrounding = checkGrounding(
        answer,
        turn.toolCalls.map((call) => call.resultJson),
      );

      await conversation.addAssistant(
        answer,
        toolCalls: [for (final call in turn.toolCalls) call.toSummary()],
      );
    } on TransportException catch (error) {
      _failure = error.userMessage;
      _blocker = _blockerFor(error.failure);
    } finally {
      _isSending = false;
      notifyListeners();
    }
  }

  static AskBlocker _blockerFor(TransportFailure failure) {
    switch (failure) {
      case TransportFailure.unauthorized:
        return AskBlocker.needsKey;
      case TransportFailure.onDeviceOnly:
        return AskBlocker.onDeviceOnly;
      case TransportFailure.budgetSpent:
        return AskBlocker.budgetSpent;
      case TransportFailure.noProviderForPolicy:
        return AskBlocker.dataPolicy;
      case TransportFailure.offline:
      case TransportFailure.outOfCredit:
      case TransportFailure.rateLimited:
      case TransportFailure.server:
      case TransportFailure.badResponse:
        return AskBlocker.retryable;
    }
  }
}
