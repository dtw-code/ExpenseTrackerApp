import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

final uuid = Uuid();
final formatter = DateFormat('dd/MM/yy');

/// Tag id used when an expense has no tag yet — auto-imported rows and any
/// data migrated from the old fixed category enum land here.
const String kFallbackTagId = 'tag_other';

class Expense {
  Expense({
    required this.title,
    required this.amount,
    required this.date,
    required this.tagId,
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

  /// References `expense_tags.tag_id`; see [TagCatalog] for the label/icon.
  final String tagId;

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
    String? tagId,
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
      tagId: tagId ?? this.tagId,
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
      'tag_id': tagId,
      // Legacy column kept NOT NULL by the original schema; mirrors tag_id.
      'category': tagId,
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
      tagId: _nullableString(map['tag_id']) ?? kFallbackTagId,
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

/// Expenses grouped under one subcategory, for the charts.
class ExpenseBucket {
  ExpenseBucket({required this.label, required this.expenses, this.icon});

  final String label;
  final IconData? icon;
  final List<Expense> expenses;

  double get totalExpenses {
    var sum = 0.0;
    for (final expense in expenses) {
      sum += expense.amount;
    }
    return sum;
  }
}
