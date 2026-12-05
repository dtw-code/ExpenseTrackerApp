/// Read tools over expenses: querying, aggregating, budget status, trends,
/// and the three "look at this" tools — unreviewed imports, likely
/// duplicates and anomalies.
///
/// Filtering happens in Dart over a repository read rather than in SQL, so
/// no tool can reach a column the schema does not have. At a few thousand
/// expenses that is comfortably fast, and it keeps the design rule intact.
library;

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/calculators/budget_calculators.dart';
import 'package:expense_tracker/services/money_model.dart';

String isoDay(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

String isoMonth(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}';

/// Rounds to paise. Doubles carry noise that would otherwise reach the
/// model as "1199.9999999".
double money(double value) => (value * 100).round() / 100;

Map<String, Object?> expenseJson(Expense expense, TagCatalog catalog) {
  final tag = catalog.tag(expense.tagId);
  final group = catalog.groupOfTag(expense.tagId);
  return {
    'id': expense.id,
    'title': expense.title,
    'amount': money(expense.amount),
    'date': isoDay(expense.date),
    'tag_id': expense.tagId,
    'tag_name': tag?.name,
    'group_id': group?.groupId,
    'group_name': group?.name,
    if (expense.sourceType != null) 'source': expense.sourceType,
  };
}

/// Everything the expense tools need, resolved once per call.
class ExpenseToolDeps {
  ExpenseToolDeps({
    ExpenseRepository? expenses,
    CategoryRepository? categories,
    MoneyModel? money,
    DateTime Function()? clock,
  }) : expenses = expenses ?? ExpenseRepository(),
       categories = categories ?? CategoryRepository(),
       money = money ?? MoneyModel(),
       now = clock ?? DateTime.now;

  final ExpenseRepository expenses;
  final CategoryRepository categories;
  final MoneyModel money;

  /// Injected so a test can sit on a fixed date. "Today" is resolved here,
  /// by the host, never by the model.
  final DateTime Function() now;
}

class QueryExpensesTool extends AgentTool {
  const QueryExpensesTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'query_expenses';

  @override
  String get description =>
      'Expenses in a date range, newest first, with the total count and sum '
      'of everything that matched. Filter by tags, subcategories, title '
      'text, amount range or import source.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'from': stringProp('First day to include, YYYY-MM-DD.'),
      'to': stringProp('Last day to include, YYYY-MM-DD.'),
      'tag_ids': stringListProp('Only these tags.'),
      'group_ids': stringListProp('Only tags in these subcategories.'),
      'text': stringProp('Case-insensitive match on the title.'),
      'min_amount': numberProp('Smallest amount to include.'),
      'max_amount': numberProp('Largest amount to include.'),
      'source': stringProp(
        'Import source, e.g. sms. Use "manual" for expenses typed by hand.',
      ),
      'limit': integerProp('How many to return. Default 50, maximum 500.'),
      'offset': integerProp('How many to skip, for paging.'),
    },
    required: ['from', 'to'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final from = args.requireDate('from');
    final to = args.requireDate('to');
    if (to.isBefore(from)) {
      return const ToolResult.failure(
        ToolError.invalidArgument('"to" is before "from".', field: 'to'),
      );
    }

    final limit = (args.optionalInt('limit') ?? 50).clamp(1, 500);
    final offset = (args.optionalInt('offset') ?? 0).clamp(0, 1 << 30);
    final tagIds = args.stringList('tag_ids').toSet();
    final groupIds = args.stringList('group_ids').toSet();
    final text = args.optionalString('text')?.toLowerCase();
    final minAmount = args.optionalDouble('min_amount');
    final maxAmount = args.optionalDouble('max_amount');
    final source = args.optionalString('source');

    final catalog = await deps.categories.loadCatalog();

    for (final tagId in tagIds) {
      if (catalog.tag(tagId) == null) {
        return ToolResult.failure(
          ToolError.notFound('No tag with id "$tagId".', field: 'tag_ids'),
        );
      }
    }
    for (final groupId in groupIds) {
      if (catalog.group(groupId) == null) {
        return ToolResult.failure(
          ToolError.notFound(
            'No subcategory with id "$groupId".',
            field: 'group_ids',
          ),
        );
      }
    }

    final all = await deps.expenses.loadExpensesBetween(from, to);
    final matched = <Expense>[];
    for (final expense in all) {
      if (tagIds.isNotEmpty && !tagIds.contains(expense.tagId)) continue;
      if (groupIds.isNotEmpty) {
        final group = catalog.groupOfTag(expense.tagId);
        if (group == null || !groupIds.contains(group.groupId)) continue;
      }
      if (text != null && !expense.title.toLowerCase().contains(text)) {
        continue;
      }
      if (minAmount != null && expense.amount < minAmount) continue;
      if (maxAmount != null && expense.amount > maxAmount) continue;
      if (source != null) {
        final actual = expense.sourceType ?? 'manual';
        if (actual != source) continue;
      }
      matched.add(expense);
    }

    matched.sort((a, b) => b.date.compareTo(a.date));
    final page = matched.skip(offset).take(limit).toList();

    return ToolResult.ok({
      'from': isoDay(from),
      'to': isoDay(to),
      'total_count': matched.length,
      'total_amount': money(
        matched.fold<double>(0, (sum, e) => sum + e.amount),
      ),
      'returned': page.length,
      'offset': offset,
      'expenses': [for (final expense in page) expenseJson(expense, catalog)],
    });
  }
}

