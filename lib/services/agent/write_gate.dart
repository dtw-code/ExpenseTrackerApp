/// Which writes happen at once, and where the rest wait for a person.
///
/// The protocol has two halves, and [approvalFor] is the only place that
/// decides which one a tool gets.
///
/// **A write that touches one record it can put back runs at once.**
/// Recording an expense, a bill, a loan or a split; marking a bill paid or
/// a loan settled. Asking to be shown a card first was costing a tap on
/// the commonest things anyone says here, and the safety it bought was
/// small: it is one row, it is attributed to the agent in the history
/// screen, and undoing it puts the world back exactly as it was. Being
/// easy to undo is the property that makes it safe to do, and that
/// property is C3's, not this file's.
///
/// The two `mark_` tools are the ones that moved after use. They edit a
/// row rather than add one, so the first cut of this policy kept them
/// behind a card — but "I paid the Netflix bill" is one of the two or
/// three things people actually say to this app, the edit is a single
/// field on a single row the user named, and its undo restores exactly
/// that field. A card there was the same tap the expense card was.
///
/// **A write that reaches rows the user cannot see still waits.**
/// Re-tagging in bulk and merging two people. These are not symmetrical
/// with their undo in anybody's head: a merge deletes a person, a bulk
/// re-tag moves rows that are not on screen, and "undo" for either means
/// restoring a state the user was never shown. So they show the exact
/// record, field by field, and wait.
///
/// What has **not** changed is the thing worth keeping. For a write that
/// waits, the model has no way to commit it: nothing it can put in a tool
/// call reaches [commit], because [commit] is only reachable from the UI.
/// The obvious alternative — the model calls the tool again with
/// `confirm: true` — puts the decision in the model's arguments, and a
/// model that sends the flag on the first call has written to someone's
/// records with nobody agreeing to it.
///
/// Anything not named in [writesThatRunAtOnce] waits. A write tool added
/// later gets a card until somebody decides otherwise, which is the right
/// way round for a default.
library;

import 'package:flutter/foundation.dart';

import 'package:expense_tracker/models/agent_action.dart';

/// Whether a write happens when the model asks, or when the user agrees.
enum WriteApproval {
  /// Runs at once. Only for a write that adds a record and nothing else.
  direct,

  /// Shown to the user as a card, and runs on their tap.
  confirmed,
}

/// The writes that run as soon as the model asks for them.
///
/// What they have in common is not that they add — it is that each one
/// touches a single record the user just named, and its undo restores
/// exactly what was there. Nothing here can reach a row the user is not
/// already talking about.
const writesThatRunAtOnce = <String>{
  'create_expense',
  'create_recurring',
  'create_loan',
  // One batch: the user's share as an expense, everyone else's as loans,
  // and it undoes as the one thing it was.
  'split_expense',
  // One field on one row the user named, and the undo puts that field
  // back. See the library comment for why these two moved.
  'mark_recurring_paid',
  'mark_loan_settled',
};

/// How [toolName] gets permission. Unknown tools wait.
WriteApproval approvalFor(String toolName) =>
    writesThatRunAtOnce.contains(toolName)
    ? WriteApproval.direct
    : WriteApproval.confirmed;

/// What a write did.
class WriteOutcome {
  const WriteOutcome({
    required this.summary,
    this.actionId,
    this.alreadyDone = false,
  });

  /// One line in plain words, for the chat.
  final String summary;

  /// The log entry, so the chat's Undo has something to call.
  final String? actionId;

  /// True when the key had already committed and nothing new happened.
  final bool alreadyDone;
}

/// A write the model has asked for and nobody has agreed to yet.
class PendingWrite {
  PendingWrite({
    required this.id,
    required this.toolName,
    required this.title,
    required this.preview,
    required this.idempotencyKey,
    required this.commit,
  });

  final String id;

  /// The tool that asked, e.g. `create_expense`.
  final String toolName;

  /// One line naming what will happen, for the card's heading.
  final String title;

  /// The exact record, field by field, as the card shows it. Everything the
  /// user is agreeing to has to be in here: a card that summarises is a
  /// card that can mislead.
  final Map<String, Object?> preview;

  /// What makes this write unique. Two identical asks in one turn are one
  /// write.
  final String idempotencyKey;

