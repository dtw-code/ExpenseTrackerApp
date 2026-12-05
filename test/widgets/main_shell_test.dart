import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/data/recurring_expense_repository.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/widgets/chat/ask_page.dart';
import 'package:expense_tracker/widgets/common/ai_orb.dart';
import 'package:expense_tracker/widgets/common/ask_orb_button.dart';
import 'package:expense_tracker/widgets/main_shell.dart';

/// V2's claim: Ask left the navigation bar for the orb.
///
/// Two things make this awkward to stand up, and both are worth knowing
/// before editing it. The screens reach the database through objects they
/// build themselves — `MoneyModel` makes its own `CategoryRepository` —
/// so stubbing the injected repositories is not enough and a real FFI
/// database is needed. And FFI queries do not complete under `testWidgets`'
/// fake clock, so the first frames are pumped inside `runAsync`, where time
/// is real. The stubs stay anyway, to keep the screens from loading
/// anything worth rendering.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('main_shell');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
  });

  tearDown(() async {
    await ExpenseDb.instance.close();
    // Windows keeps a handle on the file for a moment after closing; the
    // temp directory is not what the test is about.
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Left for the OS to clean up.
    }
  });

  Future<void> open(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: MainShell(
            repository: _StubExpenses(),
            loanRepository: _StubLoans(),
            recurringRepository: _StubRecurring(),
            categoryRepository: _StubCategories(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
    });
    // Not pumpAndSettle: the orb animates for as long as the shell is on
    // screen, which is the point of it.
    await tester.pump();
  }

  testWidgets('the navigation bar is down to the four areas', (tester) async {
    await open(tester);

    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));

    expect(bar.destinations, hasLength(4));
    for (final area in ['Expenses', 'Recurring', 'Lending', 'Overview']) {
      expect(find.text(area), findsOneWidget, reason: '$area is still a tab');
    }
  });

  testWidgets('Ask is no longer one of the tabs', (tester) async {
    await open(tester);

    expect(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Ask'),
      ),
      findsNothing,
    );
  });

  testWidgets('the orb is the way in instead', (tester) async {
    await open(tester);

    expect(find.byType(AskOrbButton), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AskOrbButton),
        matching: find.byType(AiOrb),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Ask is not built until the orb is tapped', (tester) async {
    await open(tester);

    expect(find.byType(AskPage), findsNothing);

    await tester.runAsync(() async {
      await tester.tap(find.byType(AskOrbButton));
      await tester.pump(const Duration(milliseconds: 400));
    });
    await tester.pump();

    expect(find.byType(AskPage), findsOneWidget);
  });

  testWidgets('Ask is pushed, so it comes with a way back', (tester) async {
    await open(tester);

    await tester.runAsync(() async {
      await tester.tap(find.byType(AskOrbButton));
      await tester.pump(const Duration(milliseconds: 400));
    });
    await tester.pump();

    // The back arrow is the reason Ask is pushed rather than made a fifth
    // page of the stack: its own app bar grows one for nothing.
    expect(find.byType(BackButton), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.byType(BackButton));
      await tester.pump(const Duration(milliseconds: 400));
    });
    await tester.pump();

    expect(find.byType(AskPage), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets('the orb stays reachable from every area', (tester) async {
    await open(tester);

    for (final area in ['Recurring', 'Lending', 'Overview', 'Expenses']) {
      await tester.runAsync(() async {
        await tester.tap(find.text(area));
        await tester.pump(const Duration(milliseconds: 300));
      });
      await tester.pump();

      expect(
        find.byType(AskOrbButton),
        findsOneWidget,
        reason: 'Ask applies to every area, so it cannot be hidden on $area',
      );
    }
  });
}

class _StubExpenses extends ExpenseRepository {
  @override
  Future<List<Expense>> loadMonthExpenses(DateTime month) async => [];

  @override
  Future<List<Expense>> loadAllExpenses() async => [];

  @override
  Future<List<DateTime>> loadAvailableMonths() async => [];
}

class _StubCategories extends CategoryRepository {
  @override
  Future<TagCatalog> loadCatalog() async =>
      TagCatalog(groups: const [], tags: const []);
}

class _StubLoans extends LoanRepository {
  @override
  Future<LoanBoardData> loadBoard(LoanFilter filter) async =>
      LoanBoardData.empty;
}

class _StubRecurring extends RecurringExpenseRepository {
  @override
  Future<RecurringBoardData> loadBoard(RecurringFilter filter) async =>
      RecurringBoardData.empty;
}
