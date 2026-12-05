/// The handful of settings the agent transport needs, kept in the app's own
/// `app_settings` table rather than in a second store.
///
/// Model ids live here on purpose. OpenRouter names models `vendor/model`,
/// a `:free` suffix picks the free endpoint of a model that has one, and the
/// exact slug has to match `GET /api/v1/models`. Keeping them in settings
/// means a wrong default is fixable on the device instead of in a release.
library;

import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/category_db.dart';
import 'package:expense_tracker/data/expense_db.dart';

/// Where a setting is kept. An interface because the widgets that read these
/// settings are testable only if the read does not have to reach a database.
abstract class SettingsStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

/// The real one: the app's own `app_settings` table.
class DbSettingsStore implements SettingsStore {
  DbSettingsStore({Future<Database> Function()? database})
    : _database = database ?? (() => ExpenseDb.instance.database);

  final Future<Database> Function() _database;

  @override
  Future<String?> read(String key) async {
    final db = await _database();
    final rows = await db.query(
      CategoryDb.tableSettings,
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  /// Writes without touching the taxonomy revision.
  ///
  /// `CategoryDb.setMonthlyBudget` bumps that revision because a budget
  /// change really does invalidate the agent's cached taxonomy. None of
  /// these settings do, and bumping it would throw away a good cache every
  /// time someone flicked a switch.
  @override
  Future<void> write(String key, String value) async {
    final db = await _database();
    await db.insert(CategoryDb.tableSettings, {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}

/// For tests, and for a screen that must not wait on disk.
class MemorySettingsStore implements SettingsStore {
  MemorySettingsStore([Map<String, String>? initial]) : _values = {...?initial};

  final Map<String, String> _values;

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

/// Which of the two models a request should go to.
///
/// The split is the point: a lookup or a parse does not need the model that
/// writes the advice, and the cheap one answers faster.
enum AgentModelRole {
  /// Parsing, lookups, picking a tool. Short answers, no judgement.
  fast,

  /// Planning, explanation, anything with a recommendation in it.
  planning,
}

class AgentSettings {
  AgentSettings({SettingsStore? store}) : _store = store ?? DbSettingsStore();

  final SettingsStore _store;

  static const keyOnDeviceOnly = 'agent.on_device_only';
  static const keyModelFast = 'agent.model_fast';
  static const keyModelPlanning = 'agent.model_planning';
  static const keyTokenBudget = 'agent.token_budget';
  static const keyDataCollection = 'agent.data_collection';

  /// Free, open-weight models, so a conversation costs nothing to run.
  ///
  /// Both are NVIDIA Nemotron on OpenRouter's free tier: confirmed present
  /// in `GET /api/v1/models`, priced at zero in and out, and listing `tools`
  /// among their supported parameters, which the whole agent depends on.
  /// Both roles use Ultra. With a free model the split cannot save money,
  /// and Ultra is the one of the four free Nemotrons that takes
  /// `reasoning_effort`, so the fast and planning roles still differ by the
  /// effort they ask for rather than only by name.
  ///
  /// The trade is real and is not about quality alone: free providers are
  /// usually the ones that keep and train on what they are sent, so a free
  /// model and `data_collection: deny` can leave no provider able to serve
  /// the request at all. See [denyDataCollection].
  static const defaultFastModel = 'nvidia/nemotron-3-ultra-550b-a55b:free';
  static const defaultPlanningModel = 'nvidia/nemotron-3-ultra-550b-a55b:free';

  /// Tokens one conversation may spend before the app stops and says so.
  /// Generous enough not to interrupt a real conversation, small enough that
  /// a loop that goes wrong cannot run up a bill.
  static const defaultTokenBudget = 200000;

  Future<String?> _read(String key) => _store.read(key);

  Future<void> _write(String key, String value) => _store.write(key, value);

  /// No request leaves the device while this is on. Everything that does not
  /// need the network — manual entry, every read tool, every calculator —
  /// keeps working.
  Future<bool> onDeviceOnly() async {
    return await _read(keyOnDeviceOnly) == 'true';
  }

  Future<void> setOnDeviceOnly(bool value) {
    return _write(keyOnDeviceOnly, value.toString());
  }

  Future<String> modelFor(AgentModelRole role) async {
    final stored = await _read(
      role == AgentModelRole.fast ? keyModelFast : keyModelPlanning,
    );
    if (stored != null && stored.trim().isNotEmpty) return stored.trim();
    return role == AgentModelRole.fast
        ? defaultFastModel
        : defaultPlanningModel;
  }

  Future<void> setModelFor(AgentModelRole role, String model) {
    return _write(
      role == AgentModelRole.fast ? keyModelFast : keyModelPlanning,
      model.trim(),
    );
  }

  Future<int> tokenBudget() async {
    final stored = int.tryParse(await _read(keyTokenBudget) ?? '');
    if (stored == null || stored <= 0) return defaultTokenBudget;
    return stored;
  }

  Future<void> setTokenBudget(int tokens) {
    return _write(keyTokenBudget, tokens.toString());
  }

  /// Whether to require providers that do not collect user data.
  ///
  /// Defaults to refusing them. The OpenRouter account belongs to the user,
  /// so the app cannot assume anything about how its privacy settings are
  /// configured — it sends the policy on every request instead.
  Future<bool> denyDataCollection() async {
    return await _read(keyDataCollection) != 'allow';
  }

  Future<void> setDenyDataCollection(bool deny) {
    return _write(keyDataCollection, deny ? 'deny' : 'allow');
  }
}
