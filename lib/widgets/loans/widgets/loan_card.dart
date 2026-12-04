import 'package:flutter/material.dart';

import 'package:expense_tracker/models/loan.dart';

/// One borrow/lend transaction.
///
/// Tapping the card reveals the action row: "Mark Complete" on the left and the
/// delete icon on the right of the row below the details.
class LoanCard extends StatelessWidget {
  const LoanCard({
    super.key,
    required this.loan,
    required this.expanded,
    required this.onTap,
    required this.onMarkComplete,
    required this.onDelete,
    this.creditScore,
  });

  final Loan loan;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback onMarkComplete;
  final VoidCallback onDelete;
  final int? creditScore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final isLend = loan.type == LoanType.lend;
    final accent = isLend ? colorScheme.primary : colorScheme.tertiary;
    final overdue = loan.isOverdue;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: accent.withOpacity(0.18),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(loan.type.icon, size: 18, color: accent),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                loan.personName,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _TypeChip(type: loan.type, accent: accent),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Icon(
                              Icons.event_rounded,
                              size: 14,
                              color: overdue
                                  ? colorScheme.error
                                  : colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                _dueLabel(),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: overdue
                                      ? colorScheme.error
                                      : colorScheme.onSurfaceVariant,
                                  fontWeight: overdue
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        'Rs ${loan.amount.toStringAsFixed(2)}',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: accent,
                        ),
                      ),
                      Text(
                        loan.type.direction,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (expanded) ...[
                const SizedBox(height: 10),
                Divider(
                  height: 1,
                  color: colorScheme.onSurfaceVariant.withOpacity(0.2),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    _MetaText('Created ${loan.formattedCreatedAt}'),
                    if (loan.formattedReturnDate != null)
                      _MetaText('Returned ${loan.formattedReturnDate}'),
                    if (creditScore != null)
                      _MetaText('Credit score $creditScore/100'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    if (loan.isPending)
                      FilledButton.icon(
                        onPressed: onMarkComplete,
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.check_rounded, size: 18),
                        label: const Text('Mark Complete'),
                      )
                    else
                      Row(
                        children: [
                          Icon(
                            Icons.verified_rounded,
                            size: 18,
                            color: colorScheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            loan.wasReturnedOnTime
                                ? 'Settled on time'
                                : 'Settled ${loan.daysLate} '
                                      '${loan.daysLate == 1 ? 'day' : 'days'} late',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    const Spacer(),
                    IconButton(
                      onPressed: onDelete,
                      tooltip: 'Delete transaction',
                      icon: const Icon(Icons.delete_outline_rounded),
                      color: colorScheme.error,
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _dueLabel() {
    if (loan.isCompleted) {
      return 'Due ${loan.formattedDueDate}';
    }

    final days = loan.daysUntilDue;
    if (days == 0) return 'Due today (${loan.formattedDueDate})';
    if (days == 1) return 'Due tomorrow (${loan.formattedDueDate})';
    if (days > 1) return 'Due in $days days (${loan.formattedDueDate})';

    final late = -days;
    return 'Overdue by $late ${late == 1 ? 'day' : 'days'} '
        '(${loan.formattedDueDate})';
  }
}

class _TypeChip extends StatelessWidget {
  const _TypeChip({required this.type, required this.accent});

  final LoanType type;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: accent.withOpacity(0.15),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: accent.withOpacity(0.5)),
      ),
      child: Text(
        type.label.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: accent,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

class _MetaText extends StatelessWidget {
  const _MetaText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.labelSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}
