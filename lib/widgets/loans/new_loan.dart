import 'package:flutter/material.dart';

import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/models/expense.dart' show formatter;
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';

/// Bottom sheet for recording a borrow or lend transaction.
///
/// The due date defaults to one week from today and the person field suggests
/// names already stored in the `people` table.
class NewLoan extends StatefulWidget {
  const NewLoan({super.key, required this.repository, this.knownPeople = const []});

  final LoanRepository repository;
  final List<Person> knownPeople;

  @override
  State<NewLoan> createState() => _NewLoanState();
}

class _NewLoanState extends State<NewLoan> {
  final _nameController = TextEditingController();
  final _amountController = TextEditingController();
  final _dateController = TextEditingController();

  late DateTime _dueDate;
  LoanType _type = LoanType.lend;
  var _isSaving = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _dueDate = DateTime(
      now.year,
      now.month,
      now.day,
    ).add(kDefaultLoanTerm);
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
      _showInvalidInputDialog('Please enter the person\'s name.');
      return;
    }
    if (amount == null || amount <= 0) {
      _showInvalidInputDialog('Please enter an amount greater than zero.');
      return;
    }

    setState(() => _isSaving = true);
    try {
      final created = await widget.repository.createLoan(
        personName: name,
        amount: amount,
        type: _type,
        dueDate: _dueDate,
      );
      if (!mounted) return;
      Navigator.pop(context, created);
    } catch (_) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      _showInvalidInputDialog('Could not save this transaction. Try again.');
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
              'Add borrow / lend',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 24),

            // Feature: Direction of the transaction.
            Text(
              'Type',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            SegmentedButton<LoanType>(
              segments: LoanType.values
                  .map(
                    (type) => ButtonSegment(
                      value: type,
                      icon: Icon(type.icon, size: 18),
                      label: Text(type.label),
                    ),
                  )
                  .toList(),
              selected: {_type},
              onSelectionChanged: _isSaving
                  ? null
                  : (set) => setState(() => _type = set.first),
            ),
            const SizedBox(height: 6),
            Text(
              _type == LoanType.lend
                  ? 'You gave money and expect it back.'
                  : 'You took money and owe it back.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),

            // Feature: Person, with suggestions from stored people.
            Text(
              'Person',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _nameController,
              maxLength: 50,
              textCapitalization: TextCapitalization.words,
              decoration: decoration(
                label: 'Name',
                hint: 'e.g. Rahul, Mom',
              ),
            ),
            if (widget.knownPeople.isNotEmpty) ...[
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: widget.knownPeople.take(8).map((person) {
                  return ActionChip(
                    avatar: const Icon(Icons.person_outline_rounded, size: 16),
                    label: Text(person.name),
                    onPressed: _isSaving
                        ? null
                        : () {
                            setState(() {
                              _nameController.text = person.name;
                            });
                          },
                  );
                }).toList(),
              ),
            ],
            const SizedBox(height: 16),

            // Feature: Amount and due date (defaults to one week out).
            Text(
              'Amount & due date',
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
                      label: 'Due date',
                      suffixIcon: const Icon(Icons.calendar_month_rounded),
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
                    label: Text(_isSaving ? 'Saving...' : 'Save transaction'),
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
