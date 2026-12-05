import 'package:flutter/material.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/widgets/common/auto_import_sheet.dart';
import 'package:expense_tracker/widgets/settings/categories_page.dart';
import 'package:expense_tracker/widgets/settings/agent_privacy_page.dart';
import 'package:expense_tracker/widgets/settings/agent_setup_page.dart';
import 'package:expense_tracker/widgets/settings/history_page.dart';
import 'package:expense_tracker/widgets/settings/nudges_page.dart';
import 'package:expense_tracker/widgets/settings/tool_bench_page.dart';

/// Settings. Home for the things that are configured once and then left
/// alone, so they do not clutter the screens used every day.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.categoryRepository});

  final CategoryRepository categoryRepository;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings'), centerTitle: true),
      body: ListView(
        children: [
          _SectionHeader('Budgeting'),
          ListTile(
            leading: const Icon(Icons.category_rounded),
            title: const Text('Categories & budgets'),
            subtitle: const Text(
              'Arrange tags into subcategories, set budgets and split them',
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (ctx) =>
                      CategoriesPage(repository: categoryRepository),
                ),
              );
            },
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.history_rounded),
            title: const Text('History'),
            subtitle: const Text('Every change made, with an undo on each'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (ctx) => const HistoryPage()));
            },
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.notifications_none_rounded),
            title: const Text('Summaries'),
            subtitle: const Text(
              'Occasional notifications about your own money, all off by '
              'default',
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (ctx) => const NudgesPage()));
            },
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.construction_rounded),
            title: const Text('Tool bench'),
            subtitle: const Text(
              'Run any finance-agent tool by hand and see its result',
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (ctx) => const ToolBenchPage()),
              );
            },
          ),
          const Divider(height: 1),
          _SectionHeader('Assistant'),
          ListTile(
            leading: const Icon(Icons.key_rounded),
            title: const Text('Assistant key'),
            subtitle: const Text(
              'Your own OpenRouter key, stored on this phone',
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (ctx) => const AgentSetupPage()),
              );
            },
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.privacy_tip_rounded),
            title: const Text('Assistant privacy'),
            subtitle: const Text(
              'Exactly what was sent, and a switch to send nothing',
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (ctx) => const AgentPrivacyPage()),
              );
            },
          ),
          const Divider(height: 1),
          _SectionHeader('Automation'),
          ListTile(
            leading: const Icon(Icons.sync_alt_rounded),
            title: const Text('Auto-import status'),
            subtitle: const Text('SMS and notification access for bank alerts'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => showAutoImportSheet(context),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
            child: Text(
              'Reminders for recurring bills are set per bill on the '
              'Recurring screen.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Text(
        label.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}
