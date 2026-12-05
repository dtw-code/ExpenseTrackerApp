import 'package:flutter/material.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/data/recurring_expense_repository.dart';
import 'package:expense_tracker/widgets/chat/ask_page.dart';
import 'package:expense_tracker/widgets/common/ask_orb_button.dart';
import 'package:expense_tracker/widgets/expenses.dart';
import 'package:expense_tracker/widgets/home/home_page.dart';
import 'package:expense_tracker/widgets/loans/loans_page.dart';
import 'package:expense_tracker/widgets/recurring/recurring_page.dart';

/// Bottom-navigation shell.
///
/// The areas used day to day each get a tab, which keeps the app bars free
/// for the actions that belong to the screen in front of you. Ask is not
/// one of them: it is not an area of the app but a thing you do to any of
/// them, so it sits under the thumb as a floating button rather than
/// competing with Expenses for a slot. The orb is there to make it
/// identifiable as the AI without a label, which is also why the button
/// carries no text.
class MainShell extends StatefulWidget {
  const MainShell({
    super.key,
    required this.repository,
    required this.loanRepository,
    required this.recurringRepository,
    required this.categoryRepository,
  });

  final ExpenseRepository repository;
  final LoanRepository loanRepository;
  final RecurringExpenseRepository recurringRepository;
  final CategoryRepository categoryRepository;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final pages = [
      Expenses(
        repository: widget.repository,
        categoryRepository: widget.categoryRepository,
        month: DateTime.now(),
      ),
      RecurringPage(repository: widget.recurringRepository),
      LoansPage(repository: widget.loanRepository),
      HomePage(
        repository: widget.repository,
        categoryRepository: widget.categoryRepository,
      ),
    ];

    return Scaffold(
      body: IndexedStack(index: _index, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (index) => setState(() => _index = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long_rounded),
            label: 'Expenses',
          ),
          NavigationDestination(
            icon: Icon(Icons.event_repeat_outlined),
            selectedIcon: Icon(Icons.event_repeat_rounded),
            label: 'Recurring',
          ),
          NavigationDestination(
            icon: Icon(Icons.handshake_outlined),
            selectedIcon: Icon(Icons.handshake_rounded),
            label: 'Lending',
          ),
          NavigationDestination(
            icon: Icon(Icons.insights_outlined),
            selectedIcon: Icon(Icons.insights_rounded),
            label: 'Overview',
          ),
        ],
      ),
      floatingActionButton: AskOrbButton(onPressed: () => _openAsk(context)),
    );
  }

  /// Ask arrives as a pushed route rather than as a tab.
  ///
  /// That is what gives its app bar a back arrow for nothing, and it keeps
  /// the conversation off the screen — and out of memory — until somebody
  /// asks for it.
  void _openAsk(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (context) => const AskPage()),
    );
  }
}
