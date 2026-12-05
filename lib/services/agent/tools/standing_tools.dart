/// The two tools that open a conversation: a compact digest of where the
/// money stands, and the taxonomy the agent must hold before it reasons
/// about any group or tag total.
library;

import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';

class GetTaxonomyTool extends AgentTool {
  const GetTaxonomyTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'get_taxonomy';

  @override
  String get description =>
      'Subcategories and tags with their budgets, percentage shares and '
      'rupee targets, plus a revision number. Hold a current taxonomy '
      'before reasoning about any group or tag total: the user can rename a '
      'group or move a tag, which changes what every group total means. '
      'Pass the revision of a cached copy to be told it is still current '
      'instead of receiving the whole thing again.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'known_revision': integerProp('Revision of the copy already held.'),
    },
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final known = args.optionalInt('known_revision');
    final catalog = await deps.categories.loadCatalog();

    if (known != null && known == catalog.revision) {
      return ToolResult.ok({'unchanged': true, 'revision': catalog.revision});
    }

    return ToolResult.ok({
      'revision': catalog.revision,
      'monthly_budget': money(catalog.monthlyBudget),
      'total_group_budget': money(catalog.totalGroupBudget),
      'groups': [
        for (final group in catalog.groups)
          {
            'group_id': group.groupId,
            'name': group.name,
            'slug': group.slug,
            'budget': money(group.budget),
            'allocated_percent': money(catalog.allocatedPercent(group.groupId)),
            'tags': [
              for (final tag in catalog.tagsIn(group.groupId))
                {
                  'tag_id': tag.tagId,
                  'name': tag.name,
                  'slug': tag.slug,
                  'share_percent': money(tag.sharePercent),
                  'target': money(catalog.targetForTag(tag.tagId)),
                  'is_system': tag.isSystem,
                },
            ],
          },
      ],
      'note':
          'A slug on a seeded group is a hint about intent only. The user '
          'owns these groups; never treat a slug as a guarantee of what is '
          'in one.',
    });
  }
}

class GetSnapshotTool extends AgentTool {
  const GetSnapshotTool(this.expenses, this.ledger);

  final ExpenseToolDeps expenses;
  final LedgerToolDeps ledger;

  @override
  String get name => 'get_snapshot';

  @override
  String get description =>
      'One compact digest of where the money stands right now: this month '
      'against budget overall and per subcategory, the biggest tags, '
      'pending loans both ways, what falls due next, how much is waiting to '
      'be reviewed, and recent daily averages. Call this first — routine '
      'questions need nothing else.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema();

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final now = expenses.now();
    final today = DateTime(now.year, now.month, now.day);
    final month = DateTime(now.year, now.month);

    final catalog = await expenses.categories.loadCatalog();
    final monthly = await expenses.money.load(month: month, now: now);
    final monitoring = monthly.forMonitoring();

    // One read covers both windows; 90 days is the wider of the two.
    final since = today.subtract(const Duration(days: 89));
    final recent = await expenses.expenses.loadExpensesBetween(since, today);
    final cutoff30 = today.subtract(const Duration(days: 29));
    var total30 = 0.0;
    var total90 = 0.0;
    for (final expense in recent) {
      total90 += expense.amount;
      if (!expense.date.isBefore(cutoff30)) total30 += expense.amount;
    }

    final topTags = [
      for (final group in monitoring.groups)
        for (final tag in group.tags)
          if (tag.spent > 0)
            {
              'tag_id': tag.tag.tagId,
              'name': tag.name,
              'group_name': group.name,
              'spent': money(tag.spent),
              'budget': money(tag.budget),
            },
    ]..sort((a, b) => (b['spent']! as double).compareTo(a['spent']! as double));

    final loans = await ledger.loans.getLoans(pendingOnly: true);
    var owedToUser = 0.0;
    var owedByUser = 0.0;
    var lendCount = 0;
    var borrowCount = 0;
    var loansOverdue = 0;
    for (final loan in loans) {
      if (daysBetween(now, loan.dueDate) < 0) loansOverdue++;
      if (loan.type == LoanType.lend) {
        owedToUser += loan.amount;
        lendCount++;
      } else {
        owedByUser += loan.amount;
        borrowCount++;
      }
    }

    final bills = await ledger.recurring.getAll();
    final pendingBills = [
      for (final bill in bills)
        if (bill.isPending) bill,
    ]..sort((a, b) => a.dueDate.compareTo(b.dueDate));
    final billsOverdue = pendingBills
        .where((bill) => daysBetween(now, bill.dueDate) < 0)
        .length;

    final systemTagId = catalog.systemTag?.tagId;
    final all = await expenses.expenses.loadAllExpenses();
    var unreviewed = 0;
    var unreviewedTotal = 0.0;
    for (final Expense expense in all) {
      if (expense.sourceType != null && expense.tagId == systemTagId) {
        unreviewed++;
        unreviewedTotal += expense.amount;
      }
    }

    final feasibility = monthly.forFeasibility();

    return ToolResult.ok({
      'today': isoDay(today),
      'month': isoMonth(month),
      'taxonomy_revision': catalog.revision,
      'budget': {
        'budget': money(monitoring.budget),
        'spent': money(monitoring.spent),
        'remaining': money(monitoring.remaining),
        'percent_used': monitoring.budget <= 0
            ? null
            : money(monitoring.spent / monitoring.budget * 100),
        'days_remaining': monthly.daysRemaining,
      },
      'cash': {
        'cash_remaining': money(feasibility.cashRemaining),
        'committed_out': money(feasibility.committedOut),
        'expected_in': money(feasibility.expectedIn),
        'must_disclose': feasibility.mustDisclose,
        'disclosure': feasibility.disclosure,
      },
      'groups': [
        for (final group in monitoring.groups)
          {
            'group_id': group.group.groupId,
            'name': group.name,
            'budget': money(group.budget),
            'spent': money(group.spent),
            'percent_used': group.budget <= 0
                ? null
                : money(group.spent / group.budget * 100),
          },
      ],
      'top_tags': topTags.take(5).toList(),
      'loans': {
        'pending_count': loans.length,
        'overdue_count': loansOverdue,
        'owed_to_user': money(owedToUser),
        'owed_by_user': money(owedByUser),
        'lend_count': lendCount,
        'borrow_count': borrowCount,
        'note':
            'Loans are a separate book and are not part of any budget or '
            'cash figure above.',
      },
      'next_obligations': [
        for (final bill in pendingBills.take(5)) recurringJson(bill, now),
      ],
      'attention': {
        'unreviewed_imports': unreviewed,
        'unreviewed_total': money(unreviewedTotal),
        'overdue_bills': billsOverdue,
        'overdue_loans': loansOverdue,
      },
      'daily_average': {
        'last_30_days': money(total30 / 30),
        'last_90_days': money(total90 / 90),
      },
    });
  }
}
