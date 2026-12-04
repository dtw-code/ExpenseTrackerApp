import 'package:flutter/material.dart';

import 'package:expense_tracker/models/recurring_expense.dart';

/// One recurring entry, outgoing or incoming.
///
/// Tapping the card reveals the action row: "Mark Paid" / "Mark Received" on
/// the left, edit and delete icons on the right.
class RecurringCard extends StatelessWidget {
  const RecurringCard({
    super.key,
    required this.entry,
    required this.expanded,
    required this.onTap,
    required this.onTogglePaid,
    required this.onEdit,
    required this.onDelete,
  });

  final RecurringExpense entry;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback onTogglePaid;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    // Income reads green; bills keep the monthly/weekly accent.
    final accent = entry.isExpense
        ? (entry.isMonthly ? colorScheme.primary : colorScheme.tertiary)
        : Colors.green.shade400;
    final overdue = entry.isOverdue;
    final statusColor = overdue
        ? colorScheme.error
        : (entry.isPending
              ? colorScheme.onSurfaceVariant
              : colorScheme.primary);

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
                    child: Icon(
                      entry.isExpense
                          ? entry.cycle.icon
                          : entry.directionIcon,
                      size: 18,
                      color: accent,
                    ),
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
                                entry.name,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _CycleChip(
                              label: entry.isExpense
                                  ? entry.cycle.label
                                  : '${entry.cycle.label} income',
                              accent: accent,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Icon(
                              entry.isPending
                                  ? Icons.event_rounded
                                  : Icons.task_alt_rounded,
                              size: 14,
                              color: statusColor,
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                _statusLabel(),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: statusColor,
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
                        '${entry.isExpense ? '' : '+'}'
                        'Rs ${entry.amount.toStringAsFixed(2)}',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: accent,
                        ),
                      ),
                      Text(
                        entry.cycle.everyLabel,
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
                    _MetaText(entry.scheduleLabel),
                    _MetaText('Next due ${entry.formattedDueDate}'),
                    if (entry.formattedLastPaid != null)
                      _MetaText('Last paid ${entry.formattedLastPaid}'),
                    if (entry.isPending)
                      const _MetaText('Reminder 9 AM the day before'),
                    if (!entry.isExpense)
                      const _MetaText('Not counted in dashboard budget'),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    if (entry.isPending)
                      FilledButton.icon(
                        onPressed: onTogglePaid,
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.check_rounded, size: 18),
                        label: Text(entry.settleLabel),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: onTogglePaid,
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.undo_rounded, size: 18),
                        label: Text(entry.unsettleLabel),
                      ),
                    const Spacer(),
                    IconButton(
                      onPressed: onEdit,
                      tooltip: 'Edit bill',
                      icon: const Icon(Icons.edit_outlined),
                    ),
                    IconButton(
                      onPressed: onDelete,
                      tooltip: 'Delete bill',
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

  String _statusLabel() {
    if (!entry.isPending) {
      return '${entry.settledLabel} \u00b7 next on ${entry.formattedDueDate}';
    }

    final verb = entry.dueVerb;
    final days = entry.daysUntilDue;
    if (days == 0) return '$verb today (${entry.formattedDueDate})';
    if (days == 1) return '$verb tomorrow (${entry.formattedDueDate})';
    if (days > 1) return '$verb in $days days (${entry.formattedDueDate})';

    final late = -days;
    if (!entry.isExpense) {
      return 'Expected $late ${late == 1 ? 'day' : 'days'} ago '
          '(${entry.formattedDueDate})';
    }
    return 'Overdue by $late ${late == 1 ? 'day' : 'days'} '
        '(${entry.formattedDueDate})';
  }
}

class _CycleChip extends StatelessWidget {
  const _CycleChip({required this.label, required this.accent});

  final String label;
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
        label.toUpperCase(),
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
