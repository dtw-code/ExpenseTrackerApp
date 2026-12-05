import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/agent_action.dart';
import 'package:expense_tracker/services/action_log.dart';
import 'package:expense_tracker/widgets/settings/history_page.dart';

/// C8's second exit criterion: an agent write is visible as the agent's, and
/// undoes from the same screen as anything else.
void main() {
  AgentAction action({
    required ActionActor actor,
    String actionId = 'a1',
    String summary = 'Added "Chai" (Rs 60)',
    String? conversationId,
  }) {
    return AgentAction(
      actionId: actionId,
      createdAt: DateTime(2026, 12, 12, 10, 30),
      actor: actor,
      conversationId: conversationId,
      toolName: 'create_expense',
      summary: summary,
      targetTable: ActionLog.tableExpenses,
      targetIds: const ['e1'],
      after: const [
        {'id': 'e1', 'title': 'Chai', 'amount': 60},
      ],
    );
  }

  Future<void> open(WidgetTester tester, _StubLog log) async {
    await tester.pumpWidget(MaterialApp(home: HistoryPage(log: log)));
    await tester.pumpAndSettle();
  }

  testWidgets('an agent write is named as the assistant\'s', (tester) async {
    final log = _StubLog([
      action(actor: ActionActor.agent, conversationId: 'conv-1'),
    ]);

    await open(tester, log);

    expect(find.text('Added "Chai" (Rs 60)'), findsOneWidget);
    expect(find.textContaining('by the assistant'), findsOneWidget);
  });

  testWidgets('a write of the user\'s own is not labelled', (tester) async {
    final log = _StubLog([action(actor: ActionActor.user)]);

    await open(tester, log);

    expect(find.textContaining('by the assistant'), findsNothing);
  });

  testWidgets('undoing an agent write goes through the same undo', (
    tester,
  ) async {
    final log = _StubLog([action(actor: ActionActor.agent)]);

    await open(tester, log);
    await tester.tap(find.text('Undo').first);
    await tester.pumpAndSettle();

    expect(log.undone, ['a1']);
  });

  testWidgets('a refused undo is shown, not swallowed', (tester) async {
    final log = _StubLog([
      action(actor: ActionActor.agent),
    ], refusal: 'That has already been undone.');

    await open(tester, log);
    await tester.tap(find.text('Undo').first);
    await tester.pumpAndSettle();

    expect(find.text('That has already been undone.'), findsOneWidget);
  });
}

/// The history screen reads and undoes through [ActionLog]; the trail itself
/// is covered in `action_log_test.dart`, so here it is scripted.
class _StubLog extends ActionLog {
  _StubLog(this.actions, {this.refusal});

  final List<AgentAction> actions;
  final String? refusal;
  final List<String> undone = [];

  @override
  Future<List<AgentAction>> recent({int limit = 100}) async => actions;

  @override
  Future<UndoResult> undo(String actionId) async {
    final why = refusal;
    if (why != null) return UndoResult.refused(why);
    undone.add(actionId);
    return const UndoResult.done(1);
  }
}
