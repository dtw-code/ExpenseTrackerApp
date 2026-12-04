import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

final uuid = Uuid();
final formatter = DateFormat('dd/MM/yy');

enum Category { food, travel, leisure, work }

const categoryicons = {
  Category.food: Icons.lunch_dining,
  Category.travel: Icons.flight_takeoff,
  Category.leisure: Icons.movie,
  Category.work: Icons.work,
};

class Expense {
  Expense({
    required this.title,
    required this.amount,
    required this.date,
    required this.category,
    required this.id,
    this.sourceType,
    this.sourceSender,
    this.sourceRef,
    this.sourceSmsTs,
    this.sourceFingerprint,
  });

  final String title;
  final double amount;
  final DateTime date;
  final String id;
  final Category category;

  // Metadata used for auto-import tracking and de-duplication.
  final String? sourceType;
  final String? sourceSender;
  final String? sourceRef;
  final int? sourceSmsTs;
  final String? sourceFingerprint;

  bool get isAutoImportedFromSms => sourceType == 'sms';
  bool get isAutoImportedFromNotification => sourceType == 'notification';

  String get formattedDate {
    return formatter.format(date);
  }

  Expense copyWith({
    String? id,
    String? title,
    double? amount,
    DateTime? date,
    Category? category,
    String? sourceType,
    String? sourceSender,
    String? sourceRef,
    int? sourceSmsTs,
    String? sourceFingerprint,
  }) {
    return Expense(
      id: id ?? this.id,
      title: title ?? this.title,
      amount: amount ?? this.amount,
      date: date ?? this.date,
      category: category ?? this.category,
      sourceType: sourceType ?? this.sourceType,
      sourceSender: sourceSender ?? this.sourceSender,
      sourceRef: sourceRef ?? this.sourceRef,
      sourceSmsTs: sourceSmsTs ?? this.sourceSmsTs,
      sourceFingerprint: sourceFingerprint ?? this.sourceFingerprint,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'title': title,
      'amount': amount,
      'date': date.toIso8601String(),
      'category': category.name,
      'source_type': sourceType,
      'source_sender': sourceSender,
      'source_ref': sourceRef,
      'source_sms_ts': sourceSmsTs,
      'source_fingerprint': sourceFingerprint,
    };
  }

  static Expense fromMap(Map<String, dynamic> map) {
    return Expense(
      id: map['id'] as String,
      title: map['title'] as String,
      amount: (map['amount'] as num).toDouble(),
      date: DateTime.parse(map['date'] as String),
      category: Category.values.firstWhere((c) => c.name == map['category']),
      sourceType: _nullableString(map['source_type']),
      sourceSender: _nullableString(map['source_sender']),
      sourceRef: _nullableString(map['source_ref']),
      sourceSmsTs: _nullableInt(map['source_sms_ts']),
      sourceFingerprint: _nullableString(map['source_fingerprint']),
    );
  }

  static String? _nullableString(dynamic value) {
    if (value is String && value.trim().isNotEmpty) {
      return value;
    }
    return null;
  }

  static int? _nullableInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}

class ExpenseBucket {
  ExpenseBucket({required this.category, required this.expenses});

  ExpenseBucket.forCategory(List<Expense> allExpenses, this.category)
    : expenses = allExpenses
          .where((expense) => expense.category == category)
          .toList();

  final Category category;
  final List<Expense> expenses;

  double get totalExpenses {
    var sum = 0.0;
    for (final expense in expenses) {
      sum += expense.amount;
    }
    return sum;
  }
}
