/// What left the device, recorded so the privacy screen can show it.
///
/// This is the only honest way to make the claim in the roadmap — "the
/// default payload is the snapshot plus tool results, not raw rows" — into
/// something a person can check for themselves. The record is built from the
/// body that was actually sent, not from what the code intended to send.
///
/// The key is never in it. The body carries no credential (it travels as a
/// header) but [SentRequest.record] masks the header values anyway and
/// scrubs the key out of the payload if it ever appears there. A screen
/// built to prove nothing leaks is the worst possible place to print one.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

/// One request, as it went out, plus what came back.
@immutable
class SentRequest {
  const SentRequest({
    required this.at,
    required this.endpoint,
    required this.model,
    required this.headers,
    required this.body,
    required this.byteCount,
    required this.toolNames,
    required this.dataCollectionDenied,
    this.inputTokens,
    this.outputTokens,
    this.cacheReadTokens,
    this.cacheWriteTokens,
    this.costUsd,
    this.stopReason,
    this.failure,
  });

  final DateTime at;
  final String endpoint;
  final String model;

  /// Header names with their values masked.
  final Map<String, String> headers;

  /// The request body, pretty-printed, with any credential scrubbed.
  final String body;

  /// Size of the body as sent, in bytes.
  final int byteCount;

  /// Which tool definitions went with it.
  final List<String> toolNames;

  /// Whether the request required providers that do not collect user data.
  final bool dataCollectionDenied;

  final int? inputTokens;
  final int? outputTokens;
  final int? cacheReadTokens;
  final int? cacheWriteTokens;
  final double? costUsd;
  final String? stopReason;

  /// Set when the request did not come back with an answer.
  final String? failure;

  int get totalTokens => (inputTokens ?? 0) + (outputTokens ?? 0);

  bool get cacheHit => (cacheReadTokens ?? 0) > 0;

  /// Builds a record from the real body, masking as it goes.
  static SentRequest record({
    required DateTime at,
    required String endpoint,
    required String model,
    required Map<String, String> headers,
    required Map<String, Object?> body,
    required List<String> toolNames,
    required bool dataCollectionDenied,
    String? secret,
  }) {
    final raw = jsonEncode(body);
    final pretty = const JsonEncoder.withIndent('  ').convert(body);

    return SentRequest(
      at: at,
      endpoint: endpoint,
      model: model,
      headers: {
        for (final entry in headers.entries)
          entry.key: _maskHeader(entry.key, entry.value),
      },
      body: _scrub(pretty, secret),
      byteCount: utf8.encode(raw).length,
      toolNames: List.unmodifiable(toolNames),
      dataCollectionDenied: dataCollectionDenied,
    );
  }

  SentRequest withResult({
    int? inputTokens,
    int? outputTokens,
    int? cacheReadTokens,
    int? cacheWriteTokens,
    double? costUsd,
    String? stopReason,
    String? failure,
  }) {
    return SentRequest(
      at: at,
      endpoint: endpoint,
      model: model,
      headers: headers,
      body: body,
      byteCount: byteCount,
      toolNames: toolNames,
      dataCollectionDenied: dataCollectionDenied,
      inputTokens: inputTokens ?? this.inputTokens,
      outputTokens: outputTokens ?? this.outputTokens,
      cacheReadTokens: cacheReadTokens ?? this.cacheReadTokens,
      cacheWriteTokens: cacheWriteTokens ?? this.cacheWriteTokens,
      costUsd: costUsd ?? this.costUsd,
      stopReason: stopReason ?? this.stopReason,
      failure: failure ?? this.failure,
    );
  }

  /// Anything that authenticates is shown by name only.
  static String _maskHeader(String name, String value) {
    const sensitive = {'authorization', 'x-api-key', 'cookie'};
    if (sensitive.contains(name.toLowerCase())) return '••••••••';
    return value;
  }

  /// Belt and braces: if a key ever reaches the payload, it does not reach
  /// the screen.
  static String _scrub(String text, String? secret) {
    if (secret == null || secret.trim().length < 8) return text;
    return text.replaceAll(secret.trim(), '••••••••');
  }
}

/// The recent requests, newest first, held in memory only.
///
/// Deliberately not persisted: a durable copy of every payload would be a
/// new place for the user's finances to sit, which is the opposite of the
/// point. It resets when the app does, and the screen says so.
class RequestLog extends ChangeNotifier {
  RequestLog({this.capacity = 20});

  static final RequestLog instance = RequestLog();

  final int capacity;
  final List<SentRequest> _entries = [];

  List<SentRequest> get entries => List.unmodifiable(_entries);

  SentRequest? get last => _entries.isEmpty ? null : _entries.first;

  bool get isEmpty => _entries.isEmpty;

  /// Total spend across what is still in memory.
  double get costSoFar =>
      _entries.fold<double>(0, (sum, entry) => sum + (entry.costUsd ?? 0));

  void add(SentRequest request) {
    _entries.insert(0, request);
    while (_entries.length > capacity) {
      _entries.removeLast();
    }
    notifyListeners();
  }

  /// Replaces the newest entry, once the response has been read.
  void completeLast(SentRequest request) {
    if (_entries.isEmpty) {
      add(request);
      return;
    }
    _entries[0] = request;
    notifyListeners();
  }

  void clear() {
    _entries.clear();
    notifyListeners();
  }
}
