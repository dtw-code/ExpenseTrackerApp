/// A saved conversation, and the seam that lets one be tested.
///
/// What is kept and what is dropped is the decision this file exists to
/// enforce: the user's words, the assistant's words, and a summary of each
/// tool call. Never a tool result. See [ToolCallSummary].
library;

import 'package:flutter/foundation.dart';

import 'package:expense_tracker/data/conversation_db.dart';
import 'package:expense_tracker/models/agent_message.dart';

/// Where messages are kept.
///
/// The database is the real implementation; the in-memory one exists so a
/// screen or a loop can be driven in a test without sqflite, for the same
/// reason `SettingsStore` does.
abstract class MessageStore {
  Future<void> append(AgentMessage message);
  Future<List<AgentMessage>> messagesFor(String conversationId);
  Future<String?> latestConversationId();
  Future<void> deleteAll();
}

class DbMessageStore implements MessageStore {
  const DbMessageStore();

  ConversationDb get _db => ConversationDb.instance;

  @override
  Future<void> append(AgentMessage message) => _db.append(message);

  @override
  Future<List<AgentMessage>> messagesFor(String conversationId) =>
      _db.messagesFor(conversationId);

  @override
  Future<String?> latestConversationId() => _db.latestConversationId();

  @override
  Future<void> deleteAll() => _db.deleteAll();
}

class MemoryMessageStore implements MessageStore {
  final List<AgentMessage> _rows = [];

  List<AgentMessage> get rows => List.unmodifiable(_rows);

  @override
  Future<void> append(AgentMessage message) async {
    _rows.removeWhere((row) => row.messageId == message.messageId);
    _rows.add(message);
  }

  @override
  Future<List<AgentMessage>> messagesFor(String conversationId) async {
    return _rows.where((row) => row.conversationId == conversationId).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  @override
  Future<String?> latestConversationId() async {
    if (_rows.isEmpty) return null;
    final sorted = [..._rows]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return sorted.first.conversationId;
  }

  @override
  Future<void> deleteAll() async => _rows.clear();
}

/// One conversation: the transcript on screen and the transcript on disk,
/// kept in step.
class Conversation extends ChangeNotifier {
  Conversation({
    MessageStore? store,
    String? conversationId,
    DateTime Function()? clock,
  }) : _store = store ?? const DbMessageStore(),
       _clock = clock ?? DateTime.now,
       _conversationId = conversationId ?? _newId(DateTime.now());

  final MessageStore _store;
  final DateTime Function() _clock;

  String _conversationId;
  final List<AgentMessage> _messages = [];
  var _counter = 0;

  String get conversationId => _conversationId;

  List<AgentMessage> get messages => List.unmodifiable(_messages);

  bool get isEmpty => _messages.isEmpty;

  static String _newId(DateTime at) =>
      'conv-${at.microsecondsSinceEpoch.toRadixString(36)}';

  String _nextMessageId() {
    _counter++;
    return '$_conversationId-$_counter-'
        '${_clock().microsecondsSinceEpoch.toRadixString(36)}';
  }

  /// Reopens the conversation the user was last in, or starts one.
  ///
  /// Coming back to this screen almost always means following something up,
  /// so resuming is the right default; [startNew] is one tap away.
  Future<void> resumeLatest() async {
    final previous = await _store.latestConversationId();
    _conversationId = previous ?? _newId(_clock());
    _messages
      ..clear()
      ..addAll(await _store.messagesFor(_conversationId));
    notifyListeners();
  }

  Future<void> startNew() async {
    _conversationId = _newId(_clock());
    _counter = 0;
    _messages.clear();
    notifyListeners();
  }

  Future<AgentMessage> addUser(String text) {
    return _add(
      AgentMessage(
        messageId: _nextMessageId(),
        conversationId: _conversationId,
        role: MessageRole.user,
        text: text,
        createdAt: _clock(),
      ),
    );
  }

  Future<AgentMessage> addAssistant(
    String text, {
    List<ToolCallSummary> toolCalls = const [],
  }) {
    return _add(
      AgentMessage(
        messageId: _nextMessageId(),
        conversationId: _conversationId,
        role: MessageRole.assistant,
        text: text,
        createdAt: _clock(),
        toolCalls: toolCalls,
      ),
    );
  }

  Future<AgentMessage> _add(AgentMessage message) async {
    _messages.add(message);
    notifyListeners();
    await _store.append(message);
    return message;
  }

  /// The conversation as the model needs to see it, rebuilt from text.
  ///
  /// An assistant turn that produced no text — the model called tools and
  /// then hit a ceiling — is left out: a message with empty content is not
  /// a valid turn to send back.
  List<Map<String, Object?>> toWireMessages() {
    return _messages
        .where((message) => message.text.trim().isNotEmpty)
        .map((message) => message.toWireMessage())
        .toList();
  }

  /// Forgets every saved conversation, on disk as well as on screen.
  Future<void> deleteEverything() async {
    await _store.deleteAll();
    await startNew();
  }
}
