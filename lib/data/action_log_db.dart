import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/models/agent_action.dart';

/// Storage for the audit trail.
///
/// Schema is owned here and invoked by [ExpenseDb] at database version 8.
/// The reasoning and the undo rules live in `ActionLog`; this class only
/// reads and writes rows.
class ActionLogDb {
  ActionLogDb._internal();

  static final ActionLogDb instance = ActionLogDb._internal();

  static const tableActions = 'agent_actions';

  Future<Database> get _database => ExpenseDb.instance.database;

  static Future<void> createTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $tableActions (
        action_id TEXT PRIMARY KEY,
        created_at TEXT NOT NULL,
        actor TEXT NOT NULL,
        conversation_id TEXT,
        tool_name TEXT NOT NULL,
        summary TEXT NOT NULL,
        target_table TEXT NOT NULL,
        target_ids TEXT NOT NULL,
        before_json TEXT,
        after_json TEXT,
        inverse_tool TEXT,
        inverse_args TEXT,
        undone_at TEXT,
        batch_id TEXT,
        idempotency_key TEXT
      )
    ''');

    // The history screen reads newest first.
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_actions_created
      ON $tableActions(created_at DESC)
    ''');

    // Undoing a composite action fetches its siblings.
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_actions_batch
      ON $tableActions(batch_id)
    ''');

    await addIdempotency(db);
  }

  /// The unique index that makes a repeated write impossible.
  ///
  /// Unique rather than merely indexed, and enforced by SQLite rather than
  /// by a check in Dart: a second insert carrying a key that already
  /// committed fails at the database, inside the same transaction as the
  /// mutation, so the write it belongs to is rolled back with it. A check
  /// in code would have a gap between looking and writing.
  static Future<void> addIdempotency(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info($tableActions)');
    final present = columns.any((row) => row['name'] == 'idempotency_key');
    if (!present) {
      await db.execute(
        'ALTER TABLE $tableActions ADD COLUMN idempotency_key TEXT',
      );
    }
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_actions_idempotency
      ON $tableActions(idempotency_key)
      WHERE idempotency_key IS NOT NULL
    ''');
  }

  /// Writes one entry. Takes an executor so the caller can pass the
  /// transaction the mutation itself ran in.
  static Future<void> insertAction(
    DatabaseExecutor executor,
    AgentAction action,
  ) {
    return executor.insert(tableActions, action.toMap());
  }

  /// Newest first, for the history screen.
  Future<List<AgentAction>> recent({int limit = 100}) async {
    final db = await _database;
    final rows = await db.query(
      tableActions,
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(AgentAction.fromMap).toList();
  }

  Future<AgentAction?> byId(String actionId) async {
    final db = await _database;
    final rows = await db.query(
      tableActions,
      where: 'action_id = ?',
      whereArgs: [actionId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return AgentAction.fromMap(rows.first);
  }

  /// Every entry of one composite action, oldest first.
  static Future<List<AgentAction>> byBatch(
    DatabaseExecutor executor,
    String batchId,
  ) async {
    final rows = await executor.query(
      tableActions,
      where: 'batch_id = ?',
      whereArgs: [batchId],
      orderBy: 'created_at ASC',
    );
    return rows.map(AgentAction.fromMap).toList();
  }

  static Future<void> markUndone(
    DatabaseExecutor executor,
    String actionId,
    DateTime when,
  ) {
    return executor.update(
      tableActions,
      {'undone_at': when.toIso8601String()},
      where: 'action_id = ?',
      whereArgs: [actionId],
    );
  }

  /// Removes every entry. Only for tests and a future "clear history".
  Future<void> clear() async {
    final db = await _database;
    await db.delete(tableActions);
  }
}
