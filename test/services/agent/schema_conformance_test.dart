import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';

/// Layer 2: the JSON Schema a tool advertises must describe the Dart code
/// that actually runs.
///
/// Layer 1 — the `ToolArgs` readers — is what enforces arguments, and it
/// works. The risk this layer addresses is *drift between the two*: a field
/// the Dart code demands but the schema never mentions, or an enum the
/// schema offers that the code rejects. Neither shows up as a crash. It
/// shows up as a model that keeps calling a tool correctly by the
/// description it was given and keeps being told it is wrong, burning a
/// round each time, with nothing in the logs that looks like a bug.
///
/// These tests are written against the registry as a whole rather than
/// tool by tool, so a tool added in C8 is covered the day it is added.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  final now = DateTime(2026, 12, 12, 12);

  late Directory tempDir;
  late ToolRegistry registry;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('schema_conformance');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    await ExpenseRepository().createExpense(
      title: 'Lunch',
      amount: 220,
      date: DateTime(2026, 12, 3),
      tagId: 'tag_food',
    );
    registry = ToolRegistry(
      expenses: ExpenseToolDeps(clock: () => now),
      ledger: LedgerToolDeps(clock: () => now),
    );
  });

  tearDownAll(() async {
    await ExpenseDb.instance.configure();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows may still hold the file; the temp dir is disposable.
    }
  });

  Map<String, Object?> propertiesOf(AgentTool tool) =>
      (tool.schema['properties'] as Map?)?.cast<String, Object?>() ?? const {};

  List<String> requiredOf(AgentTool tool) => [
    for (final name in (tool.schema['required'] as List? ?? const []))
      name as String,
  ];

  Map<String, Object?> propertyOf(AgentTool tool, String field) =>
      (propertiesOf(tool)[field]! as Map).cast<String, Object?>();

  /// A value the schema says is acceptable for one property.
  ///
  /// Dates are read out of the description rather than guessed, because
  /// `{"type": "string"}` is all the schema says about them and a tool that
  /// wants `YYYY-MM-DD` refuses anything else — correctly.
  Object? sampleFor(Map<String, Object?> property) {
    final type = property['type'] as String?;
    final description = (property['description'] as String? ?? '')
        .toLowerCase();
    final options = property['enum'] as List?;

    if (options != null && options.isNotEmpty) return options.first;

    switch (type) {
      case 'string':
        if (description.contains('yyyy-mm-dd')) return '2026-12-01';
        if (description.contains('yyyy-mm')) return '2026-12';
        if (description.contains('tag_id') || description.contains('a tag')) {
          return 'tag_food';
        }
        return 'tag_food';
      case 'number':
        return 100;
      case 'integer':
        return 2;
      case 'boolean':
        return true;
      case 'array':
        final items = (property['items'] as Map?)?.cast<String, Object?>();
        if (items == null) return const <Object?>[];
        if (items['type'] == 'object') {
          final inner =
              (items['properties'] as Map?)?.cast<String, Object?>() ??
              const {};
          final innerRequired = [
            for (final name in (items['required'] as List? ?? const []))
              name as String,
          ];
          return [
            {
              for (final name in innerRequired)
                name: sampleFor((inner[name]! as Map).cast<String, Object?>()),
            },
          ];
        }
        return [sampleFor(items)];
      default:
        return null;
    }
  }

  /// Every required argument, filled with something the schema allows.
  Map<String, Object?> completeArguments(AgentTool tool) => {
    for (final field in requiredOf(tool))
      field: sampleFor(propertyOf(tool, field)),
  };

  group('the schema is well formed', () {
    for (final tool in ToolRegistry().tools) {
      test('${tool.name} declares what it takes', () {
        expect(tool.schema['type'], 'object', reason: tool.name);
        expect(tool.schema['properties'], isA<Map>(), reason: tool.name);

        final properties = propertiesOf(tool);
        for (final entry in properties.entries) {
          final property = (entry.value as Map).cast<String, Object?>();
          expect(
            property['type'],
            isA<String>(),
            reason: '${tool.name}.${entry.key} has no type',
          );
          expect(
            property['description'],
            isA<String>(),
            reason:
                '${tool.name}.${entry.key} has no description — the '
                'model has only this to go on',
          );
        }

        for (final field in requiredOf(tool)) {
          expect(
            properties.keys,
            contains(field),
            reason: '${tool.name} requires $field but never describes it',
          );
        }
      });
    }
  });

  group('what the schema requires, the code enforces', () {
    for (final tool in ToolRegistry().tools) {
      final required = [
        for (final name in (tool.schema['required'] as List? ?? const []))
          name as String,
      ];
      if (required.isEmpty) continue;

      for (final missing in required) {
        test('${tool.name} refuses a call with no $missing', () async {
          final arguments = completeArguments(tool)..remove(missing);
          final result = await registry.invoke(tool.name, arguments);

          expect(
            result.ok,
            isFalse,
            reason:
                '${tool.name} accepted a call missing $missing, which '
                'its schema says is required',
          );
          expect(
            result.error!.code,
            'invalid_argument',
            reason:
                '${tool.name} without $missing gave '
                '${result.error} — a missing required argument should be '
                'invalid_argument, not a swallowed internal error',
          );
          expect(result.error!.field, missing, reason: tool.name);
        });
      }
    }
  });

  group('what the code requires, the schema declares', () {
    for (final tool in ToolRegistry().tools) {
      test('${tool.name} asks for nothing it did not advertise', () async {
        // Called with nothing at all. Whatever the code then complains
        // about must be a field the model was told to send.
        final result = await registry.invoke(tool.name, const {});
        if (result.ok) return;
        if (result.error!.code != 'invalid_argument') return;

        final field = result.error!.field;
        expect(
          field,
          isNotNull,
          reason:
              '${tool.name} refused an empty call without saying which '
              'argument was wrong: ${result.error}',
        );
        expect(
          requiredOf(tool),
          contains(field),
          reason:
              '${tool.name} demands "$field" but its schema does not '
              'list it as required, so the model is never told to send it',
        );
      });
    }
  });

  group('enums mean what they say', () {
    for (final tool in ToolRegistry().tools) {
      final properties = propertiesOf(tool);
      for (final entry in properties.entries) {
        final property = (entry.value as Map).cast<String, Object?>();
        final options = property['enum'] as List?;
        if (options == null) continue;

        test(
          '${tool.name}.${entry.key} accepts every value it offers',
          () async {
            for (final option in options) {
              final arguments = completeArguments(tool)..[entry.key] = option;
              final result = await registry.invoke(tool.name, arguments);

              if (result.ok) continue;
              expect(
                result.error!.field,
                isNot(entry.key),
                reason:
                    '${tool.name} offers ${entry.key}="$option" in its '
                    'schema but refuses it: ${result.error}',
              );
            }
          },
        );

        test(
          '${tool.name}.${entry.key} refuses a value it does not offer',
          () async {
            final arguments = completeArguments(tool)
              ..[entry.key] = 'definitely-not-an-option';
            final result = await registry.invoke(tool.name, arguments);

            expect(result.ok, isFalse, reason: '${tool.name}.${entry.key}');
            expect(result.error!.code, 'invalid_argument');
            expect(result.error!.field, entry.key);
          },
        );
      }
    }
  });

  group('a wrong type is refused, never swallowed', () {
    for (final tool in ToolRegistry().tools) {
      final properties = propertiesOf(tool);
      for (final entry in properties.entries) {
        final property = (entry.value as Map).cast<String, Object?>();
        final type = property['type'] as String?;
        if (type != 'number' && type != 'integer') continue;

        test('${tool.name}.${entry.key} rejects words where it wants a '
            'number', () async {
          final arguments = completeArguments(tool)
            ..[entry.key] = 'quite a lot';
          final result = await registry.invoke(tool.name, arguments);

          expect(
            result.ok,
            isFalse,
            reason: '${tool.name} accepted a word as ${entry.key}',
          );
          expect(
            result.error!.code,
            'invalid_argument',
            reason:
                '${tool.name}.${entry.key} given a word gave '
                '${result.error} — a type error reaching the model as '
                '"tool_failed" tells it nothing it can act on',
          );
          expect(result.error!.field, entry.key);
        });
      }
    }
  });

  group('the edges of a tool call', () {
    test('an argument the schema never mentions is ignored', () async {
      // Models invent fields. Refusing one would be defensible; crashing
      // or silently misreading the call would not.
      final result = await registry.invoke('get_months_with_data', const {
        'please_hurry': true,
      });
      expect(result.ok, isTrue, reason: result.error.toString());
    });

    test('null arguments are the same as none', () async {
      final result = await registry.invoke('get_snapshot');
      expect(result.ok, isTrue, reason: result.error.toString());
    });

    test('an unknown tool is a result, not an exception', () async {
      final result = await registry.invoke('delete_everything', const {});
      expect(result.ok, isFalse);
      expect(result.error!.code, 'unknown_tool');
    });

    test('every tool has a description long enough to choose it by', () {
      for (final tool in ToolRegistry().tools) {
        expect(tool.description.length, greaterThan(30), reason: tool.name);
      }
    });
  });
}
