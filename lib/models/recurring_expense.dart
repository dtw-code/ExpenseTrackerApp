import 'package:flutter/material.dart';

import 'package:expense_tracker/models/expense.dart' show formatter, uuid;

/// Hour of the day the "due tomorrow" reminder fires.
const int kRecurringReminderHour = 9;

/// How often a recurring expense repeats.
enum RecurrenceCycle { monthly, weekly }

extension RecurrenceCycleX on RecurrenceCycle {
  bool get isMonthly => this == RecurrenceCycle.monthly;

  String get label => isMonthly ? 'Monthly' : 'Weekly';

  String get everyLabel => isMonthly ? 'Every month' : 'Every week';

  IconData get icon =>
      isMonthly ? Icons.calendar_month_rounded : Icons.date_range_rounded;
}

/// A bill the user pays on a fixed cycle: rent, water, a subscription.
///
/// [dueDate] always holds the **next** date the bill is due. [isPending] says
/// whether that particular due date has been paid yet; once a paid due date
/// falls into the past, the date rolls to the following cycle and the entry
/// becomes pending again.
class RecurringExpense {
  RecurringExpense({
    required this.id,
    required this.name,
    required this.amount,
    required this.dueDate,
    required this.isPending,
    required this.isMonthly,
    required this.createdAt,
    this.lastPaidDate,
  });

  final String id;
  final String name;
  final double amount;
  final DateTime dueDate;
  final bool isPending;
  final bool isMonthly;
  final DateTime createdAt;
  final DateTime? lastPaidDate;

  RecurrenceCycle get cycle =>
      isMonthly ? RecurrenceCycle.monthly : RecurrenceCycle.weekly;

  /// Pending and the due date has already passed.
  bool get isOverdue => isPending && daysUntilDue < 0;

  bool get isDueToday => isPending && daysUntilDue == 0;

  /// Whole days until the due date; negative when overdue.
  int get daysUntilDue => dayOf(dueDate).difference(_today).inDays;

  String get formattedDueDate => formatter.format(dueDate);
  String? get formattedLastPaid {
    final paid = lastPaidDate;
    return paid == null ? null : formatter.format(paid);
  }

  /// Human description of the repeat rule, e.g. "Every month on the 5th".
  String get scheduleLabel {
    if (isMonthly) {
      return 'Every month on the ${_ordinal(dueDate.day)}';
    }
    return 'Every week on ${_weekdayName(dueDate.weekday)}';
  }

  /// When the "due tomorrow" notification should fire.
  DateTime get reminderTime {
    final dayBefore = dayOf(dueDate).subtract(const Duration(days: 1));
    return DateTime(
      dayBefore.year,
      dayBefore.month,
      dayBefore.day,
      kRecurringReminderHour,
    );
  }

  /// The due date one cycle after [dueDate].
  ///
  /// Monthly keeps the day of the month where possible and clamps to the last
  /// day for shorter months (the 31st becomes the 30th, or the 28th/29th).
  DateTime get nextDueDate => advanceFrom(dueDate);

  DateTime advanceFrom(DateTime from) {
    if (!isMonthly) {
      return dayOf(from).add(const Duration(days: 7));
    }

    final targetDay = from.day;
    final year = from.month == 12 ? from.year + 1 : from.year;
    final month = from.month == 12 ? 1 : from.month + 1;
    final lastDay = DateUtils.getDaysInMonth(year, month);
    return DateTime(year, month, targetDay > lastDay ? lastDay : targetDay);
  }

  /// Rolls [dueDate] forward until it is today or later.
  ///
  /// Used when a paid cycle has elapsed, so the entry reappears as pending for
  /// the new cycle.
  RecurringExpense rolledForward() {
    if (isPending || !dayOf(dueDate).isBefore(_today)) return this;

    var next = nextDueDate;
    while (next.isBefore(_today)) {
      next = advanceFrom(next);
    }

    return copyWith(dueDate: next, isPending: true);
  }

