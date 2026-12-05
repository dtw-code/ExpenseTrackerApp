/// Does every figure in an answer come from a tool?
///
/// "Never invent a number" is a line in the system prompt, and a line in a
/// prompt is a hope. This is the check: pull every figure out of the answer,
/// pull every number out of the tool results that turn produced, and name
/// the ones that do not match. The eval asserts it across the whole set,
/// and the chat screen can flag a turn that fails it.
///
/// It is a net, not a proof. The exemptions below are the places where a
/// digit in an answer legitimately has no tool result behind it — dates,
/// ordinals, years — and each one is a small hole in the net. A figure that
/// slips through is a false pass; a date mistaken for a figure would be a
/// false alarm, which is worse, because an alarm nobody believes gets
/// switched off.
library;

import 'dart:convert';

/// One figure found in an answer.
class AnswerFigure {
  const AnswerFigure({
    required this.text,
    required this.value,
    required this.offset,
  });

  /// As written, e.g. `1,23,456.50`.
  final String text;

  final double value;

  /// Where it starts in the answer, so a caller can show it in context.
  final int offset;

  @override
  String toString() => text;
}

class GroundingReport {
  const GroundingReport({
    required this.figures,
    required this.ungrounded,
    required this.exempt,
  });

  /// Every figure considered.
  final List<AnswerFigure> figures;

  /// The ones no tool result accounts for.
  final List<AnswerFigure> ungrounded;

  /// The ones skipped as dates, years or ordinals.
  final List<AnswerFigure> exempt;

  bool get isGrounded => ungrounded.isEmpty;

  /// For a test failure message, or a debug badge.
  String describe() {
    if (isGrounded) {
      return 'All ${figures.length} figures are grounded.';
    }
    final names = ungrounded.map((figure) => figure.text).join(', ');
    return 'Not in any tool result: $names';
  }
}

const _monthWords = [
  'january',
  'february',
  'march',
  'april',
  'may',
  'june',
  'july',
  'august',
  'september',
  'october',
  'november',
  'december',
  'jan',
  'feb',
  'mar',
  'apr',
  'jun',
  'jul',
  'aug',
  'sep',
  'sept',
  'oct',
  'nov',
  'dec',
];

/// Numbers written in English that the model may use instead of digits.
/// These are not checked — "a couple of subscriptions" is prose, not a
/// figure — and are listed only to say the omission is deliberate.
const spelledOutNumbersAreNotChecked = true;

final _figurePattern = RegExp(
  // An optional rupee marker, then digits with Indian or Western grouping.
  r'(?:₹\s*|rs\.?\s*)?(\d{1,3}(?:,\d{2,3})+(?:\.\d+)?|\d+(?:\.\d+)?)',
  caseSensitive: false,
);

final _isoDatePattern = RegExp(r'\d{4}-\d{2}(?:-\d{2})?');
final _ordinalPattern = RegExp(r'\d+(?:st|nd|rd|th)\b', caseSensitive: false);

/// Pulls every figure out of an answer, marking the exempt ones.
({List<AnswerFigure> figures, List<AnswerFigure> exempt}) figuresIn(
  String answer,
) {
  final figures = <AnswerFigure>[];
  final exempt = <AnswerFigure>[];

  final isoSpans = _isoDatePattern
      .allMatches(answer)
      .map((match) => (match.start, match.end))
      .toList();
  final ordinalSpans = _ordinalPattern
      .allMatches(answer)
      .map((match) => (match.start, match.end))
      .toList();

  for (final match in _figurePattern.allMatches(answer)) {
    final raw = match.group(1)!;
    final value = double.tryParse(raw.replaceAll(',', ''));
    if (value == null) continue;

    // The digits, not the rupee marker in front of them: a caller showing
    // the figure in context wants to point at the number.
    final start = match.end - raw.length;
    final figure = AnswerFigure(text: raw, value: value, offset: start);

    final insideIso = isoSpans.any(
      (span) => start >= span.$1 && start < span.$2,
    );
    final insideOrdinal = ordinalSpans.any(
      (span) => start >= span.$1 && start < span.$2,
    );

    if (insideIso || insideOrdinal || _looksLikeDate(answer, match)) {
      exempt.add(figure);
      continue;
    }

    figures.add(figure);
  }

  return (figures: figures, exempt: exempt);
}

