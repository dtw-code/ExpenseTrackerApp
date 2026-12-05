/// The calculation tools. Each one resolves the month's money, hands the
/// numbers to a pure calculator and reports what came back.
///
/// None of them does arithmetic of its own: the sums live in
/// `lib/services/calculators/`, where they are tested without a database.
/// `calc_safe_to_spend` sits in `expense_tools.dart` and `calc_settlement`
/// in `ledger_tools.dart`, each beside the data it reads.
library;

import 'package:expense_tracker/models/monthly_money.dart';
import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/calculators/budget_calculators.dart';
import 'package:expense_tracker/services/calculators/cost_calculators.dart';
import 'package:expense_tracker/services/calculators/goal_calculators.dart';

/// Shared by the tools that need this month's figures.
mixin _NeedsMoney on AgentTool {
  ExpenseToolDeps get deps;

  Future<MonthlyMoney> monthlyFor(ToolArgs args) async {
    final now = deps.now();
    final month = args.optionalMonth('month') ?? DateTime(now.year, now.month);
    return deps.money.load(month: month, now: now);
  }
}

SpendCycle _cycleFrom(String name) => switch (name) {
  'day' => SpendCycle.day,
  'week' => SpendCycle.week,
  'year' => SpendCycle.year,
  _ => SpendCycle.month,
};

const _cycleNames = ['day', 'week', 'month', 'year'];

class CalcAffordabilityTool extends AgentTool with _NeedsMoney {
  CalcAffordabilityTool(this.deps);

  @override
  final ExpenseToolDeps deps;

  @override
  String get name => 'calc_affordability';

  @override
  String get description =>
      'Whether one purchase fits, today or on a given date, after bills '
      'still due. When it does not fit, gives the first date in the month '
      'that would. Money other people owe the user is not counted, in '
      'either direction.';

  @override
  ToolKind get kind => ToolKind.calculation;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'amount': numberProp('What it would cost, in rupees.'),
      'when': stringProp('The day to check, YYYY-MM-DD. Defaults to today.'),
      'month': stringProp('Month as YYYY-MM. Defaults to the current one.'),
    },
    required: ['amount'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final amount = args.requireDouble('amount');
    if (amount <= 0) {
      return const ToolResult.failure(
        ToolError.invalidArgument(
          'Expected an amount above zero.',
          field: 'amount',
        ),
      );
    }
    final when = args.optionalDate('when');
    final monthly = await monthlyFor(args);
    final result = calcAffordability(monthly, amount, when: when);

    return ToolResult.ok({
      'amount': money(result.amount),
      'when': isoDay(result.when),
      'fits': result.fits,
      'available': money(result.available),
      'budget_remaining': money(result.budgetRemaining),
      'obligations': money(result.obligations),
      'income_counted_by_then': money(result.incomeCountedByThen),
      'shortfall': money(result.shortfall),
      'slack': money(result.slack),
      'safe_from_date': result.safeFromDate == null
          ? null
          : isoDay(result.safeFromDate!),
      'must_disclose': result.mustDisclose,
      'disclosure':
          'This answer counts bills still due and income expected by that '
          'date. It does not count money other people owe.',
    });
  }
}

class CalcWhatIfTool extends AgentTool with _NeedsMoney {
  CalcWhatIfTool(this.deps);

  @override
  final ExpenseToolDeps deps;

  @override
  String get name => 'calc_what_if';

  @override
  String get description =>
      'What changing one or more budgets would do, per line and to the '
      'monthly and yearly total. Changes nothing: this is a projection.';

