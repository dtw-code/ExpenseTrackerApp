import 'dart:convert';

/// Who performed a logged mutation.
enum ActionActor {
  /// The finance agent, acting on a tool call.
  agent,

  /// The person, acting through the app's own screens.
  user;

  static ActionActor fromName(String? value) {
    return ActionActor.values.firstWhere(
      (actor) => actor.name == value,
      orElse: () => ActionActor.user,
    );
  }
}

/// What a logged mutation did to the rows it touched.
enum ActionKind { create, update, delete }

/// One entry in the audit trail: a mutation, and enough state to reverse it.
///
/// [before] and [after] hold the complete rows, not a diff, so an undo never
/// has to guess what a column used to be. Which of them is null says what
/// happened: no before means the rows were created, no after means they were
/// deleted.
class AgentAction {
  const AgentAction({
    required this.actionId,
    required this.createdAt,
    required this.actor,
    required this.toolName,
    required this.summary,
    required this.targetTable,
    required this.targetIds,
    this.conversationId,
    this.before,
    this.after,
    this.inverseTool,
    this.inverseArgs,
    this.undoneAt,
    this.batchId,
    this.idempotencyKey,
  });

  final String actionId;
  final DateTime createdAt;
  final ActionActor actor;

  /// Null for anything the user did through the app.
  final String? conversationId;

  /// What makes this write unique, so asking for it twice cannot do it
  /// twice. Derived from the conversation, the turn and the arguments;
  /// null for anything the user did through the app, where the button
  /// press is the intent and pressing it twice means twice.
  final String? idempotencyKey;

  /// The tool or repository call that ran, e.g. `create_expense`.
  final String toolName;

  /// One line in plain words, for the history screen.
  final String summary;

  final String targetTable;

  /// Every row this action touched. A bulk retag has many.
  final List<String> targetIds;

  /// Full prior state of each affected row; null when they did not exist.
  final List<Map<String, Object?>>? before;

  /// Full new state of each affected row; null when they were deleted.
  final List<Map<String, Object?>>? after;

  /// Set only when reversing this action needs more than restoring rows —
  /// an agent tool with a side effect outside the database, say. The ordinary
  /// undo path replays [before] and needs neither of these.
  final String? inverseTool;
  final Map<String, Object?>? inverseArgs;

  /// When this action was reversed; null while it still stands.
  final DateTime? undoneAt;

  /// Groups the rows of one composite action, so something like a three-way
  /// split undoes as a unit.
  final String? batchId;

  bool get isUndone => undoneAt != null;

  ActionKind get kind {
    if (before == null) return ActionKind.create;
    if (after == null) return ActionKind.delete;
    return ActionKind.update;
  }

  AgentAction copyWith({DateTime? undoneAt}) {
    return AgentAction(
      actionId: actionId,
      createdAt: createdAt,
      actor: actor,
      conversationId: conversationId,
      toolName: toolName,
      summary: summary,
      targetTable: targetTable,
      targetIds: targetIds,
      before: before,
      after: after,
      inverseTool: inverseTool,
      inverseArgs: inverseArgs,
      undoneAt: undoneAt ?? this.undoneAt,
      idempotencyKey: idempotencyKey,
      batchId: batchId,
    );
  }

  Map<String, Object?> toMap() {
    return {
      'action_id': actionId,
      'created_at': createdAt.toIso8601String(),
      'actor': actor.name,
      'conversation_id': conversationId,
      'tool_name': toolName,
      'summary': summary,
      'target_table': targetTable,
      'target_ids': jsonEncode(targetIds),
      'before_json': before == null ? null : jsonEncode(before),
      'after_json': after == null ? null : jsonEncode(after),
      'inverse_tool': inverseTool,
      'inverse_args': inverseArgs == null ? null : jsonEncode(inverseArgs),
      'undone_at': undoneAt?.toIso8601String(),
      'batch_id': batchId,
      'idempotency_key': idempotencyKey,
    };
  }

  static AgentAction fromMap(Map<String, Object?> map) {
    return AgentAction(
      actionId: map['action_id'] as String,
      createdAt: DateTime.parse(map['created_at'] as String),
      actor: ActionActor.fromName(map['actor'] as String?),
      conversationId: map['conversation_id'] as String?,
      toolName: map['tool_name'] as String,
      summary: map['summary'] as String,
      targetTable: map['target_table'] as String,
      targetIds: _decodeIds(map['target_ids']),
      before: _decodeRows(map['before_json']),
      after: _decodeRows(map['after_json']),
      inverseTool: map['inverse_tool'] as String?,
      inverseArgs: _decodeArgs(map['inverse_args']),
      undoneAt: _parseDate(map['undone_at']),
      batchId: map['batch_id'] as String?,
      idempotencyKey: map['idempotency_key'] as String?,
    );
  }

  static List<String> _decodeIds(Object? raw) {
    if (raw is! String || raw.isEmpty) return const [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return decoded.map((value) => value.toString()).toList();
  }

  static List<Map<String, Object?>>? _decodeRows(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! List) return null;
    return [
      for (final row in decoded)
        if (row is Map) row.map((key, value) => MapEntry(key.toString(), value)),
    ];
  }

  static Map<String, Object?>? _decodeArgs(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    return decoded.map((key, value) => MapEntry(key.toString(), value));
  }

  static DateTime? _parseDate(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    return DateTime.parse(raw);
  }
}
