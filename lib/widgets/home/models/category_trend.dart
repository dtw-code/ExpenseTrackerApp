class CategoryTrend {
  const CategoryTrend({
    required this.current,
    required this.historicalAverageTillToday,
    required this.targetTillToday,
  });

  final double current;
  final double historicalAverageTillToday;
  final double targetTillToday;

  double get vsHistoryPercent {
    if (historicalAverageTillToday <= 0) return 0;
    return (current - historicalAverageTillToday) / historicalAverageTillToday;
  }

  double get vsTargetPercent {
    if (targetTillToday <= 0) return 0;
    return (current - targetTillToday) / targetTillToday;
  }

  static CategoryTrend empty() {
    return const CategoryTrend(
      current: 0,
      historicalAverageTillToday: 0,
      targetTillToday: 0,
    );
  }
}