  @override
  ToolKind get kind => ToolKind.calculation;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'changes': objectListProp(
        'One entry per budget to move. Give either absolute or percent.',
        properties: {
          'id': stringProp('A group_id or a tag_id.'),
          'scope': stringProp(
            'Whether the id is a subcategory or a tag.',
            values: const ['group', 'tag'],
          ),
          'absolute': numberProp('The new monthly figure in rupees.'),
          'percent': numberProp(
            'A relative move instead: -20 is a fifth less.',
          ),
        },
        required: ['id', 'scope'],
      ),
      'month': stringProp('Month as YYYY-MM. Defaults to the current one.'),
    },
    required: ['changes'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final raw = args.objectList('changes');
    if (raw.isEmpty) {
      return const ToolResult.failure(
        ToolError.invalidArgument(
          'Give at least one change.',
          field: 'changes',
        ),
      );
    }

    final monthly = await monthlyFor(args);
    final changes = <WhatIfChange>[];
    for (final entry in raw) {
      final item = ToolArgs(entry);
      final id = item.requireString('id');
      final scope = item.oneOf('scope', const ['group', 'tag']);
      final absolute = item.optionalDouble('absolute');
      final percent = item.optionalDouble('percent');
      if (absolute == null && percent == null) {
        return ToolResult.failure(
          ToolError.invalidArgument(
            'Change for "$id" gives neither absolute nor percent.',
            field: 'changes',
          ),
        );
      }
      if (scope == 'group') {
        if (monthly.catalog.group(id) == null) {
          return ToolResult.failure(
            ToolError.notFound(
              'No subcategory with id "$id".',
              field: 'changes',
            ),
          );
        }
        changes.add(
          WhatIfChange.group(id, absolute: absolute, percent: percent),
        );
      } else {
        if (monthly.catalog.tag(id) == null) {
          return ToolResult.failure(
            ToolError.notFound('No tag with id "$id".', field: 'changes'),
          );
        }
        changes.add(WhatIfChange.tag(id, absolute: absolute, percent: percent));
      }
    }

    final result = calcWhatIf(monthly, changes);
    return ToolResult.ok({
      'monthly_before': money(result.monthlyBefore),
      'monthly_after': money(result.monthlyAfter),
      'monthly_delta': money(result.monthlyDelta),
      'annual_delta': money(result.annualDelta),
      'lines': [
        for (final line in result.lines)
          {
            'id': line.id,
            'name': line.name,
            'scope': line.isGroup ? 'group' : 'tag',
            'before': money(line.before),
            'after': money(line.after),
            'delta': money(line.delta),
          },
      ],
      'note': 'A projection only. No budget was changed.',
    });
  }
}

class CalcAnnualiseTool extends AgentTool {
  const CalcAnnualiseTool();

  @override
  String get name => 'calc_annualise';

  @override
  String get description =>
      'One amount on a cycle, expressed per week, per month and per year.';

  @override
  ToolKind get kind => ToolKind.calculation;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'amount': numberProp('The amount in rupees.'),
      'cycle': stringProp('How often it is paid.', values: _cycleNames),
    },
    required: ['amount', 'cycle'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final amount = args.requireDouble('amount');
    final cycle = args.oneOf('cycle', _cycleNames);
    final cost = calcAnnualise(amount, _cycleFrom(cycle));
    return ToolResult.ok({
      'amount': money(cost.amount),
      'cycle': cycle,
      'per_week': money(cost.perWeek),
      'per_month': money(cost.perMonth),
      'per_year': money(cost.perYear),
    });
  }
}

class CalcRepeatPurchaseCostTool extends AgentTool with _NeedsMoney {
  CalcRepeatPurchaseCostTool(this.deps);

  @override
  final ExpenseToolDeps deps;

  @override
  String get name => 'calc_repeat_purchase_cost';

  @override
  String get description =>
      'What a habit costs: one amount, so many times per cycle, expressed '
      'per week, month and year, and as a share of the monthly budget.';

