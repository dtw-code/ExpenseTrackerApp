import 'package:flutter/material.dart';

import 'package:expense_tracker/models/expense.dart' show uuid;

/// Most subcategories (groups) the user may have.
const int kMaxGroups = 5;

/// Slug of the tag that can never be deleted; unsorted spend lands here.
const String kSystemTagSlug = 'other';

/// Icons a group or tag can use, keyed by the string stored in the database.
const Map<String, IconData> kIconRegistry = {
  'basket': Icons.shopping_basket_rounded,
  'home': Icons.home_rounded,
  'receipt': Icons.receipt_long_rounded,
  'bus': Icons.directions_bus_rounded,
  'health': Icons.favorite_rounded,
  'restaurant': Icons.restaurant_rounded,
  'bag': Icons.shopping_bag_rounded,
  'movie': Icons.movie_rounded,
  'subscription': Icons.subscriptions_rounded,
  'flight': Icons.flight_takeoff_rounded,
  'school': Icons.school_rounded,
  'work': Icons.work_rounded,
  'gift': Icons.card_giftcard_rounded,
  'more': Icons.more_horiz_rounded,
  'sparkle': Icons.auto_awesome_rounded,
  'growth': Icons.trending_up_rounded,
  'wallet': Icons.account_balance_wallet_rounded,
  'pet': Icons.pets_rounded,
  'fuel': Icons.local_gas_station_rounded,
  'phone': Icons.smartphone_rounded,
  'coffee': Icons.local_cafe_rounded,
  'fitness': Icons.fitness_center_rounded,
};

IconData iconForKey(String? key) {
  return kIconRegistry[key] ?? Icons.label_rounded;
}

/// A subcategory: the bucket a monthly budget is set on.
///
/// Groups are user-owned — they can be renamed and their tags moved around —
/// so [slug] only records which default a group started as. Code must never
/// branch on it for behaviour, but the finance agent may read it as a hint
/// about what the user considers essential.
class ExpenseGroup {
  ExpenseGroup({
    required this.groupId,
    required this.name,
    required this.sortOrder,
    this.slug,
    this.iconKey,
    this.budget = 0,
  });

  final String groupId;
  final String name;
  final String? slug;
  final String? iconKey;
  final int sortOrder;

  /// Monthly budget in rupees for everything in this group.
  final double budget;

  IconData get icon => iconForKey(iconKey);

  ExpenseGroup copyWith({
    String? name,
    String? slug,
    String? iconKey,
    int? sortOrder,
    double? budget,
  }) {
    return ExpenseGroup(
      groupId: groupId,
      name: name ?? this.name,
      slug: slug ?? this.slug,
      iconKey: iconKey ?? this.iconKey,
      sortOrder: sortOrder ?? this.sortOrder,
      budget: budget ?? this.budget,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'group_id': groupId,
      'name': name,
      'slug': slug,
      'icon_key': iconKey,
      'sort_order': sortOrder,
      'budget': budget,
    };
  }

  static ExpenseGroup fromMap(Map<String, dynamic> map) {
    return ExpenseGroup(
      groupId: map['group_id'] as String,
      name: map['name'] as String,
      slug: map['slug'] as String?,
      iconKey: map['icon_key'] as String?,
      sortOrder: (map['sort_order'] as num?)?.toInt() ?? 0,
      budget: (map['budget'] as num?)?.toDouble() ?? 0,
    );
  }

  static ExpenseGroup create({
    required String name,
    required int sortOrder,
    String? iconKey,
    double budget = 0,
  }) {
    return ExpenseGroup(
      groupId: uuid.v4(),
      name: name.trim(),
      sortOrder: sortOrder,
      iconKey: iconKey,
      budget: budget,
    );
  }
}

/// A tag: the thing an individual expense is filed under.
///
/// [sharePercent] is this tag's slice of its group's monthly budget, so the
/// rupee target is derived rather than stored twice.
class ExpenseTag {
  ExpenseTag({
    required this.tagId,
    required this.groupId,
    required this.name,
    required this.sortOrder,
    this.slug,
    this.iconKey,
    this.sharePercent = 0,
    this.isSystem = false,
  });

  final String tagId;
  final String groupId;
  final String name;
  final String? slug;
  final String? iconKey;
  final double sharePercent;
  final int sortOrder;

  /// System tags cannot be deleted or moved out of the app's control.
  final bool isSystem;

  String get nameKey => normalizeName(name);

  IconData get icon => iconForKey(iconKey);

