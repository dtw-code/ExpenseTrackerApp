import 'dart:async';

import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/action_log_db.dart';
import 'package:expense_tracker/data/category_db.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/agent_action.dart';
import 'package:expense_tracker/models/expense.dart' show uuid;

/// A rupee figure for a history line: paise only when there are any.
String rupees(num amount) {
  final value = amount.toDouble();
  final whole = value.truncateToDouble() == value;
  return 'Rs ${whole ? value.toStringAsFixed(0) : value.toStringAsFixed(2)}';
}

/// What came of an undo attempt.
class UndoResult {
  const UndoResult.done(this.entriesReversed) : refusal = null;

  const UndoResult.refused(String this.refusal) : entriesReversed = 0;

  /// Why the undo did not happen, in words that can be shown as-is.
  final String? refusal;

  /// How many log entries were reversed; a composite action reverses several.
  final int entriesReversed;

  bool get ok => refusal == null;
}

/// The audit trail: every mutation, with enough state to reverse it.
///
/// Built before any agent write tool exists, so no write can be born
/// unlogged. The log entry is written inside the same transaction as the
/// mutation, which is the whole point — a crash between the two cannot leave
/// a change that nothing recorded, or a record of a change that never landed.
///
/// ### Using it
///
/// ```dart
/// await ActionLog.instance.record(
///   toolName: 'delete_expense',
///   summary: 'Deleted "Chai" (Rs 60)',
///   table: ActionLog.tableExpenses,
///   ids: [expense.id],
///   run: (txn) => db.deleteExpense(expense.id, executor: txn),
/// );
/// ```
///
/// [record] reads the affected rows before and after [run], so neither the
/// caller nor the undo has to describe the change: the rows themselves are
/// the description.
///
/// ### What is not logged
///
/// Housekeeping writes that no user asked for stay out of the history, or it
/// would fill with entries nobody can act on:
///
/// - rolling a paid recurring entry on to its next cycle at app start,
/// - bumping the taxonomy revision counter.
///
/// Both are consequences of something else, and neither is a row a person
/// would ask to put back.
///
/// A derived write that *does* change a row an undo has to restore — a credit
/// score after a loan changes — is logged, but inside the [batch] of the
/// action that caused it, so the history shows one entry and the undo puts
/// both rows back.
class ActionLog {
  ActionLog({ExpenseDb? db, ActionLogDb? log})
    : _db = db ?? ExpenseDb.instance,
      _log = log ?? ActionLogDb.instance;

  static final ActionLog instance = ActionLog();

  final ExpenseDb _db;
  final ActionLogDb _log;

  // Table names, so a caller cannot pass one this class has no key for.
  static const tableExpenses = 'expenses';
  static const tableRecurring = RecurringExpenseDb.tableRecurring;
  static const tableLoans = LoanDb.tableLoans;
  static const tablePeople = LoanDb.tablePeople;
  static const tableGroups = CategoryDb.tableGroups;
  static const tableTags = CategoryDb.tableTags;
  static const tableSettings = CategoryDb.tableSettings;

  /// Primary key of each table the log can restore rows into.
  ///
  /// Kept here rather than in the log row so that one place decides it, and
  /// an unknown table fails loudly at the write instead of quietly at the
  /// undo.
  static const Map<String, String> _idColumns = {
    tableExpenses: 'id',
    tableRecurring: 'id',
    tableLoans: 'trans_id',
    tablePeople: 'person_id',
    tableGroups: 'group_id',
    tableTags: 'tag_id',
    tableSettings: 'key',
  };

  static String idColumnFor(String table) {
    final column = _idColumns[table];
    if (column == null) {
      throw ArgumentError.value(
        table,
        'table',
        'No primary key registered, so an undo could not restore its rows',
      );
    }
    return column;
  }

  static const _zoneExecutor = #expenseTrackerActionExecutor;
  static const _zoneBatch = #expenseTrackerActionBatch;
  static const _zoneActor = #expenseTrackerActionActor;
  static const _zoneConversation = #expenseTrackerActionConversation;
  static const _zoneRecorded = #expenseTrackerActionRecorded;
  static const _zoneIdempotency = #expenseTrackerActionIdempotency;

  /// The transaction a [batch] is currently running in, or null outside one.
  ///
  /// Anything that **reads** inside a batch must pass this down. A read
  /// issued on the plain database handle while a transaction is open waits
  /// for that transaction to finish, and the transaction is waiting for the
  /// read: the app stops dead, with no error to show for it.
  static DatabaseExecutor? get currentExecutor =>
      Zone.current[_zoneExecutor] as DatabaseExecutor?;