  @override
  ToolKind get kind => ToolKind.calculation;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'unit_amount': numberProp('What one of them costs, in rupees.'),
      'times': numberProp('How many per cycle.'),
      'per': stringProp('The cycle.', values: _cycleNames),
      'month': stringProp('Month as YYYY-MM. Defaults to the current one.'),
    },
    required: ['unit_amount', 'times', 'per'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final unitAmount = args.requireDouble('unit_amount');
    final times = args.requireDouble('times');
    final per = args.oneOf('per', _cycleNames);
    final monthly = await monthlyFor(args);

    final result = calcRepeatPurchaseCost(
      money: monthly,
      unitAmount: unitAmount,
      times: times,
      per: _cycleFrom(per),
    );

    return ToolResult.ok({
      'unit_amount': money(result.unitAmount),
      'times': result.times,
      'per': per,
      'budget': money(result.budget),
      'per_week': money(result.perWeek),
      'per_month': money(result.perMonth),
      'per_year': money(result.perYear),
      'budget_share_percent': money(result.budgetShare * 100),
    });
  }
}

class CalcBreakEvenTool extends AgentTool {
  const CalcBreakEvenTool();

  @override
  String get name => 'calc_break_even';

  @override
  String get description =>
      'Compares two options — something paid once plus a cost per use — at '
      'a usage level, and says where they cost the same.';

  @override
  ToolKind get kind => ToolKind.calculation;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'option_a_name': stringProp('What to call the first option.'),
      'option_a_upfront': numberProp('What the first option costs once.'),
      'option_a_per_unit': numberProp('What it then costs per use.'),
      'option_b_name': stringProp('What to call the second option.'),
      'option_b_upfront': numberProp('What the second option costs once.'),
      'option_b_per_unit': numberProp('What it then costs per use.'),
      'usage': numberProp('How many uses to compare at.'),
    },
    required: [
      'option_a_upfront',
      'option_a_per_unit',
      'option_b_upfront',
      'option_b_per_unit',
      'usage',
    ],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final optionA = CostOption(
      name: args.optionalString('option_a_name') ?? 'Option A',
      upfront: args.requireDouble('option_a_upfront'),
      perUnit: args.requireDouble('option_a_per_unit'),
    );
    final optionB = CostOption(
      name: args.optionalString('option_b_name') ?? 'Option B',
      upfront: args.requireDouble('option_b_upfront'),
      perUnit: args.requireDouble('option_b_per_unit'),
    );
    final usage = args.requireDouble('usage');

    final result = calcBreakEven(
      optionA: optionA,
      optionB: optionB,
      usage: usage,
    );

    return ToolResult.ok({
      'usage': usage,
      'option_a': {
        'name': optionA.name,
        'upfront': money(optionA.upfront),
        'per_unit': money(optionA.perUnit),
        'total_at_usage': money(result.totalA),
      },
      'option_b': {
        'name': optionB.name,
        'upfront': money(optionB.upfront),
        'per_unit': money(optionB.perUnit),
        'total_at_usage': money(result.totalB),
      },
      'cheaper': result.cheaper?.name,
      'difference': money(result.difference),
      'crossover_usage': result.crossoverUsage == null
          ? null
          : money(result.crossoverUsage!),
      'crossover_ahead': result.crossoverAhead,
      'never_crosses': result.crossoverUsage == null,
    });
  }
}

class CalcSavingsPlanTool extends AgentTool with _NeedsMoney {
  CalcSavingsPlanTool(this.deps);

  @override
  final ExpenseToolDeps deps;

  @override
  String get name => 'calc_savings_plan';

  @override
  String get description =>
      'What reaching an amount by a date would take per day, week and '
      'month, and a verdict measured against what the month has going '
      'spare. The spare figure is returned, so an answer can say what the '
      'verdict was measured against: one month is a thin basis for it.';

