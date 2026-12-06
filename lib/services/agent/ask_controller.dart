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
import 'package:expense_tracker/services/agent/thread_summary.dart';
import 'package:expense_tracker/services/agent/transport/openrouter_client.dart';
import 'package:expense_tracker/services/agent/write_gate.dart';
import 'package:expense_tracker/services/action_log.dart';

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
      // This is where writing is switched on, and the only place: the chat
      // is the one screen that can show a confirmation card, so it is the
      // one runner allowed to reach a write tool. Anything else that builds
      // an AgentRunner stays read-only by default.
      _runner = runner ?? AgentRunner(allowWrites: true) {
    // The transcript is the conversation's to own, so the screen has to
    // hear about a message the moment it lands rather than at the end of
    // the turn.
    this.conversation.addListener(notifyListeners);
    _runner.gate.addListener(notifyListeners);
  }

  @override
  void dispose() {
    conversation.removeListener(notifyListeners);
    _runner.gate.removeListener(notifyListeners);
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

  /// True from the moment Stop is pressed until the turn actually ends.
  ///
  /// Its own state because the two are not the same: a stop is a request,
  /// and the second or so between asking and the turn reaching a tidy
  /// exit is time the button has to account for rather than look dead.
  bool get isStopping => _isStopping;
  bool _isStopping = false;

  /// Asks the turn in flight to stop.
  ///
  /// What has already been written stays, and so does any record a tool
  /// made before the stop — the Undo covers that, and it is the honest
  /// thing to leave on screen.
  void stop() {
    if (!_isSending || _isStopping) return;
    _isStopping = true;
    _runner.stop();
    notifyListeners();
  }

  /// The answer as far as it has arrived, while a turn is in flight.
  ///
  /// Empty until the model starts writing. The screen shows this in place
  /// of the "thinking" line, so a slow answer reads as a slow answer and
  /// not as a stall.
  String get streamingText => _streamingText;
  String _streamingText = '';

  /// The last failure, in the words the user should see.
  String? get failure => _failure;

  AskBlocker? get blocker => _blocker;

  /// Whether the last answer's figures all came from tool results.
  ///
  /// Shown rather than hidden: an answer the check cannot account for is
  /// exactly the answer someone should not act on.
  GroundingReport? get lastGrounding => _lastGrounding;

  List<AgentMessage> get messages => conversation.messages;

  /// Writes the model has asked for and nobody has agreed to yet.
  ///
  /// The card the user taps lives off this list. Nothing in it has touched
  /// the database; see `write_gate.dart` for why the model cannot make it.
  List<PendingWrite> get pendingWrites => _runner.gate.pending;

  /// What the last confirmed write did, so the chat can offer an Undo.
  WriteOutcome? get lastWrite => _lastWrite;
  WriteOutcome? _lastWrite;

  /// Set when an undo was refused, in the words the user should see.
  String? get undoMessage => _undoMessage;
  String? _undoMessage;

  /// Every saved thread, newest first. Refreshed when one is opened,
  /// started or deleted, and when the screen loads.
  List<ThreadSummary> get threads => List.unmodifiable(_threads);
  List<ThreadSummary> _threads = const [];

  /// Which thread is on screen, so the list can mark it.
  String get conversationId => conversation.conversationId;

  Future<void> refreshThreads() async {
    _threads = await conversation.threads();
    notifyListeners();
  }

  /// Opens a thread the user picked. The model's view of the conversation
  /// is rebuilt from it, so the next question belongs to that thread and
  /// to no other.
  Future<void> openThread(String id) async {
    if (_isSending || id == conversation.conversationId) return;
    _isLoading = true;
    notifyListeners();

    await conversation.openThread(id);
    _runner
      ..reset()
      ..bindConversation(id)
      ..restore(conversation.toWireMessages());
    _runner.gate.clear();
    _failure = null;
    _blocker = null;
    _lastGrounding = null;
    _lastWrite = null;
    _undoMessage = null;

    _isLoading = false;
    await refreshThreads();
  }

  Future<void> deleteThread(String id) async {
    await conversation.deleteThread(id);
    if (conversation.messages.isEmpty) {
      _runner
        ..reset()
        ..bindConversation(conversation.conversationId);
      _runner.gate.clear();
    }
    await refreshThreads();
  }

  double get costSoFar => _runner.costSoFar;

  int get tokensSpent => _runner.tokensSpent;

  /// Opens the screen on a conversation of its own.
  ///
  /// It used to reopen whatever was last on screen, on the reasoning that
  /// coming back usually means following something up. In use it does
  /// not: the chat is reached from a button on the home screen, and what
  /// somebody has in mind when they press it is the thing they want to
  /// ask now, not the thread they left behind on Tuesday. Resuming put
  /// that question at the end of a transcript they had to scroll past,
  /// and paid for the old turns in tokens on every request.
  ///
  /// Nothing is lost by it. A thread is saved the moment it has a
  /// message in it, the list is one tap away, and a conversation opened
  /// and left unused writes no row at all.
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();

    await conversation.startNew();
    _runner
      ..reset()
      ..bindConversation(conversation.conversationId);
    _runner.gate.clear();

    _isLoading = false;
    await refreshThreads();
  }

  Future<void> startNew() async {
    await conversation.startNew();
    _runner
      ..reset()
      ..bindConversation(conversation.conversationId);
    _runner.gate.clear();
    _failure = null;
    _blocker = null;
    _lastGrounding = null;
    _lastWrite = null;
    _undoMessage = null;
    await refreshThreads();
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
    _isStopping = false;
    _failure = null;
    _blocker = null;
    _lastGrounding = null;
    notifyListeners();

    // What the gate had already run before this turn, so a write made
    // during it can be told apart from one the user is still looking at
    // the Undo for.
    final writesBefore = _runner.gate.lastOutcome;

    try {
      final turn = await _runner.ask(
        question,
        onText: (text) {
          _streamingText = text;
          notifyListeners();
        },
      );
      final answer = turn.text.trim().isEmpty
          ? 'I did not get an answer back. Ask again.'
          : turn.text.trim();

      _lastGrounding = checkGrounding(
        answer,
        turn.toolCalls.map((call) => call.resultJson),
      );

      // An additive write runs without a card, so the Undo is the only
      // thing standing between the user and a row they did not want. It
      // has to be here the moment the turn ends.
      final ranNow = _runner.gate.lastOutcome;
      if (ranNow != null && ranNow != writesBefore) _lastWrite = ranNow;

      await conversation.addAssistant(
        answer,
        toolCalls: [for (final call in turn.toolCalls) call.toSummary()],
      );
    } on TransportException catch (error) {
      _failure = error.userMessage;
      _blocker = _blockerFor(error.failure);
    } finally {
      _isSending = false;
      _isStopping = false;
      _streamingText = '';
      notifyListeners();
      // A thread's title is its first question and its date is its last
      // message, so the list is stale the moment a turn ends.
      await refreshThreads();
    }
  }

  /// Runs a pending write, on the user's tap and nothing else.
  ///
  /// The outcome is added to the transcript as the assistant's own line, so
  /// the conversation records what happened and a follow-up question makes
  /// sense after a restart.
  Future<void> confirmWrite(String id) async {
    final write = _runner.gate.byId(id);
    if (write == null) return;

    _failure = null;
    _undoMessage = null;
    notifyListeners();

    try {
      final outcome = await _runner.gate.commit(id);
      _lastWrite = outcome;
      await conversation.addAssistant(outcome.summary);
    } catch (error) {
      // A write that fails is the one thing the user must not be left
      // guessing about, so it is said plainly rather than logged.
      _failure = 'That could not be saved: $error';
      _blocker = null;
    }
    notifyListeners();
  }

  /// Drops a pending write the user declined, and tells the model so in
  /// the transcript rather than leaving it to assume.
  Future<void> cancelWrite(String id) async {
    final write = _runner.gate.byId(id);
    if (write == null) return;
    _runner.gate.cancel(id);
    await conversation.addAssistant(
      'Not saved — you cancelled "${write.title.toLowerCase()}".',
    );
    notifyListeners();
  }

  /// Reverses the last confirmed write.
  Future<void> undoLastWrite() async {
    final actionId = _lastWrite?.actionId;
    if (actionId == null) return;

    final result = await ActionLog.instance.undo(actionId);
    if (result.ok) {
      _lastWrite = null;
      _undoMessage = null;
      await conversation.addAssistant('Undone.');
    } else {
      // A stale undo is refused by C3's rules; the reason is the user's to
      // read, not something to swallow.
      _undoMessage = result.refusal;
    }
    notifyListeners();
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