class AggregateExpensesTool extends AgentTool {
  const AggregateExpensesTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'aggregate_expenses';

  @override
  String get description =>
      'Totals, counts and averages per bucket over a date range. Bucket by '
      'tag, subcategory, month, week, day or import source.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'from': stringProp('First day to include, YYYY-MM-DD.'),
      'to': stringProp('Last day to include, YYYY-MM-DD.'),
      'group_by': stringProp(
        'What each bucket is.',
        values: const ['tag', 'group', 'month', 'week', 'day', 'source'],
      ),
      'limit': integerProp('Keep only the largest N buckets.'),
    },
    required: ['from', 'to', 'group_by'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final from = args.requireDate('from');
    final to = args.requireDate('to');
    final groupBy = args.oneOf('group_by', const [
      'tag',
      'group',
      'month',
      'week',
      'day',
      'source',
    ]);
    final limit = args.optionalInt('limit');

    final catalog = await deps.categories.loadCatalog();
    final expenses = await deps.expenses.loadExpensesBetween(from, to);

    final totals = <String, double>{};
    final counts = <String, int>{};
    final labels = <String, String>{};

    for (final expense in expenses) {
      final (key, label) = _bucketFor(expense, groupBy, catalog);
      totals.update(
        key,
        (v) => v + expense.amount,
        ifAbsent: () => expense.amount,
      );
      counts.update(key, (v) => v + 1, ifAbsent: () => 1);
      labels[key] = label;
    }

    var buckets = [
      for (final key in totals.keys)
        {
          'key': key,
          'label': labels[key],
          'total': money(totals[key]!),
          'count': counts[key],
          'average': money(totals[key]! / counts[key]!),
        },
    ];

    // Time buckets read in order; everything else reads largest first.
    const chronological = {'month', 'week', 'day'};
    if (chronological.contains(groupBy)) {
      buckets.sort(
        (a, b) => (a['key']! as String).compareTo(b['key']! as String),
      );
    } else {
      buckets.sort(
        (a, b) => (b['total']! as double).compareTo(a['total']! as double),
      );
      if (limit != null && limit > 0) buckets = buckets.take(limit).toList();
    }

    return ToolResult.ok({
      'from': isoDay(from),
      'to': isoDay(to),
      'group_by': groupBy,
      'bucket_count': buckets.length,
      'total': money(expenses.fold<double>(0, (sum, e) => sum + e.amount)),
      'buckets': buckets,
    });
  }

  (String, String) _bucketFor(
    Expense expense,
    String groupBy,
    TagCatalog catalog,
  ) {
    switch (groupBy) {
      case 'tag':
        return (expense.tagId, catalog.labelFor(expense.tagId));
      case 'group':
        final group = catalog.groupOfTag(expense.tagId);
        return (group?.groupId ?? 'ungrouped', group?.name ?? 'Ungrouped');
      case 'month':
        return (isoMonth(expense.date), isoMonth(expense.date));
      case 'week':
        final monday = expense.date.subtract(
          Duration(days: expense.date.weekday - 1),
        );
        final key = isoDay(DateTime(monday.year, monday.month, monday.day));
        return (key, 'Week of $key');
      case 'day':
        return (isoDay(expense.date), isoDay(expense.date));
      default:
        final source = expense.sourceType ?? 'manual';
        return (source, source);
    }
  }
}

class GetBudgetStatusTool extends AgentTool {
  const GetBudgetStatusTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'get_budget_status';

