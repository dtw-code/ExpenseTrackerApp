import 'package:flutter/material.dart';

import 'package:expense_tracker/app.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/services/no_expense_reminder_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final repository = ExpenseRepository();
  final loanRepository = LoanRepository();

  await NoExpenseReminderService.instance.initialize();
  await NoExpenseReminderService.instance.scheduleNoExpenseReminderIfNeeded(
    repository: repository,
  );

  runApp(
    ExpenseTrackerApp(
      repository: repository,
      loanRepository: loanRepository,
    ),
  );
}
