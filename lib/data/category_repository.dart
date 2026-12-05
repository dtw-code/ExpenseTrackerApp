import 'package:expense_tracker/data/category_db.dart';
import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/services/action_log.dart';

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
  CategoryRepository({CategoryDb? db, ActionLog? log})
    : _db = db ?? CategoryDb.instance,
      _log = log ?? ActionLog.instance;

  final CategoryDb _db;
  final ActionLog _log;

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
    final renamed = group.copyWith(name: name.trim());
    return _log.record(
      toolName: 'rename_group',
      summary: 'Renamed "${group.name}" to "${renamed.name}"',
      table: ActionLog.tableGroups,
      ids: [group.groupId],
      mutate: (txn) => _db.upsertGroup(renamed, executor: txn),
    );
  }

  Future<void> setGroupBudget(ExpenseGroup group, double budget) {
    final updated = group.copyWith(budget: budget < 0 ? 0 : budget);
    return _log.record(
      toolName: 'set_group_budget',
      summary: '${group.name} budget set to ${rupees(updated.budget)}',
      table: ActionLog.tableGroups,
      ids: [group.groupId],
      mutate: (txn) => _db.upsertGroup(updated, executor: txn),
    );
  }

  Future<ExpenseGroup?> addGroup(TagCatalog catalog, String name) async {
    if (!catalog.canAddGroup) return null;

    final group = ExpenseGroup.create(
      name: name,
      sortOrder: catalog.groups.length,
      iconKey: 'wallet',
    );
    await _log.record(
      toolName: 'create_group',
      summary: 'Added subcategory "${group.name}"',
      table: ActionLog.tableGroups,
      ids: [group.groupId],
      mutate: (txn) => _db.upsertGroup(group, executor: txn),
    );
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

    final moved = catalog.tagsIn(group.groupId);
    await _log.batch(() async {
      if (moved.isNotEmpty) {
        await _log.record(
          toolName: 'move_tags',
          summary: moved.length == 1
              ? 'Moved "${moved.single.name}" to ${fallback.name}'
              : 'Moved ${moved.length} tags to ${fallback.name}',
          table: ActionLog.tableTags,
          ids: [for (final tag in moved) tag.tagId],
          mutate: (txn) => _db.moveTagsToGroup(
            group.groupId,
            fallback.groupId,
            executor: txn,
          ),
        );
      }

      await _log.record(
        toolName: 'delete_group',
        summary: 'Deleted subcategory "${group.name}"',
        table: ActionLog.tableGroups,
        ids: [group.groupId],
        mutate: (txn) => _db.deleteGroupRow(group.groupId, executor: txn),
      );
    });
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

    await _log.record(
      toolName: 'create_tag',
      summary: 'Added tag "${tag.name}"',
      table: ActionLog.tableTags,
      ids: [tag.tagId],
      mutate: (txn) => _db.upsertTag(tag, executor: txn),
    );
    return tag;
  }

  Future<void> renameTag(ExpenseTag tag, String name) {
    final renamed = tag.copyWith(name: name.trim());
    return _log.record(
      toolName: 'rename_tag',
      summary: 'Renamed "${tag.name}" to "${renamed.name}"',
      table: ActionLog.tableTags,
      ids: [tag.tagId],
      mutate: (txn) => _db.upsertTag(renamed, executor: txn),
    );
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
  ///
  /// Both writes share a batch, so undoing brings the tag back *and* takes
  /// the share off the siblings again.
  Future<void> deleteTag(TagCatalog catalog, ExpenseTag tag) {
    return _log.batch(() async {
      await _log.record(
        toolName: 'delete_tag',
        summary: 'Deleted tag "${tag.name}"',
        table: ActionLog.tableTags,
        ids: [tag.tagId],
        mutate: (txn) => _db.deleteTag(tag.tagId, executor: txn),
      );

      final siblings = catalog
          .tagsIn(tag.groupId)
          .where((candidate) => candidate.tagId != tag.tagId)
          .toList();
      if (siblings.isEmpty) return;

      final freed = tag.sharePercent / siblings.length;
      final updated = [
        for (var i = 0; i < siblings.length; i++)
          siblings[i].copyWith(
            sharePercent: _round1(siblings[i].sharePercent + freed),
            sortOrder: i,
          ),
      ];

      await _log.record(
        toolName: 'set_tag_shares',
        summary: 'Shared "${tag.name}" budget out among its siblings',
        table: ActionLog.tableTags,
        ids: [for (final sibling in updated) sibling.tagId],
        mutate: (txn) => _db.upsertTags(updated, executor: txn),
      );
    });
  }

  /// Moves a tag into another subcategory, appending it to that group's list.
  Future<void> moveTag({
    required TagCatalog catalog,
    required ExpenseTag tag,
    required String targetGroupId,
  }) async {
    if (tag.groupId == targetGroupId) return;

    final target = catalog.tagsIn(targetGroupId);
    final destination = catalog.group(targetGroupId);
    final moved = tag.copyWith(
      groupId: targetGroupId,
      sortOrder: target.length,
      sharePercent: 0,
    );

    await _log.batch(() async {
      await _log.record(
        toolName: 'move_tag',
        summary: 'Moved "${tag.name}" to ${destination?.name ?? 'another '
            'subcategory'}',
        table: ActionLog.tableTags,
        ids: [tag.tagId],
        mutate: (txn) => _db.upsertTag(moved, executor: txn),
      );

      // The tag it left has a hole in its allocation; hand the share back.
      final remaining = catalog
          .tagsIn(tag.groupId)
          .where((candidate) => candidate.tagId != tag.tagId)
          .toList();
      if (remaining.isEmpty || tag.sharePercent <= 0) return;

      final freed = tag.sharePercent / remaining.length;
      final updated = [
        for (final sibling in remaining)
          sibling.copyWith(
            sharePercent: _round1(sibling.sharePercent + freed),
          ),
      ];

      await _log.record(
        toolName: 'set_tag_shares',
        summary: 'Shared the freed budget among the remaining tags',
        table: ActionLog.tableTags,
        ids: [for (final sibling in updated) sibling.tagId],
        mutate: (txn) => _db.upsertTags(updated, executor: txn),
      );
    });
  }

  /// Saves the percentage split for one group's tags.
  Future<void> saveShares(
    Map<String, double> sharesByTagId,
    TagCatalog catalog,
  ) {
    final updated = <ExpenseTag>[];
    sharesByTagId.forEach((tagId, share) {
      final tag = catalog.tag(tagId);
      if (tag == null) return;
      updated.add(tag.copyWith(sharePercent: _round1(share)));
    });
    if (updated.isEmpty) return Future.value();

    return _log.record(
      toolName: 'set_tag_shares',
      summary: 'Changed the budget split across ${updated.length} tags',
      table: ActionLog.tableTags,
      ids: [for (final tag in updated) tag.tagId],
      mutate: (txn) => _db.upsertTags(updated, executor: txn),
    );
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

    return _log.record(
      toolName: 'set_tag_shares',
      summary: 'Split ${catalog.group(groupId)?.name ?? 'the subcategory'} '
          'evenly across ${updated.length} tags',
      table: ActionLog.tableTags,
      ids: [for (final tag in updated) tag.tagId],
      mutate: (txn) => _db.upsertTags(updated, executor: txn),
    );
  }

  // -------------------------------------------------------------- settings

  Future<void> setMonthlyBudget(double value) {
    final amount = value < 0 ? 0.0 : value;
    return _log.record(
      toolName: 'set_monthly_budget',
      summary: 'Monthly budget set to ${rupees(amount)}',
      table: ActionLog.tableSettings,
      ids: [CategoryDb.settingMonthlyBudget],
      mutate: (txn) => _db.setMonthlyBudget(amount, executor: txn),
    );
  }

  static double _round1(double value) {
    return (value * 10).roundToDouble() / 10;
  }
}
