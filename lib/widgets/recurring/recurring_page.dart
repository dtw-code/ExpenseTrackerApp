import 'package:flutter/material.dart';

import 'package:expense_tracker/data/recurring_expense_repository.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/widgets/common/undo_snackbar.dart';
import 'package:expense_tracker/widgets/recurring/new_recurring_expense.dart';
import 'package:expense_tracker/widgets/recurring/widgets/recurring_card.dart';
import 'package:expense_tracker/widgets/recurring/widgets/recurring_summary_banner.dart';

/// Recurring screen.
///
/// Lists money that repeats every month or every week — bills going out and
/// income coming in, in separate sections — with a totals banner on top. Each
/// entry schedules a reminder a day before its date.
class RecurringPage extends StatefulWidget {
  const RecurringPage({super.key, required this.repository});

  final RecurringExpenseRepository repository;

  @override
  State<RecurringPage> createState() => _RecurringPageState();
}

class _RecurringPageState extends State<RecurringPage> {
  RecurringFilter _filter = RecurringFilter.pending;
  RecurringBoardData _data = RecurringBoardData.empty;

  bool _isLoading = true;
  String? _expandedId;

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

  Future<void> _openSheet({RecurringExpense? entryToEdit}) async {
    final saved = await showModalBottomSheet<RecurringExpense>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => NewRecurringExpense(
        repository: widget.repository,
        existingEntry: entryToEdit,
      ),
    );

    if (saved == null || !mounted) return;
    setState(() => _expandedId = null);
    await _load();
  }

  void _toggleCard(RecurringExpense entry) {
    setState(() {
      _expandedId = _expandedId == entry.id ? null : entry.id;
    });
  }

  // Feature: Mark the current cycle paid (or undo that), with undo snackbar.
  Future<void> _togglePaid(RecurringExpense entry) async {
    final wasPending = entry.isPending;
    if (wasPending) {
      await widget.repository.markPaid(entry);
    } else {
      await widget.repository.markPending(entry);
    }

    if (!mounted) return;
    setState(() => _expandedId = null);
    await _load();

    if (!mounted) return;
    UndoSnackBar.show(
      context: context,
      message: wasPending
          ? '${entry.name}: marked ${entry.settledLabel.toLowerCase()}'
          : '${entry.name}: back to pending',
      onUndo: () async {
        if (wasPending) {
          await widget.repository.markPending(entry);
        } else {
          await widget.repository.markPaid(entry);
        }
        await _load();
      },
    );
  }

  // Feature: Delete a bill, with undo restore.
  Future<void> _delete(RecurringExpense entry) async {
    await widget.repository.delete(entry);
    if (!mounted) return;

    setState(() => _expandedId = null);
    await _load();

    if (!mounted) return;
    UndoSnackBar.show(
      context: context,
      message: 'Recurring entry deleted',
      onUndo: () async {
        await widget.repository.restore(entry);
        await _load();
      },
    );
  }

  Future<void> _changeFilter(RecurringFilter filter) async {
    setState(() {
      _filter = filter;
      _isLoading = true;
      _expandedId = null;
    });
    await _load();
  }

  Widget _buildCard(RecurringExpense entry) {
    return RecurringCard(
      entry: entry,
      expanded: _expandedId == entry.id,
      onTap: () => _toggleCard(entry),
      onTogglePaid: () => _togglePaid(entry),
      onEdit: () => _openSheet(entryToEdit: entry),
      onDelete: () => _delete(entry),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (_isLoading) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Recurring'),
          centerTitle: true,
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final entries = _data.entries;
    final outgoing = entries.where((entry) => entry.isExpense).toList();
    final incoming = entries.where((entry) => !entry.isExpense).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Recurring'),
        centerTitle: true,
        actions: [
          IconButton(
            onPressed: () => _openSheet(),
            tooltip: 'Add recurring entry',
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
      body: !_data.hasAny
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Nothing recurring yet.\n'
                  'Add rent, bills or subscriptions to get reminded a day '
                  'before each payment \u2014 or add your salary as recurring '
                  'income.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: SegmentedButton<RecurringFilter>(
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                      ),
                      segments: const [
                        ButtonSegment(
                          value: RecurringFilter.pending,
                          label: Text('Pending'),
                        ),
                        ButtonSegment(
                          value: RecurringFilter.paid,
                          label: Text('Paid'),
                        ),
                        ButtonSegment(
                          value: RecurringFilter.all,
                          label: Text('All'),
                        ),
                      ],
                      selected: {_filter},
                      onSelectionChanged: (set) => _changeFilter(set.first),
                    ),
                  ),

                  // Feature: Pending totals and monthly commitment.
                  RecurringSummaryBanner(summary: _data.summary),

                  Expanded(
                    child: entries.isEmpty
                        ? ListView(
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(32),
                                child: Text(
                                  _filter == RecurringFilter.pending
                                      ? 'Nothing pending right now.'
                                      : 'Nothing marked done yet.',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium,
                                ),
                              ),
                            ],
                          )
                        : ListView(
                            padding: const EdgeInsets.only(top: 4, bottom: 24),
                            children: [
                              // Feature: Outgoing and incoming kept apart, so
                              // the two never read as one running total.
                              if (outgoing.isNotEmpty) ...[
                                _SectionLabel(
                                  icon: Icons.arrow_upward_rounded,
                                  label: 'Money out',
                                  count: outgoing.length,
                                ),
                                ...outgoing.map(_buildCard),
                              ],
                              if (incoming.isNotEmpty) ...[
                                _SectionLabel(
                                  icon: Icons.arrow_downward_rounded,
                                  label: 'Money in',
                                  count: incoming.length,
                                ),
                                ...incoming.map(_buildCard),
                              ],
                            ],
                          ),
                  ),
                ],
              ),
            ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({
    required this.icon,
    required this.label,
    required this.count,
  });

  final IconData icon;
  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 2),
      child: Row(
        children: [
          Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(
            label.toUpperCase(),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '($count)',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