  @override
  String get description =>
      'Budget against spend for a month, overall and per subcategory and '
      'tag: percent used, whether that is ahead of or behind the pace the '
      'day of the month implies, the projected month-end total, and the '
      'date a target is forecast to be crossed.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'month': stringProp('Month as YYYY-MM. Defaults to the current one.'),
    },
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final now = deps.now();
    final month = args.optionalMonth('month') ?? DateTime(now.year, now.month);
    final money_ = await deps.money.load(month: month, now: now);
    final view = money_.forMonitoring();

    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final elapsed = daysInMonth - money_.daysRemaining + 1;
    final dayOfMonth = elapsed.clamp(1, daysInMonth);
    final paceFraction = dayOfMonth / daysInMonth;

    Map<String, Object?> line({
      required String id,
      required String label,
      required double budget,
      required double spent,
    }) {
      final percentUsed = budget <= 0 ? null : money(spent / budget * 100);
      final projected = money(spent / paceFraction);
      return {
        'id': id,
        'name': label,
        'budget': money(budget),
        'spent': money(spent),
        'remaining': money(budget - spent),
        'percent_used': percentUsed,
        'expected_percent_by_now': money(paceFraction * 100),
        'pace': _paceWord(budget, spent, paceFraction),
        'projected_month_end': projected,
        'projected_over_budget': budget > 0 && projected > budget,
        'forecast_crossing_date': _crossingDate(
          budget: budget,
          spent: spent,
          dayOfMonth: dayOfMonth,
          daysInMonth: daysInMonth,
          month: month,
        ),
      };
    }

    return ToolResult.ok({
      'month': isoMonth(month),
      'day_of_month': dayOfMonth,
      'days_in_month': daysInMonth,
      'days_remaining': money_.daysRemaining,
      'overall': line(
        id: 'overall',
        label: 'Overall',
        budget: view.budget,
        spent: view.spent,
      ),
      'groups': [
        for (final group in view.groups)
          {
            ...line(
              id: group.group.groupId,
              label: group.name,
              budget: group.budget,
              spent: group.spent,
            ),
            'tags': [
              for (final tag in group.tags)
                line(
                  id: tag.tag.tagId,
                  label: tag.name,
                  budget: tag.budget,
                  spent: tag.spent,
                ),
            ],
          },
      ],
    });
  }

  static String _paceWord(double budget, double spent, double paceFraction) {
    if (budget <= 0) return 'no_budget';
    final expected = budget * paceFraction;
    if (spent > budget) return 'over_budget';
    // A tenth of the budget either way is noise, not a trend.
    final slack = budget * 0.1;
    if (spent > expected + slack) return 'ahead_of_pace';
    if (spent < expected - slack) return 'behind_pace';
    return 'on_pace';
  }

  /// The day the budget is forecast to be used up, if spending carries on at
  /// the rate so far. Null when there is no budget, nothing spent, or the
  /// line does not reach its budget this month.
  static String? _crossingDate({
    required double budget,
    required double spent,
    required int dayOfMonth,
    required int daysInMonth,
    required DateTime month,
  }) {
    if (budget <= 0 || spent <= 0) return null;
    final perDay = spent / dayOfMonth;
    if (perDay <= 0) return null;

    final dayCrossed = (budget / perDay).ceil();
    if (dayCrossed > daysInMonth) return null;
    if (dayCrossed < 1) return null;
    return isoDay(DateTime(month.year, month.month, dayCrossed));
  }
}

class GetTrendsTool extends AgentTool {
  const GetTrendsTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'get_trends';

  @override
  String get description =>
      'Spending per day or per month across a range, with a running total.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'from': stringProp('First day to include, YYYY-MM-DD.'),
      'to': stringProp('Last day to include, YYYY-MM-DD.'),
      'granularity': stringProp('Bucket size.', values: const ['day', 'month']),
    },
    required: ['from', 'to'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final from = args.requireDate('from');
    final to = args.requireDate('to');
    final granularity = args.oneOf('granularity', const [
      'day',
      'month',
    ], fallback: 'month');

    final expenses = await deps.expenses.loadExpensesBetween(from, to);
    final totals = <String, double>{};
    for (final expense in expenses) {
      final key = granularity == 'day'
          ? isoDay(expense.date)
          : isoMonth(expense.date);
      totals.update(
        key,
        (v) => v + expense.amount,
        ifAbsent: () => expense.amount,
      );
    }

    final keys = totals.keys.toList()..sort();
    var running = 0.0;
    final points = <Map<String, Object?>>[];
    for (final key in keys) {
      running += totals[key]!;
      points.add({
        'bucket': key,
        'total': money(totals[key]!),
        'running_total': money(running),
      });
    }

    return ToolResult.ok({
      'from': isoDay(from),
      'to': isoDay(to),
      'granularity': granularity,
      'total': money(running),
      'points': points,
    });
  }
}

