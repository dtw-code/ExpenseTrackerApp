import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';

/// A tool that always throws, to prove nothing escapes invoke().
class _Exploding extends AgentTool {
  const _Exploding();

  @override
  String get name => 'explode';

  @override
  String get description => 'Throws.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema();

  @override
  Future<ToolResult> run(ToolArgs args) async {
    throw StateError('boom');
  }
}

class _Echo extends AgentTool {
  const _Echo();

  @override
  String get name => 'echo';

  @override
  String get description => 'Returns what it was given.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'text': stringProp('Anything.'),
      'day': stringProp('A day, YYYY-MM-DD.'),
      'month': stringProp('A month, YYYY-MM.'),
      'count': integerProp('A whole number.'),
      'mode': stringProp('One of.', values: const ['a', 'b']),
    },
    required: ['text'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    return ToolResult.ok({
      'text': args.requireString('text'),
      'day': args.optionalDate('day')?.toIso8601String(),
      'month': args.optionalMonth('month')?.toIso8601String(),
      'count': args.optionalInt('count'),
      'mode': args.oneOf('mode', const ['a', 'b'], fallback: 'a'),
      'tags': args.stringList('tags'),
    });
  }
}

void main() {
  group('result shape', () {
    test('a success is ok plus the payload, flattened', () async {
      final result = await const _Echo().invoke({'text': 'hi'});
      expect(result.ok, isTrue);
      expect(result.toJson()['ok'], isTrue);
      expect(result.toJson()['text'], 'hi');
    });

    test('a failure carries a code, a message and the field', () async {
      final result = await const _Echo().invoke({'text': ''});
      expect(result.ok, isFalse);
      final error = result.toJson()['error']! as Map<String, Object?>;
      expect(result.toJson()['ok'], isFalse);
      expect(error['code'], 'invalid_argument');
      expect(error['field'], 'text');
      expect(error['message'], isNotEmpty);
    });

    test(
      'a thrown exception comes back as a result, never as a throw',
      () async {
        final result = await const _Exploding().invoke();
        expect(result.ok, isFalse);
        final error = result.toJson()['error']! as Map<String, Object?>;
        expect(error['code'], 'tool_failed');
        expect(error['message'], contains('boom'));
      },
    );
  });

  group('argument reading', () {
    test('a missing required argument is rejected by name', () async {
      final result = await const _Echo().invoke();
      final error = result.toJson()['error']! as Map<String, Object?>;
      expect(error['field'], 'text');
    });

    test('dates and months are parsed, absent ones stay null', () async {
      final result = await const _Echo().invoke({
        'text': 'hi',
        'day': '2026-12-05',
        'month': '2026-11',
      });
      expect(result.data['day'], DateTime(2026, 12, 5).toIso8601String());
      expect(result.data['month'], DateTime(2026, 11).toIso8601String());

      final bare = await const _Echo().invoke({'text': 'hi'});
      expect(bare.data['day'], isNull);
      expect(bare.data['month'], isNull);
    });

    test('a malformed date is an invalid argument, not a crash', () async {
      final result = await const _Echo().invoke({
        'text': 'hi',
        'day': 'last tuesday',
      });
      final error = result.toJson()['error']! as Map<String, Object?>;
      expect(error['code'], 'invalid_argument');
      expect(error['field'], 'day');
    });

    test(
      'an enum outside the list is rejected and names the options',
      () async {
        final result = await const _Echo().invoke({'text': 'hi', 'mode': 'z'});
        final error = result.toJson()['error']! as Map<String, Object?>;
        expect(error['field'], 'mode');
        expect(error['message'], contains('a, b'));
      },
    );

    test('an absent enum falls back, an absent list is empty', () async {
      final result = await const _Echo().invoke({'text': 'hi'});
      expect(result.data['mode'], 'a');
      expect(result.data['tags'], isEmpty);
    });
  });

  group('the registry', () {
    final registry = ToolRegistry();

    test('every tool has a unique name and a non-empty description', () {
      final names = registry.names;
      expect(names.toSet(), hasLength(names.length));
      for (final tool in registry.tools) {
        expect(tool.description, isNotEmpty, reason: tool.name);
        expect(tool.name, matches(RegExp(r'^[a-z][a-z0-9_]*$')));
      }
    });

    test('the definition list is what the API expects', () {
      for (final definition in registry.definitions()) {
        expect(
          definition.keys,
          containsAll(['name', 'description', 'input_schema']),
        );
        final schema = definition['input_schema']! as Map<String, Object?>;
        expect(schema['type'], 'object');
        expect(schema['properties'], isA<Map<String, Object?>>());

        // Everything named required must actually be a declared property.
        final properties = schema['properties']! as Map<String, Object?>;
        for (final field in (schema['required'] as List?) ?? const []) {
          expect(
            properties.keys,
            contains(field),
            reason: definition['name'] as String,
          );
        }
      }
    });

    test('every kind is represented, and a write knows it is one', () {
      // C5 registered no write tools; C8 does. What keeps them out of the
      // model's reach is the runner's gate, not their absence here —
      // see agent_runner_test.dart.
      expect(registry.ofKind(ToolKind.read), isNotEmpty);
      expect(registry.ofKind(ToolKind.calculation), isNotEmpty);
      expect(registry.ofKind(ToolKind.write), isNotEmpty);
      // A write tool's name says it writes. No read is ever called
      // "create_", and nothing that changes data hides behind a "get_".
      for (final tool in registry.ofKind(ToolKind.write)) {
        expect(
          tool.name,
          matches(RegExp('^(create|mark|update|delete|retag|split|merge)_')),
        );
      }
      for (final tool in registry.ofKind(ToolKind.read)) {
        expect(
          tool.name,
          isNot(
            matches(RegExp('^(create|mark|update|delete|retag|split|merge)_')),
          ),
        );
      }
    });

    test('the read tools of the spec are all present', () {
      expect(
        registry.names,
        containsAll([
          'get_snapshot',
          'get_taxonomy',
          'query_expenses',
          'aggregate_expenses',
          'get_budget_status',
          'get_trends',
          'get_months_with_data',
          'get_recurring',
          'get_loans',
          'get_people',
          'get_person_history',
          'get_obligations_calendar',
          'get_unreviewed_imports',
          'get_duplicate_candidates',
          'get_anomalies',
          'get_subscription_audit',
        ]),
      );
    });

    test('every calculator of the spec is invokable', () {
      expect(
        registry.names,
        containsAll([
          'calc_safe_to_spend',
          'calc_affordability',
          'calc_what_if',
          'calc_annualise',
          'calc_repeat_purchase_cost',
          'calc_break_even',
          'calc_savings_plan',
          'calc_goal_comparison',
          'calc_settlement',
        ]),
      );
    });

    test('an unknown name is a result that lists the real ones', () async {
      final result = await registry.invoke('get_everything');
      expect(result.ok, isFalse);
      final error = result.toJson()['error']! as Map<String, Object?>;
      expect(error['code'], 'unknown_tool');
      expect(error['message'], contains('get_snapshot'));
    });
  });
}
