import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/conversation_db.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/models/agent_message.dart';
import 'package:expense_tracker/services/agent/thread_summary.dart';

/// The thread list is a query, not a table, so the query is the thing that
/// has to be right.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory tempDir;
  var tick = DateTime(2026, 12, 12, 9);

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('conversation_db');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    tick = DateTime(2026, 12, 12, 9);
  });

  tearDown(() async {
    await ExpenseDb.instance.configure();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows may still hold the file; the temp dir is disposable.
    }
  });

  Future<void> say(
    String conversationId,
    MessageRole role,
    String text, {
    Duration after = const Duration(minutes: 1),
  }) async {
    tick = tick.add(after);
    await ConversationDb.instance.append(
      AgentMessage(
        messageId: '$conversationId-${tick.microsecondsSinceEpoch}',
        conversationId: conversationId,
        role: role,
        text: text,
        createdAt: tick,
      ),
    );
  }

  Future<List<ThreadSummary>> threads() => ConversationDb.instance.threads();

  test('a thread is titled by its own first question', () async {
    await say('conv-1', MessageRole.user, 'What did I spend on food?');
    await say('conv-1', MessageRole.assistant, 'Rs 4,000.');
    await say('conv-1', MessageRole.user, 'And on travel?');

    final thread = (await threads()).single;

    expect(thread.id, 'conv-1');
    expect(thread.title, 'What did I spend on food?');
    expect(thread.messageCount, 3);
    expect(thread.lastAt, tick);
  });

  test('threads come back newest activity first', () async {
    await say('conv-1', MessageRole.user, 'First thread');
    await say('conv-2', MessageRole.user, 'Second thread');
    await say('conv-1', MessageRole.user, 'Back to the first');

    expect(
      (await threads()).map((thread) => thread.id),
      ['conv-1', 'conv-2'],
      reason: 'conv-1 was spoken to last',
    );
  });

  test('a title comes from the thread it belongs to, not the table', () async {
    // The correlated subquery is the part that can go wrong: a plain
    // MIN(created_at) over the whole table would title every thread with
    // the oldest question anywhere.
    await say('conv-1', MessageRole.user, 'The oldest question of all');
    await say('conv-2', MessageRole.user, 'A later, different question');

    final byId = {for (final thread in await threads()) thread.id: thread};

    expect(byId['conv-1']!.title, 'The oldest question of all');
    expect(byId['conv-2']!.title, 'A later, different question');
  });

  test('a thread that only ever answered is still named', () async {
    // Possible after C8: a confirmed write writes an assistant line.
    await say('conv-1', MessageRole.assistant, 'Added "Chai" for Rs 60');

    expect((await threads()).single.title, ThreadSummary.untitled);
  });

  test('deleting one thread leaves the others alone', () async {
    await say('conv-1', MessageRole.user, 'First thread');
    await say('conv-2', MessageRole.user, 'Second thread');

    await ConversationDb.instance.deleteConversation('conv-1');

    expect((await threads()).map((thread) => thread.id), ['conv-2']);
    expect(await ConversationDb.instance.messagesFor('conv-1'), isEmpty);
    expect(await ConversationDb.instance.messagesFor('conv-2'), hasLength(1));
  });

  test('the list is capped, newest kept', () async {
    for (var i = 0; i < 60; i++) {
      await say('conv-$i', MessageRole.user, 'Thread number $i');
    }

    final all = await ConversationDb.instance.threads();

    expect(all, hasLength(50));
    expect(all.first.id, 'conv-59');
  });
}
