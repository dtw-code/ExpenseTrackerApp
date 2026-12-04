import 'package:flutter/material.dart';

import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/widgets/home/models/category_trend.dart';

class CategoryTrendChip extends StatelessWidget {
  const CategoryTrendChip({
    super.key,
    required this.category,
    required this.trend,
    required this.colorScheme,
  });

  final Category category;
  final CategoryTrend trend;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    final vsTarget = trend.vsTargetPercent;
    final isUnderTarget = vsTarget <= 0;
    final arrowIcon = isUnderTarget
        ? Icons.arrow_downward_rounded
        : Icons.arrow_upward_rounded;
    final arrowColor = isUnderTarget ? Colors.greenAccent : colorScheme.error;
    final percentAbs = (vsTarget * 100).abs();

    final icon = categoryicons[category];
    final name = category.name[0].toUpperCase() + category.name.substring(1);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colorScheme.surfaceVariant.withOpacity(0.4),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: colorScheme.primary),
          const SizedBox(width: 6),
          Text(name, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(width: 8),
          Icon(arrowIcon, size: 16, color: arrowColor),
          const SizedBox(width: 2),
          Text(
            '${percentAbs.toStringAsFixed(0)}%',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: arrowColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