  RecurringExpense copyWith({
    String? id,
    String? name,
    double? amount,
    DateTime? dueDate,
    bool? isPending,
    bool? isMonthly,
    DateTime? createdAt,
    DateTime? lastPaidDate,
    bool clearLastPaidDate = false,
  }) {
    return RecurringExpense(
      id: id ?? this.id,
      name: name ?? this.name,
      amount: amount ?? this.amount,
      dueDate: dueDate ?? this.dueDate,
      isPending: isPending ?? this.isPending,
      isMonthly: isMonthly ?? this.isMonthly,
      createdAt: createdAt ?? this.createdAt,
      lastPaidDate: clearLastPaidDate
          ? null
          : (lastPaidDate ?? this.lastPaidDate),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'amount': amount,
      'due_date': dueDate.toIso8601String(),
      'is_pending': isPending ? 1 : 0,
      'is_monthly': isMonthly ? 1 : 0,
      'created_at': createdAt.toIso8601String(),
      'last_paid_date': lastPaidDate?.toIso8601String(),
    };
  }

  static RecurringExpense fromMap(Map<String, dynamic> map) {
    final rawPaid = map['last_paid_date'] as String?;
    return RecurringExpense(
      id: map['id'] as String,
      name: map['name'] as String,
      amount: (map['amount'] as num).toDouble(),
      dueDate: DateTime.parse(map['due_date'] as String),
      isPending: (map['is_pending'] as num?)?.toInt() != 0,
      isMonthly: (map['is_monthly'] as num?)?.toInt() != 0,
      createdAt: DateTime.parse(map['created_at'] as String),
      lastPaidDate: (rawPaid == null || rawPaid.isEmpty)
          ? null
          : DateTime.parse(rawPaid),
    );
  }

  /// Builds a pending entry with a fresh id.
  static RecurringExpense create({
    required String name,
    required double amount,
    required DateTime dueDate,
    required bool isMonthly,
  }) {
    return RecurringExpense(
      id: uuid.v4(),
      name: name.trim(),
      amount: amount,
      dueDate: dayOf(dueDate),
      isPending: true,
      isMonthly: isMonthly,
      createdAt: DateTime.now(),
    );
  }

  /// Notification id derived from [id], kept clear of other reminder ids.
  int get notificationId => 20000 + (id.hashCode.abs() % 20000);

  static DateTime dayOf(DateTime value) {
    return DateTime(value.year, value.month, value.day);
  }

  static DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  static String _ordinal(int day) {
    if (day >= 11 && day <= 13) return '${day}th';
    switch (day % 10) {
      case 1:
        return '${day}st';
      case 2:
        return '${day}nd';
      case 3:
        return '${day}rd';
      default:
        return '${day}th';
    }
  }

  static String _weekdayName(int weekday) {
    const names = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    return names[(weekday - 1).clamp(0, 6)];
  }
}

/// Totals shown above the recurring expense list.
class RecurringSummary {
  const RecurringSummary({
    required this.pendingCount,
    required this.overdueCount,
    required this.monthlyTotal,
    required this.weeklyTotal,
    required this.dueSoonCount,
  });

  final int pendingCount;
  final int overdueCount;
  final double monthlyTotal;
  final double weeklyTotal;

  /// Pending entries due within the next seven days.
  final int dueSoonCount;

  /// Rough monthly commitment: weekly bills counted as 52/12 occurrences.
  double get estimatedMonthlyOutgo => monthlyTotal + weeklyTotal * 52 / 12;

  factory RecurringSummary.fromEntries(List<RecurringExpense> entries) {
    var pending = 0;
    var overdue = 0;
    var dueSoon = 0;
    var monthly = 0.0;
    var weekly = 0.0;

    for (final entry in entries) {
      if (entry.isMonthly) {
        monthly += entry.amount;
      } else {
        weekly += entry.amount;
      }

      if (!entry.isPending) continue;
      pending++;
      if (entry.isOverdue) {
        overdue++;
      } else if (entry.daysUntilDue <= 7) {
        dueSoon++;
      }
    }

    return RecurringSummary(
      pendingCount: pending,
      overdueCount: overdue,
      monthlyTotal: monthly,
      weeklyTotal: weekly,
      dueSoonCount: dueSoon,
    );
  }

  static const RecurringSummary empty = RecurringSummary(
    pendingCount: 0,
    overdueCount: 0,
    monthlyTotal: 0,
    weeklyTotal: 0,
    dueSoonCount: 0,
  );
}
