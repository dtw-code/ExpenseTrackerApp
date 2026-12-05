/// The tool contract the finance agent will be given.
///
/// Three rules from the tool specification are enforced here rather than
/// left to each tool:
///
/// - **No raw SQL from the model.** A tool takes typed parameters and calls
///   a repository. There is nowhere for a query to be passed in.
/// - **Ids, not names.** Lookups take `tag_id`, `person_id`, `trans_id`;
///   finding an id from a name is a separate read, so a near-miss on a name
///   cannot quietly act on the wrong record.
/// - **A bad argument is a result, not a crash.** Every failure comes back
///   as a structured error with a code and a field, because the model has to
///   be able to read it and try again.
library;

/// What a tool does, and therefore what it is allowed to do without asking.
enum ToolKind {
  /// Reads only. May be called without confirmation.
  read,

  /// Changes stored data. Previews first, commits only on a yes.
  write,

  /// Pure arithmetic, no database at all.
  calculation,
}

/// Why a tool call did not produce an answer.
///
/// The codes are deliberately few and plain: the model has to branch on
/// them, and a long list of near-synonyms would make that worse.
class ToolError {
  const ToolError(this.code, this.message, {this.field});

  /// An argument was missing, the wrong type, or outside its allowed set.
  const ToolError.invalidArgument(String message, {String? field})
    : this('invalid_argument', message, field: field);

  /// The argument was well-formed but names something that is not there.
  const ToolError.notFound(String message, {String? field})
    : this('not_found', message, field: field);

  /// No tool by that name.
  const ToolError.unknownTool(String message)
    : this('unknown_tool', message, field: 'name');

  /// The tool threw. Should be rare; it means a bug, not bad input.
  const ToolError.failed(String message) : this('tool_failed', message);

  final String code;
  final String message;

  /// Which argument is at fault, when one is.
  final String? field;

  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    if (field != null) 'field': field,
  };

  @override
  String toString() => '$code: $message${field == null ? '' : ' ($field)'}';
}

/// Thrown inside a tool by the argument readers; never escapes [AgentTool.invoke].
class ToolArgumentException implements Exception {
  const ToolArgumentException(this.error);

  final ToolError error;

  @override
  String toString() => error.toString();
}

/// What a tool call produced.
class ToolResult {
  const ToolResult.ok(this.data) : error = null;

  const ToolResult.failure(ToolError this.error) : data = const {};

  final Map<String, Object?> data;
  final ToolError? error;

  bool get ok => error == null;

  /// The shape that goes back to the model.
  Map<String, Object?> toJson() {
    final failure = error;
    if (failure != null) return {'ok': false, 'error': failure.toJson()};
    return {'ok': true, ...data};
  }
}

/// Typed, checked access to the arguments a model supplied.
///
/// Every reader either returns the value or throws [ToolArgumentException],
/// which [AgentTool.invoke] turns into a structured error. No tool body ever
/// needs a cast or a null check.
class ToolArgs {
  ToolArgs(Map<String, Object?>? raw) : _raw = raw ?? const {};

  final Map<String, Object?> _raw;

  bool has(String field) => _raw[field] != null;

  Never _bad(String field, String message) {
    throw ToolArgumentException(
      ToolError.invalidArgument(message, field: field),
    );
  }

  String requireString(String field) {
    final value = _raw[field];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    _bad(field, 'Expected a non-empty string.');
  }

