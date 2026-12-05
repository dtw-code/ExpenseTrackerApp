import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:expense_tracker/models/agent_action.dart';
import 'package:expense_tracker/services/action_log.dart';

/// Everything that has changed the data, newest first, with an Undo on each.
///
/// Entries that belong to one composite action are shown as a single row —
/// deleting a tag also reshuffles its siblings' budget shares, and a person
/// reading this wants "deleted a tag", not the bookkeeping behind it. Undo
/// reverses the whole group.
class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, ActionLog? log}) : _log = log;

  final ActionLog? _log;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  late final ActionLog _log = widget._log ?? ActionLog.instance;

  final _timestamp = DateFormat('d MMM, h:mm a');

  bool _isLoading = true;
  List<_HistoryEntry> _entries = const [];
  String? _busyActionId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final actions = await _log.recent();
    if (!mounted) return;
    setState(() {
      _entries = _group(actions);
      _isLoading = false;
    });
  }

  /// Collapses each batch into one row, keeping the newest-first order.
  static List<_HistoryEntry> _group(List<AgentAction> actions) {
    final entries = <_HistoryEntry>[];
    final batchIndex = <String, int>{};

    for (final action in actions) {
      final batchId = action.batchId;
      if (batchId == null) {
        entries.add(_HistoryEntry([action]));
        continue;
      }

      final existing = batchIndex[batchId];
      if (existing == null) {
        batchIndex[batchId] = entries.length;
        entries.add(_HistoryEntry([action]));
      } else {
        entries[existing].actions.add(action);
      }
    }

    return entries;
  }

  Future<void> _undo(_HistoryEntry entry) async {
    setState(() => _busyActionId = entry.leading.actionId);
    final result = await _log.undo(entry.leading.actionId);
    if (!mounted) return;
    setState(() => _busyActionId = null);

    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        content: Text(result.ok ? 'Undone' : result.refusal!),
      ),
    );

    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('History'), centerTitle: true),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _entries.isEmpty
          ? _EmptyHistory(theme: theme)
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: _entries.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final entry = _entries[index];
                  return _HistoryTile(
                    entry: entry,
                    timestamp: _timestamp,
                    isBusy: _busyActionId == entry.leading.actionId,
                    onUndo: () => _undo(entry),
                  );
                },
              ),
            ),
    );
  }
}

/// One row: a single action, or a batch shown as the action that led it.
class _HistoryEntry {
  _HistoryEntry(this.actions);

  final List<AgentAction> actions;

  /// Tools that only ever support another write. When a batch contains one
  /// of these and something else, the something else is what gets shown.
  static const _supporting = {
    'recompute_credit_score',
    'set_tag_shares',
    'move_tags',
    'create_person',
  };

  AgentAction get leading {
    for (final action in actions) {
      if (!_supporting.contains(action.toolName)) return action;
    }
    return actions.first;
  }

  bool get isUndone => actions.every((action) => action.isUndone);

  /// How many writes this row stands for, when it is more than one.
  int get writeCount => actions.length;
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({
    required this.entry,
    required this.timestamp,
    required this.isBusy,
    required this.onUndo,
  });

  final _HistoryEntry entry;
  final DateFormat timestamp;
  final bool isBusy;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final action = entry.leading;
    final undone = entry.isUndone;

    final subtitle = <String>[
      timestamp.format(action.createdAt),
      if (action.actor == ActionActor.agent) 'by the assistant',
      if (entry.writeCount > 1) '${entry.writeCount} changes',
    ].join(' · ');

    return ListTile(
      leading: Icon(
        _iconFor(action),
        color: undone
            ? theme.colorScheme.onSurfaceVariant
            : theme.colorScheme.primary,
      ),
      title: Text(
        action.summary,
        style: TextStyle(
          decoration: undone ? TextDecoration.lineThrough : null,
          color: undone ? theme.colorScheme.onSurfaceVariant : null,
        ),
      ),
      subtitle: Text(
        undone ? '$subtitle · undone' : subtitle,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: undone
          ? null
          : isBusy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : TextButton(onPressed: onUndo, child: const Text('Undo')),
    );
  }

  static IconData _iconFor(AgentAction action) {
    switch (action.kind) {
      case ActionKind.create:
        return Icons.add_circle_outline_rounded;
      case ActionKind.update:
        return Icons.edit_outlined;
      case ActionKind.delete:
        return Icons.delete_outline_rounded;
    }
  }
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory({required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.history_rounded,
              size: 48,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              'Nothing has changed yet',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              'Every change you or the assistant make shows up here, and '
              'can be undone from it.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
