import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/models/person.dart';

final _monthLabel = DateFormat('MMMM yyyy');

/// Bottom sheet that edits the status / person / month filter.
class LoanFilterSheet extends StatefulWidget {
  const LoanFilterSheet({
    super.key,
    required this.filter,
    required this.people,
    required this.months,
  });

  final LoanFilter filter;
  final List<Person> people;
  final List<DateTime> months;

  @override
  State<LoanFilterSheet> createState() => _LoanFilterSheetState();
}

class _LoanFilterSheetState extends State<LoanFilterSheet> {
  late LoanFilter _draft;

  @override
  void initState() {
    super.initState();
    _draft = widget.filter;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    Widget sectionTitle(String text) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(
          color: colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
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
                'Filter transactions',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 20),

              sectionTitle('Status'),
              SegmentedButton<LoanStatusFilter>(
                style: const ButtonStyle(
                  visualDensity: VisualDensity.compact,
                ),
                segments: const [
                  ButtonSegment(
                    value: LoanStatusFilter.pending,
                    label: Text('Pending'),
                  ),
                  ButtonSegment(
                    value: LoanStatusFilter.completed,
                    label: Text('Past'),
                  ),
                  ButtonSegment(
                    value: LoanStatusFilter.all,
                    label: Text('All'),
                  ),
                ],
                selected: {_draft.status},
                onSelectionChanged: (set) {
                  setState(() => _draft = _draft.copyWith(status: set.first));
                },
              ),
              const SizedBox(height: 20),

              sectionTitle('By person'),
              if (widget.people.isEmpty)
                Text(
                  'No people recorded yet.',
                  style: theme.textTheme.bodySmall,
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilterChip(
                      label: const Text('Everyone'),
                      selected: _draft.personId == null,
                      onSelected: (_) {
                        setState(
                          () => _draft = _draft.copyWith(clearPerson: true),
                        );
                      },
                    ),
                    ...widget.people.map((person) {
                      return FilterChip(
                        label: Text(person.name),
                        selected: _draft.personId == person.personId,
                        onSelected: (selected) {
                          setState(() {
                            _draft = selected
                                ? _draft.copyWith(personId: person.personId)
                                : _draft.copyWith(clearPerson: true);
                          });
                        },
                      );
                    }),
                  ],
                ),
              const SizedBox(height: 20),

              sectionTitle('By month (date created)'),
              if (widget.months.isEmpty)
                Text(
                  'No transactions recorded yet.',
                  style: theme.textTheme.bodySmall,
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilterChip(
                      label: const Text('All months'),
                      selected: _draft.month == null,
                      onSelected: (_) {
                        setState(
                          () => _draft = _draft.copyWith(clearMonth: true),
                        );
                      },
                    ),
                    ...widget.months.map((month) {
                      final selected =
                          _draft.month != null &&
                          _draft.month!.year == month.year &&
                          _draft.month!.month == month.month;
                      return FilterChip(
                        label: Text(_monthLabel.format(month)),
                        selected: selected,
                        onSelected: (isSelected) {
                          setState(() {
                            _draft = isSelected
                                ? _draft.copyWith(month: month)
                                : _draft.copyWith(clearMonth: true);
                          });
                        },
                      );
                    }),
                  ],
                ),
              const SizedBox(height: 28),

              Row(
                children: [
                  TextButton(
                    onPressed: () {
                      Navigator.pop(context, const LoanFilter());
                    },
                    child: const Text('Reset'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => Navigator.pop(context, _draft),
                      icon: const Icon(Icons.filter_alt_rounded, size: 20),
                      label: const Text('Apply filters'),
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