class GetMonthsWithDataTool extends AgentTool {
  const GetMonthsWithDataTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'get_months_with_data';

  @override
  String get description =>
      'Months that have at least one expense, newest first. Use it before '
      'asking for a range, so no range is invented.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema();

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final months = await deps.expenses.loadAvailableMonths();
    return ToolResult.ok({
      'count': months.length,
      'months': [for (final month in months) isoMonth(month)],
    });
  }
}

class GetUnreviewedImportsTool extends AgentTool {
  const GetUnreviewedImportsTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'get_unreviewed_imports';

  @override
  String get description =>
      'Auto-imported expenses still sitting on the fallback tag, so they can '
      'be filed properly. Newest first.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {'limit': integerProp('How many to return. Default 50.')},
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final limit = (args.optionalInt('limit') ?? 50).clamp(1, 500);
    final catalog = await deps.categories.loadCatalog();
    final systemTagId = catalog.systemTag?.tagId;

    final all = await deps.expenses.loadAllExpenses();
    final pending = [
      for (final expense in all)
        if (expense.sourceType != null && expense.tagId == systemTagId) expense,
    ]..sort((a, b) => b.date.compareTo(a.date));

    return ToolResult.ok({
      'count': pending.length,
      'system_tag_id': systemTagId,
      'expenses': [
        for (final expense in pending.take(limit))
          expenseJson(expense, catalog),
      ],
    });
  }
}

class GetDuplicateCandidatesTool extends AgentTool {
  const GetDuplicateCandidatesTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'get_duplicate_candidates';

  @override
  String get description =>
      'Expenses of the same amount recorded close together, which SMS '
      'import makes likely. Candidates only — a real repeat purchase looks '
      'the same, so never delete one without asking.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'from': stringProp('First day to include, YYYY-MM-DD.'),
      'to': stringProp('Last day to include, YYYY-MM-DD.'),
      'window_minutes': integerProp(
        'How close together counts. Default 1440, one day.',
      ),
    },
    required: ['from', 'to'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final from = args.requireDate('from');
    final to = args.requireDate('to');
    final window = Duration(
      minutes: (args.optionalInt('window_minutes') ?? 1440).clamp(1, 43200),
    );

    final catalog = await deps.categories.loadCatalog();
    final expenses = await deps.expenses.loadExpensesBetween(from, to);

    final byAmount = <String, List<Expense>>{};
    for (final expense in expenses) {
      byAmount
          .putIfAbsent(expense.amount.toStringAsFixed(2), () => [])
          .add(expense);
    }

    final groups = <Map<String, Object?>>[];
    for (final entry in byAmount.entries) {
      if (entry.value.length < 2) continue;
      final sorted = entry.value..sort((a, b) => a.date.compareTo(b.date));

      var cluster = <Expense>[sorted.first];
      for (final expense in sorted.skip(1)) {
        if (expense.date.difference(cluster.last.date).abs() <= window) {
          cluster.add(expense);
          continue;
        }
        if (cluster.length > 1) groups.add(_cluster(cluster, catalog));
        cluster = [expense];
      }
      if (cluster.length > 1) groups.add(_cluster(cluster, catalog));
    }

    groups.sort(
      (a, b) => (b['amount']! as double).compareTo(a['amount']! as double),
    );

    return ToolResult.ok({
      'from': isoDay(from),
      'to': isoDay(to),
      'window_minutes': window.inMinutes,
      'group_count': groups.length,
      'groups': groups,
    });
  }

  Map<String, Object?> _cluster(List<Expense> cluster, TagCatalog catalog) {
    return {
      'amount': money(cluster.first.amount),
      'count': cluster.length,
      'expenses': [
        for (final expense in cluster) expenseJson(expense, catalog),
      ],
    };
  }
}

class GetAnomaliesTool extends AgentTool {
  const GetAnomaliesTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'get_anomalies';

