/// What the app may say first, and when.
///
/// Six kinds, each with one notification id for all time. That is what
/// makes re-scheduling idempotent: planning the morning digest again
/// replaces the one already scheduled rather than adding a second. Two
/// loans past due are therefore one notification, which is the better
/// notification anyway.
library;

enum NudgeKind {
  morningDigest,
  weeklyReview,
  loanDue,
  budgetBreach,
  importsWaiting,
  monthEnd,
}

extension NudgeKindDetail on NudgeKind {
  /// The notification id. The recurring reminders own 20000–40000; these
  /// start where those stop.
  int get notificationId => switch (this) {
    NudgeKind.morningDigest => 40001,
    NudgeKind.weeklyReview => 40002,
    NudgeKind.loanDue => 40003,
    NudgeKind.budgetBreach => 40004,
    NudgeKind.importsWaiting => 40005,
    NudgeKind.monthEnd => 40006,
  };

  /// Where the switch is kept. Absent means off.
  String get settingKey => 'nudge.$name';

  /// What the settings screen calls it.
  String get label => switch (this) {
    NudgeKind.morningDigest => 'Morning summary',
    NudgeKind.weeklyReview => 'Weekly review',
    NudgeKind.loanDue => 'Loan reminders',
    NudgeKind.budgetBreach => 'Budget warnings',
    NudgeKind.importsWaiting => 'Unfiled imports',
    NudgeKind.monthEnd => 'Month end',
  };

  /// What it will actually do, in the words of someone deciding whether to
  /// allow it.
  String get describedAs => switch (this) {
    NudgeKind.morningDigest =>
      'Once each morning: what is left to spend today, and anything due.',
    NudgeKind.weeklyReview =>
      'Sunday evening: where the week went, and one thing worth changing.',
    NudgeKind.loanDue =>
      'When money you lent is past its date: did they pay you back?',
    NudgeKind.budgetBreach =>
      'When a subcategory has gone past its budget, or is on course to.',
    NudgeKind.importsWaiting =>
      'When imported expenses have been sitting unfiled.',
    NudgeKind.monthEnd =>
      'On the last day of the month: how the month finished.',
  };
}

/// One notification, composed and ready to schedule.
class Nudge {
  const Nudge({
    required this.kind,
    required this.title,
    required this.body,
    required this.when,
  });

  final NudgeKind kind;
  final String title;
  final String body;

  /// When it should appear, in local time. Always in the future at the
  /// moment it was planned.
  final DateTime when;

  int get id => kind.notificationId;

  @override
  String toString() => '${kind.name} at $when: $title — $body';
}
