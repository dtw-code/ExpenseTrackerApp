import 'package:expense_tracker/models/expense.dart';

class MonthCategoryKey {
  const MonthCategoryKey(this.year, this.month, this.category);

  final int year;
  final int month;
  final Category category;

  @override
  bool operator ==(Object other) {
    return other is MonthCategoryKey &&
        other.year == year &&
        other.month == month &&
        other.category == category;
  }

  @override
  int get hashCode => Object.hash(year, month, category);
}
