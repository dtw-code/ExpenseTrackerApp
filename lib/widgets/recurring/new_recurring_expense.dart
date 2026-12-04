import 'package:flutter/material.dart';

import 'package:expense_tracker/data/recurring_expense_repository.dart';
import 'package:expense_tracker/models/expense.dart' show formatter;
import 'package:expense_tracker/models/recurring_expense.dart';

/// Bottom sheet for adding or editing a recurring bill.
///
/// The date field holds the **next** payment date; the monthly/weekly toggle
/// decides how it repeats after that.
class NewRecurringExpense extends StatefulWidget {
  const NewRecurringExpense({
    super.key,
    required this.repository,
    this.existingEntry,
  });

  final RecurringExpenseRepository repository;
  final RecurringExpense? existingEntry;

  @override
  State<NewRecurringExpense> createState() => _NewRecurringExpenseState();
}

class _NewRecurringExpenseState extends State<NewRecurringExpense> {
  final _nameController = TextEditingController();
  final _amountController = TextEditingController();
  final _dateController = TextEditingController();

  late DateTime _dueDate;
  RecurrenceCycle _cycle = RecurrenceCycle.monthly;
  var _isExpense = true;
  var _isSaving = false;

  bool get _isEditMode => widget.existingEntry != null;

  @override
  void initState() {
    super.initState();

    final existing = widget.existingEntry;
    if (existing != null) {
      _nameController.text = existing.name;
      _amountController.text = existing.amount.toStringAsFixed(2);
      _dueDate = existing.dueDate;
      _cycle = existing.cycle;
      _isExpense = existing.isExpense;
    } else {
      final now = DateTime.now();
      _dueDate = DateTime(now.year, now.month, now.day);
    }

    _dateController.text = formatter.format(_dueDate);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _amountController.dispose();
    _dateController.dispose();
    super.dispose();
  }