/// A day beside a month name, or a bare year with no money marker.
bool _looksLikeDate(String answer, RegExpMatch match) {
  final lower = answer.toLowerCase();
  final matched = match.group(0)!.toLowerCase();
  final hasMoneyMarker = matched.startsWith('₹') || matched.startsWith('rs');
  if (hasMoneyMarker) return false;

  final before = lower.substring(
    (match.start - 12).clamp(0, lower.length),
    match.start,
  );
  final after = lower.substring(
    match.end,
    (match.end + 12).clamp(0, lower.length),
  );

  for (final month in _monthWords) {
    if (before.contains(month) || after.contains(month)) return true;
  }

  final value = double.tryParse(match.group(1)!.replaceAll(',', ''));
  final isYearShaped =
      value != null &&
      value >= 1990 &&
      value <= 2100 &&
      !match.group(1)!.contains('.') &&
      !match.group(1)!.contains(',');
  if (isYearShaped) {
    // A year is a year unless the sentence is clearly about money.
    const moneyWords = ['₹', 'rupee', 'spent', 'budget', 'cost', 'total'];
    final window = '$before$after';
    if (!moneyWords.any(window.contains)) return true;
  }

  return false;
}

/// Every number a tool handed back, flattened.
Set<double> numbersIn(Iterable<String> toolResultsJson) {
  final found = <double>{};
  for (final json in toolResultsJson) {
    if (json.trim().isEmpty) continue;
    try {
      _collect(jsonDecode(json), found);
    } on FormatException {
      // Not JSON: fall back to scraping digits out of it, which is still
      // better than declaring every figure ungrounded.
      for (final match in _figurePattern.allMatches(json)) {
        final value = double.tryParse(match.group(1)!.replaceAll(',', ''));
        if (value != null) found.add(value);
      }
    }
  }
  return found;
}

void _collect(Object? node, Set<double> into) {
  if (node is num) {
    into.add(node.toDouble());
  } else if (node is String) {
    final direct = double.tryParse(node);
    if (direct != null) {
      into.add(direct);
      return;
    }
    // Figures embedded in a string, e.g. "5 days" or a formatted amount.
    for (final match in _figurePattern.allMatches(node)) {
      final value = double.tryParse(match.group(1)!.replaceAll(',', ''));
      if (value != null) into.add(value);
    }
  } else if (node is List) {
    for (final child in node) {
      _collect(child, into);
    }
  } else if (node is Map) {
    for (final child in node.values) {
      _collect(child, into);
    }
  }
}

/// Checks an answer against the results of the turn that produced it.
///
/// [tolerance] allows for the model rounding a figure for readability:
/// ₹1,199.50 reported as ₹1,200 is grounded, ₹1,250 is not.
GroundingReport checkGrounding(
  String answer,
  Iterable<String> toolResultsJson, {
  double tolerance = 0.51,
}) {
  final extracted = figuresIn(answer);
  final results = numbersIn(toolResultsJson);
  final ungrounded = <AnswerFigure>[];

  for (final figure in extracted.figures) {
    if (_matches(figure.value, results, tolerance)) continue;
    ungrounded.add(figure);
  }

  return GroundingReport(
    figures: extracted.figures,
    ungrounded: ungrounded,
    exempt: extracted.exempt,
  );
}

bool _matches(double value, Set<double> results, double tolerance) {
  for (final result in results) {
    if ((value - result).abs() <= tolerance) return true;
    // Rounded to the nearest rupee, which is how a figure gets quoted in a
    // sentence. Nothing coarser: ₹8,500 standing in for ₹8,450.50 is a
    // different number to the person reading it, and letting that pass
    // would hide exactly the kind of drift this check is for.
    if (value == result.roundToDouble()) return true;
  }
  return false;
}
