import 'package:expense_tracker/models/expense.dart' show uuid;

/// Neutral starting credit score for a newly created person.
const int kDefaultCreditScore = 50;

/// Lowest / highest value a credit score can hold.
const int kMinCreditScore = 0;
const int kMaxCreditScore = 100;

/// A counterparty in a borrow/lend transaction.
///
/// Stored in the `people` table. [nameKey] is a normalised (lower-cased,
/// whitespace-collapsed) copy of [name] and is kept unique so the same person
/// is never created twice from slightly different spellings.
class Person {
  Person({
    required this.personId,
    required this.name,
    this.creditScore = kDefaultCreditScore,
  });

  final String personId;
  final String name;
  final int creditScore;

  String get nameKey => normalizeName(name);

  Person copyWith({String? personId, String? name, int? creditScore}) {
    return Person(
      personId: personId ?? this.personId,
      name: name ?? this.name,
      creditScore: creditScore ?? this.creditScore,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'person_id': personId,
      'name': name,
      'name_key': nameKey,
      'credit_score': creditScore,
    };
  }

  static Person fromMap(Map<String, dynamic> map) {
    return Person(
      personId: map['person_id'] as String,
      name: map['name'] as String,
      creditScore: (map['credit_score'] as num?)?.toInt() ?? kDefaultCreditScore,
    );
  }

  /// Creates a person with a fresh id.
  static Person create(String name) {
    return Person(personId: uuid.v4(), name: name.trim());
  }

  /// Normalised key used for duplicate detection.
  static String normalizeName(String name) {
    return name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  /// Clamps a raw score into the supported range.
  static int clampScore(int score) {
    if (score < kMinCreditScore) return kMinCreditScore;
    if (score > kMaxCreditScore) return kMaxCreditScore;
    return score;
  }
}
