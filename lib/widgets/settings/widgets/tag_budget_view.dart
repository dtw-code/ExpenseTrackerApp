import 'package:flutter/material.dart';

import 'package:expense_tracker/models/expense_group.dart';

/// Budget view: the overall monthly budget, a budget per subcategory, and a
/// percentage split of each subcategory across its tags.
///
/// Percentages are edited with a slider and a live rupee read-out, with a
/// per-group meter showing how much of the 100% is claimed. Leaving some
/// unallocated is allowed (it reads as a buffer); going over 100% is blocked
/// at save time.
class TagBudgetView extends StatelessWidget {
  const TagBudgetView({
    super.key,
    required this.catalog,
    required this.monthlyBudgetController,
    required this.groupBudgetControllers,
    required this.draftShares,
    required this.onShareChanged,
    required this.onSplitEvenly,
    required this.onBudgetsChanged,
  });

  final TagCatalog catalog;
  final TextEditingController monthlyBudgetController;
  final Map<String, TextEditingController> groupBudgetControllers;

  /// Live percentage per tag id while the user is dragging sliders.
  final Map<String, double> draftShares;

  final void Function(String tagId, double share) onShareChanged;
  final void Function(ExpenseGroup group) onSplitEvenly;
  final VoidCallback onBudgetsChanged;

  double _groupBudget(ExpenseGroup group) {
    final text = groupBudgetControllers[group.groupId]?.text ?? '';
    return double.tryParse(text.trim()) ?? group.budget;
  }

  double _allocated(ExpenseGroup group) {
    return catalog
        .tagsIn(group.groupId)
        .fold<double>(0, (sum, tag) => sum + (draftShares[tag.tagId] ?? 0));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final overall = double.tryParse(monthlyBudgetController.text.trim()) ?? 0;
    final assigned = catalog.groups.fold<double>(
      0,
      (sum, group) => sum + _groupBudget(group),
    );

    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: colorScheme.outline.withOpacity(0.5)),
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        // Feature: Overall monthly budget and how much of it is handed out.
        Text(
          'Overall monthly budget',
          style: theme.textTheme.titleSmall?.copyWith(
            color: colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: monthlyBudgetController,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => onBudgetsChanged(),
          decoration: InputDecoration(
            prefixText: 'Rs ',
            labelText: 'Total you plan to spend each month',
            border: inputBorder,
            enabledBorder: inputBorder,
            focusedBorder: inputBorder.copyWith(
              borderSide: BorderSide(color: colorScheme.primary, width: 2),
            ),
          ),
        ),
        const SizedBox(height: 10),
        _OverallMeter(overall: overall, assigned: assigned),
        const SizedBox(height: 20),

        // Feature: Per-subcategory budget and its percentage split.
        ...catalog.groups.map((group) {
          final tags = catalog.tagsIn(group.groupId);
          final budget = _groupBudget(group);
          final allocated = _allocated(group);

          return Container(
            margin: const EdgeInsets.only(bottom: 16),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            decoration: BoxDecoration(
              color: colorScheme.surfaceVariant.withOpacity(0.25),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: colorScheme.outline.withOpacity(0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(group.icon, size: 18, color: colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        group.name,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 128,
                      child: TextField(
                        controller: groupBudgetControllers[group.groupId],
                        keyboardType:
                            const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                        textAlign: TextAlign.end,
                        onChanged: (_) => onBudgetsChanged(),
                        decoration: InputDecoration(
                          isDense: true,
                          prefixText: 'Rs ',
                          border: inputBorder,
                          enabledBorder: inputBorder,
                          focusedBorder: inputBorder.copyWith(
                            borderSide: BorderSide(
                              color: colorScheme.primary,
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _AllocationMeter(
                  allocated: allocated,
                  budget: budget,
                  onSplitEvenly: () => onSplitEvenly(group),
                ),
                const SizedBox(height: 4),
                ...tags.map((tag) {
                  final share = draftShares[tag.tagId] ?? 0;
                  final rupees = budget * share / 100;

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              tag.icon,
                              size: 15,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                tag.name,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                            Text(
                              '${share.toStringAsFixed(share % 1 == 0 ? 0 : 1)}%',
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: colorScheme.primary,
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 86,
                              child: Text(
                                'Rs ${rupees.toStringAsFixed(0)}',
                                textAlign: TextAlign.end,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 7,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 14,
                            ),
                          ),
                          child: Slider(
                            value: share.clamp(0, 100),
                            max: 100,
                            divisions: 100,
                            label: '${share.round()}%',
                            onChanged: (value) =>
                                onShareChanged(tag.tagId, value),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          );
        }),
      ],
    );
  }
}

class _OverallMeter extends StatelessWidget {
  const _OverallMeter({required this.overall, required this.assigned});

  final double overall;
  final double assigned;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (overall <= 0) {
      return Text(
        'Set an overall budget to see how much of it each subcategory takes.',
        style: theme.textTheme.bodySmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
        ),
      );
    }

    final ratio = (assigned / overall).clamp(0.0, 1.5);
    final over = assigned > overall;
    final difference = (overall - assigned).abs();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: ratio > 1 ? 1 : ratio,
            minHeight: 8,
            backgroundColor: colorScheme.surfaceVariant,
            color: over ? colorScheme.error : colorScheme.primary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          over
              ? 'Subcategory budgets exceed your overall budget by '
                    'Rs ${difference.toStringAsFixed(0)}.'
              : 'Rs ${assigned.toStringAsFixed(0)} of '
                    'Rs ${overall.toStringAsFixed(0)} assigned '
                    '\u00b7 Rs ${difference.toStringAsFixed(0)} left to assign',
          style: theme.textTheme.bodySmall?.copyWith(
            color: over ? colorScheme.error : colorScheme.onSurfaceVariant,
            fontWeight: over ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
      ],
    );
  }
}

class _AllocationMeter extends StatelessWidget {
  const _AllocationMeter({
    required this.allocated,
    required this.budget,
    required this.onSplitEvenly,
  });

  final double allocated;
  final double budget;
  final VoidCallback onSplitEvenly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final over = allocated > 100.05;
    final remaining = 100 - allocated;
    final unassignedRupees = budget * remaining / 100;

    final String message;
    if (over) {
      message = 'Over by ${(allocated - 100).toStringAsFixed(1)}%';
    } else if (remaining.abs() < 0.05) {
      message = 'Fully allocated';
    } else {
      message =
          '${remaining.toStringAsFixed(remaining % 1 == 0 ? 0 : 1)}% unallocated'
          '${budget > 0 ? ' \u00b7 Rs ${unassignedRupees.toStringAsFixed(0)}' : ''}';
    }

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: (allocated / 100).clamp(0.0, 1.0),
                  minHeight: 6,
                  backgroundColor: colorScheme.surfaceVariant,
                  color: over ? colorScheme.error : colorScheme.primary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                message,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: over
                      ? colorScheme.error
                      : colorScheme.onSurfaceVariant,
                  fontWeight: over ? FontWeight.w700 : FontWeight.normal,
                ),
              ),
            ],
          ),
        ),
        TextButton(
          onPressed: onSplitEvenly,
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          child: const Text('Split evenly'),
        ),
      ],
    );
  }
}
