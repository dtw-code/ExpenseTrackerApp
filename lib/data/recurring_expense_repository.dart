import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/action_log.dart';
import 'package:expense_tracker/services/recurring_reminder_service.dart';

/// Which entries the recurring expenses screen is showing.
enum RecurringFilter { pending, paid, all }

/// Everything the recurring expenses screen needs for one render.
class RecurringBoardData {
  const RecurringBoardData({
    required this.entries,
    required this.summary,
    required this.hasAny,
    required this.hasAnyPending,
  });

  final List<RecurringExpense> entries;
  final RecurringSummary summary;
  final bool hasAny;
  final bool hasAnyPending;

  static const RecurringBoardData empty = RecurringBoardData(
    entries: [],
    summary: RecurringSummary.empty,
    hasAny: false,
    hasAnyPending: false,
  );
}

/// Single entry point the UI uses for recurring bills.
///
/// Every write re-syncs the day-before reminders, so the scheduled
/// notifications always match what is stored.
class RecurringExpenseRepository {
  RecurringExpenseRepository({
    RecurringExpenseDb? db,
    RecurringReminderService? reminders,
    ActionLog? log,
  }) : _db = db ?? RecurringExpenseDb.instance,
       _reminders = reminders ?? RecurringReminderService.instance,
       _log = log ?? ActionLog.instance;

  final ActionLog _log;

  final RecurringExpenseDb _db;
  final RecurringReminderService _reminders;

  Future<RecurringBoardData> loadBoard(RecurringFilter filter) async {
    final all = await _rollElapsedCycles();

    final entries = switch (filter) {
      RecurringFilter.pending => all.where((e) => e.isPending).toList(),
      RecurringFilter.paid => all.where((e) => !e.isPending).toList(),
      RecurringFilter.all => all,
    };

    return RecurringBoardData(
      entries: entries,
      summary: RecurringSummary.fromEntries(all),
      hasAny: all.isNotEmpty,
      hasAnyPending: all.any((entry) => entry.isPending),
    );
  }

  /// Moves paid entries whose due date has passed on to their next cycle.
  Future<List<RecurringExpense>> _rollElapsedCycles() async {
    final all = await _db.getAll();
    final rolled = <RecurringExpense>[];
    var changed = false;

    for (final entry in all) {
      final next = entry.rolledForward();
      if (!identical(next, entry)) {
        // Housekeeping at app start, not something the user did, so it is
        // deliberately not logged: a history full of calendar arithmetic
        // would bury the entries that can actually be undone.
        await _db.update(next);
        changed = true;
      }
      rolled.add(next);
    }

    rolled.sort((a, b) => a.dueDate.compareTo(b.dueDate));
    if (changed) await _syncReminders(rolled);
    return rolled;
  }

  Future<RecurringExpense> create({
    required String name,
    required double amount,
    required DateTime dueDate,
    required bool isMonthly,
    bool isExpense = true,
  }) async {
    final entry = RecurringExpense.create(
      name: name,
      amount: amount,
      dueDate: dueDate,
      isMonthly: isMonthly,
      isExpense: isExpense,
    );

    await _log.record(
      toolName: 'create_recurring',
      summary: '${entry.isExpense ? 'Added bill' : 'Added income'} '
          '"${entry.name}" for ${rupees(entry.amount)}',
      table: ActionLog.tableRecurring,
      ids: [entry.id],
      mutate: (txn) => _db.insert(entry, executor: txn),
    );
    await _syncReminders();
    return entry;
  }

  Future<RecurringExpense> update(RecurringExpense entry) async {
    await _log.record(
      toolName: 'update_recurring',
      summary: 'Edited "${entry.name}"',
      table: ActionLog.tableRecurring,
      ids: [entry.id],
      mutate: (txn) => _db.update(entry, executor: txn),
    );
    await _syncReminders();
    return entry;
  }

  /// Marks the current due date as paid; the entry rolls to the next cycle
  /// once that date passes.
  Future<RecurringExpense> markPaid(RecurringExpense entry) async {
    final paid = entry.copyWith(
      isPending: false,
      lastPaidDate: DateTime.now(),
    );
    await _log.record(
      toolName: 'settle_recurring',
      summary: '"${entry.name}" marked ${entry.settledLabel.toLowerCase()}',
      table: ActionLog.tableRecurring,
      ids: [entry.id],
      mutate: (txn) => _db.update(paid, executor: txn),
    );
    await _syncReminders();
    return paid;
  }

  /// Undo of [markPaid].
  Future<RecurringExpense> markPending(RecurringExpense entry) async {
    final pending = entry.copyWith(isPending: true);
    await _log.record(
      toolName: 'unsettle_recurring',
      summary: '"${entry.name}" back to pending',
      table: ActionLog.tableRecurring,
      ids: [entry.id],
      mutate: (txn) => _db.update(pending, executor: txn),
    );
    await _syncReminders();
    return pending;
  }

  Future<void> delete(RecurringExpense entry) async {
    await _log.record(
      toolName: 'delete_recurring',
      summary: 'Deleted "${entry.name}" (${rupees(entry.amount)})',
      table: ActionLog.tableRecurring,
      ids: [entry.id],
      mutate: (txn) => _db.delete(entry.id, executor: txn),
    );
    await _syncReminders();
  }

  /// Re-inserts a deleted entry, for the undo snackbar. Logged as its own
  /// action; see [ExpenseRepository.insertExpense] for why.
  Future<void> restore(RecurringExpense entry) async {
    await _log.record(
      toolName: 'restore_recurring',
      summary: 'Restored "${entry.name}" (${rupees(entry.amount)})',
      table: ActionLog.tableRecurring,
      ids: [entry.id],
      mutate: (txn) => _db.insert(entry, executor: txn),
    );
    await _syncReminders();
  }

  /// Re-schedules reminders from the stored list; called at app start.
  Future<void> syncRemindersFromStorage() async {
    await _rollElapsedCycles();
    await _syncReminders();
  }

  Future<void> _syncReminders([List<RecurringExpense>? entries]) async {
    final list = entries ?? await _db.getAll();
    await _reminders.syncReminders(list);
  }
}