  Future<void> _presentDatePicker() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueDate,
      firstDate: DateTime(now.year - 1, now.month, now.day),
      lastDate: DateTime(now.year + 5, now.month, now.day),
      helpText: _isExpense ? 'Next payment date' : 'Next expected date',
    );
    if (picked == null) return;

    setState(() {
      _dueDate = picked;
      _dateController.text = formatter.format(picked);
    });
  }

  void _showInvalidInputDialog(String message) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Invalid input'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _submit() async {
    final name = _nameController.text.trim();
    final amount = double.tryParse(_amountController.text.trim());

    if (name.isEmpty) {
      _showInvalidInputDialog(
        _isExpense
            ? 'Please enter a name for this bill.'
            : 'Please enter a name for this income.',
      );
      return;
    }
    if (amount == null || amount <= 0) {
      _showInvalidInputDialog('Please enter an amount greater than zero.');
      return;
    }

    setState(() => _isSaving = true);
    try {
      final existing = widget.existingEntry;
      final saved = existing == null
          ? await widget.repository.create(
              name: name,
              amount: amount,
              dueDate: _dueDate,
              isMonthly: _cycle.isMonthly,
              isExpense: _isExpense,
            )
          : await widget.repository.update(
              existing.copyWith(
                name: name,
                amount: amount,
                dueDate: RecurringExpense.dayOf(_dueDate),
                isMonthly: _cycle.isMonthly,
                isExpense: _isExpense,
              ),
            );

      if (!mounted) return;
      Navigator.pop(context, saved);
    } catch (_) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      _showInvalidInputDialog('Could not save this entry. Try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final keyboardSpace = MediaQuery.of(context).viewInsets.bottom;

    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: colorScheme.outline.withOpacity(0.5)),
    );

    InputDecoration decoration({
      required String label,
      String? hint,
      String? prefixText,
      Widget? suffixIcon,
    }) {
      return InputDecoration(
        labelText: label,
        hintText: hint,
        prefixText: prefixText,
        suffixIcon: suffixIcon,
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: inputBorder.copyWith(
          borderSide: BorderSide(color: colorScheme.primary, width: 2),
        ),
      );
    }

    final previewEntry = RecurringExpense(
      id: 'preview',
      name: '',
      amount: 0,
      dueDate: _dueDate,
      isPending: true,
      isMonthly: _cycle.isMonthly,
      isExpense: _isExpense,
      createdAt: DateTime.now(),
    );

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: keyboardSpace + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 20),
                decoration: BoxDecoration(
                  color: colorScheme.onSurfaceVariant.withOpacity(0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Text(
              _isEditMode
                  ? (_isExpense ? 'Edit recurring bill' : 'Edit recurring income')
                  : 'Add recurring entry',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 24),

            // Feature: Direction. Decides whether this is money out or in.
            Text(
              'Type',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: true,
                  icon: Icon(Icons.arrow_upward_rounded, size: 18),
                  label: Text('Expense'),
                ),
                ButtonSegment(
                  value: false,
                  icon: Icon(Icons.arrow_downward_rounded, size: 18),
                  label: Text('Income'),
                ),
              ],
              selected: {_isExpense},
              onSelectionChanged: _isSaving
                  ? null
                  : (set) => setState(() => _isExpense = set.first),
            ),
            const SizedBox(height: 6),
            Text(
              _isExpense
                  ? 'Money you pay out on a schedule.'
                  : 'Money you receive on a schedule. Your dashboard budget '
                        'stays exactly as you set it.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),

            // Feature: Name.
            Text(
              'Details',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _nameController,
              maxLength: 50,
              textCapitalization: TextCapitalization.sentences,
              decoration: decoration(
                label: _isExpense ? 'Expense name' : 'Income name',
                hint: _isExpense
                    ? 'e.g. House rent, Water bill, Netflix'
                    : 'e.g. Salary, Stipend, Rent received',
              ),
            ),
            const SizedBox(height: 8),

            // Feature: Repeat cycle.
            Text(
              'Repeats',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            SegmentedButton<RecurrenceCycle>(
              segments: RecurrenceCycle.values
                  .map(
                    (cycle) => ButtonSegment(
                      value: cycle,
                      icon: Icon(cycle.icon, size: 18),
                      label: Text(cycle.label),
                    ),
                  )
                  .toList(),
              selected: {_cycle},
              onSelectionChanged: _isSaving
                  ? null
                  : (set) => setState(() => _cycle = set.first),
            ),
            const SizedBox(height: 20),

            // Feature: Amount and the next payment date.
            Text(
              _isExpense ? 'Amount & payment date' : 'Amount & expected date',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    controller: _amountController,
                    maxLength: 10,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: decoration(
                      label: 'Amount',
                      prefixText: 'Rs ',
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: TextField(
                    controller: _dateController,
                    readOnly: true,
                    onTap: _isSaving ? null : _presentDatePicker,
                    decoration: decoration(
                      label: _isExpense ? 'Next payment' : 'Next expected',
                      suffixIcon: const Icon(Icons.calendar_month_rounded),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  Icons.notifications_active_outlined,
                  size: 16,
                  color: colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _isExpense
                        ? '${previewEntry.scheduleLabel}. '
                              'You will be reminded a day before, at 9 AM.'
                        : '${previewEntry.scheduleLabel}. '
                              'A reminder the day before helps you check it '
                              'arrived.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),

            // Feature: Save/cancel actions.
            Row(
              children: [
                TextButton(
                  onPressed: _isSaving ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _isSaving ? null : _submit,
                    icon: _isSaving
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colorScheme.onPrimary,
                            ),
                          )
                        : const Icon(Icons.check_rounded, size: 20),
                    label: Text(
                      _isSaving
                          ? 'Saving...'
                          : (_isEditMode
                                ? 'Update entry'
                                : (_isExpense
                                      ? 'Save bill'
                                      : 'Save income')),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
