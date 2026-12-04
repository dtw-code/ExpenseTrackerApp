import 'package:flutter/material.dart';

import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/widgets/chart/trend_chart.dart';
import 'package:expense_tracker/widgets/common/auto_import_sheet.dart';
import 'package:expense_tracker/widgets/expenses.dart';
import 'package:expense_tracker/widgets/home/models/category_trend.dart';
import 'package:expense_tracker/widgets/home/month_tile.dart';
import 'package:expense_tracker/widgets/home/utils/trend_calculator.dart';
import 'package:expense_tracker/widgets/home/widgets/category_trend_chip.dart';
import 'package:expense_tracker/widgets/home/widgets/targets_editor.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.repository});

  final ExpenseRepository repository;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _isLoading = true;
  bool _showAllTimeTrend = true;

  List<DateTime> _months = [];
  List<TrendPoint> _trendPoints = [];

  final Map<DateTime, double> _totalsByMonth = {};
  final Map<DateTime, List<Expense>> _expensesByMonth = {};

  Map<Category, double> _targets = {};
  Map<Category, CategoryTrend> _categoryTrends = {};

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

    final totalsByMonth = <DateTime, double>{};
    final expensesByMonth = <DateTime, List<Expense>>{};
    for (final month in months) {
      final expenses = await widget.repository.loadMonthExpenses(month);
      expensesByMonth[month] = expenses;
      totalsByMonth[month] = expenses.fold<double>(
        0,
        (sum, expense) => sum + expense.amount,
      );
    }

    final allExpenses = await widget.repository.loadAllExpenses();
    final targets = await widget.repository.loadCategoryTargets();

    final trendPoints = _showAllTimeTrend
        ? buildAllTimeTrend(allExpenses)
        : buildCurrentMonthTrend(allExpenses);
    final categoryTrends = buildCategoryTrends(allExpenses, targets: targets);

    if (!mounted) return;

    setState(() {
      _months = months;
      _trendPoints = trendPoints;
      _targets = targets;
      _categoryTrends = categoryTrends;

      _totalsByMonth
        ..clear()
        ..addAll(totalsByMonth);

      _expensesByMonth
        ..clear()
        ..addAll(expensesByMonth);

      _isLoading = false;
    });
  }

  Future<void> _updateTrendVisibility(bool showAllTime) async {
    setState(() {
      _showAllTimeTrend = showAllTime;
      _isLoading = true;
    });

    final allExpenses = await widget.repository.loadAllExpenses();
    final trendPoints = showAllTime
        ? buildAllTimeTrend(allExpenses)
        : buildCurrentMonthTrend(allExpenses);

    if (!mounted) return;
    setState(() {
      _trendPoints = trendPoints;
      _isLoading = false;
    });
  }

  Future<void> _saveTargets(Map<Category, double> updatedTargets) async {
    await widget.repository.saveCategoryTargets(updatedTargets);
    if (!mounted) return;

    final allExpenses = await widget.repository.loadAllExpenses();
    final trends = buildCategoryTrends(allExpenses, targets: updatedTargets);

    if (!mounted) return;
    setState(() {
      _targets = updatedTargets;
      _categoryTrends = trends;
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

  double? _buildExpectedThisMonthProjection() {
    if (_showAllTimeTrend || _trendPoints.isEmpty) {
      return null;
    }

    final now = DateTime.now();
    final currentDay = now.day;
    if (currentDay <= 0) return null;

    final lastTotal = _trendPoints.last.total;
    final daysInMonth = DateUtils.getDaysInMonth(now.year, now.month);
    return (lastTotal / currentDay) * daysInMonth;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final colorScheme = Theme.of(context).colorScheme;
    final expectedThisMonth = _buildExpectedThisMonthProjection();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Expense Overview'),
        centerTitle: true,
        actions: [
          IconButton(
            onPressed: () => showAutoImportSheet(context),
            icon: const Icon(Icons.sync_alt_rounded),
            tooltip: 'Auto-import status',
          ),
        ],
      ),
      body: _months.isEmpty
          ? const Center(child: Text('No expenses yet. Start adding some!'))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Feature: Spending trend graph with all-time/month toggle.
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Spending trend',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      SegmentedButton<bool>(
                        style: const ButtonStyle(
                          visualDensity: VisualDensity.compact,
                        ),
                        segments: const [
                          ButtonSegment(value: true, label: Text('All time')),
                          ButtonSegment(
                            value: false,
                            label: Text('This month'),
                          ),
                        ],
                        selected: {_showAllTimeTrend},
                        onSelectionChanged: (set) {
                          _updateTrendVisibility(set.first);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TrendChart(points: _trendPoints, label: null),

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
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),

                  // Feature: Per-category status compared to monthly target pace.
                  Text(
                    'Category insights (this month)',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: Category.values.map((category) {
                      final trend =
                          _categoryTrends[category] ?? CategoryTrend.empty();
                      return CategoryTrendChip(
                        category: category,
                        trend: trend,
                        colorScheme: colorScheme,
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 20),

                  // Feature: Editable per-category monthly budget targets.
                  TargetsEditor(initialTargets: _targets, onSave: _saveTargets),
                  const SizedBox(height: 24),

                  // Feature: Month cards to open detailed expense lists.
                  GridView.count(
                    physics: const NeverScrollableScrollPhysics(),
                    shrinkWrap: true,
                    crossAxisCount: 2,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    childAspectRatio: 3 / 4,
                    children: _months.map((month) {
                      final expenses =
                          _expensesByMonth[month] ?? const <Expense>[];
                      final total = _totalsByMonth[month] ?? 0;
                      return MonthTile(
                        month: month,
                        total: total,
                        expenses: expenses,
                        onTap: () => _openMonth(month),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
    );
  }
}