  /// Runs [body] with everything it writes attributed to the agent.
  ///
  /// Attribution lives in a zone for the same reason the open transaction
  /// does: the repositories write through [record] already, and threading
  /// an actor and a conversation id through every one of their signatures
  /// would spread agent vocabulary across screens that have nothing to do
  /// with the agent. Inside here, a repository method that has never heard
  /// of a conversation still logs the write as the agent's.
  static Future<T> asAgent<T>(
    String conversationId,
    Future<T> Function() body, {
    List<String>? collectInto,
    String? idempotencyKey,
  }) {
    return runZoned(
      body,
      zoneValues: {
        _zoneActor: ActionActor.agent,
        _zoneConversation: conversationId,
        if (collectInto != null) _zoneRecorded: collectInto,
        if (idempotencyKey != null)
          _zoneIdempotency: _OneShotKey(idempotencyKey),
      },
    );
  }

  /// Who the current write belongs to, when a zone says so.
  static ActionActor? get currentActor =>
      Zone.current[_zoneActor] as ActionActor?;

  /// The conversation the current write belongs to, when there is one.
  static String? get currentConversationId =>
      Zone.current[_zoneConversation] as String?;

  /// Runs [mutate] and writes one log entry describing what it did to [ids]
  /// in [table], both inside one transaction.
  ///
  /// [ids] is every row the mutation may touch, named up front so the before
  /// state can be read. Rows that do not exist yet are simply absent from it.
  Future<T> record<T>({
    required String toolName,
    required String summary,
    required String table,
    required List<String> ids,
    required Future<T> Function(DatabaseExecutor txn) mutate,
    ActionActor? actor,
    String? conversationId,
    String? inverseTool,
    Map<String, Object?>? inverseArgs,
    String? idempotencyKey,
  }) async {
    // An explicit actor wins; otherwise the zone decides, and outside a
    // zone a write belongs to the person using the app.
    final resolvedActor = actor ?? currentActor ?? ActionActor.user;
    final resolvedConversation = conversationId ?? currentConversationId;
    // The key belongs to the *write*, not to every row it touches: making
    // a loan writes a person, the loan and a recomputed score, and giving
    // all three the same key would trip the unique index on the second.
    // So the zone hands it out once.
    final resolvedKey =
        idempotencyKey ??
        (Zone.current[_zoneIdempotency] as _OneShotKey?)?.take();

    final ambient = Zone.current[_zoneExecutor] as DatabaseExecutor?;
    if (ambient != null) {
      return _recordOn(
        ambient,
        toolName: toolName,
        summary: summary,
        table: table,
        ids: ids,
        mutate: mutate,
        actor: resolvedActor,
        conversationId: resolvedConversation,
        inverseTool: inverseTool,
        inverseArgs: inverseArgs,
        idempotencyKey: resolvedKey,
      );
    }

    final db = await _db.database;
    return db.transaction((txn) {
      return _recordOn(
        txn,
        toolName: toolName,
        summary: summary,
        table: table,
        ids: ids,
        mutate: mutate,
        actor: resolvedActor,
        conversationId: resolvedConversation,
        inverseTool: inverseTool,
        inverseArgs: inverseArgs,
        idempotencyKey: resolvedKey,
      );
    });
  }

  /// Groups everything [body] logs into one composite action.
  ///
  /// The entries share a `batch_id`, run in one transaction, and undo as a
  /// unit in reverse order. Use it when a single thing the user did needs
  /// more than one write — splitting a bill, or deleting a tag and handing
  /// its budget share back to its siblings.
  Future<T> batch<T>(Future<T> Function() body) async {
    if (Zone.current[_zoneBatch] != null) {
      // Already inside one; joining it keeps the undo a single unit.
      return body();
    }

    final db = await _db.database;
    return db.transaction((txn) {
      return runZoned(
        body,
        zoneValues: {_zoneExecutor: txn, _zoneBatch: uuid.v4()},
      );
    });
  }

  Future<T> _recordOn<T>(
    DatabaseExecutor executor, {
    required String toolName,
    required String summary,
    required String table,
    required List<String> ids,
    required Future<T> Function(DatabaseExecutor txn) mutate,
    required ActionActor actor,
    String? conversationId,
    String? inverseTool,
    Map<String, Object?>? inverseArgs,
    String? idempotencyKey,
  }) async {
    final idColumn = idColumnFor(table);
    final before = await _readRows(executor, table, idColumn, ids);
    final value = await mutate(executor);
    final after = await _readRows(executor, table, idColumn, ids);

    final action = AgentAction(
      actionId: uuid.v4(),
      createdAt: DateTime.now(),
      actor: actor,
      conversationId: conversationId,
      toolName: toolName,
      summary: summary,
      targetTable: table,
      targetIds: ids,
      before: before.isEmpty ? null : before,
      after: after.isEmpty ? null : after,
      inverseTool: inverseTool,
      inverseArgs: inverseArgs,
      batchId: Zone.current[_zoneBatch] as String?,
      idempotencyKey: idempotencyKey,
    );
    await ActionLogDb.insertAction(executor, action);
    (Zone.current[_zoneRecorded] as List<String>?)?.add(action.actionId);

    return value;
  }