  @override
  String get description =>
      'Expenses far outside the usual range for their tag, and tags whose '
      'monthly total jumped against their own average. Describes what is '
      'unusual; it does not decide whether anything is wrong.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'from': stringProp('First day to include, YYYY-MM-DD.'),
      'to': stringProp('Last day to include, YYYY-MM-DD.'),
      'sensitivity': stringProp(
        'How far from usual counts. Default normal.',
        values: const ['low', 'normal', 'high'],
      ),
    },
    required: ['from', 'to'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final from = args.requireDate('from');
    final to = args.requireDate('to');
    final sensitivity = args.oneOf('sensitivity', const [
      'low',
      'normal',
      'high',
    ], fallback: 'normal');
    // How many times the tag's own average an expense has to be.
    final factor = switch (sensitivity) {
      'low' => 4.0,
      'high' => 2.0,
      _ => 3.0,
    };

    final catalog = await deps.categories.loadCatalog();
    final expenses = await deps.expenses.loadExpensesBetween(from, to);

    final byTag = <String, List<Expense>>{};
    for (final expense in expenses) {
      byTag.putIfAbsent(expense.tagId, () => []).add(expense);
    }

    final large = <Map<String, Object?>>[];
    final jumps = <Map<String, Object?>>[];

    for (final entry in byTag.entries) {
      final rows = entry.value;
      // Two expenses cannot establish what "usual" means.
      if (rows.length < 3) continue;

      final total = rows.fold<double>(0, (sum, e) => sum + e.amount);
      final average = total / rows.length;
      for (final expense in rows) {
        if (expense.amount >= average * factor) {
          large.add({
            ...expenseJson(expense, catalog),
            'tag_average': money(average),
            'times_average': money(expense.amount / average),
          });
        }
      }

      final byMonth = <String, double>{};
      for (final expense in rows) {
        byMonth.update(
          isoMonth(expense.date),
          (v) => v + expense.amount,
          ifAbsent: () => expense.amount,
        );
      }
      if (byMonth.length < 3) continue;

      final months = byMonth.keys.toList()..sort();
      final monthlyAverage =
          byMonth.values.fold<double>(0, (sum, v) => sum + v) / byMonth.length;
      final latest = months.last;
      final latestTotal = byMonth[latest]!;
      if (monthlyAverage > 0 && latestTotal >= monthlyAverage * 1.5) {
        jumps.add({
          'tag_id': entry.key,
          'tag_name': catalog.labelFor(entry.key),
          'month': latest,
          'total': money(latestTotal),
          'monthly_average': money(monthlyAverage),
          'times_average': money(latestTotal / monthlyAverage),
        });
      }
    }

    large.sort(
      (a, b) => (b['times_average']! as double).compareTo(
        a['times_average']! as double,
      ),
    );
    jumps.sort(
      (a, b) => (b['times_average']! as double).compareTo(
        a['times_average']! as double,
      ),
    );

    return ToolResult.ok({
      'from': isoDay(from),
      'to': isoDay(to),
      'sensitivity': sensitivity,
      'large_expenses': large,
      'tag_jumps': jumps,
    });
  }
}

/// The safe-to-spend figure, as a tool. Thin: the arithmetic is in
/// [calcSafeToSpend] and is tested there.
class CalcSafeToSpendTool extends AgentTool {
  const CalcSafeToSpendTool(this.deps);

  final ExpenseToolDeps deps;

  @override
  String get name => 'calc_safe_to_spend';

  @override
  String get description =>
      'What can be spent per day for the rest of the month and still stay '
      'inside the budget, after bills still due. Expected income is not '
      'counted: money arriving does not raise the plan.';

  @override
  ToolKind get kind => ToolKind.calculation;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'month': stringProp('Month as YYYY-MM. Defaults to the current one.'),
      'group_id': stringProp(
        'Limit to one subcategory. Bills are left out of a per-subcategory '
        'figure, because they are not filed under one.',
      ),
    },
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final now = deps.now();
    final month = args.optionalMonth('month') ?? DateTime(now.year, now.month);
    final groupId = args.optionalString('group_id');

    final monthly = await deps.money.load(month: month, now: now);
    if (groupId != null && monthly.catalog.group(groupId) == null) {
      return ToolResult.failure(
        ToolError.notFound(
          'No subcategory with id "$groupId".',
          field: 'group_id',
        ),
      );
    }

    final safe = calcSafeToSpend(monthly, groupId: groupId);
    return ToolResult.ok({
      'month': isoMonth(month),
      'scope': safe.scope.name,
      'label': safe.label,
      'budget': money(safe.budget),
      'spent': money(safe.spent),
      'committed_out': money(safe.committedOut),
      'available': money(safe.available),
      'days_remaining': safe.daysRemaining,
      'per_day': money(safe.perDay),
      'over_committed': safe.isOverCommitted,
      'shortfall': money(safe.shortfall),
    });
  }
}
