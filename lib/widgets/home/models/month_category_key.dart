/// Key for grouping expense totals by (year, month, subcategory).
class MonthCategoryKey {
  const MonthCategoryKey(this.year, this.month, this.groupId);

  final int year;
  final int month;
  final String groupId;

  @override
  bool operator ==(Object other) {
    return other is MonthCategoryKey &&
        other.year == year &&
        other.month == month &&
        other.groupId == groupId;
  }

  @override
  int get hashCode => Object.hash(year, month, groupId);
}
