import 'package:flutter/material.dart';

import 'package:expense_tracker/models/loan.dart';

/// Totals banner shown above the transaction list.
class LoanSummaryBanner extends StatelessWidget {
  const LoanSummaryBanner({super.key, required this.summary});

  final LoanSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final net = summary.net;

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
                Icons.handshake_rounded,
                size: 20,
                color: colorScheme.onPrimaryContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${summary.pendingCount} pending '
                  '${summary.pendingCount == 1 ? 'transaction' : 'transactions'}',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colorScheme.onPrimaryContainer,
                  ),
                ),
              ),
              if (summary.overdueCount > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.error.withOpacity(0.18),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${summary.overdueCount} overdue',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.error,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _SummaryCell(
                label: 'Owed to you',
                amount: summary.totalLent,
                icon: LoanType.lend.icon,
                color: colorScheme.onPrimaryContainer,
              ),
              Container(
                width: 1,
                height: 34,
                color: colorScheme.onPrimaryContainer.withOpacity(0.2),
              ),
              _SummaryCell(
                label: 'You owe',
                amount: summary.totalBorrowed,
                icon: LoanType.borrow.icon,
                color: colorScheme.onPrimaryContainer,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            net == 0
                ? 'Net settled: Rs 0'
                : net > 0
                ? 'Net in your favour: Rs ${net.toStringAsFixed(2)}'
                : 'Net against you: Rs ${net.abs().toStringAsFixed(2)}',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: colorScheme.onPrimaryContainer.withOpacity(0.85),
            ),
          ),
        ],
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
