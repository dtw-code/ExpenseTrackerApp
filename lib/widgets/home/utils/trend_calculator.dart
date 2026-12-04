import 'package:flutter/material.dart';

import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/widgets/chart/trend_chart.dart';
import 'package:expense_tracker/widgets/home/models/category_trend.dart';
import 'package:expense_tracker/widgets/home/models/month_category_key.dart';

List<TrendPoint> buildAllTimeTrend(List<Expense> allExpenses) {
  if (allExpenses.isEmpty) return const [];

  final totalsByMonth = <DateTime, double>{};
  for (final expense in allExpenses) {
    final month = DateTime(expense.date.year, expense.date.month);
    totalsByMonth.update(
      month,
      (value) => value + expense.amount,
      ifAbsent: () => expense.amount,
    );
  }

  final months = totalsByMonth.keys.toList()..sort();
  return months
      .map(
        (month) => TrendPoint(date: month, total: totalsByMonth[month] ?? 0.0),
      )
      .toList(growable: false);
}

List<TrendPoint> buildCurrentMonthTrend(List<Expense> allExpenses) {
  if (allExpenses.isEmpty) return const [];

  final now = DateTime.now();
  final start = DateTime(now.year, now.month, 1);
  final end = DateTime(now.year, now.month + 1, 1);

  final filtered = allExpenses
      .where(
        (expense) =>
            expense.date.isAfter(start.subtract(const Duration(days: 1))) &&
            expense.date.isBefore(end),
      )
      .toList();
  if (filtered.isEmpty) return const [];

  filtered.sort((a, b) => a.date.compareTo(b.date));
  final totalsByDay = <DateTime, double>{};
  for (final expense in filtered) {
    final day = DateTime(
      expense.date.year,
      expense.date.month,
      expense.date.day,
    );
    totalsByDay.update(
      day,
      (value) => value + expense.amount,
      ifAbsent: () => expense.amount,
    );
  }

  final sortedDays = totalsByDay.keys.toList()..sort();
  var running = 0.0;
  return sortedDays
      .map((day) {
        running += totalsByDay[day] ?? 0;
        return TrendPoint(date: day, total: running);
      })
      .toList(growable: false);
}

Map<Category, CategoryTrend> buildCategoryTrends(
  List<Expense> allExpenses, {
  required Map<Category, double> targets,
  DateTime? now,
}) {
  final effectiveNow = now ?? DateTime.now();
  final todayDay = effectiveNow.day;

  // Group values by (year, month, category) to compare month-to-month fairly.
  final monthCategoryTotalsTillDay = <MonthCategoryKey, double>{};
  final currentMonthTotalsTillDay = <Category, double>{};

  for (final expense in allExpenses) {
    if (expense.date.day > todayDay) continue;

    final key = MonthCategoryKey(
      expense.date.year,
      expense.date.month,
      expense.category,
    );
    monthCategoryTotalsTillDay.update(
      key,
      (value) => value + expense.amount,
      ifAbsent: () => expense.amount,
    );

    if (expense.date.year == effectiveNow.year &&
        expense.date.month == effectiveNow.month) {
      currentMonthTotalsTillDay.update(
        expense.category,
        (value) => value + expense.amount,
        ifAbsent: () => expense.amount,
      );
    }
  }

  final perMonthSums = <Category, List<double>>{};
  monthCategoryTotalsTillDay.forEach((key, value) {
    perMonthSums.putIfAbsent(key.category, () => []).add(value);
  });

  final result = <Category, CategoryTrend>{};
  for (final category in Category.values) {
    final sums = perMonthSums[category] ?? const <double>[];
    final historicalAverage = sums.isEmpty
        ? 0.0
        : sums.reduce((a, b) => a + b) / sums.length;
    final current = currentMonthTotalsTillDay[category] ?? 0.0;

    final targetPerMonth = targets[category] ?? 1000.0;
    final daysInMonth = DateUtils.getDaysInMonth(
      effectiveNow.year,
      effectiveNow.month,
    );
    final expectedTillToday = (targetPerMonth / daysInMonth) * todayDay;

    result[category] = CategoryTrend(
      current: current,
      historicalAverageTillToday: historicalAverage,
      targetTillToday: expectedTillToday,
    );
  }

  return result;
}
