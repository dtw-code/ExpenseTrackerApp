import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/expense_group.dart';

class NewExpense extends StatefulWidget {
  const NewExpense({
    super.key,
    required this.repository,
    required this.catalog,
    this.existingExpense,
  });

  final ExpenseRepository repository;
  final TagCatalog catalog;
  final Expense? existingExpense;

  @override
  State<NewExpense> createState() => _NewExpenseState();
}

class _NewExpenseState extends State<NewExpense> {
  final _titleController = TextEditingController();
  final _amountController = TextEditingController();
  final _dateController = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  DateTime? _selectedDate;

  /// Picked first; the tag list only appears once this is set.
  String? _selectedGroupId;
  String? _selectedTagId;
  var _isSending = false;

  bool get _isEditMode => widget.existingExpense != null;

  @override
  void initState() {
    super.initState();
    _prefillForEditMode();
  }

  // Feature: Preload existing values when opening the sheet for editing.
  void _prefillForEditMode() {
    final existing = widget.existingExpense;
    if (existing == null) return;

    _titleController.text = existing.title;
    _amountController.text = existing.amount.toStringAsFixed(2);
    _selectedDate = existing.date;
    _dateController.text = formatter.format(existing.date);
    _selectedTagId = existing.tagId;
    _selectedGroupId = widget.catalog.groupOfTag(existing.tagId)?.groupId;
  }

  Future<void> _presentDatePicker() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate ?? now,
      firstDate: DateTime(now.year - 1, now.month, now.day),
      lastDate: now,
    );
    if (picked != null) {
      setState(() {
        _selectedDate = picked;
        _dateController.text = formatter.format(picked);
      });
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _amountController.dispose();
    _dateController.dispose();
    super.dispose();
  }

  void _showInvalidInputDialog([String? message]) {
    final text =
        message ?? 'Please enter a valid title, amount, date and tag.';
    if (Platform.isIOS) {
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } else {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Invalid input'),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    }
  }

  // Feature: Save a brand-new expense or update an existing one.
  Future<void> _submitExpenseData() async {
    final amount = double.tryParse(_amountController.text);
    final amountInvalid = amount == null || amount <= 0;
    final tagId = _selectedTagId;
    if (_titleController.text.trim().isEmpty ||
        amountInvalid ||
        _selectedDate == null) {
      _showInvalidInputDialog();
      return;
    }
    if (tagId == null) {
      _showInvalidInputDialog(
        _selectedGroupId == null
            ? 'Please choose a category for this expense.'
            : 'Please choose a tag under '
                  '${widget.catalog.group(_selectedGroupId)?.name ?? 'this category'}.',
      );
      return;
    }

    try {
      setState(() => _isSending = true);

      if (_isEditMode) {
        final updated = widget.existingExpense!.copyWith(
          title: _titleController.text.trim(),
          amount: amount,
          date: _selectedDate!,
          tagId: tagId,
        );

        await widget.repository.updateExpense(updated);

        if (!mounted) return;
        Navigator.pop(context, updated);
        return;
      }

      final created = await widget.repository.createExpense(
        title: _titleController.text,
        amount: amount,
        date: _selectedDate!,
        tagId: tagId,
      );

      if (!mounted) return;
      Navigator.pop(context, created);
    } catch (_) {
      _showInvalidInputDialog();
    } finally {
      if (mounted) setState(() => _isSending = false);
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

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 16,
        bottom: keyboardSpace + 24,
      ),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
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
                _isEditMode ? 'Edit expense' : 'Add expense',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 24),

              // Feature: Core expense details.
              Text(
                'Details',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: _titleController,
                maxLength: 50,
                decoration: InputDecoration(
                  labelText: 'Title',
                  hintText: 'e.g. Groceries, Movie ticket',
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
              const SizedBox(height: 20),

              // Feature: Amount and date selection.
              Text(
                'Amount & date',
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
                    flex: 2,
                    child: TextFormField(
                      controller: _amountController,
                      maxLength: 10,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        prefixText: 'Rs ',
                        labelText: 'Amount',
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
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      readOnly: true,
                      onTap: _isSending ? null : _presentDatePicker,
                      controller: _dateController,
                      decoration: InputDecoration(
                        labelText: 'Date',
                        hintText: 'Pick date',
                        border: inputBorder,
                        enabledBorder: inputBorder,
                        focusedBorder: inputBorder.copyWith(
                          borderSide: BorderSide(
                            color: colorScheme.primary,
                            width: 2,
                          ),
                        ),
                        suffixIcon: const Icon(Icons.calendar_month_rounded),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // Feature: Two-step picker. Category first, then its tags,
              // so the sheet shows a handful of chips instead of all of them.
              Text(
                'Category',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: widget.catalog.groups.map((group) {
                  final isSelected = _selectedGroupId == group.groupId;
                  return ChoiceChip(
                    selected: isSelected,
                    avatar: Icon(
                      group.icon,
                      size: 16,
                      color: isSelected
                          ? colorScheme.onSecondaryContainer
                          : colorScheme.onSurfaceVariant,
                    ),
                    label: Text(group.name),
                    onSelected: _isSending
                        ? null
                        : (selected) {
                            if (!selected) return;
                            setState(() {
                              _selectedGroupId = group.groupId;
                              // Keep the tag only if it belongs here.
                              final current = widget.catalog.tag(
                                _selectedTagId,
                              );
                              if (current?.groupId != group.groupId) {
                                _selectedTagId = null;
                              }
                            });
                          },
                  );
                }).toList(),
              ),

              if (_selectedGroupId != null) ...[
                const SizedBox(height: 16),
                Text(
                  'Tag in '
                  '${widget.catalog.group(_selectedGroupId)?.name ?? ''}',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: widget.catalog.tagsIn(_selectedGroupId!).map((
                    tag,
                  ) {
                    final isSelected = _selectedTagId == tag.tagId;
                    return FilterChip(
                      selected: isSelected,
                      label: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            tag.icon,
                            size: 16,
                            color: isSelected
                                ? colorScheme.onSecondaryContainer
                                : colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Text(tag.name),
                        ],
                      ),
                      onSelected: _isSending
                          ? null
                          : (selected) {
                              setState(
                                () => _selectedTagId = selected
                                    ? tag.tagId
                                    : null,
                              );
                            },
                    );
                  }).toList(),
                ),
              ] else ...[
                const SizedBox(height: 8),
                Text(
                  'Pick a category to see its tags.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
                            const SizedBox(height: 28),

              // Feature: Save/cancel actions.
              Row(
                children: [
                  TextButton(
                    onPressed: _isSending ? null : () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _isSending ? null : _submitExpenseData,
                      icon: _isSending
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
                        _isSending
                            ? 'Saving...'
                            : (_isEditMode ? 'Update expense' : 'Save expense'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
