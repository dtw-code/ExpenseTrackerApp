import 'package:flutter/material.dart';

import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/new_expense.dart';
import 'package:expense_tracker/services/no_expense_reminder_service.dart';
import 'package:expense_tracker/services/notification_access_service.dart';
import 'package:expense_tracker/services/sms_permission_service.dart';
import 'package:expense_tracker/widgets/chart/chart.dart';
import 'package:expense_tracker/widgets/common/undo_snackbar.dart';
import 'package:expense_tracker/widgets/expenses_list.dart';
import 'package:expense_tracker/widgets/home/home_page.dart';
import 'package:expense_tracker/widgets/loans/loans_page.dart';

class Expenses extends StatefulWidget {
  const Expenses({
    super.key,
    required this.repository,
    required this.month,
    this.showHomeButton = true,
    this.loanRepository,
  });

  final ExpenseRepository repository;
  final DateTime month;
  final bool showHomeButton;

  /// Borrow/lend data access; a default instance is created when omitted.
  final LoanRepository? loanRepository;

  @override
  State<Expenses> createState() => _ExpensesState();
}

class _ExpensesState extends State<Expenses> with WidgetsBindingObserver {
  final List<Expense> _registeredExpense = [];
  late final LoanRepository _loanRepository =
      widget.loanRepository ?? LoanRepository();
  final Set<String> _selectedIds = {};

  var isloading = true;
  var _selectionMode = false;
  double _total = 0;

  bool _smsPermissionGranted = false;
  bool _notificationAccessGranted = false;

  DateTime get _month => DateTime(widget.month.year, widget.month.month);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _loadExpenses();
    _ensureSmsPermission();
    _refreshAutoImportStatus();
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
      _refreshAutoImportStatus();
    }
  }

  // Feature: Runtime permission for Android SMS auto-import.
  Future<void> _ensureSmsPermission() async {
    final alreadyGranted = await SmsPermissionService.isReceiveSmsGranted();
    if (alreadyGranted || !mounted) {
      await _refreshAutoImportStatus();
      return;
    }

    final granted = await SmsPermissionService.requestReceiveSmsPermission();
    await _refreshAutoImportStatus();

    if (granted || !mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'SMS permission denied. Auto-import from bank SMS is disabled.',
        ),
      ),
    );
  }

  Future<void> _refreshAutoImportStatus() async {
    final smsGranted = await SmsPermissionService.isReceiveSmsGranted();
    final notificationGranted =
        await NotificationAccessService.isNotificationAccessGranted();
    if (!mounted) return;

    setState(() {
      _smsPermissionGranted = smsGranted;
      _notificationAccessGranted = notificationGranted;
    });
  }

  Future<void> _openAutoImportSheet() async {
    await _refreshAutoImportStatus();
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setLocalState) {
            Future<void> refreshLocal() async {
              final smsGranted = await SmsPermissionService.isReceiveSmsGranted();
              final notificationGranted =
                  await NotificationAccessService.isNotificationAccessGranted();

              if (!mounted) return;
              setState(() {
                _smsPermissionGranted = smsGranted;
                _notificationAccessGranted = notificationGranted;
              });

              setLocalState(() {});
            }

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.sync_alt_rounded,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Auto-import status',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _buildStatusTile(
                      context,
                      title: 'SMS receiver',
                      enabled: _smsPermissionGranted,
                      description: _smsPermissionGranted
                          ? 'RECEIVE_SMS permission granted.'
                          : 'Permission needed for SMS broadcast import.',
                      actionLabel:
                          _smsPermissionGranted ? null : 'Grant SMS permission',
                      onAction: _smsPermissionGranted
                          ? null
                          : () async {
                              await SmsPermissionService
                                  .requestReceiveSmsPermission();
                              await refreshLocal();
                            },
                    ),
                    const SizedBox(height: 8),
                    _buildStatusTile(
                      context,
                      title: 'Notification listener',
                      enabled: _notificationAccessGranted,
                      description: _notificationAccessGranted
                          ? 'Notification access enabled.'
                          : 'Enable notification access to import RCS/chat bank alerts.',
                      actionLabel: _notificationAccessGranted
                          ? null
                          : 'Open notification access',
                      onAction: _notificationAccessGranted
                          ? null
                          : () async {
                              await NotificationAccessService
                                  .openNotificationAccessSettings();
                            },
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Only matching bank debit alerts are processed. '
                      'Other notifications are ignored.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildStatusTile(
    BuildContext context, {
    required String title,
    required bool enabled,
    required String description,
    required String? actionLabel,
    required Future<void> Function()? onAction,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceVariant.withOpacity(0.4),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            enabled ? Icons.check_circle_rounded : Icons.error_outline_rounded,
            color: enabled ? Colors.green : colorScheme.error,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  description,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          if (actionLabel != null && onAction != null)
            TextButton(
              onPressed: () {
                onAction();
              },
              child: Text(actionLabel),
            ),
        ],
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
              onPressed: _openAutoImportSheet,
              icon: Icon(
                _notificationAccessGranted || _smsPermissionGranted
                    ? Icons.sync_alt_rounded
                    : Icons.sync_problem_rounded,
              ),
              tooltip: 'Auto-import status',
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
