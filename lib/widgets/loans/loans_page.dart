import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';
import 'package:expense_tracker/widgets/common/undo_snackbar.dart';
import 'package:expense_tracker/widgets/loans/new_loan.dart';
import 'package:expense_tracker/widgets/loans/widgets/loan_card.dart';
import 'package:expense_tracker/widgets/loans/widgets/loan_filter_sheet.dart';
import 'package:expense_tracker/widgets/loans/widgets/loan_summary_banner.dart';

final _monthLabel = DateFormat('MMMM yyyy');

/// Borrow & lend screen.
///
/// Shows pending transactions by default, with a summary banner on top. Past
/// (settled) transactions are reachable through the person/month filters.
class LoansPage extends StatefulWidget {
  const LoansPage({super.key, required this.repository});

  final LoanRepository repository;

  @override
  State<LoansPage> createState() => _LoansPageState();
}

class _LoansPageState extends State<LoansPage> {
  LoanFilter _filter = const LoanFilter();
  LoanBoardData _data = LoanBoardData.empty;

  bool _isLoading = true;
  String? _expandedTransId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final data = await widget.repository.loadBoard(_filter);
    if (!mounted) return;
    setState(() {
      _data = data;
      _isLoading = false;
    });
  }

  Map<String, int> get _creditScores {
    return {
      for (final Person person in _data.people)
        person.personId: person.creditScore,
    };
  }

  Future<void> _openAddSheet() async {
    final created = await showModalBottomSheet<Loan>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => NewLoan(
        repository: widget.repository,
        knownPeople: _data.people,
      ),
    );

    if (created == null || !mounted) return;
    await _load();
  }

  Future<void> _openFilterSheet() async {
    final applied = await showModalBottomSheet<LoanFilter>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => LoanFilterSheet(
        filter: _filter,
        people: _data.people,
        months: _data.months,
      ),
    );

    if (applied == null || !mounted) return;
    setState(() {
      _filter = applied;
      _isLoading = true;
      _expandedTransId = null;
    });
    await _load();
  }

  void _toggleCard(Loan loan) {
    setState(() {
      _expandedTransId = _expandedTransId == loan.transId
          ? null
          : loan.transId;
    });
  }

  // Feature: Settle a transaction, with undo back to pending.
  Future<void> _markComplete(Loan loan) async {
    await widget.repository.markComplete(loan);
    if (!mounted) return;

    setState(() => _expandedTransId = null);
    await _load();

    if (!mounted) return;
    UndoSnackBar.show(
      context: context,
      message: '${loan.personName}: marked complete',
      actionLabel: 'Undo',
      onUndo: () async {
        await widget.repository.markPending(loan);
        await _load();
      },
    );
  }

  // Feature: Delete a transaction, with undo restore.
  Future<void> _deleteLoan(Loan loan) async {
    await widget.repository.deleteLoan(loan);
    if (!mounted) return;

    setState(() => _expandedTransId = null);
    await _load();

    if (!mounted) return;
    UndoSnackBar.show(
      context: context,
      message: 'Transaction deleted',
      onUndo: () async {
        await widget.repository.restoreLoan(loan);
        await _load();
      },
    );
  }

  void _clearFilters() {
    setState(() {
      _filter = const LoanFilter();
      _isLoading = true;
      _expandedTransId = null;
    });
    _load();
  }

  List<Widget> _buildActiveFilterChips() {
    final chips = <Widget>[];

    if (_filter.status != LoanStatusFilter.pending) {
      chips.add(
        _FilterPill(
          label: _filter.status == LoanStatusFilter.completed
              ? 'Past transactions'
              : 'All transactions',
          onClear: () {
            setState(() {
              _filter = _filter.copyWith(status: LoanStatusFilter.pending);
              _isLoading = true;
            });
            _load();
          },
        ),
      );
    }

    final personId = _filter.personId;
    if (personId != null) {
      final person = _data.people.firstWhere(
        (candidate) => candidate.personId == personId,
        orElse: () => Person(personId: personId, name: 'Unknown'),
      );
      chips.add(
        _FilterPill(
          label: person.name,
          onClear: () {
            setState(() {
              _filter = _filter.copyWith(clearPerson: true);
              _isLoading = true;
            });
            _load();
          },
        ),
      );
    }

    final month = _filter.month;
    if (month != null) {
      chips.add(
        _FilterPill(
          label: _monthLabel.format(month),
          onClear: () {
            setState(() {
              _filter = _filter.copyWith(clearMonth: true);
              _isLoading = true;
            });
            _load();
          },
        ),
      );
    }

    return chips;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (_isLoading) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Borrow & Lend'),
          centerTitle: true,
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final filterChips = _buildActiveFilterChips();
    final loans = _data.loans;

    // Default view with nothing pending: show only the empty message.
    final showEmptyDefault =
        _filter.isDefault && !_data.hasAnyPending && loans.isEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Borrow & Lend'),
        centerTitle: true,
        actions: [
          IconButton(
            onPressed: _openFilterSheet,
            tooltip: 'Filter',
            icon: Icon(
              _filter.isDefault
                  ? Icons.filter_alt_outlined
                  : Icons.filter_alt_rounded,
            ),
          ),
          IconButton(
            onPressed: _openAddSheet,
            tooltip: 'Add transaction',
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
      body: showEmptyDefault
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No ongoing transactions',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: Column(
                children: [
                  if (filterChips.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: Row(
                        children: [
                          Expanded(
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: filterChips,
                            ),
                          ),
                          TextButton(
                            onPressed: _clearFilters,
                            child: const Text('Clear'),
                          ),
                        ],
                      ),
                    ),

                  // Feature: Summary of pending borrow/lend totals.
                  if (_data.summary.pendingCount > 0)
                    LoanSummaryBanner(summary: _data.summary),

                  Expanded(
                    child: loans.isEmpty
                        ? ListView(
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(32),
                                child: Text(
                                  _filter.status == LoanStatusFilter.pending
                                      ? 'No ongoing transactions match these filters'
                                      : 'No transactions match these filters',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium,
                                ),
                              ),
                            ],
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.only(top: 4, bottom: 24),
                            itemCount: loans.length,
                            itemBuilder: (ctx, index) {
                              final loan = loans[index];
                              return LoanCard(
                                loan: loan,
                                expanded: _expandedTransId == loan.transId,
                                creditScore: _creditScores[loan.personId],
                                onTap: () => _toggleCard(loan),
                                onMarkComplete: () => _markComplete(loan),
                                onDelete: () => _deleteLoan(loan),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({required this.label, required this.onClear});

  final String label;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return InputChip(
      label: Text(label),
      visualDensity: VisualDensity.compact,
      onDeleted: onClear,
      deleteIcon: const Icon(Icons.close_rounded, size: 16),
    );
  }
}