  /// Runs the write. Held by the gate, called only by [WriteGate.commit].
  final Future<WriteOutcome> Function() commit;

  /// What the model is told: a preview, and that nothing has happened.
  Map<String, Object?> toToolResult() => {
    'requires_confirmation': true,
    'confirmation_id': id,
    'preview': preview,
    'note':
        'Nothing has been written. The user has been shown this and must '
        'confirm it in the app. Describe it to them and wait; you cannot '
        'confirm it yourself.',
  };
}

/// Holds pending writes, and is the only way one can be committed.
class WriteGate extends ChangeNotifier {
  final Map<String, PendingWrite> _pending = {};
  final Map<String, WriteOutcome> _committed = {};

  /// The writes waiting on the user, oldest first.
  List<PendingWrite> get pending => List.unmodifiable(_pending.values);

  bool get hasPending => _pending.isNotEmpty;

  PendingWrite? byId(String id) => _pending[id];

  /// Registers a write and returns what the model should be told.
  ///
  /// Asking for the same thing twice in one turn — the same idempotency
  /// key — returns the existing pending write rather than a second card.
  PendingWrite offer(PendingWrite write) {
    final existing = _pending.values
        .where((item) => item.idempotencyKey == write.idempotencyKey)
        .firstOrNull;
    if (existing != null) return existing;

    _pending[write.id] = write;
    notifyListeners();
    return write;
  }

  /// Whether this key has already been committed in this session.
  WriteOutcome? outcomeFor(String idempotencyKey) => _committed[idempotencyKey];

  /// The last write that actually ran, whichever way it was allowed.
  ///
  /// The chat reads this to offer an Undo, which is the whole reason a
  /// direct write is safe enough to be direct.
  WriteOutcome? get lastOutcome => _lastOutcome;
  WriteOutcome? _lastOutcome;

  /// Runs a write that needs nobody's tap.
  ///
  /// Called by the write tool itself, for the tools [writesThatRunAtOnce]
  /// names and no others. It never reaches [_pending], so there is no card
  /// and nothing for the user to dismiss; what they get instead is the
  /// Undo, and the row in the history screen attributed to the agent.
  Future<WriteOutcome> runDirectly(PendingWrite write) async {
    final outcome = await write.commit();
    _committed[write.idempotencyKey] = outcome;
    _lastOutcome = outcome;
    notifyListeners();
    return outcome;
  }

  /// Runs a pending write. Called by the UI, on the user's tap, and by
  /// nothing else.
  ///
  /// The write is removed before it runs, so a second tap on a card that is
  /// still on screen cannot start it twice. The unique index on the log row
  /// is what covers the same thing across restarts.
  Future<WriteOutcome> commit(String id) async {
    final write = _pending.remove(id);
    if (write == null) {
      throw StateError(
        'No pending write $id; it was cancelled or already '
        'committed.',
      );
    }
    notifyListeners();

    final outcome = await write.commit();
    _committed[write.idempotencyKey] = outcome;
    _lastOutcome = outcome;
    notifyListeners();
    return outcome;
  }

  /// Drops a pending write the user said no to.
  void cancel(String id) {
    if (_pending.remove(id) != null) notifyListeners();
  }

  void clear() {
    if (_pending.isEmpty && _committed.isEmpty && _lastOutcome == null) return;
    _pending.clear();
    _committed.clear();
    _lastOutcome = null;
    notifyListeners();
  }
}

/// Builds the key that makes a write unique.
///
/// The conversation and the turn, so the same question asked again
/// tomorrow is a new write; the tool and its arguments, so two different
/// asks in one turn stay two writes. Arguments are sorted, because a model
/// that emits the same fields in a different order means the same thing.
String idempotencyKeyFor({
  required String conversationId,
  required int turn,
  required String toolName,
  required Map<String, Object?> arguments,
}) {
  final keys = arguments.keys.toList()..sort();
  final parts = [
    for (final key in keys)
      if (key != 'confirm') '$key=${arguments[key]}',
  ];
  return '$conversationId/$turn/$toolName/${parts.join('&')}';
}

/// What the log row should say this write was.
///
/// Kept beside the gate so a write tool names its action the same way the
/// history screen reads it.
const agentActor = ActionActor.agent;
