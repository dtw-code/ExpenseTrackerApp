import 'package:flutter/material.dart';

import 'package:expense_tracker/services/calculators/budget_calculators.dart';

/// The per-day allowance, in one line under the month's total.
///
/// This is `calcSafeToSpend` surfaced on its own, before any agent exists to
/// quote it: the figure is useful by itself, and showing it here keeps the
/// calculator honest — a wrong number is visible every day rather than
/// hiding behind a chat reply.
class SafeToSpendLine extends StatelessWidget {
  const SafeToSpendLine({super.key, required this.safeToSpend});

  final SafeToSpend safeToSpend;

  /// Nothing useful to say when no budget is set, or the month is over.
  static bool worthShowing(SafeToSpend safeToSpend) {
    if (safeToSpend.budget <= 0) return false;
    return safeToSpend.daysRemaining > 0;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final days = safeToSpend.daysRemaining;
    final dayWord = days == 1 ? 'day' : 'days';

    final overCommitted = safeToSpend.isOverCommitted;
    final text = overCommitted
        ? 'Rs ${safeToSpend.shortfall.toStringAsFixed(0)} past the plan, '
              'with $days $dayWord to go'
        : 'Rs ${safeToSpend.perDay.toStringAsFixed(0)} a day for the '
              'remaining $days $dayWord';

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          overCommitted
              ? Icons.warning_amber_rounded
              : Icons.today_rounded,
          size: 16,
          color: overCommitted
              ? colors.error
              : colors.onPrimaryContainer.withValues(alpha: 0.8),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: overCommitted
                  ? colors.error
                  : colors.onPrimaryContainer.withValues(alpha: 0.8),
            ),
          ),
        ),
      ],
    );
  }
}
