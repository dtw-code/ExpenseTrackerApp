import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/widgets/settings/tool_bench_page.dart';

/// The developer screen is how the tool layer is exercised by hand on a real
/// device, so it has to show the result verbatim — including a refusal.
void main() {
  final registry = ToolRegistry();

  Future<void> pump(WidgetTester tester, {String? tool}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ToolBenchPage(registry: registry, initialTool: tool),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('every tool is offered, with a count', (tester) async {
    await pump(tester);
    expect(
      find.textContaining('${registry.tools.length} tools'),
      findsOneWidget,
    );
  });

  testWidgets('a calculation runs and its JSON is shown', (tester) async {
    await pump(tester, tool: 'calc_annualise');

    await tester.enterText(
      find.byType(TextField),
      '{"amount": 199, "cycle": "month"}',
    );
    await tester.tap(find.text('Run'));
    await tester.pumpAndSettle();

    expect(find.text('OK'), findsOneWidget);
    expect(find.textContaining('"per_year": 2388'), findsOneWidget);
  });

  testWidgets('a refusal is shown as the model would see it', (tester) async {
    await pump(tester, tool: 'calc_annualise');

    await tester.enterText(
      find.byType(TextField),
      '{"amount": 199, "cycle": "fortnight"}',
    );
    await tester.tap(find.text('Run'));
    await tester.pumpAndSettle();

    expect(find.text('Failed'), findsOneWidget);
    expect(find.textContaining('"code": "invalid_argument"'), findsOneWidget);
    expect(find.textContaining('"field": "cycle"'), findsOneWidget);
  });

  testWidgets('arguments that are not JSON are caught before any tool runs', (
    tester,
  ) async {
    await pump(tester, tool: 'calc_annualise');

    await tester.enterText(find.byType(TextField), 'amount = 199');
    await tester.tap(find.text('Run'));
    await tester.pumpAndSettle();

    expect(find.textContaining('not valid JSON'), findsOneWidget);
  });

  testWidgets('the schema of the selected tool can be read on the spot', (
    tester,
  ) async {
    await pump(tester, tool: 'calc_annualise');

    await tester.tap(find.byIcon(Icons.data_object_rounded));
    await tester.pumpAndSettle();

    expect(find.text('calc_annualise'), findsWidgets);
    expect(find.textContaining('"input_schema"'), findsNothing);
    expect(find.textContaining('"amount"'), findsOneWidget);
  });
}
