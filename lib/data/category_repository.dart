import 'package:expense_tracker/data/category_db.dart';
import 'package:expense_tracker/models/expense_group.dart';

/// Why a tag cannot be deleted right now.
enum TagDeleteBlock { inUse, systemTag, lastInGroup }

class TagDeleteCheck {
  const TagDeleteCheck({this.block, this.uses = 0});

  final TagDeleteBlock? block;
  final int uses;

  bool get allowed => block == null;

  String get reason {
    switch (block) {
      case TagDeleteBlock.inUse:
        return uses == 1
            ? 'Used by 1 expense. Re-tag it first.'
            : 'Used by $uses expenses. Re-tag them first.';
      case TagDeleteBlock.systemTag:
        return 'Other is the fallback tag and cannot be removed.';
      case TagDeleteBlock.lastInGroup:
        return 'A subcategory needs at least one tag.';
      case null:
        return '';
    }
  }
}

/// Reads and writes the expense taxonomy.
class CategoryRepository {
  CategoryRepository({CategoryDb? db}) : _db = db ?? CategoryDb.instance;

  final CategoryDb _db;

  /// Loads the whole taxonomy in one go.
  Future<TagCatalog> loadCatalog() async {
    final groups = await _db.getGroups();
    final tags = await _db.getTags();
    final budget = await _db.getMonthlyBudget();
    final revision = await _db.getTaxonomyRevision();

    return TagCatalog(
      groups: groups,
      tags: tags,
      monthlyBudget: budget,
      revision: revision,
    );
  }

  /// Current taxonomy revision — one tiny read.
  ///
  /// A consumer holding a cached [TagCatalog] compares this against
  /// `catalog.revision` and only calls [loadCatalog] when they differ.
  Future<int> currentRevision() => _db.getTaxonomyRevision();

  /// True when a cached catalog is still accurate.
  Future<bool> isCatalogCurrent(TagCatalog cached) async {
    return cached.revision == await _db.getTaxonomyRevision();
  }

  Future<Map<String, int>> loadTagUsage() => _db.getTagUsageCounts();

  // ---------------------------------------------------------------- groups

  Future<void> renameGroup(ExpenseGroup group, String name) {
    return _db.upsertGroup(group.copyWith(name: name.trim()));
  }

  Future<void> setGroupBudget(ExpenseGroup group, double budget) {
    return _db.upsertGroup(group.copyWith(budget: budget < 0 ? 0 : budget));
  }

  Future<ExpenseGroup?> addGroup(TagCatalog catalog, String name) async {
    if (!catalog.canAddGroup) return null;

    final group = ExpenseGroup.create(
      name: name,
      sortOrder: catalog.groups.length,
      iconKey: 'wallet',
    );
    await _db.upsertGroup(group);
    return group;
  }

  /// Removes a group, moving its tags into the group that owns the system
  /// tag so nothing is orphaned.
  Future<void> deleteGroup(TagCatalog catalog, ExpenseGroup group) async {
    if (catalog.groups.length <= 1) return;

    final fallback = catalog.groups.firstWhere(
      (candidate) => candidate.groupId != group.groupId,
      orElse: () => group,
    );
    if (fallback.groupId == group.groupId) return;

    await _db.deleteGroup(group.groupId, fallback.groupId);
  }

  // ------------------------------------------------------------------ tags

  Future<bool> tagNameTaken(String name, {String? exceptTagId}) {
    return _db.tagNameExists(name, exceptTagId: exceptTagId);
  }

  Future<ExpenseTag> addTag({
    required TagCatalog catalog,
    required String groupId,
    required String name,
    String? iconKey,
  }) async {
    final siblings = catalog.tagsIn(groupId);
    final tag = ExpenseTag.create(
      groupId: groupId,
      name: name,
      sortOrder: siblings.length,
      iconKey: iconKey ?? 'label',
    );

    await _db.upsertTag(tag);
    return tag;
  }

