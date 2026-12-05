import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/models/agent_message.dart';
import 'package:expense_tracker/services/agent/thread_summary.dart';

/// Storage for saved conversations.
///
/// Schema is owned here and invoked by [ExpenseDb] at database version 9.
/// Rows are append-only: a conversation is a record of what was asked and
/// answered, so nothing here updates a message after it is written.
class ConversationDb {
  ConversationDb._internal();

  static final ConversationDb instance = ConversationDb._internal();

  static const tableMessages = 'agent_messages';

  Future<Database> get _database => ExpenseDb.instance.database;

  static Future<void> createTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $tableMessages (
        message_id TEXT PRIMARY KEY,
        conversation_id TEXT NOT NULL,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        tool_calls_json TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    // Reading one conversation back in order is the only query that matters.
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_messages_conversation
      ON $tableMessages(conversation_id, created_at)
    ''');
  }

  Future<void> append(AgentMessage message) async {
    final db = await _database;
    await db.insert(
      tableMessages,
      message.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Oldest first: a conversation is read in the order it happened.
  Future<List<AgentMessage>> messagesFor(String conversationId) async {
    final db = await _database;
    final rows = await db.query(
      tableMessages,
      where: 'conversation_id = ?',
      whereArgs: [conversationId],
      orderBy: 'created_at ASC, rowid ASC',
    );
    return rows.map(AgentMessage.fromMap).toList();
  }

  /// The conversation the user was last in, or null if there is none.
  ///
  /// Opening the screen resumes rather than starting afresh, because the
  /// usual reason to come back is to follow something up.
  Future<String?> latestConversationId() async {
    final db = await _database;
    final rows = await db.query(
      tableMessages,
      columns: ['conversation_id'],
      orderBy: 'created_at DESC, rowid DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['conversation_id'] as String?;
  }

  /// Every thread, newest activity first.
  ///
  /// A thread is its messages: the title is its own first question, and the
  /// date is its last message. There is no conversations table, so there is
  /// nothing that can disagree with the rows it describes.
  Future<List<ThreadSummary>> threads({int limit = 50}) async {
    final db = await _database;
    final rows = await db.rawQuery(
      '''
      SELECT
        m.conversation_id AS id,
        MAX(m.created_at) AS last_at,
        COUNT(*) AS message_count,
        (
          SELECT content FROM $tableMessages AS first
          WHERE first.conversation_id = m.conversation_id
            AND first.role = 'user'
          ORDER BY first.created_at ASC, first.rowid ASC
          LIMIT 1
        ) AS title
      FROM $tableMessages AS m
      GROUP BY m.conversation_id
      ORDER BY last_at DESC
      LIMIT ?
    ''',
      [limit],
    );
    return rows.map(ThreadSummary.fromRow).toList();
  }

  /// Every conversation id, newest activity first.
  Future<List<String>> conversationIds({int limit = 50}) async {
    final db = await _database;
    final rows = await db.rawQuery(
      '''
      SELECT conversation_id, MAX(created_at) AS last_at
      FROM $tableMessages
      GROUP BY conversation_id
      ORDER BY last_at DESC
      LIMIT ?
    ''',
      [limit],
    );
    return rows.map((row) => row['conversation_id'] as String).toList();
  }

  Future<void> deleteConversation(String conversationId) async {
    final db = await _database;
    await db.delete(
      tableMessages,
      where: 'conversation_id = ?',
      whereArgs: [conversationId],
    );
  }

  /// Clears every saved conversation. The privacy screen offers this.
  Future<void> deleteAll() async {
    final db = await _database;
    await db.delete(tableMessages);
  }
}
