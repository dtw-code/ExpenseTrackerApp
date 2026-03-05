import 'package:flutter/material.dart';

import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/widgets/chart/trend_chart.dart';
import 'package:expense_tracker/widgets/expenses.dart';
import 'package:expense_tracker/widgets/home/month_tile.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.repository,
  });

  final ExpenseRepository repository;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _isLoading = true;
  List<DateTime> _months = [];
  final Map<DateTime, double> _totalsByMonth = {};
  final Map<DateTime, List<Expense>> _expensesByMonth = {};

  List<TrendPoint> _trendPoints = [];
  bool _showAllTimeTrend = true;

  Map<Category, double> _targets = {};
  Map<Category, _CategoryTrend> _categoryTrends = {};

  @override
  void initState() {
    super.initState();
    _loadMonths();
  }

  Future<void> _loadMonths() async {
    setState(() {
      _isLoading = true;
    });

    final months = await widget.repository.loadAvailableMonths();

    final totals = <DateTime, double>{};
    final expensesByMonth = <DateTime, List<Expense>>{};
    for (final month in months) {
      final expenses = await widget.repository.loadMonthExpenses(month);
      expensesByMonth[month] = expenses;
      totals[month] = expenses.fold<double>(
        0,
        (sum, e) => sum + e.amount,
      );
    }

    final allExpenses = await widget.repository.loadAllExpenses();
    final targets = await widget.repository.loadCategoryTargets();
    final trend = _showAllTimeTrend
        ? _buildAllTimeTrend(allExpenses)
        : _buildCurrentMonthTrend(allExpenses);
    final trendsByCategory =
        _buildCategoryTrends(allExpenses, targets: targets);

    if (!mounted) return;

    setState(() {
      _months = months;
      _totalsByMonth
        ..clear()
        ..addAll(totals);
      _expensesByMonth
        ..clear()
        ..addAll(expensesByMonth);
      _trendPoints = trend;
      _targets = targets;
      _categoryTrends = trendsByCategory;
      _isLoading = false;
    });
  }

  void _openMonth(DateTime month) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (ctx) => Expenses(
          repository: widget.repository,
          month: month,
          showHomeButton: false,
        ),
      ),
    );
  }

  List<TrendPoint> _buildAllTimeTrend(List<Expense> all) {
    // All-time should be comparable month-to-month (not a constantly rising
    // cumulative line), so we show monthly totals.
    if (all.isEmpty) return const [];
    final byMonth = <DateTime, double>{};
    for (final e in all) {
      final month = DateTime(e.date.year, e.date.month);
      byMonth.update(month, (v) => v + e.amount, ifAbsent: () => e.amount);
    }
    final months = byMonth.keys.toList()..sort();
    return months
        .map(
          (m) => TrendPoint(
            date: m,
            total: byMonth[m] ?? 0.0,
          ),
        )
        .toList(growable: false);
  }

  List<TrendPoint> _buildCurrentMonthTrend(List<Expense> all) {
    if (all.isEmpty) return const [];
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, 1);
    final end = DateTime(now.year, now.month + 1, 1);
    final filtered = all.where((e) => e.date.isAfter(start.subtract(const Duration(days: 1))) && e.date.isBefore(end)).toList();
    if (filtered.isEmpty) return const [];
    filtered.sort((a, b) => a.date.compareTo(b.date));
    final byDay = <DateTime, double>{};
    for (final e in filtered) {
      final day = DateTime(e.date.year, e.date.month, e.date.day);
      byDay.update(day, (value) => value + e.amount, ifAbsent: () => e.amount);
    }
    final sortedDays = byDay.keys.toList()..sort();
    double running = 0;
    return sortedDays
        .map((d) {
          running += byDay[d] ?? 0;
          return TrendPoint(date: d, total: running);
        })
        .toList(growable: false);
  }

  Map<Category, _CategoryTrend> _buildCategoryTrends(
    List<Expense> all, {
    required Map<Category, double> targets,
  }) {
    final now = DateTime.now();
    final todayDay = now.day;

    // group by (year, month, category)
    final Map<_MonthCategoryKey, double> monthCategoryTotalsTillDay = {};
    final Map<Category, double> currentMonthTotalsTillDay = {};

    for (final e in all) {
      if (e.date.day <= todayDay) {
        final key = _MonthCategoryKey(e.date.year, e.date.month, e.category);
        monthCategoryTotalsTillDay.update(
          key,
          (value) => value + e.amount,
          ifAbsent: () => e.amount,
        );
        if (e.date.year == now.year && e.date.month == now.month) {
          currentMonthTotalsTillDay.update(
            e.category,
            (value) => value + e.amount,
            ifAbsent: () => e.amount,
          );
        }
      }
    }

    final Map<Category, List<double>> perMonthSums = {};
    monthCategoryTotalsTillDay.forEach((key, value) {
      perMonthSums.putIfAbsent(key.category, () => []).add(value);
    });

    final Map<Category, _CategoryTrend> result = {};
    for (final category in Category.values) {
      final list = perMonthSums[category] ?? const <double>[];
      final double historicalAverage = list.isEmpty
          ? 0.0
          : list.reduce((a, b) => a + b) / list.length;
      final double current = currentMonthTotalsTillDay[category] ?? 0.0;

      final double targetPerMonth = targets[category] ?? 1000.0;
      final daysInMonth = DateUtils.getDaysInMonth(now.year, now.month);
      final expectedPerDay = targetPerMonth / daysInMonth;
      final expectedTillToday = expectedPerDay * todayDay;

      result[category] = _CategoryTrend(
        current: current,
        historicalAverageTillToday: historicalAverage,
        targetTillToday: expectedTillToday,
      );
    }

    return result;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(),
        ),
      );
    }

    final colorScheme = Theme.of(context).colorScheme;

    double? expectedThisMonth;
    if (!_showAllTimeTrend && _trendPoints.isNotEmpty) {
      final now = DateTime.now();
      final lastTotal = _trendPoints.last.total;
      final day = now.day;
      final daysInMonth = DateUtils.getDaysInMonth(now.year, now.month);
      if (day > 0) {
        expectedThisMonth = (lastTotal / day) * daysInMonth;
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Expense Overview'),
        centerTitle: true,
      ),
      body: _months.isEmpty
          ? const Center(
              child: Text('No expenses yet. Start adding some!'),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Top trend graph + toggle
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Spending trend',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      SegmentedButton<bool>(
                        style: ButtonStyle(
                          visualDensity: VisualDensity.compact,
                        ),
                        segments: const [
                          ButtonSegment(
                            value: true,
                            label: Text('All time'),
                          ),
                          ButtonSegment(
                            value: false,
                            label: Text('This month'),
                          ),
                        ],
                        selected: {_showAllTimeTrend},
                        onSelectionChanged: (set) async {
                          final value = set.first;
                          setState(() {
                            _showAllTimeTrend = value;
                            _isLoading = true;
                          });
                          final all = await widget.repository.loadAllExpenses();
                          final trend = value
                              ? _buildAllTimeTrend(all)
                              : _buildCurrentMonthTrend(all);
                          if (!mounted) return;
                          setState(() {
                            _trendPoints = trend;
                            _isLoading = false;
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TrendChart(
                    points: _trendPoints,
                    label: null,
                  ),
                  if (expectedThisMonth != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceVariant.withOpacity(0.4),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.trending_up_rounded,
                            size: 20,
                            color: colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Projected spend this month: '
                              'Rs ${expectedThisMonth.toStringAsFixed(0)}',
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),

                  // Category trend row
                  Text(
                    'Category insights (this month)',
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: Category.values.map((category) {
                      final trend =
                          _categoryTrends[category] ?? _CategoryTrend.empty();
                      return _CategoryTrendChip(
                        category: category,
                        trend: trend,
                        colorScheme: colorScheme,
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 20),

                  // Targets editor
                  _TargetsEditor(
                    initialTargets: _targets,
                    onSave: (updated) async {
                      await widget.repository.saveCategoryTargets(updated);
                      if (!mounted) return;
                      final all = await widget.repository.loadAllExpenses();
                      final trends =
                          _buildCategoryTrends(all, targets: updated);
                      setState(() {
                        _targets = updated;
                        _categoryTrends = trends;
                      });
                    },
                  ),
                  const SizedBox(height: 24),

                  // Months grid
                  GridView.count(
                    physics: const NeverScrollableScrollPhysics(),
                    shrinkWrap: true,
                    crossAxisCount: 2,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    childAspectRatio: 3 / 4,
                    children: _months
                        .map(
                          (month) {
                            final expenses =
                                _expensesByMonth[month] ?? const <Expense>[];
                            final total = _totalsByMonth[month] ?? 0;
                            return MonthTile(
                              month: month,
                              total: total,
                              expenses: expenses,
                              onTap: () => _openMonth(month),
                            );
                          },
                        )
                        .toList(),
                  ),
                ],
              ),
            ),
    );
  }
}

class _MonthCategoryKey {
  const _MonthCategoryKey(this.year, this.month, this.category);

  final int year;
  final int month;
  final Category category;

  @override
  bool operator ==(Object other) {
    return other is _MonthCategoryKey &&
        other.year == year &&
        other.month == month &&
        other.category == category;
  }

  @override
  int get hashCode => Object.hash(year, month, category);
}

class _CategoryTrend {
  const _CategoryTrend({
    required this.current,
    required this.historicalAverageTillToday,
    required this.targetTillToday,
  });

  final double current;
  final double historicalAverageTillToday;
  final double targetTillToday;

  double get vsHistoryPercent {
    if (historicalAverageTillToday <= 0) return 0;
    return (current - historicalAverageTillToday) / historicalAverageTillToday;
  }

  double get vsTargetPercent {
    if (targetTillToday <= 0) return 0;
    return (current - targetTillToday) / targetTillToday;
  }

  static _CategoryTrend empty() => const _CategoryTrend(
        current: 0,
        historicalAverageTillToday: 0,
        targetTillToday: 0,
      );
}

class _CategoryTrendChip extends StatelessWidget {
  const _CategoryTrendChip({
    required this.category,
    required this.trend,
    required this.colorScheme,
  });

  final Category category;
  final _CategoryTrend trend;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    final vsTarget = trend.vsTargetPercent;
    final isUnderTarget = vsTarget <= 0;
    final arrowIcon =
        isUnderTarget ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded;
    final arrowColor =
        isUnderTarget ? Colors.greenAccent : colorScheme.error;
    final percentAbs = (vsTarget * 100).abs();

    final icon = categoryicons[category];
    final name =
        category.name[0].toUpperCase() + category.name.substring(1);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colorScheme.surfaceVariant.withOpacity(0.4),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: colorScheme.primary),
          const SizedBox(width: 6),
          Text(
            name,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(width: 8),
          Icon(
            arrowIcon,
            size: 16,
            color: arrowColor,
          ),
          const SizedBox(width: 2),
          Text(
            '${percentAbs.toStringAsFixed(0)}%',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: arrowColor,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }
}

class _TargetsEditor extends StatefulWidget {
  const _TargetsEditor({
    required this.initialTargets,
    required this.onSave,
  });

  final Map<Category, double> initialTargets;
  final Future<void> Function(Map<Category, double>) onSave;

  @override
  State<_TargetsEditor> createState() => _TargetsEditorState();
}

class _TargetsEditorState extends State<_TargetsEditor> {
  bool _expanded = false;
  final Map<Category, TextEditingController> _controllers = {};

  @override
  void initState() {
    super.initState();
    for (final category in Category.values) {
      final initial =
          widget.initialTargets[category]?.toStringAsFixed(0) ?? '1000';
      _controllers[category] = TextEditingController(text: initial);
    }
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _handleSave() async {
    final Map<Category, double> updated = {};
    for (final entry in _controllers.entries) {
      final parsed = double.tryParse(entry.value.text.trim());
      updated[entry.key] = parsed == null || parsed <= 0 ? 1000 : parsed;
    }
    await widget.onSave(updated);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Monthly targets',
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            TextButton.icon(
              onPressed: () {
                setState(() {
                  _expanded = !_expanded;
                });
              },
              icon: Icon(
                _expanded
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
              ),
              label: const Text('Set targets'),
            ),
          ],
        ),
        if (_expanded) ...[
          const SizedBox(height: 8),
          Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              color: colorScheme.surfaceVariant.withOpacity(0.4),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: Category.values.map((category) {
                    final name = category.name[0].toUpperCase() +
                        category.name.substring(1);
                    return SizedBox(
                      width: 140,
                      child: TextField(
                        controller: _controllers[category],
                        keyboardType:
                            const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: '$name budget',
                          prefixText: 'Rs ',
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _handleSave,
                    child: const Text('Save targets'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}


