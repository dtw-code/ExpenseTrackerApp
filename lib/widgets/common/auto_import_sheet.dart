import 'package:flutter/material.dart';

import 'package:expense_tracker/services/notification_access_service.dart';
import 'package:expense_tracker/services/sms_permission_service.dart';

/// Opens the auto-import status sheet (SMS receiver + notification listener).
Future<void> showAutoImportSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => const AutoImportSheet(),
  );
}

/// Shows whether bank-alert auto-import is wired up, and lets the user grant
/// the permissions it needs.
class AutoImportSheet extends StatefulWidget {
  const AutoImportSheet({super.key});

  @override
  State<AutoImportSheet> createState() => _AutoImportSheetState();
}

class _AutoImportSheetState extends State<AutoImportSheet> {
  bool _smsGranted = false;
  bool _notificationGranted = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final smsGranted = await SmsPermissionService.isReceiveSmsGranted();
    final notificationGranted =
        await NotificationAccessService.isNotificationAccessGranted();

    if (!mounted) return;
    setState(() {
      _smsGranted = smsGranted;
      _notificationGranted = notificationGranted;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.sync_alt_rounded,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  'Auto-import status',
                  style: theme.textTheme.titleMedium,
                ),
              ],
            ),
            const SizedBox(height: 12),
            _StatusTile(
              title: 'SMS receiver',
              enabled: _smsGranted,
              description: _smsGranted
                  ? 'RECEIVE_SMS permission granted.'
                  : 'Permission needed for SMS broadcast import.',
              actionLabel: _smsGranted ? null : 'Grant SMS permission',
              onAction: _smsGranted
                  ? null
                  : () async {
                      await SmsPermissionService.requestReceiveSmsPermission();
                      await _refresh();
                    },
            ),
            const SizedBox(height: 8),
            _StatusTile(
              title: 'Notification listener',
              enabled: _notificationGranted,
              description: _notificationGranted
                  ? 'Notification access enabled.'
                  : 'Enable notification access to import RCS/chat bank alerts.',
              actionLabel: _notificationGranted
                  ? null
                  : 'Open notification access',
              onAction: _notificationGranted
                  ? null
                  : () async {
                      await NotificationAccessService
                          .openNotificationAccessSettings();
                      await _refresh();
                    },
            ),
            const SizedBox(height: 12),
            Text(
              'Only matching bank debit alerts are processed. '
              'Other notifications are ignored.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusTile extends StatelessWidget {
  const _StatusTile({
    required this.title,
    required this.enabled,
    required this.description,
    required this.actionLabel,
    required this.onAction,
  });

  final String title;
  final bool enabled;
  final String description;
  final String? actionLabel;
  final Future<void> Function()? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceVariant.withOpacity(0.4),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            enabled ? Icons.check_circle_rounded : Icons.error_outline_rounded,
            color: enabled ? Colors.green : colorScheme.error,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(description, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          if (actionLabel != null && onAction != null)
            TextButton(
              onPressed: () {
                onAction!();
              },
              child: Text(actionLabel!),
            ),
        ],
      ),
    );
  }
}
