import 'package:flutter/material.dart';

import 'package:expense_tracker/app.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/data/recurring_expense_repository.dart';
import 'package:expense_tracker/services/no_expense_reminder_service.dart';
import 'package:expense_tracker/services/nudges/local_nudge_delivery.dart';
import 'package:expense_tracker/services/nudges/nudge_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final repository = ExpenseRepository();
  final loanRepository = LoanRepository();
  final recurringRepository = RecurringExpenseRepository();
  final categoryRepository = CategoryRepository();

  await NoExpenseReminderService.instance.initialize();
  await NoExpenseReminderService.instance.scheduleNoExpenseReminderIfNeeded(
    repository: repository,
  );

  // Feature: Re-arm the day-before reminders for recurring bills on launch.
  await recurringRepository.syncRemindersFromStorage();

  // C10: re-plan the summaries from today's figures. With every switch off
  // — which is how they start — this cancels what it owns and returns.
  await NudgeService(delivery: LocalNudgeDelivery.instance).sync();

  runApp(
    ExpenseTrackerApp(
      repository: repository,
      loanRepository: loanRepository,
      recurringRepository: recurringRepository,
      categoryRepository: categoryRepository,
    ),
  );
}