  @override
  ToolKind get kind => ToolKind.calculation;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'goal_amount': numberProp('What is needed in total, in rupees.'),
      'by_date': stringProp('When it is needed, YYYY-MM-DD.'),
      'already_saved': numberProp('What is set aside already. Default 0.'),
      'monthly_spare': numberProp(
        'The room the plan comes out of. Defaults to what this month has '
        'left after spending and bills.',
      ),
      'month': stringProp('Month as YYYY-MM. Defaults to the current one.'),
    },
    required: ['goal_amount', 'by_date'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final goalAmount = args.requireDouble('goal_amount');
    final byDate = args.requireDate('by_date');
    final monthly = await monthlyFor(args);

    final plan = calcSavingsPlan(
      money: monthly,
      goalAmount: goalAmount,
      byDate: byDate,
      alreadySaved: args.optionalDouble('already_saved') ?? 0,
      monthlySpare: args.optionalDouble('monthly_spare'),
    );

    return ToolResult.ok({
      'goal_amount': money(plan.goalAmount),
      'already_saved': money(plan.alreadySaved),
      'remaining': money(plan.remaining),
      'from': isoDay(plan.from),
      'by_date': isoDay(plan.byDate),
      'days_available': plan.daysAvailable,
      'per_day': money(plan.perDay),
      'per_week': money(plan.perWeek),
      'per_month': money(plan.perMonth),
      'monthly_spare': money(plan.monthlySpare),
      'verdict': plan.verdict.name,
      'is_reachable': plan.isReachable,
      'note':
          'The verdict compares the monthly figure against one month of '
          'spare room, not against a long history.',
    });
  }
}

class CalcGoalComparisonTool extends AgentTool with _NeedsMoney {
  CalcGoalComparisonTool(this.deps);

  @override
  final ExpenseToolDeps deps;

  @override
  String get name => 'calc_goal_comparison';

  @override
  String get description =>
      'Several goals weighed against one pot of spare money: which arrives '
      'first, what each needs a month, and what chasing all of them at once '
      'would take. Each goal with a date is measured as though it had the '
      'pot to itself, which is why the combined figure matters.';

  @override
  ToolKind get kind => ToolKind.calculation;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'goals': objectListProp(
        'The goals to compare.',
        properties: {
          'name': stringProp('What it is for.'),
          'amount': numberProp('What it costs in total, in rupees.'),
          'already_saved': numberProp('What is set aside already.'),
          'by_date': stringProp('When it is wanted, YYYY-MM-DD. Optional.'),
        },
        required: ['name', 'amount'],
      ),
      'monthly_spare': numberProp(
        'The pot they come out of. Defaults to what this month has left '
        'after spending and bills.',
      ),
      'month': stringProp('Month as YYYY-MM. Defaults to the current one.'),
    },
    required: ['goals'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final raw = args.objectList('goals');
    if (raw.isEmpty) {
      return const ToolResult.failure(
        ToolError.invalidArgument('Give at least one goal.', field: 'goals'),
      );
    }

    final goals = <Goal>[];
    for (final entry in raw) {
      final item = ToolArgs(entry);
      goals.add(
        Goal(
          name: item.requireString('name'),
          amount: item.requireDouble('amount'),
          alreadySaved: item.optionalDouble('already_saved') ?? 0,
          byDate: item.optionalDate('by_date'),
        ),
      );
    }

    final monthly = await monthlyFor(args);
    final result = calcGoalComparison(
      money: monthly,
      goals: goals,
      monthlySpare: args.optionalDouble('monthly_spare'),
    );

    return ToolResult.ok({
      'from': isoDay(result.from),
      'monthly_spare': money(result.monthlySpare),
      'combined_per_month': money(result.combinedPerMonth),
      'all_together_fit': result.allTogetherFit,
      'combined_shortfall': money(result.combinedShortfall),
      'soonest': result.soonest?.goal.name,
      'standings': [
        for (final standing in result.standings)
          {
            'name': standing.goal.name,
            'amount': money(standing.goal.amount),
            'already_saved': money(standing.goal.alreadySaved),
            'remaining': money(standing.goal.remaining),
            'required_per_month': money(standing.requiredPerMonth),
            'reachable_on': standing.reachableOn == null
                ? null
                : isoDay(standing.reachableOn!),
            'out_of_reach': standing.reachableOn == null,
          },
      ],
      'note':
          'Each goal with a date is measured as though all the spare money '
          'went to it. Pursuing them together costs combined_per_month.',
    });
  }
}