  Future<void> renameTag(ExpenseTag tag, String name) {
    return _db.upsertTag(tag.copyWith(name: name.trim()));
  }

  /// Whether this tag can be removed, and why not when it cannot.
  TagDeleteCheck canDeleteTag({
    required TagCatalog catalog,
    required ExpenseTag tag,
    required Map<String, int> usage,
  }) {
    if (tag.isSystem) {
      return const TagDeleteCheck(block: TagDeleteBlock.systemTag);
    }

    final uses = usage[tag.tagId] ?? 0;
    if (uses > 0) {
      return TagDeleteCheck(block: TagDeleteBlock.inUse, uses: uses);
    }

    if (catalog.tagsIn(tag.groupId).length <= 1) {
      return const TagDeleteCheck(block: TagDeleteBlock.lastInGroup);
    }

    return const TagDeleteCheck();
  }

  /// Deletes a tag and hands its budget share back to its siblings.
  Future<void> deleteTag(TagCatalog catalog, ExpenseTag tag) async {
    await _db.deleteTag(tag.tagId);

    final siblings = catalog
        .tagsIn(tag.groupId)
        .where((candidate) => candidate.tagId != tag.tagId)
        .toList();
    if (siblings.isEmpty) return;

    final freed = tag.sharePercent / siblings.length;
    await _db.upsertTags([
      for (var i = 0; i < siblings.length; i++)
        siblings[i].copyWith(
          sharePercent: _round1(siblings[i].sharePercent + freed),
          sortOrder: i,
        ),
    ]);
  }

  /// Moves a tag into another subcategory, appending it to that group's list.
  Future<void> moveTag({
    required TagCatalog catalog,
    required ExpenseTag tag,
    required String targetGroupId,
  }) async {
    if (tag.groupId == targetGroupId) return;

    final target = catalog.tagsIn(targetGroupId);
    await _db.upsertTag(
      tag.copyWith(
        groupId: targetGroupId,
        sortOrder: target.length,
        sharePercent: 0,
      ),
    );

    // The tag it left has a hole in its allocation; hand the share back.
    final remaining = catalog
        .tagsIn(tag.groupId)
        .where((candidate) => candidate.tagId != tag.tagId)
        .toList();
    if (remaining.isEmpty || tag.sharePercent <= 0) return;

    final freed = tag.sharePercent / remaining.length;
    await _db.upsertTags([
      for (final sibling in remaining)
        sibling.copyWith(
          sharePercent: _round1(sibling.sharePercent + freed),
        ),
    ]);
  }

  /// Saves the percentage split for one group's tags.
  Future<void> saveShares(Map<String, double> sharesByTagId, TagCatalog catalog) {
    final updated = <ExpenseTag>[];
    sharesByTagId.forEach((tagId, share) {
      final tag = catalog.tag(tagId);
      if (tag == null) return;
      updated.add(tag.copyWith(sharePercent: _round1(share)));
    });

    return _db.upsertTags(updated);
  }

  /// Spreads 100% evenly across a group's tags.
  Future<void> splitEvenly(TagCatalog catalog, String groupId) {
    final tags = catalog.tagsIn(groupId);
    if (tags.isEmpty) return Future.value();

    final even = _round1(100 / tags.length);
    final updated = <ExpenseTag>[];
    for (var i = 0; i < tags.length; i++) {
      // Give the rounding remainder to the last tag so the total is exactly
      // 100.
      final share = i == tags.length - 1
          ? _round1(100 - even * (tags.length - 1))
          : even;
      updated.add(tags[i].copyWith(sharePercent: share));
    }

    return _db.upsertTags(updated);
  }

  // -------------------------------------------------------------- settings

  Future<void> setMonthlyBudget(double value) {
    return _db.setMonthlyBudget(value < 0 ? 0 : value);
  }

  static double _round1(double value) {
    return (value * 10).roundToDouble() / 10;
  }
}
