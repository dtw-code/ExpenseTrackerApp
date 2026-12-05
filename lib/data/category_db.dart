import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/models/expense_group.dart';

/// Data access for the expense taxonomy: subcategories ("groups"), the tags
/// inside them, and the app-wide settings that go with budgeting.
///
/// Schema is owned here and invoked by [ExpenseDb] at database version 6.
class CategoryDb {
  CategoryDb._internal();

  static final CategoryDb instance = CategoryDb._internal();

  static const tableGroups = 'expense_groups';
  static const tableTags = 'expense_tags';
  static const tableSettings = 'app_settings';
  static const tableExpenses = 'expenses';

  /// Settings key holding the user's overall monthly budget.
  static const settingMonthlyBudget = 'monthly_budget';

  /// Settings key holding the taxonomy revision counter.
  ///
  /// Bumped by every write that changes groups, tags or budgets. A consumer
  /// that caches the taxonomy — the finance agent above all — only needs to
  /// re-read when this number differs from the one it cached.
  static const settingTaxonomyRevision = 'taxonomy_revision';

  Future<Database> get _database => ExpenseDb.instance.database;

  // ---------------------------------------------------------------- schema

  static Future<void> createTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $tableGroups (
        group_id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        slug TEXT,
        icon_key TEXT,
        sort_order INTEGER NOT NULL DEFAULT 0,
        budget REAL NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS $tableTags (
        tag_id TEXT PRIMARY KEY,
        group_id TEXT NOT NULL,
        name TEXT NOT NULL,
        name_key TEXT NOT NULL UNIQUE,
        slug TEXT,
        icon_key TEXT,
        share_percent REAL NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0,
        is_system INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (group_id) REFERENCES $tableGroups(group_id)
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS $tableSettings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_tags_group ON $tableTags(group_id)
    ''');

    await _addExpenseTagColumn(db);
    await _seedDefaults(db);
    await _migrateLegacyCategories(db);
  }

  static Future<void> _addExpenseTagColumn(Database db) async {
    final info = await db.rawQuery('PRAGMA table_info($tableExpenses)');
    final hasTagId = info.any((row) => row['name'] == 'tag_id');
    if (!hasTagId) {
      await db.execute('ALTER TABLE $tableExpenses ADD COLUMN tag_id TEXT');
    }

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_expenses_tag
      ON $tableExpenses(tag_id)
    ''');
  }

  // ------------------------------------------------------- default content

  /// The taxonomy a new install starts with: four subcategories following the
  /// needs / wants / future / everything-else split.
  static const List<_SeedGroup> _seedGroups = [
    _SeedGroup(
      slug: 'essentials',
      name: 'Essentials',
      iconKey: 'home',
      tags: [
        _SeedTag('groceries', 'Groceries', 'basket', 30),
        _SeedTag('housing', 'Rent & Housing', 'home', 35),
        _SeedTag('utilities', 'Bills & Utilities', 'receipt', 15),
        _SeedTag('transport', 'Transport', 'bus', 12),
        _SeedTag('health', 'Health', 'health', 8),
      ],
    ),
    _SeedGroup(
      slug: 'lifestyle',
      name: 'Lifestyle',
      iconKey: 'sparkle',
      tags: [
        _SeedTag('food', 'Food & Dining', 'restaurant', 35),
        _SeedTag('shopping', 'Shopping', 'bag', 25),
        _SeedTag('leisure', 'Entertainment', 'movie', 15),
        _SeedTag('subscriptions', 'Subscriptions', 'subscription', 10),
        _SeedTag('travel', 'Travel', 'flight', 15),
      ],
    ),
    _SeedGroup(
      slug: 'growth',
      name: 'Growth',
      iconKey: 'growth',
      tags: [
        _SeedTag('education', 'Education', 'school', 70),
        _SeedTag('work', 'Work', 'work', 30),
      ],
    ),
    _SeedGroup(
      slug: 'others',
      name: 'Others',
      iconKey: 'more',
      tags: [
        _SeedTag('gifts', 'Gifts & Giving', 'gift', 50),
        _SeedTag(kSystemTagSlug, 'Other', 'more', 50, isSystem: true),
      ],
    ),
  ];

