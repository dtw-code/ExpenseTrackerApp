import 'package:flutter/material.dart';

import 'package:expense_tracker/models/recurring_expense.dart';

/// Totals banner shown above the recurring list.
///
/// Outgoing and incoming are reported separately. Recurring income is shown
/// for reference only — the dashboard budget stays the figure the user set.
class RecurringSummaryBanner extends StatelessWidget {
  const RecurringSummaryBanner({super.key, required this.summary});

  final RecurringSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            colorScheme.primaryContainer.withOpacity(0.5),
            colorScheme.primaryContainer.withOpacity(0.2),
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.event_repeat_rounded,
                size: 20,
                color: colorScheme.onPrimaryContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${summary.pendingCount} '
                  '${summary.pendingCount == 1 ? 'bill' : 'bills'} pending'
                  '${summary.pendingIncomeCount > 0 ? ' · ${summary.pendingIncomeCount} incoming' : ''}',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colorScheme.onPrimaryContainer,
                  ),
                ),
              ),
              if (summary.overdueCount > 0)
                _Badge(
                  label: '${summary.overdueCount} overdue',
                  color: colorScheme.error,
                )
              else if (summary.dueSoonCount > 0)
                _Badge(
                  label: '${summary.dueSoonCount} due soon',
                  color: colorScheme.onPrimaryContainer,
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _SummaryCell(
                label: 'Monthly bills',
                amount: summary.monthlyTotal,
                icon: Icons.calendar_month_rounded,
                color: colorScheme.onPrimaryContainer,
              ),
              Container(
                width: 1,
                height: 34,
                color: colorScheme.onPrimaryContainer.withOpacity(0.2),
              ),
              _SummaryCell(
                label: 'Weekly bills',
                amount: summary.weeklyTotal,
                icon: Icons.date_range_rounded,
                color: colorScheme.onPrimaryContainer,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Approx. Rs ${summary.estimatedMonthlyOutgo.toStringAsFixed(2)} '
            'committed per month',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: colorScheme.onPrimaryContainer.withOpacity(0.85),
            ),
          ),
          if (summary.hasIncome) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 8,
              ),
              decoration: BoxDecoration(
                color: colorScheme.onPrimaryContainer.withOpacity(0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.arrow_downward_rounded,
                        size: 13,
                        color: Colors.green.shade300,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Recurring income approx. Rs '
                        '${summary.estimatedMonthlyIncome.toStringAsFixed(2)} '
                        '· net Rs '
                        '${summary.estimatedMonthlyNet.toStringAsFixed(2)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Reference only — your budget stays as you set it.',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onPrimaryContainer.withOpacity(0.7),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.18),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _SummaryCell extends StatelessWidget {
  const _SummaryCell({
    required this.label,
    required this.amount,
    required this.icon,
    required this.color,
  });

  final String label;
  final double amount;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Expanded(
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 14, color: color.withOpacity(0.8)),
              const SizedBox(width: 4),
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: color.withOpacity(0.8),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            'Rs ${amount.toStringAsFixed(2)}',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