  String? optionalString(String field) {
    final value = _raw[field];
    if (value == null) return null;
    if (value is String) {
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    _bad(field, 'Expected a string.');
  }

  double requireDouble(String field) {
    final value = optionalDouble(field);
    if (value == null) _bad(field, 'Expected a number.');
    return value;
  }

  double? optionalDouble(String field) {
    final value = _raw[field];
    if (value == null) return null;
    if (value is num) return value.toDouble();
    if (value is String) {
      final parsed = double.tryParse(value.trim());
      if (parsed != null) return parsed;
    }
    _bad(field, 'Expected a number.');
  }

  int requireInt(String field) {
    final value = optionalInt(field);
    if (value == null) _bad(field, 'Expected a whole number.');
    return value;
  }

  int? optionalInt(String field) {
    final value = _raw[field];
    if (value == null) return null;
    if (value is int) return value;
    if (value is num && value == value.roundToDouble()) return value.toInt();
    if (value is String) {
      final parsed = int.tryParse(value.trim());
      if (parsed != null) return parsed;
    }
    _bad(field, 'Expected a whole number.');
  }

  bool optionalBool(String field, {bool fallback = false}) {
    final value = _raw[field];
    if (value == null) return fallback;
    if (value is bool) return value;
    _bad(field, 'Expected true or false.');
  }

  /// An ISO-8601 date, `YYYY-MM-DD` or a full timestamp, reduced to a day.
  DateTime requireDate(String field) {
    final value = optionalDate(field);
    if (value == null) _bad(field, 'Expected a date as YYYY-MM-DD.');
    return value;
  }

  DateTime? optionalDate(String field) {
    final value = _raw[field];
    if (value == null) return null;
    if (value is DateTime) return DateTime(value.year, value.month, value.day);
    if (value is String) {
      final parsed = DateTime.tryParse(value.trim());
      if (parsed != null) {
        return DateTime(parsed.year, parsed.month, parsed.day);
      }
    }
    _bad(field, 'Expected a date as YYYY-MM-DD.');
  }

  /// A month, given as `YYYY-MM` or any date inside it.
  DateTime? optionalMonth(String field) {
    final value = _raw[field];
    if (value == null) return null;
    if (value is String) {
      final text = value.trim();
      final parsed = DateTime.tryParse(text.length == 7 ? '$text-01' : text);
      if (parsed != null) return DateTime(parsed.year, parsed.month);
    }
    if (value is DateTime) return DateTime(value.year, value.month);
    _bad(field, 'Expected a month as YYYY-MM.');
  }

  List<String> stringList(String field) {
    final value = _raw[field];
    if (value == null) return const [];
    if (value is String) return [value];
    if (value is List) {
      return [
        for (final item in value)
          if (item != null) item.toString(),
      ];
    }
    _bad(field, 'Expected a list of strings.');
  }

  List<Map<String, Object?>> objectList(String field) {
    final value = _raw[field];
    if (value == null) return const [];
    if (value is List) {
      return [
        for (final item in value)
          if (item is Map)
            item.map((key, value) => MapEntry(key.toString(), value))
          else
            _bad(field, 'Expected a list of objects.'),
      ];
    }
    _bad(field, 'Expected a list of objects.');
  }

  /// One of [allowed], with [fallback] when the argument is absent.
  String oneOf(String field, List<String> allowed, {String? fallback}) {
    final value = optionalString(field);
    if (value == null) {
      if (fallback != null) return fallback;
      _bad(field, 'Expected one of: ${allowed.join(', ')}.');
    }
    if (!allowed.contains(value)) {
      _bad(field, 'Expected one of: ${allowed.join(', ')}. Got "$value".');
    }
    return value;
  }
}

/// One callable tool.
abstract class AgentTool {
  const AgentTool();

  String get name;

  /// What the model is told this does. Written for the model, not for us.
  String get description;

  ToolKind get kind;

  /// JSON Schema for the arguments, as the API expects it.
  Map<String, Object?> get schema;

  /// The body. Throwing [ToolArgumentException] here is the normal way to
  /// reject an argument; [invoke] turns it into a result.
  Future<ToolResult> run(ToolArgs args);

  /// Runs the tool, turning every failure into a structured result.
  ///
  /// Nothing escapes: a model that gets an exception instead of JSON has no
  /// way to recover, so even a bug comes back as `tool_failed`.
  Future<ToolResult> invoke([Map<String, Object?>? args]) async {
    try {
      return await run(ToolArgs(args));
    } on ToolArgumentException catch (error) {
      return ToolResult.failure(error.error);
    } catch (error) {
      return ToolResult.failure(ToolError.failed(error.toString()));
    }
  }

  /// The definition sent to the API.
  Map<String, Object?> definition() => {
    'name': name,
    'description': description,
    'input_schema': schema,
  };
}

/// Builds a JSON Schema object, so every tool spells it the same way.
Map<String, Object?> toolSchema({
  Map<String, Map<String, Object?>> properties = const {},
  List<String> required = const [],
}) {
  return {
    'type': 'object',
    'properties': properties,
    if (required.isNotEmpty) 'required': required,
  };
}

Map<String, Object?> stringProp(String description, {List<String>? values}) => {
  'type': 'string',
  'description': description,
  if (values != null) 'enum': values,
};

Map<String, Object?> numberProp(String description) => {
  'type': 'number',
  'description': description,
};

Map<String, Object?> integerProp(String description) => {
  'type': 'integer',
  'description': description,
};

Map<String, Object?> stringListProp(String description) => {
  'type': 'array',
  'items': {'type': 'string'},
  'description': description,
};

Map<String, Object?> boolProp(String description) => {
  'type': 'boolean',
  'description': description,
};

/// An array of objects, each shaped by [properties].
Map<String, Object?> objectListProp(
  String description, {
  required Map<String, Map<String, Object?>> properties,
  List<String> required = const [],
}) => {
  'type': 'array',
  'description': description,
  'items': toolSchema(properties: properties, required: required),
};
