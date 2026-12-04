import 'package:flutter/material.dart';

import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/expense_group.dart';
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

/// Per-subcategory spend this month against its budget pace and against the
/// same stretch of previous months. Keyed by group id.
Map<String, CategoryTrend> buildGroupTrends(
  List<Expense> allExpenses, {
  required TagCatalog catalog,
  DateTime? now,
}) {
  final effectiveNow = now ?? DateTime.now();
  final todayDay = effectiveNow.day;

  final monthGroupTotalsTillDay = <MonthCategoryKey, double>{};
  final currentMonthTotalsTillDay = <String, double>{};

  for (final expense in allExpenses) {
    if (expense.date.day > todayDay) continue;

    final groupId = catalog.groupOfTag(expense.tagId)?.groupId;
    if (groupId == null) continue;

    final key = MonthCategoryKey(
      expense.date.year,
      expense.date.month,
      groupId,
    );
    monthGroupTotalsTillDay.update(
      key,
      (value) => value + expense.amount,
      ifAbsent: () => expense.amount,
    );

    if (expense.date.year == effectiveNow.year &&
        expense.date.month == effectiveNow.month) {
      currentMonthTotalsTillDay.update(
        groupId,
        (value) => value + expense.amount,
        ifAbsent: () => expense.amount,
      );
    }
  }

  final perMonthSums = <String, List<double>>{};
  monthGroupTotalsTillDay.forEach((key, value) {
    perMonthSums.putIfAbsent(key.groupId, () => []).add(value);
  });

  final daysInMonth = DateUtils.getDaysInMonth(
    effectiveNow.year,
    effectiveNow.month,
  );

  final result = <String, CategoryTrend>{};
  for (final group in catalog.groups) {
    final sums = perMonthSums[group.groupId] ?? const <double>[];
    final historicalAverage = sums.isEmpty
        ? 0.0
        : sums.reduce((a, b) => a + b) / sums.length;

    result[group.groupId] = CategoryTrend(
      current: currentMonthTotalsTillDay[group.groupId] ?? 0.0,
      historicalAverageTillToday: historicalAverage,
      targetTillToday: (group.budget / daysInMonth) * todayDay,
    );
  }

  return result;
}

/// Spend per tag for the current month, keyed by tag id.
Map<String, double> buildTagTotalsThisMonth(
  List<Expense> allExpenses, {
  DateTime? now,
}) {
  final effectiveNow = now ?? DateTime.now();
  final totals = <String, double>{};

  for (final expense in allExpenses) {
    if (expense.date.year != effectiveNow.year ||
        expense.date.month != effectiveNow.month) {
      continue;
    }
    totals.update(
      expense.tagId,
      (value) => value + expense.amount,
      ifAbsent: () => expense.amount,
    );
  }

  return totals;
}