  ExpenseTag copyWith({
    String? groupId,
    String? name,
    String? slug,
    String? iconKey,
    double? sharePercent,
    int? sortOrder,
    bool? isSystem,
  }) {
    return ExpenseTag(
      tagId: tagId,
      groupId: groupId ?? this.groupId,
      name: name ?? this.name,
      slug: slug ?? this.slug,
      iconKey: iconKey ?? this.iconKey,
      sharePercent: sharePercent ?? this.sharePercent,
      sortOrder: sortOrder ?? this.sortOrder,
      isSystem: isSystem ?? this.isSystem,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'tag_id': tagId,
      'group_id': groupId,
      'name': name,
      'name_key': nameKey,
      'slug': slug,
      'icon_key': iconKey,
      'share_percent': sharePercent,
      'sort_order': sortOrder,
      'is_system': isSystem ? 1 : 0,
    };
  }

  static ExpenseTag fromMap(Map<String, dynamic> map) {
    return ExpenseTag(
      tagId: map['tag_id'] as String,
      groupId: map['group_id'] as String,
      name: map['name'] as String,
      slug: map['slug'] as String?,
      iconKey: map['icon_key'] as String?,
      sharePercent: (map['share_percent'] as num?)?.toDouble() ?? 0,
      sortOrder: (map['sort_order'] as num?)?.toInt() ?? 0,
      isSystem: (map['is_system'] as num?)?.toInt() == 1,
    );
  }

  static ExpenseTag create({
    required String groupId,
    required String name,
    required int sortOrder,
    String? iconKey,
    double sharePercent = 0,
  }) {
    return ExpenseTag(
      tagId: uuid.v4(),
      groupId: groupId,
      name: name.trim(),
      sortOrder: sortOrder,
      iconKey: iconKey,
      sharePercent: sharePercent,
    );
  }

  static String normalizeName(String name) {
    return name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }
}

/// An immutable snapshot of the whole taxonomy, loaded once and passed down
/// the widget tree so no screen has to hit the database for a label or icon.
class TagCatalog {
  TagCatalog({
    required this.groups,
    required this.tags,
    this.monthlyBudget = 0,
    this.revision = 0,
  }) : _tagsById = {for (final tag in tags) tag.tagId: tag},
       _groupsById = {for (final group in groups) group.groupId: group};

  final List<ExpenseGroup> groups;
  final List<ExpenseTag> tags;

  /// The user's overall monthly budget, from app settings.
  final double monthlyBudget;

  /// Bumped on every taxonomy or budget change. A cached copy of this
  /// catalog is still current while this number has not moved, so the
  /// finance agent can skip re-reading and re-sending the whole taxonomy.
  final int revision;

  final Map<String, ExpenseTag> _tagsById;
  final Map<String, ExpenseGroup> _groupsById;

  static final TagCatalog empty = TagCatalog(groups: const [], tags: const []);

  bool get isEmpty => tags.isEmpty;

  ExpenseTag? tag(String? tagId) => tagId == null ? null : _tagsById[tagId];

  ExpenseGroup? group(String? groupId) =>
      groupId == null ? null : _groupsById[groupId];

  ExpenseGroup? groupOfTag(String? tagId) => group(tag(tagId)?.groupId);

  List<ExpenseTag> tagsIn(String groupId) {
    return tags.where((tag) => tag.groupId == groupId).toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
  }

  /// The tag unsorted and auto-imported expenses fall back to.
  ExpenseTag? get systemTag {
    for (final tag in tags) {
      if (tag.isSystem) return tag;
    }
    return tags.isEmpty ? null : tags.last;
  }

  String labelFor(String? tagId) => tag(tagId)?.name ?? 'Other';

  IconData iconFor(String? tagId) =>
      tag(tagId)?.icon ?? Icons.label_rounded;

  /// Rupee target for one tag: its share of its group's budget.
  double targetForTag(String tagId) {
    final found = tag(tagId);
    if (found == null) return 0;
    final owner = group(found.groupId);
    if (owner == null) return 0;
    return owner.budget * found.sharePercent / 100;
  }

  /// How much of a group's budget its tags have claimed, as a percentage.
  double allocatedPercent(String groupId) {
    return tagsIn(
      groupId,
    ).fold<double>(0, (sum, tag) => sum + tag.sharePercent);
  }

  /// Sum of every group's budget. This is what the overall budget is checked
  /// against.
  double get totalGroupBudget =>
      groups.fold<double>(0, (sum, group) => sum + group.budget);

  bool get canAddGroup => groups.length < kMaxGroups;

  TagCatalog copyWith({
    List<ExpenseGroup>? groups,
    List<ExpenseTag>? tags,
    double? monthlyBudget,
    int? revision,
  }) {
    return TagCatalog(
      groups: groups ?? this.groups,
      tags: tags ?? this.tags,
      monthlyBudget: monthlyBudget ?? this.monthlyBudget,
      revision: revision ?? this.revision,
    );
  }
}
