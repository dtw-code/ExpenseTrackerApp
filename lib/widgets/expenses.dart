import 'package:flutter/material.dart';

import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/data/recurring_expense_repository.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/new_expense.dart';
import 'package:expense_tracker/services/no_expense_reminder_service.dart';
import 'package:expense_tracker/services/sms_permission_service.dart';
import 'package:expense_tracker/widgets/chart/chart.dart';
import 'package:expense_tracker/widgets/common/undo_snackbar.dart';
import 'package:expense_tracker/widgets/expenses_list.dart';
import 'package:expense_tracker/widgets/home/home_page.dart';
import 'package:expense_tracker/widgets/loans/loans_page.dart';
import 'package:expense_tracker/widgets/recurring/recurring_page.dart';

class Expenses extends StatefulWidget {
  const Expenses({
    super.key,
    required this.repository,
    required this.month,
    this.showHomeButton = true,
    this.loanRepository,
    this.recurringRepository,
  });

  final ExpenseRepository repository;
  final DateTime month;
  final bool showHomeButton;

  /// Borrow/lend data access; a default instance is created when omitted.
  final LoanRepository? loanRepository;

  /// Recurring bill data access; a default instance is created when omitted.
  final RecurringExpenseRepository? recurringRepository;

  @override
  State<Expenses> createState() => _ExpensesState();
}

class _ExpensesState extends State<Expenses> with WidgetsBindingObserver {
  final List<Expense> _registeredExpense = [];
  late final LoanRepository _loanRepository =
      widget.loanRepository ?? LoanRepository();
  late final RecurringExpenseRepository _recurringRepository =
      widget.recurringRepository ?? RecurringExpenseRepository();
  final Set<String> _selectedIds = {};

  var isloading = true;
  var _selectionMode = false;
  double _total = 0;

