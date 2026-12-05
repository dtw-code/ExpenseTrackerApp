/// Strict reading of whatever comes back from the model.
///
/// Layer 3 of the validation story. Layers 1 and 2 guard what the *model*
/// sends *us* as tool arguments; this guards what the *provider* sends us as
/// a reply, which is a different risk with a different cause.
///
/// The cause is translation. The app speaks Anthropic's shape to
/// OpenRouter, and OpenRouter converts that to each provider's native format
/// and back. Running an open-weight model through that path means the reply
/// is assembled by a translator, not by Anthropic, and a translator can
/// hand back `content` as a bare string, `input` as the JSON *text* of an
/// object (which is how OpenAI-shaped tool calls carry arguments), or token
/// counts as strings. A plain `as` cast on any of those throws a `TypeError`
/// — not a `TransportException` — which nothing in the agent catches, so it
/// would reach the user as a crashed screen rather than a message.
///
/// So every field is read through a function that either returns the value
/// or throws [ResponseFormatException] naming the field. The caller turns
/// that into one controlled `badResponse` failure. Lenience is allowed only
/// where it is unambiguous — a numeric string is a number, a JSON object in
/// a string is that object — and each case says why.
library;

import 'dart:convert';

/// A reply that could not be read. Carries the field, so the privacy screen
/// and the logs say which one rather than "bad response".
class ResponseFormatException implements Exception {
  const ResponseFormatException(this.field, this.detail);

  /// Dotted path, e.g. `content[1].input`.
  final String field;

  final String detail;

  String get message => '$field: $detail';

  @override
  String toString() => 'ResponseFormatException($message)';
}

Never _bad(String field, Object? value, String expected) {
  final type = value == null ? 'null' : value.runtimeType.toString();
  throw ResponseFormatException(field, 'expected $expected, got $type');
}

/// A string, or nothing. Anything else is a malformed reply.
String? optionalString(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is String) return value;
  _bad(field, value, 'a string');
}

String requireString(Map<String, Object?> json, String field) {
  final value = optionalString(json, field);
  if (value == null || value.isEmpty) {
    throw ResponseFormatException(field, 'missing');
  }
  return value;
}

/// A number, or a string that is plainly one.
///
/// Token counts arriving as `"1200"` is a known habit of translated
/// responses, and reading it as 1200 loses nothing: the alternative is to
/// fail a turn the model actually completed, over a figure used only for
/// the cost display.
num? optionalNumber(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is num) return value;
  if (value is String) {
    final parsed = num.tryParse(value.trim());
    if (parsed != null) return parsed;
  }
  _bad(field, value, 'a number');
}

/// An object, or nothing.
Map<String, Object?>? optionalObject(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is Map) return value.cast<String, Object?>();
  _bad(field, value, 'an object');
}

/// The content blocks of a reply.
///
/// Absent means absent — a refusal can carry none — but present and not a
/// list is a reply we cannot read, and so is a block that is not an object.
/// Nothing is skipped silently: a block dropped without a word is how an
/// answer quietly loses the tool call it was built on.
List<Map<String, Object?>> contentBlocks(Map<String, Object?> json) {
  final value = json['content'];
  if (value == null) return const [];
  if (value is! List) _bad('content', value, 'a list of blocks');

  final blocks = <Map<String, Object?>>[];
  for (var index = 0; index < value.length; index++) {
    final block = value[index];
    if (block is! Map) {
      _bad('content[$index]', block, 'an object');
    }
    final typed = block.cast<String, Object?>();
    final kind = typed['type'];
    if (kind != null && kind is! String) {
      _bad('content[$index].type', kind, 'a string');
    }
    // A text block with a non-string body is the one that would otherwise
    // throw deep inside a getter, far from here.
    if (kind == 'text' && typed['text'] != null && typed['text'] is! String) {
      _bad('content[$index].text', typed['text'], 'a string');
    }
    blocks.add(typed);
  }
  return blocks;
}

/// One `tool_use` block, already checked.
///
/// The runner takes these instead of raw maps, so there is exactly one
/// place where a tool call can be malformed and it is this file.
class ToolUse {
  const ToolUse({required this.id, required this.name, required this.input});

  /// The id a `tool_result` must quote. Without it the next request is
  /// rejected, so an empty one is a malformed reply, not a detail.
  final String id;

  final String name;

  final Map<String, Object?> input;

  /// Reads a `tool_use` block found at [path].
  static ToolUse parse(Map<String, Object?> block, String path) {
    return ToolUse(
      id: requireString(block, 'id'),
      name: requireString(block, 'name'),
      input: _input(block['input'], '$path.input'),
    );
  }

  /// Arguments as an object.
  ///
  /// A missing `input` is an empty object: a tool with no required
  /// arguments is legitimately called with none, and Layer 1 refuses it if
  /// it did need some. A *string* is decoded, because an OpenAI-shaped tool
  /// call carries its arguments as JSON text and the translation does not
  /// always undo that. Anything else is malformed.
  static Map<String, Object?> _input(Object? value, String field) {
    if (value == null) return const {};
    if (value is Map) return value.cast<String, Object?>();
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return const {};
      final Object? decoded;
      try {
        decoded = jsonDecode(trimmed);
      } on FormatException catch (error) {
        throw ResponseFormatException(
          field,
          'arguments were a string that is not JSON: ${error.message}',
        );
      }
      if (decoded is Map) return decoded.cast<String, Object?>();
      _bad(field, decoded, 'an object');
    }
    _bad(field, value, 'an object');
  }
}

/// Every `tool_use` block in a reply, validated.
List<ToolUse> toolUsesIn(List<Map<String, Object?>> blocks) {
  final uses = <ToolUse>[];
  for (var index = 0; index < blocks.length; index++) {
    final block = blocks[index];
    if (block['type'] != 'tool_use') continue;
    uses.add(ToolUse.parse(block, 'content[$index]'));
  }
  return uses;
}
