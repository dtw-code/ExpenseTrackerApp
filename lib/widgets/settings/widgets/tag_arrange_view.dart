import 'package:flutter/material.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/models/expense_group.dart';

/// Drag-and-drop view: tags shown as chips under their subcategory, dragged
/// between subcategories, created and deleted in place.
class TagArrangeView extends StatelessWidget {
  const TagArrangeView({
    super.key,
    required this.catalog,
    required this.usage,
    required this.repository,
    required this.onMoveTag,
    required this.onAddTag,
    required this.onDeleteTag,
    required this.onRenameTag,
    required this.onRenameGroup,
    required this.onAddGroup,
    required this.onDeleteGroup,
  });

  final TagCatalog catalog;
  final Map<String, int> usage;
  final CategoryRepository repository;

  final void Function(ExpenseTag tag, String targetGroupId) onMoveTag;
  final void Function(ExpenseGroup group) onAddTag;
  final void Function(ExpenseTag tag) onDeleteTag;
  final void Function(ExpenseTag tag) onRenameTag;
  final void Function(ExpenseGroup group) onRenameGroup;
  final VoidCallback onAddGroup;
  final void Function(ExpenseGroup group) onDeleteGroup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Text(
          'Long-press a tag and drop it on another subcategory to move it. '
          'Budgets are set per subcategory, so moving a tag changes which '
          'budget it counts against.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        ...catalog.groups.map(
          (group) => _GroupDropZone(
            group: group,
            catalog: catalog,
            usage: usage,
            repository: repository,
            onMoveTag: onMoveTag,
            onAddTag: onAddTag,
            onDeleteTag: onDeleteTag,
            onRenameTag: onRenameTag,
            onRenameGroup: onRenameGroup,
            onDeleteGroup: onDeleteGroup,
          ),
        ),
        const SizedBox(height: 8),
        if (catalog.canAddGroup)
          OutlinedButton.icon(
            onPressed: onAddGroup,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text(
              'Add subcategory (${catalog.groups.length}/$kMaxGroups)',
            ),
          )
        else
          Text(
            'Maximum of $kMaxGroups subcategories reached.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

class _GroupDropZone extends StatelessWidget {
  const _GroupDropZone({
    required this.group,
    required this.catalog,
    required this.usage,
    required this.repository,
    required this.onMoveTag,
    required this.onAddTag,
    required this.onDeleteTag,
    required this.onRenameTag,
    required this.onRenameGroup,
    required this.onDeleteGroup,
  });

  final ExpenseGroup group;
  final TagCatalog catalog;
  final Map<String, int> usage;
  final CategoryRepository repository;

  final void Function(ExpenseTag tag, String targetGroupId) onMoveTag;
  final void Function(ExpenseGroup group) onAddTag;
  final void Function(ExpenseTag tag) onDeleteTag;
  final void Function(ExpenseTag tag) onRenameTag;
  final void Function(ExpenseGroup group) onRenameGroup;
  final void Function(ExpenseGroup group) onDeleteGroup;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tags = catalog.tagsIn(group.groupId);

    return DragTarget<ExpenseTag>(
      onWillAcceptWithDetails: (details) =>
          details.data.groupId != group.groupId,
      onAcceptWithDetails: (details) => onMoveTag(details.data, group.groupId),
      builder: (ctx, candidate, rejected) {
        final isTargeted = candidate.isNotEmpty;

        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          decoration: BoxDecoration(
            color: isTargeted
                ? colorScheme.primaryContainer.withOpacity(0.35)
                : colorScheme.surfaceVariant.withOpacity(0.25),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isTargeted
                  ? colorScheme.primary
                  : colorScheme.outline.withOpacity(0.3),
              width: isTargeted ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(group.icon, size: 18, color: colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      group.name,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    '${tags.length} ${tags.length == 1 ? 'tag' : 'tags'}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert_rounded, size: 20),
                    tooltip: 'Subcategory options',
                    onSelected: (value) {
                      if (value == 'rename') onRenameGroup(group);
                      if (value == 'delete') onDeleteGroup(group);
                    },
                    itemBuilder: (ctx) => [
                      const PopupMenuItem(
                        value: 'rename',
                        child: Text('Rename'),
                      ),
                      if (catalog.groups.length > 1)
                        const PopupMenuItem(
                          value: 'delete',
                          child: Text('Delete subcategory'),
                        ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ...tags.map(
                    (tag) => _DraggableTagChip(
                      tag: tag,
                      check: repository.canDeleteTag(
                        catalog: catalog,
                        tag: tag,
                        usage: usage,
                      ),
                      onDelete: () => onDeleteTag(tag),
                      onRename: () => onRenameTag(tag),
                    ),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.add_rounded, size: 16),
                    label: const Text('Add tag'),
                    onPressed: () => onAddTag(group),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DraggableTagChip extends StatelessWidget {
  const _DraggableTagChip({
    required this.tag,
    required this.check,
    required this.onDelete,
    required this.onRename,
  });

  final ExpenseTag tag;
  final TagDeleteCheck check;
  final VoidCallback onDelete;
  final VoidCallback onRename;

  @override
  Widget build(BuildContext context) {
    final chip = InputChip(
      avatar: Icon(tag.icon, size: 16),
      label: Text(tag.name),
      onPressed: onRename,
      onDeleted: onDelete,
      deleteIcon: Icon(
        check.allowed ? Icons.close_rounded : Icons.lock_outline_rounded,
        size: 16,
      ),
      deleteButtonTooltipMessage: check.allowed
          ? 'Delete ${tag.name}'
          : check.reason,
    );

    if (tag.isSystem) return chip;

    return LongPressDraggable<ExpenseTag>(
      data: tag,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: Material(
        color: Colors.transparent,
        child: Transform.translate(
          offset: const Offset(-40, -20),
          child: Chip(
            avatar: Icon(tag.icon, size: 16),
            label: Text(tag.name),
            backgroundColor: Theme.of(context).colorScheme.primaryContainer,
          ),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: chip),
      child: chip,
    );
  }
}
