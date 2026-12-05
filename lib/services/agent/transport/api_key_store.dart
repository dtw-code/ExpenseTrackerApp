/// Custody of the user's OpenRouter key, and the one call that checks it.
///
/// The key is the user's own: they paste it at setup, it is billed to their
/// account, and nothing is shipped in the APK. It lives in the Android
/// Keystore by way of `flutter_secure_storage`, never in `SharedPreferences`,
/// and it is masked everywhere it could be displayed or logged.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Where the key is kept. An interface so a test never touches the keychain.
abstract class SecretStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

class KeychainSecretStore implements SecretStore {
  const KeychainSecretStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const _slot = 'openrouter_api_key';

  @override
  Future<String?> read() => _storage.read(key: _slot);

  @override
  Future<void> write(String value) => _storage.write(key: _slot, value: value);

  @override
  Future<void> delete() => _storage.delete(key: _slot);
}

/// An in-memory store, for tests and for a device with no keychain.
class MemorySecretStore implements SecretStore {
  String? _value;

  @override
  Future<String?> read() async => _value;

  @override
  Future<void> write(String value) async => _value = value;

  @override
  Future<void> delete() async => _value = null;
}

/// How a key check turned out.
enum KeyCheck {
  /// The key works. [KeyCheckResult.status] describes it.
  ok,

  /// The key is not usable: wrong, revoked, or mistyped.
  invalid,

  /// Too many checks from this address. The key may be perfectly good —
  /// retry, do not reject it.
  rateLimited,

  /// The device could not reach OpenRouter at all. Says nothing about the
  /// key.
  offline,
}

/// What `GET /api/v1/key` reports about the key the user pasted.
class KeyStatus {
  const KeyStatus({
    required this.label,
    required this.limit,
    required this.limitRemaining,
    required this.limitReset,
    required this.usage,
  });

  /// The name the user gave the key on OpenRouter.
  final String? label;

  /// Credit limit in dollars, or null when the key has none.
  final double? limit;

  /// Credits left, or null when the key is unlimited.
  final double? limitRemaining;

  /// How the limit resets — "weekly", for instance — or null when it never
  /// does.
  final String? limitReset;

  /// All-time credits spent on this key.
  final double usage;

  /// No limit at all, which means this app could spend the user's whole
  /// balance. The setup screen says so out loud.
  bool get isUnlimited => limit == null;

  static KeyStatus fromJson(Map<String, Object?> body) {
    // Everything of interest sits under a `data` wrapper.
    final data = (body['data'] as Map?)?.cast<String, Object?>() ?? const {};
    double? number(Object? value) =>
        value == null ? null : (value as num).toDouble();

    return KeyStatus(
      label: data['label'] as String?,
      limit: number(data['limit']),
      limitRemaining: number(data['limit_remaining']),
      limitReset: data['limit_reset'] as String?,
      usage: number(data['usage']) ?? 0,
    );
  }
}

class KeyCheckResult {
  const KeyCheckResult(this.check, {this.status, this.message});

  final KeyCheck check;

  /// Present when [check] is [KeyCheck.ok].
  final KeyStatus? status;

  /// What to show the user when it is not.
  final String? message;

  bool get isOk => check == KeyCheck.ok;
}

class ApiKeyStore {
  ApiKeyStore({SecretStore? store, http.Client? client})
    : _store = store ?? const KeychainSecretStore(),
      _client = client ?? http.Client();

  final SecretStore _store;
  final http.Client _client;

  static final keyEndpoint = Uri.parse('https://openrouter.ai/api/v1/key');

  /// Where the user gets a key. Shown as text on the setup screen; the app
  /// opens nothing on their behalf.
  static const keysPageUrl = 'https://openrouter.ai/settings/keys';

  Future<String?> read() => _store.read();

  Future<bool> hasKey() async {
    final key = await _store.read();
    return key != null && key.trim().isNotEmpty;
  }

  Future<void> save(String key) => _store.write(key.trim());

  Future<void> remove() => _store.delete();

  /// Checks a key against OpenRouter before it is saved, so a typo fails on
  /// the setup screen rather than in the middle of a conversation.
  ///
  /// The rules here are deliberate. OpenRouter's docs do not say what an
  /// invalid or revoked key returns, so nothing branches on 401: anything
  /// that is not a 200 means "not usable". The exception is 429, which this
  /// endpoint applies per IP address and without rate-limit headers — a
  /// burst while someone is pasting would otherwise throw away a perfectly
  /// good key and send them off to make another one.
  Future<KeyCheckResult> check(String key) async {
    if (key.trim().isEmpty) {
      return const KeyCheckResult(
        KeyCheck.invalid,
        message: 'Paste your OpenRouter key to continue.',
      );
    }

    http.Response response;
    try {
      response = await _client.get(
        keyEndpoint,
        headers: {'Authorization': 'Bearer ${key.trim()}'},
      );
    } on SocketException {
      return const KeyCheckResult(
        KeyCheck.offline,
        message: 'No connection, so the key could not be checked.',
      );
    } on http.ClientException {
      return const KeyCheckResult(
        KeyCheck.offline,
        message: 'No connection, so the key could not be checked.',
      );
    } on TimeoutException {
      return const KeyCheckResult(
        KeyCheck.offline,
        message: 'OpenRouter did not answer in time.',
      );
    }

    if (response.statusCode == 429) {
      return const KeyCheckResult(
        KeyCheck.rateLimited,
        message: 'Too many checks just now. Wait a moment and try again.',
      );
    }

    if (response.statusCode != 200) {
      return const KeyCheckResult(
        KeyCheck.invalid,
        message:
            'OpenRouter did not accept that key. Check it and paste it '
            'again.',
      );
    }

    try {
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) throw const FormatException('not an object');
      return KeyCheckResult(
        KeyCheck.ok,
        status: KeyStatus.fromJson(decoded.cast<String, Object?>()),
      );
    } on FormatException {
      return const KeyCheckResult(
        KeyCheck.invalid,
        message: 'OpenRouter sent an answer this app could not read.',
      );
    } on TypeError {
      return const KeyCheckResult(
        KeyCheck.invalid,
        message: 'OpenRouter sent an answer this app could not read.',
      );
    }
  }

  /// Checks the key already stored, for the settings screen.
  Future<KeyCheckResult> checkStored() async {
    final key = await _store.read();
    if (key == null || key.trim().isEmpty) {
      return const KeyCheckResult(
        KeyCheck.invalid,
        message: 'No key saved yet.',
      );
    }
    return check(key);
  }
}

/// Masks a key for display. Never show one in full, anywhere.
String maskSecret(String? secret) {
  if (secret == null || secret.isEmpty) return '(none)';
  final trimmed = secret.trim();
  if (trimmed.length <= 8) return '••••';
  return '${trimmed.substring(0, 6)}…${trimmed.substring(trimmed.length - 4)}';
}