  /// Newest entries first, for the history screen.
  Future<List<AgentAction>> recent({int limit = 100}) => _log.recent(limit: limit);

  Future<AgentAction?> byId(String actionId) => _log.byId(actionId);

  /// Puts the rows an action touched back the way they were.
  ///
  /// Refuses when the action has already been undone, or when anything has
  /// changed since it ran: a stale undo would silently throw away whatever
  /// happened in between, which is worse than not undoing at all.
  ///
  /// An action that is part of a batch takes its whole batch with it, in
  /// reverse order.
  Future<UndoResult> undo(String actionId) async {
    final db = await _db.database;
    return db.transaction<UndoResult>((txn) async {
      final rows = await txn.query(
        ActionLogDb.tableActions,
        where: 'action_id = ?',
        whereArgs: [actionId],
        limit: 1,
      );
      if (rows.isEmpty) {
        return const UndoResult.refused('That action is no longer recorded.');
      }

      final action = AgentAction.fromMap(rows.first);
      final batchId = action.batchId;
      final entries = batchId == null
          ? [action]
          : await ActionLogDb.byBatch(txn, batchId);

      if (entries.any((entry) => entry.isUndone)) {
        return const UndoResult.refused('That has already been undone.');
      }

      // Check every entry before touching any, so a batch is all or nothing.
      for (final entry in entries.reversed) {
        final reason = await _stalenessReason(txn, entry);
        if (reason != null) return UndoResult.refused(reason);
      }

      final now = DateTime.now();
      for (final entry in entries.reversed) {
        await _applyInverse(txn, entry);
        await ActionLogDb.markUndone(txn, entry.actionId, now);
      }

      return UndoResult.done(entries.length);
    });
  }

  /// Why this entry cannot be reversed right now, or null when it can.
  Future<String?> _stalenessReason(
    DatabaseExecutor executor,
    AgentAction action,
  ) async {
    final idColumn = idColumnFor(action.targetTable);
    final current = await _readRows(
      executor,
      action.targetTable,
      idColumn,
      action.targetIds,
    );
    final expected = action.after ?? const <Map<String, Object?>>[];

    if (current.length != expected.length) {
      return current.isEmpty
          ? 'That has already been removed, so there is nothing to undo.'
          : 'This changed after the action, so undoing it would discard '
                'the newer change.';
    }

    final currentById = {
      for (final row in current) row[idColumn].toString(): row,
    };
    for (final row in expected) {
      final now = currentById[row[idColumn].toString()];
      if (now == null || !_sameRow(row, now)) {
        return 'This changed after the action, so undoing it would discard '
            'the newer change.';
      }
    }

    return null;
  }

  Future<void> _applyInverse(
    DatabaseExecutor executor,
    AgentAction action,
  ) async {
    final table = action.targetTable;
    final idColumn = idColumnFor(table);

    switch (action.kind) {
      case ActionKind.create:
        for (final id in action.targetIds) {
          await executor.delete(table, where: '$idColumn = ?', whereArgs: [id]);
        }
      case ActionKind.delete:
        for (final row in action.before ?? const []) {
          await executor.insert(
            table,
            row,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      case ActionKind.update:
        for (final row in action.before ?? const []) {
          await executor.update(
            table,
            row,
            where: '$idColumn = ?',
            whereArgs: [row[idColumn]],
          );
        }
    }
  }

  Future<List<Map<String, Object?>>> _readRows(
    DatabaseExecutor executor,
    String table,
    String idColumn,
    List<String> ids,
  ) async {
    if (ids.isEmpty) return const [];

    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await executor.query(
      table,
      where: '$idColumn IN ($placeholders)',
      whereArgs: ids,
    );
    // A plain copy: query results are read-only views.
    return [for (final row in rows) Map<String, Object?>.from(row)];
  }

  /// Row equality that survives a round trip through JSON, where an integral
  /// REAL can come back as an int.
  bool _sameRow(Map<String, Object?> a, Map<String, Object?> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key)) return false;
      final left = entry.value;
      final right = b[entry.key];
      if (left is num && right is num) {
        if (left.toDouble() != right.toDouble()) return false;
        continue;
      }
      if (left != right) return false;
    }
    return true;
  }
}

/// A key that may be used once.
///
/// One confirmed write is one thing the user agreed to, however many rows
/// it touches, so only its first log entry carries the key that makes it
/// unrepeatable.
class _OneShotKey {
  _OneShotKey(this._key);

  String? _key;

  String? take() {
    final value = _key;
    _key = null;
    return value;
  }
}
