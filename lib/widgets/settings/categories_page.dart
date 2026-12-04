import 'package:flutter/material.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/widgets/settings/widgets/tag_arrange_view.dart';
import 'package:expense_tracker/widgets/settings/widgets/tag_budget_view.dart';

/// Categories & budgets.
///
/// "Arrange" moves tags between subcategories and creates or deletes them;
/// "Budgets" sets the overall budget, each subcategory's budget, and the
/// percentage of that budget each tag may use.
class CategoriesPage extends StatefulWidget {
  const CategoriesPage({super.key, required this.repository});

  final CategoryRepository repository;

  @override
  State<CategoriesPage> createState() => _CategoriesPageState();
}

class _CategoriesPageState extends State<CategoriesPage> {
  TagCatalog _catalog = TagCatalog.empty;
  Map<String, int> _usage = const {};

  final _monthlyBudgetController = TextEditingController();
  final Map<String, TextEditingController> _groupBudgetControllers = {};
  final Map<String, double> _draftShares = {};

  bool _isLoading = true;
  bool _isDirty = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _monthlyBudgetController.dispose();
    for (final controller in _groupBudgetControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load({bool keepDrafts = false}) async {
    final catalog = await widget.repository.loadCatalog();
    final usage = await widget.repository.loadTagUsage();
    if (!mounted) return;

    setState(() {
      _catalog = catalog;
      _usage = usage;

      if (!keepDrafts) {
        _monthlyBudgetController.text = catalog.monthlyBudget <= 0
            ? ''
            : catalog.monthlyBudget.toStringAsFixed(0);
      }

      for (final group in catalog.groups) {
        final existing = _groupBudgetControllers[group.groupId];
        final text = group.budget <= 0 ? '' : group.budget.toStringAsFixed(0);
        if (existing == null) {
          _groupBudgetControllers[group.groupId] = TextEditingController(
            text: text,
          );
        } else if (!keepDrafts) {
          existing.text = text;
        }
      }

      for (final tag in catalog.tags) {
        if (!keepDrafts || !_draftShares.containsKey(tag.tagId)) {
          _draftShares[tag.tagId] = tag.sharePercent;
        }
      }
      _draftShares.removeWhere(
        (tagId, _) => catalog.tag(tagId) == null,
      );

      _isLoading = false;
    });
  }

  void _markDirty() => setState(() => _isDirty = true);

  // ------------------------------------------------------------- arranging

  Future<void> _moveTag(ExpenseTag tag, String targetGroupId) async {
    await widget.repository.moveTag(
      catalog: _catalog,
      tag: tag,
      targetGroupId: targetGroupId,
    );
    await _load();

    if (!mounted) return;
    final target = _catalog.group(targetGroupId);
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          content: Text(
            '${tag.name} moved to ${target?.name ?? 'another subcategory'}. '
            'Set its share in Budgets.',
          ),
        ),
      );
  }

  Future<void> _addTag(ExpenseGroup group) async {
    final name = await _promptForName(
      title: 'New tag in ${group.name}',
      hint: 'e.g. Fuel, Coffee, Gym',
    );
    if (name == null || name.isEmpty) return;

    if (await widget.repository.tagNameTaken(name)) {
      if (!mounted) return;
      _showMessage('A tag called "$name" already exists.');
      return;
    }

    await widget.repository.addTag(
      catalog: _catalog,
      groupId: group.groupId,
      name: name,
    );
    await _load(keepDrafts: true);
  }

  Future<void> _renameTag(ExpenseTag tag) async {
    final name = await _promptForName(
      title: 'Rename tag',
      initial: tag.name,
      hint: 'Tag name',
    );
    if (name == null || name.isEmpty || name == tag.name) return;

    if (await widget.repository.tagNameTaken(name, exceptTagId: tag.tagId)) {
      if (!mounted) return;
      _showMessage('A tag called "$name" already exists.');
      return;
    }

    await widget.repository.renameTag(tag, name);
    await _load(keepDrafts: true);
  }

  // Feature: Delete a tag, but never one that expenses still point at.
  Future<void> _deleteTag(ExpenseTag tag) async {
    final check = widget.repository.canDeleteTag(
      catalog: _catalog,
      tag: tag,
      usage: _usage,
    );

    if (!check.allowed) {
      _showMessage('Cannot delete "${tag.name}". ${check.reason}');
      return;
    }

    final confirmed = await _confirm(
      title: 'Delete "${tag.name}"?',
      message:
          'No expense uses this tag. Its budget share goes back to the other '
          'tags in ${_catalog.group(tag.groupId)?.name ?? 'this subcategory'}.',
      confirmLabel: 'Delete',
    );
    if (confirmed != true) return;

    await widget.repository.deleteTag(_catalog, tag);
    await _load();
  }

  Future<void> _renameGroup(ExpenseGroup group) async {
    final name = await _promptForName(
      title: 'Rename subcategory',
      initial: group.name,
      hint: 'e.g. Essentials, Lifestyle',
    );
    if (name == null || name.isEmpty || name == group.name) return;

    await widget.repository.renameGroup(group, name);
    await _load(keepDrafts: true);
  }

  Future<void> _addGroup() async {
    final name = await _promptForName(
      title: 'New subcategory',
      hint: 'e.g. Savings, Family',
    );
    if (name == null || name.isEmpty) return;

    await widget.repository.addGroup(_catalog, name);
    await _load(keepDrafts: true);
  }

  Future<void> _deleteGroup(ExpenseGroup group) async {
    final tags = _catalog.tagsIn(group.groupId);
    final fallback = _catalog.groups.firstWhere(
      (candidate) => candidate.groupId != group.groupId,
      orElse: () => group,
    );

    final confirmed = await _confirm(
      title: 'Delete "${group.name}"?',
      message: tags.isEmpty
          ? 'This subcategory has no tags.'
          : 'Its ${tags.length} '
                '${tags.length == 1 ? 'tag moves' : 'tags move'} to '
                '"${fallback.name}". No expense is deleted.',
      confirmLabel: 'Delete',
    );
    if (confirmed != true) return;

    await widget.repository.deleteGroup(_catalog, group);
    await _load();
  }

  // --------------------------------------------------------------- budgets

  void _onShareChanged(String tagId, double share) {
    setState(() {
      _draftShares[tagId] = share;
      _isDirty = true;
    });
  }

  Future<void> _splitEvenly(ExpenseGroup group) async {
    await widget.repository.splitEvenly(_catalog, group.groupId);
    await _load(keepDrafts: false);
    _markDirty();
  }

  /// Blocks saving when any subcategory hands out more than 100%.
  String? _validationError() {
    for (final group in _catalog.groups) {
      final allocated = _catalog
          .tagsIn(group.groupId)
          .fold<double>(0, (sum, tag) => sum + (_draftShares[tag.tagId] ?? 0));
      if (allocated > 100.05) {
        return '${group.name} is over-allocated '
            '(${allocated.toStringAsFixed(1)}%). Bring it to 100% or less.';
      }
    }
    return null;
  }

  Future<void> _save() async {
    final error = _validationError();
    if (error != null) {
      _showMessage(error);
      return;
    }

    await widget.repository.setMonthlyBudget(
      double.tryParse(_monthlyBudgetController.text.trim()) ?? 0,
    );

    for (final group in _catalog.groups) {
      final text = _groupBudgetControllers[group.groupId]?.text.trim() ?? '';
      await widget.repository.setGroupBudget(
        group,
        double.tryParse(text) ?? 0,
      );
    }

    await widget.repository.saveShares(_draftShares, _catalog);
    await _load();

    if (!mounted) return;
    setState(() => _isDirty = false);
    _showMessage('Categories and budgets saved.');
  }

  // ----------------------------------------------------------------- utils

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          content: Text(message),
        ),
      );
  }

  Future<String?> _promptForName({
    required String title,
    required String hint,
    String? initial,
  }) {
    final controller = TextEditingController(text: initial ?? '');

    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 24,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: (value) => Navigator.pop(ctx, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<bool?> _confirm({
    required String title,
    required String message,
    required String confirmLabel,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Categories & Budgets'),
          centerTitle: true,
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Categories & Budgets'),
          centerTitle: true,
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Arrange', icon: Icon(Icons.drag_indicator_rounded)),
              Tab(text: 'Budgets', icon: Icon(Icons.pie_chart_outline_rounded)),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            TagArrangeView(
              catalog: _catalog,
              usage: _usage,
              repository: widget.repository,
              onMoveTag: _moveTag,
              onAddTag: _addTag,
              onDeleteTag: _deleteTag,
              onRenameTag: _renameTag,
              onRenameGroup: _renameGroup,
              onAddGroup: _addGroup,
              onDeleteGroup: _deleteGroup,
            ),
            TagBudgetView(
              catalog: _catalog,
              monthlyBudgetController: _monthlyBudgetController,
              groupBudgetControllers: _groupBudgetControllers,
              draftShares: _draftShares,
              onShareChanged: _onShareChanged,
              onSplitEvenly: _splitEvenly,
              onBudgetsChanged: _markDirty,
            ),
          ],
        ),
        floatingActionButton: _isDirty
            ? FloatingActionButton.extended(
                onPressed: _save,
                icon: const Icon(Icons.save_rounded),
                label: const Text('Save'),
              )
            : null,
      ),
    );
  }
}
