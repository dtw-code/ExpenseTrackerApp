import 'package:flutter/material.dart';

import 'package:expense_tracker/widgets/common/top_notice.dart';

/// Shows the "deleted — undo" notice (single or bulk delete).
///
/// Kept as its own name because the wording and the timing are a decision
/// of their own; the presentation is [TopNotice], which puts it at the top
/// of the screen and out of the way of the bottom bar.
class UndoSnackBar {
  UndoSnackBar._();

  static void show({
    required BuildContext context,
    required VoidCallback onUndo,
    String message = 'Expense deleted',
    String actionLabel = 'Undo',
    int durationSeconds = 4,
  }) {
    TopNotice.show(
      context,
      message: message,
      icon: Icons.delete_outline_rounded,
      actionLabel: actionLabel,
      onAction: onUndo,
      tone: TopNoticeTone.warning,
      duration: Duration(seconds: durationSeconds),
    );
  }

  /// Message when multiple expenses were deleted.
  static void showBulkUndo({
    required BuildContext context,
    required VoidCallback onUndo,
    int count = 0,
    int durationSeconds = 5,
  }) {
    show(
      context: context,
      onUndo: onUndo,
      message: count <= 1 ? 'Expense deleted' : '$count expenses deleted',
      actionLabel: 'Undo all',
      durationSeconds: durationSeconds,
    );
  }
}
