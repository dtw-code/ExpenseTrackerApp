/// Where a write waits for a person to agree to it.
///
/// The protocol in one line: **a write tool never writes.** Called by the
/// model, it describes what it would do and stops. The commit is run by the
/// app, against the pending write held here, when the user taps Confirm.
///
/// That shape is deliberate. The obvious design — the model calls the tool
/// again with `confirm: true` — puts the decision in the model's arguments,
/// and a model that sends the flag on the first call has then written to
/// someone's records with nobody agreeing to it. A line in the system
/// prompt saying "ask first" is a request, not a gate. Here the model has
/// no way to commit at all: nothing it can put in a tool call reaches
/// [commit], because [commit] is only reachable from the UI.
///
/// What the model does get is the preview, so it can describe the record in
/// its own words and answer questions about it before the user decides.
library;

import 'package:flutter/foundation.dart';

import 'package:expense_tracker/models/agent_action.dart';

/// What a confirmed write did.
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
  WriteOutcome? outcomeFor(String idempotencyKey) =>
      _committed[idempotencyKey];

  /// Runs a pending write. Called by the UI, on the user's tap, and by
  /// nothing else.
  ///
  /// The write is removed before it runs, so a second tap on a card that is
  /// still on screen cannot start it twice. The unique index on the log row
  /// is what covers the same thing across restarts.
  Future<WriteOutcome> commit(String id) async {
    final write = _pending.remove(id);
    if (write == null) {
      throw StateError('No pending write $id; it was cancelled or already '
          'committed.');
    }
    notifyListeners();

    final outcome = await write.commit();
    _committed[write.idempotencyKey] = outcome;
    notifyListeners();
    return outcome;
  }

  /// Drops a pending write the user said no to.
  void cancel(String id) {
    if (_pending.remove(id) != null) notifyListeners();
  }

  void clear() {
    if (_pending.isEmpty && _committed.isEmpty) return;
    _pending.clear();
    _committed.clear();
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
