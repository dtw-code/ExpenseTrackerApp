/// Reads the figures, asks [planNudges] what to say, and delivers it.
///
/// The thinking is in the planner; this is the part that has to touch a
/// database and a platform plugin, kept as thin as it can be so that the
/// untestable half is also the uninteresting half.
library;

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart'
    show DbSettingsStore, SettingsStore;
import 'package:expense_tracker/services/money_model.dart';
import 'package:expense_tracker/services/nudges/nudge.dart';
import 'package:expense_tracker/services/nudges/nudge_planner.dart';

/// Which nudges the user has allowed. Absent means off, for all of them.
class NudgeSettings {
  NudgeSettings({SettingsStore? store}) : _store = store ?? DbSettingsStore();

  final SettingsStore _store;

  Future<bool> isOn(NudgeKind kind) async =>
      await _store.read(kind.settingKey) == 'true';

  Future<void> setOn(NudgeKind kind, bool value) =>
      _store.write(kind.settingKey, value.toString());

  Future<Set<NudgeKind>> enabled() async {
    final on = <NudgeKind>{};
    for (final kind in NudgeKind.values) {
      if (await isOn(kind)) on.add(kind);
    }
    return on;
  }
}

/// Where a composed notification goes.
///
/// An interface because the real one is a platform plugin, and because a
/// test of "what would be scheduled over a week" should not need one.
abstract class NudgeDelivery {
  /// Clears every notification this layer owns, and nothing else's.
  Future<void> cancelAll();

  Future<void> schedule(Nudge nudge);

  /// Shows one immediately — the settings screen's "send now".
  Future<void> show(Nudge nudge);
}

/// Remembers what it was asked to do. Used by tests, and by the settings
/// screen when the plugin is not available.
class RecordedNudgeDelivery implements NudgeDelivery {
  final List<Nudge> scheduled = [];
  final List<Nudge> shown = [];
  int cancellations = 0;

  @override
  Future<void> cancelAll() async {
    cancellations++;
    scheduled.clear();
  }

  @override
  Future<void> schedule(Nudge nudge) async => scheduled.add(nudge);

  @override
  Future<void> show(Nudge nudge) async => shown.add(nudge);
}

class NudgeService {
  NudgeService({
    NudgeSettings? settings,
    NudgeDelivery? delivery,
    MoneyModel? money,
    ExpenseRepository? expenses,
    CategoryRepository? categories,
    LoanDb? loans,
    DateTime Function()? clock,
  }) : _settings = settings ?? NudgeSettings(),
       _delivery = delivery ?? RecordedNudgeDelivery(),
       _money = money ?? MoneyModel(),
       _expenses = expenses ?? ExpenseRepository(),
       _categories = categories ?? CategoryRepository(),
       _loans = loans ?? LoanDb.instance,
       _clock = clock ?? DateTime.now;

  final NudgeSettings _settings;
  final NudgeDelivery _delivery;
  final MoneyModel _money;
  final ExpenseRepository _expenses;
  final CategoryRepository _categories;
  final LoanDb _loans;
  final DateTime Function() _clock;

  NudgeSettings get settings => _settings;

  /// Re-plans everything and schedules it.
  ///
  /// Safe to call as often as anything changes: each kind has one id, so
  /// scheduling again replaces what was there rather than adding to it.
  Future<List<Nudge>> sync() async {
    final enabled = await _settings.enabled();
    await _delivery.cancelAll();
    if (enabled.isEmpty) return const [];

    final now = _clock();
    final planned = planNudges(
      now: now,
      enabled: enabled,
      data: await readData(now),
    );

    for (final nudge in planned) {
      await _delivery.schedule(nudge);
    }
    return planned;
  }

  /// Sends one now, as it would read. Returns null when there is nothing
  /// to say — which is itself the useful answer on a settings screen.
  Future<Nudge?> fireNow(NudgeKind kind) async {
    final now = _clock();
    final nudge = composeNow(kind: kind, now: now, data: await readData(now));
    if (nudge == null) return null;
    await _delivery.show(nudge);
    return nudge;
  }

  /// Everything the planner is allowed to know, read once.
  Future<NudgeData> readData(DateTime now) async {
    final money = await _money.load(now: now);
    final catalog = await _categories.loadCatalog();

    final openLends = [
      for (final loan in await _loans.getLoans(pendingOnly: true))
        if (loan.type == LoanType.lend) loan,
    ];

    final systemTagId = catalog.systemTag?.tagId;
    final all = await _expenses.loadAllExpenses();
    final unfiled = systemTagId == null
        ? 0
        : all
              .where(
                (expense) =>
                    expense.sourceType != null && expense.tagId == systemTagId,
              )
              .length;

    // Weeks run Monday to Sunday, and "this week" ends now rather than on
    // Sunday: a review on Sunday evening is about the week just had.
    final today = DateTime(now.year, now.month, now.day);
    final thisMonday = today.subtract(Duration(days: today.weekday - 1));
    final lastMonday = thisMonday.subtract(const Duration(days: 7));

    Map<String, double> byGroup(DateTime from, DateTime to) {
      final totals = <String, double>{};
      for (final expense in all) {
        final day = DateTime(
          expense.date.year,
          expense.date.month,
          expense.date.day,
        );
        if (day.isBefore(from) || !day.isBefore(to)) continue;
        final group = catalog.groupOfTag(expense.tagId);
        final name = group?.name ?? 'Everything else';
        totals[name] = (totals[name] ?? 0) + expense.amount;
      }
      return totals;
    }

    return NudgeData(
      money: money,
      openLends: openLends,
      unreviewedImports: unfiled,
      thisWeekByGroup: byGroup(thisMonday, today.add(const Duration(days: 1))),
      lastWeekByGroup: byGroup(lastMonday, thisMonday),
    );
  }
}
