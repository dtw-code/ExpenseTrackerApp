import 'package:flutter/material.dart';

import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/widgets/expenses_item.dart';

class ExpenseList extends StatelessWidget {
  const ExpenseList({
    super.key,
    required this.expenses,
    required this.removeExpense,
    required this.catalog,
    this.selectedIds = const {},
    this.onItemTap,
    this.onItemDoubleTap,
    this.onItemLongPress,
  });

  final List<Expense> expenses;
  final TagCatalog catalog;
  final void Function(Expense expense) removeExpense;
  final Set<String> selectedIds;
  final void Function(Expense expense)? onItemTap;
  final void Function(Expense expense)? onItemDoubleTap;
  final void Function(Expense expense)? onItemLongPress;

  bool get isSelectionMode => onItemTap != null;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      itemCount: expenses.length,
      itemBuilder: (ctx, index) {
        final expense = expenses[index];
        final isSelected = selectedIds.contains(expense.id);

        final child = ExpenseItem(
          expense,
          catalog: catalog,
          isSelected: isSelected,
          onTap: onItemTap != null ? () => onItemTap!(expense) : null,
          onDoubleTap: onItemDoubleTap != null
              ? () => onItemDoubleTap!(expense)
              : null,
          onLongPress: onItemLongPress != null
              ? () => onItemLongPress!(expense)
              : null,
        );

        // Feature: Disable swipe delete while multi-select mode is active.
        if (isSelectionMode) {
          return child;
        }

        // Feature: Preserve existing swipe-to-delete behavior in normal mode.
        return Dismissible(
          key: ValueKey(expense.id),
          dismissThresholds: const {DismissDirection.endToStart: 0.4},
          direction: DismissDirection.endToStart,
          background: Container(
            alignment: Alignment.centerRight,
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            padding: const EdgeInsets.only(right: 20),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.error.withOpacity(0.2),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Icons.delete_outline_rounded,
              color: Theme.of(context).colorScheme.error,
              size: 28,
            ),
          ),
          onDismissed: (_) => removeExpense(expense),
          child: child,
        );
      },
    );
  }
}