  DateTime get _month => DateTime(widget.month.year, widget.month.month);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _loadExpenses();
    _ensureSmsPermission();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadExpenses();
    }
  }

  // Feature: Runtime permission for Android SMS auto-import.
  Future<void> _ensureSmsPermission() async {
    final alreadyGranted = await SmsPermissionService.isReceiveSmsGranted();
    if (alreadyGranted || !mounted) return;

    final granted = await SmsPermissionService.requestReceiveSmsPermission();
    if (granted || !mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'SMS permission denied. Auto-import from bank SMS is disabled.',
        ),
      ),
    );
  }

  // Feature: Keep the 9 PM reminder in sync with today's data.
  Future<void> _syncNoExpenseReminder() {
    return NoExpenseReminderService.instance.scheduleNoExpenseReminderIfNeeded(
      repository: widget.repository,
    );
  }

  void _recalculateTotal() {
    _total = _registeredExpense.fold(0, (sum, item) => sum + item.amount);
  }

  Future<void> _loadExpenses() async {
    final loaded = await widget.repository.loadMonthExpenses(_month);
    if (!mounted) return;

    setState(() {
      _registeredExpense
        ..clear()
        ..addAll(loaded)
        ..sort((a, b) => a.date.compareTo(b.date));
      _recalculateTotal();
      isloading = false;
    });

    await _syncNoExpenseReminder();
  }

  // Feature: Open add/edit overlay and merge the saved item into list state.
  Future<void> _openExpenseOverlay({Expense? expenseToEdit}) async {
    final saved = await showModalBottomSheet<Expense>(
      isScrollControlled: true,
      context: context,
      builder: (ctx) => NewExpense(
        repository: widget.repository,
        existingExpense: expenseToEdit,
      ),
    );

    if (saved == null || !mounted) return;

    setState(() {
      final existingIndex = _registeredExpense.indexWhere(
        (item) => item.id == saved.id,
      );
      if (existingIndex == -1) {
        _registeredExpense.add(saved);
      } else {
        _registeredExpense[existingIndex] = saved;
      }

      _registeredExpense.sort((a, b) => a.date.compareTo(b.date));
      _recalculateTotal();
    });

    await _syncNoExpenseReminder();
  }

  Future<void> _openAddExpenseOverlay() {
    return _openExpenseOverlay();
  }

  Future<void> _openEditExpenseOverlay(Expense expense) {
    return _openExpenseOverlay(expenseToEdit: expense);
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _onItemLongPress(Expense expense) {
    setState(() {
      _selectionMode = true;
      _selectedIds.add(expense.id);
    });
  }

  void _onItemTap(Expense expense) {
    if (!_selectionMode) return;

    setState(() {
      if (_selectedIds.contains(expense.id)) {
        _selectedIds.remove(expense.id);
        if (_selectedIds.isEmpty) _selectionMode = false;
      } else {
        _selectedIds.add(expense.id);
      }
    });
  }

  // Feature: Single-item delete with undo.
  Future<void> removeExpense(Expense expense) async {
    final expenseIndex = _registeredExpense.indexOf(expense);
    setState(() {
      _registeredExpense.remove(expense);
      _recalculateTotal();
    });

    await widget.repository.deleteExpense(expense);
    await _syncNoExpenseReminder();

    if (!mounted) return;
    UndoSnackBar.show(
      context: context,
      message: 'Expense deleted',
      onUndo: () async {
        setState(() {
          _registeredExpense.insert(expenseIndex, expense);
          _registeredExpense.sort((a, b) => a.date.compareTo(b.date));
          _recalculateTotal();
        });
        await widget.repository.insertExpense(expense);
        await _syncNoExpenseReminder();
      },
    );
  }

  // Feature: Multi-select delete (keeps long-press workflow unchanged).
  Future<void> _deleteSelectedExpenses() async {
    final toDelete = _registeredExpense
        .where((expense) => _selectedIds.contains(expense.id))
        .toList();
    if (toDelete.isEmpty) return;

    for (final expense in toDelete) {
      _registeredExpense.remove(expense);
      await widget.repository.deleteExpense(expense);
    }

    setState(() {
      _recalculateTotal();
      _selectedIds.clear();
      _selectionMode = false;
    });

    await _syncNoExpenseReminder();

    if (!mounted) return;
    UndoSnackBar.showBulkUndo(
      context: context,
      count: toDelete.length,
      onUndo: () async {
        for (final expense in toDelete) {
          await widget.repository.insertExpense(expense);
        }

        setState(() {
          _registeredExpense.addAll(toDelete);
          _registeredExpense.sort((a, b) => a.date.compareTo(b.date));
          _recalculateTotal();
        });

        await _syncNoExpenseReminder();
      },
    );
  }

  Widget _buildTotalBanner(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 2, 16, 16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Theme.of(context).colorScheme.primaryContainer.withOpacity(0.5),
            Theme.of(context).colorScheme.primaryContainer.withOpacity(0.2),
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.account_balance_wallet_rounded,
            size: 20,
            color: Theme.of(context).colorScheme.onPrimaryContainer,
          ),
          const SizedBox(width: 8),
          Text(
            'Total: Rs ${_total.toStringAsFixed(2)}',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 16,
              color: Theme.of(context).colorScheme.onPrimaryContainer,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;

    // Feature: Empty/list state rendering.
    Widget maincontent = const Center(
      child: Text('No expenses yet. Start adding some!'),
    );

    if (_registeredExpense.isNotEmpty) {
      maincontent = ExpenseList(
        expenses: _registeredExpense,
        removeExpense: removeExpense,
        selectedIds: _selectedIds,
        onItemTap: _selectionMode ? _onItemTap : null,
        onItemDoubleTap: _selectionMode ? null : _openEditExpenseOverlay,
        onItemLongPress: _selectionMode ? null : _onItemLongPress,
      );
    }

    if (isloading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return Scaffold(
      appBar: AppBar(
        leading: _selectionMode
            ? IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: _exitSelectionMode,
              )
            : null,
        title: Text(
          _selectionMode
              ? '${_selectedIds.length} selected'
              : 'Expense Tracker',
        ),
        centerTitle: true,
        actions: [
          if (_selectionMode) ...[
            IconButton(
              onPressed: _selectedIds.isEmpty ? null : _deleteSelectedExpenses,
              icon: const Icon(Icons.delete_outline_rounded),
              tooltip: 'Delete selected',
            ),
          ] else ...[
            IconButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (ctx) =>
                        RecurringPage(repository: _recurringRepository),
                  ),
                );
              },
              icon: const Icon(Icons.event_repeat_rounded),
              tooltip: 'Recurring expenses',
            ),
            IconButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (ctx) => LoansPage(repository: _loanRepository),
                  ),
                );
              },
              icon: const Icon(Icons.handshake_outlined),
              tooltip: 'Borrow & Lend',
            ),
            if (widget.showHomeButton)
              IconButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (ctx) => HomePage(repository: widget.repository),
                    ),
                  );
                },
                icon: const Icon(Icons.home_outlined),
              ),
            IconButton(
              onPressed: _openAddExpenseOverlay,
              icon: const Icon(Icons.add_rounded),
            ),
          ],
        ],
      ),
      body: width < 600
          ? Column(
              children: [
                // Feature: Compact layout for phones.
                Chart(expenses: _registeredExpense),
                Expanded(child: maincontent),
                _buildTotalBanner(context),
              ],
            )
          : Row(
              children: [
                // Feature: Split layout for wider screens.
                Expanded(child: Chart(expenses: _registeredExpense)),
                Expanded(
                  child: Column(
                    children: [
                      Expanded(child: maincontent),
                      _buildTotalBanner(context),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}