  static Future<void> _seedDefaults(Database db) async {
    final existing = await db.query(tableGroups, limit: 1);
    if (existing.isNotEmpty) return;

    var groupOrder = 0;
    for (final seedGroup in _seedGroups) {
      final group = ExpenseGroup(
        groupId: 'group_${seedGroup.slug}',
        name: seedGroup.name,
        slug: seedGroup.slug,
        iconKey: seedGroup.iconKey,
        sortOrder: groupOrder++,
      );
      await db.insert(
        tableGroups,
        group.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      var tagOrder = 0;
      for (final seedTag in seedGroup.tags) {
        final tag = ExpenseTag(
          tagId: 'tag_${seedTag.slug}',
          groupId: group.groupId,
          name: seedTag.name,
          slug: seedTag.slug,
          iconKey: seedTag.iconKey,
          sharePercent: seedTag.share,
          sortOrder: tagOrder++,
          isSystem: seedTag.isSystem,
        );
        await db.insert(
          tableTags,
          tag.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
  }

  /// Points existing expense rows at the tag their old enum category became,
  /// and turns old per-category targets into group budgets.
  static Future<void> _migrateLegacyCategories(Database db) async {
    const legacyToTag = {
      'food': 'tag_food',
      'travel': 'tag_travel',
      'leisure': 'tag_leisure',
      'work': 'tag_work',
    };

    for (final entry in legacyToTag.entries) {
      await db.update(
        tableExpenses,
        {'tag_id': entry.value},
        where: 'tag_id IS NULL AND category = ?',
        whereArgs: [entry.key],
      );
    }

    // Anything unrecognised goes to the system tag rather than being lost.
    await db.update(
      tableExpenses,
      {'tag_id': 'tag_$kSystemTagSlug'},
      where: 'tag_id IS NULL',
    );

    // Old category_targets become the budget of whichever group now owns the
    // matching tag; the seeded percentage split inside the group is kept.
    final targetRows = await db.query('category_targets');
    if (targetRows.isEmpty) return;

    final budgetByGroup = <String, double>{};
    for (final row in targetRows) {
      final tagId = legacyToTag[row['category'] as String?];
      final amount = (row['target'] as num?)?.toDouble() ?? 0;
      if (tagId == null || amount <= 0) continue;

      final tagRows = await db.query(
        tableTags,
        columns: const ['group_id'],
        where: 'tag_id = ?',
        whereArgs: [tagId],
        limit: 1,
      );
      if (tagRows.isEmpty) continue;

      final groupId = tagRows.first['group_id'] as String;
      budgetByGroup.update(
        groupId,
        (value) => value + amount,
        ifAbsent: () => amount,
      );
    }

    for (final entry in budgetByGroup.entries) {
      await db.update(
        tableGroups,
        {'budget': entry.value},
        where: 'group_id = ?',
        whereArgs: [entry.key],
      );
    }
  }

  // -------------------------------------------------------------- revision

  Future<int> getTaxonomyRevision({DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    final rows = await db.query(
      tableSettings,
      where: 'key = ?',
      whereArgs: [settingTaxonomyRevision],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    return int.tryParse(rows.first['value'] as String? ?? '') ?? 0;
  }

  /// Records that the taxonomy changed. Called by every mutation here so no
  /// caller can forget it.
  /// Not an action in its own right: the counter is a consequence of a
  /// taxonomy write, so it rides inside that write's transaction and never
  /// gets a history entry of its own.
  Future<int> bumpTaxonomyRevision({DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    final next = await getTaxonomyRevision(executor: db) + 1;
    await db.insert(tableSettings, {
      'key': settingTaxonomyRevision,
      'value': next.toString(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return next;
  }

  // ---------------------------------------------------------------- groups

  Future<List<ExpenseGroup>> getGroups() async {
    final db = await _database;
    final rows = await db.query(tableGroups, orderBy: 'sort_order ASC');
    return rows.map(ExpenseGroup.fromMap).toList();
  }

  Future<void> upsertGroup(
    ExpenseGroup group, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    await db.insert(
      tableGroups,
      group.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await bumpTaxonomyRevision(executor: db);
  }

  /// Moves every tag of one group into another, so deleting a group never
  /// orphans an expense.
  ///
  /// Split from [deleteGroupRow] because the two touch different tables, and
  /// the audit trail records one table per entry.
  Future<void> moveTagsToGroup(
    String fromGroupId,
    String toGroupId, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    await db.update(
      tableTags,
      {'group_id': toGroupId},
      where: 'group_id = ?',
      whereArgs: [fromGroupId],
    );
    await bumpTaxonomyRevision(executor: db);
  }

  /// Deletes the group row itself. Move its tags first.
  Future<void> deleteGroupRow(
    String groupId, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    await db.delete(tableGroups, where: 'group_id = ?', whereArgs: [groupId]);
    await bumpTaxonomyRevision(executor: db);
  }

  // ------------------------------------------------------------------ tags

  Future<List<ExpenseTag>> getTags() async {
    final db = await _database;
    final rows = await db.query(
      tableTags,
      orderBy: 'group_id ASC, sort_order ASC',
    );
    return rows.map(ExpenseTag.fromMap).toList();
  }

  Future<bool> tagNameExists(String name, {String? exceptTagId}) async {
    final db = await _database;
    final rows = await db.query(
      tableTags,
      where: exceptTagId == null
          ? 'name_key = ?'
          : 'name_key = ? AND tag_id != ?',
      whereArgs: exceptTagId == null
          ? [ExpenseTag.normalizeName(name)]
          : [ExpenseTag.normalizeName(name), exceptTagId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> upsertTag(ExpenseTag tag, {DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    await db.insert(
      tableTags,
      tag.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await bumpTaxonomyRevision(executor: db);
  }

  Future<void> upsertTags(
    List<ExpenseTag> tags, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    final batch = db.batch();
    for (final tag in tags) {
      batch.insert(
        tableTags,
        tag.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
    await bumpTaxonomyRevision(executor: db);
  }

  Future<void> deleteTag(String tagId, {DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    await db.delete(tableTags, where: 'tag_id = ?', whereArgs: [tagId]);
    await bumpTaxonomyRevision(executor: db);
  }

  /// How many expenses currently use each tag. Drives "in use, cannot
  /// delete".
  Future<Map<String, int>> getTagUsageCounts() async {
    final db = await _database;
    final rows = await db.rawQuery('''
      SELECT tag_id, COUNT(*) AS uses
      FROM $tableExpenses
      WHERE tag_id IS NOT NULL
      GROUP BY tag_id
    ''');

    return {
      for (final row in rows)
        row['tag_id'] as String: (row['uses'] as num).toInt(),
    };
  }

  // -------------------------------------------------------------- settings

  Future<double> getMonthlyBudget() async {
    final db = await _database;
    final rows = await db.query(
      tableSettings,
      where: 'key = ?',
      whereArgs: [settingMonthlyBudget],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    return double.tryParse(rows.first['value'] as String? ?? '') ?? 0;
  }

  Future<void> setMonthlyBudget(
    double value, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    await db.insert(tableSettings, {
      'key': settingMonthlyBudget,
      'value': value.toString(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await bumpTaxonomyRevision(executor: db);
  }
}

class _SeedGroup {
  const _SeedGroup({
    required this.slug,
    required this.name,
    required this.iconKey,
    required this.tags,
  });

  final String slug;
  final String name;
  final String iconKey;
  final List<_SeedTag> tags;
}

class _SeedTag {
  const _SeedTag(
    this.slug,
    this.name,
    this.iconKey,
    this.share, {
    this.isSystem = false,
  });

  final String slug;
  final String name;
  final String iconKey;
  final double share;
  final bool isSystem;
}
