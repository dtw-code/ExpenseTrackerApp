/// One line in the thread list.
///
/// Built from the messages themselves rather than from a row of its own:
/// see `conversation_db.dart` for why there is no conversations table.
library;

class ThreadSummary {
  const ThreadSummary({
    required this.id,
    required this.title,
    required this.lastAt,
    required this.messageCount,
  });

  final String id;

  /// The thread's first question, which is what it was about.
  final String title;

  final DateTime lastAt;
  final int messageCount;

  /// A thread with no question in it yet — only possible if an answer or a
  /// write landed before the user said anything — still needs a name.
  static const untitled = 'New conversation';

  static ThreadSummary fromRow(Map<String, Object?> row) {
    final title = (row['title'] as String?)?.trim();
    return ThreadSummary(
      id: row['id']! as String,
      title: title == null || title.isEmpty ? untitled : title,
      lastAt: DateTime.parse(row['last_at']! as String),
      messageCount: (row['message_count']! as num).toInt(),
    );
  }
}
