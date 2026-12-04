import 'package:flutter/material.dart';

import 'package:expense_tracker/models/expense.dart';

class TargetsEditor extends StatefulWidget {
  const TargetsEditor({
    super.key,
    required this.initialTargets,
    required this.onSave,
  });

  final Map<Category, double> initialTargets;
  final Future<void> Function(Map<Category, double>) onSave;

  @override
  State<TargetsEditor> createState() => _TargetsEditorState();
}

class _TargetsEditorState extends State<TargetsEditor> {
  bool _expanded = false;
  final Map<Category, TextEditingController> _controllers = {};

  @override
  void initState() {
    super.initState();
    _initializeControllers(widget.initialTargets);
  }

  @override
  void didUpdateWidget(covariant TargetsEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTargets != widget.initialTargets) {
      _initializeControllers(widget.initialTargets, reset: true);
    }
  }

  void _initializeControllers(
    Map<Category, double> targets, {
    bool reset = false,
  }) {
    for (final category in Category.values) {
      final initial = targets[category]?.toStringAsFixed(0) ?? '1000';
      if (reset && _controllers.containsKey(category)) {
        _controllers[category]!.text = initial;
      } else {
        _controllers[category] = TextEditingController(text: initial);
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _handleSave() async {
    final updated = <Category, double>{};
    for (final entry in _controllers.entries) {
      final parsed = double.tryParse(entry.value.text.trim());
      updated[entry.key] = parsed == null || parsed <= 0 ? 1000 : parsed;
    }
    await widget.onSave(updated);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Monthly targets',
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            TextButton.icon(
              onPressed: () {
                setState(() {
                  _expanded = !_expanded;
                });
              },
              icon: Icon(
                _expanded
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
              ),
              label: const Text('Set targets'),
            ),
          ],
        ),
        if (_expanded) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              color: colorScheme.surfaceVariant.withOpacity(0.4),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: Category.values.map((category) {
                    final name =
                        category.name[0].toUpperCase() +
                        category.name.substring(1);
                    return SizedBox(
                      width: 140,
                      child: TextField(
                        controller: _controllers[category],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: '$name budget',
                          prefixText: 'Rs ',
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _handleSave,
                    child: const Text('Save targets'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
