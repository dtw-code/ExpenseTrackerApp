import 'dart:convert';

/// Who said one line of a conversation.
enum MessageRole {
  user,
  assistant;

  static MessageRole fromName(String? value) {
    return MessageRole.values.firstWhere(
      (role) => role.name == value,
      orElse: () => MessageRole.assistant,
    );
  }
}

/// What one tool call did, kept for the transcript.
///
/// The *result* is deliberately absent. A tool result is a photograph of
/// money that moves: storing `get_budget_status`'s answer and replaying it
/// tomorrow would have the agent state a stale figure as current. The name
/// and the arguments are enough to show the user what was read, and the
/// model re-reads whatever it needs on the next turn.
class ToolCallSummary {
  const ToolCallSummary({
    required this.name,
    required this.arguments,
    required this.ok,
    this.milliseconds,
  });

  final String name;
  final Map<String, Object?> arguments;
  final bool ok;

  /// How long the call took, when it was timed.
  final int? milliseconds;

  Map<String, Object?> toJson() => {
    'name': name,
    'arguments': arguments,
    'ok': ok,
    if (milliseconds != null) 'ms': milliseconds,
  };

  static ToolCallSummary fromJson(Map<String, Object?> json) {
    return ToolCallSummary(
      name: json['name'] as String? ?? '',
      arguments:
          (json['arguments'] as Map?)?.cast<String, Object?>() ?? const {},
      ok: json['ok'] as bool? ?? true,
      milliseconds: (json['ms'] as num?)?.toInt(),
    );
  }

  /// Arguments as one short line, for the chat screen.
  String get argumentLine {
    if (arguments.isEmpty) return '';
    return arguments.entries
        .map((entry) => '${entry.key}: ${entry.value}')
        .join(', ');
  }
}

/// One line of a saved conversation.
class AgentMessage {
  const AgentMessage({
    required this.messageId,
    required this.conversationId,
    required this.role,
    required this.text,
    required this.createdAt,
    this.toolCalls = const [],
  });

  final String messageId;
  final String conversationId;
  final MessageRole role;

  /// The words, as the user typed them or the model wrote them. Never a
  /// content-block structure: the wire shape belongs to the transport.
  final String text;

  final DateTime createdAt;

  /// Empty for anything the user said.
  final List<ToolCallSummary> toolCalls;

  Map<String, Object?> toMap() => {
    'message_id': messageId,
    'conversation_id': conversationId,
    'role': role.name,
    'content': text,
    'tool_calls_json': toolCalls.isEmpty
        ? null
        : jsonEncode(toolCalls.map((call) => call.toJson()).toList()),
    'created_at': createdAt.toIso8601String(),
  };

  static AgentMessage fromMap(Map<String, Object?> map) {
    return AgentMessage(
      messageId: map['message_id'] as String,
      conversationId: map['conversation_id'] as String,
      role: MessageRole.fromName(map['role'] as String?),
      text: map['content'] as String? ?? '',
      createdAt:
          DateTime.tryParse(map['created_at'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      toolCalls: _decodeCalls(map['tool_calls_json'] as String?),
    );
  }

  static List<ToolCallSummary> _decodeCalls(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((entry) => ToolCallSummary.fromJson(entry.cast()))
          .toList();
    } on FormatException {
      // A transcript is not worth losing over one unreadable row.
      return const [];
    }
  }

  /// The shape the model expects, rebuilt from the text.
  Map<String, Object?> toWireMessage() => {
    'role': role == MessageRole.user ? 'user' : 'assistant',
    'content': text,
  };
}
